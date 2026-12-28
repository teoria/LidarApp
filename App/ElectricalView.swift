import LidarCore
import SwiftUI

/// Revisão dos pontos elétricos: confirmar, corrigir, descartar ou acrescentar o que o scan não pegou.
struct ElectricalView: View {
    let projectID: UUID
    @Binding var room: Room
    @Environment(Library.self) private var library
    @State private var adding = false

    var body: some View {
        List {
            if let project = library.project(projectID),
               let data = try? FloorPlanPDF.render(project: project, room: room, sheet: .electrical, preview: true) {
                Section { PDFThumbnail(data: data, title: "Planta de pontos elétricos") }
            }
            let unverified = room.walls.indices.filter { !room.walls[$0].isElectricallyVerified }
            if !unverified.isEmpty {
                Section {
                    Label("Paredes não verificadas: \(unverified.map(wallTag).joined(separator: ", "))", systemImage: "eye.slash").foregroundStyle(.attention)
                } footer: { Text("Não foram vistas de frente, a 1 ou 2 m. Podem ter pontos que não estão na lista.") }
            }
            Section("Pontos") {
                ForEach($room.electricalPoints) { $point in
                    NavigationLink { PointView(point: $point, room: room, photo: photo(point)) } label: { row(point) }
                        .swipeActions(edge: .leading) { Button("Confirmar") { point.status = .confirmed }.tint(.green) }
                        .swipeActions { Button("Descartar") { point.status = .rejected }.tint(.red) }
                }
                if room.electricalPoints.isEmpty { Text("Nenhum ponto. Marque durante o scan ou acrescente aqui.").foregroundStyle(.secondary) }
            }
            Section { } footer: {
                Text("A planta mostra só pontos visíveis. Não representa fiação embutida, circuitos nem carga, e não indica onde é seguro furar.")
            }
        }
        .navigationTitle("Pontos elétricos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Button { adding = true } label: { BarLabel("Acrescentar ponto", "plus") }.buttonStyle(.borderedProminent).disabled(room.walls.isEmpty)
            }
        }
        .sheet(isPresented: $adding) { AddPointView(room: room) { room.electricalPoints.append($0) } }
        .onDisappear { library.upsert(room, in: projectID) }
    }

    private func row(_ point: ElectricalPoint) -> some View {
        HStack(spacing: 14) {
            IconTile(icon: point.kind.icon, color: point.status == .rejected ? .gray : .accentColor)
            VStack(alignment: .leading) {
                Text(point.kind.name).strikethrough(point.status == .rejected)
                Text(place(point)).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            switch point.status {
            case .pending: Text("A confirmar").font(.caption).foregroundStyle(.attention)
            case .confirmed: Image(systemName: "checkmark.circle").foregroundStyle(.good).accessibilityLabel("Confirmado")
            case .rejected: Text("Descartado").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func place(_ point: ElectricalPoint) -> String {
        let height = "altura \(metres(point.height)) m"
        guard let i = room.walls.firstIndex(where: { $0.id == point.wallID }) else { return "Teto, \(height)" }
        // De dentro do cômodo, o canto esquerdo é o fim da parede.
        return "Parede \(wallTag(i)), a \(metres(room.walls[i].length.value - point.along)) m do canto esquerdo, \(height)"
    }

    private func photo(_ point: ElectricalPoint) -> URL? {
        guard let session = room.sessionID, let photo = point.photo else { return nil }
        return library.store.sessionURL(projectID, session).appending(path: photo)
    }
}

private struct PointView: View {
    @Binding var point: ElectricalPoint
    let room: Room
    let photo: URL?
    @State private var image: UIImage?

    var body: some View {
        Form {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 260)
                    .accessibilityLabel("Foto do ponto marcado")
            }
            Section {
                // Trocar parede por teto mudaria a posição; só oferece tipos do mesmo lugar.
                Picker("Tipo", selection: $point.kind) {
                    ForEach(ElectricalPoint.Kind.allCases.filter { $0.isOnCeiling == (point.wallID == nil) }, id: \.self) { Text($0.name).tag($0) }
                }
                LabeledContent("Altura do piso") {
                    TextField("Altura", value: Binding(get: { point.height.value }, set: { v in
                        guard v >= 0, v < 20, abs(v - point.height.value) > 0.0005 else { return }
                        point.height = Measure(v, .manual)
                    }), format: .number.precision(.fractionLength(2)).locale(Locale(identifier: "pt_BR")))
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
            }
            Section {
                TextField("Circuito", text: $point.circuit)
                TextField("Tensão", text: $point.voltage)
            } header: { Text("Informado por você") } footer: { Text("O app não mede circuito nem tensão.") }
            Section {
                Button("Confirmar ponto") { point.status = .confirmed }.disabled(point.status == .confirmed)
                Button("Descartar ponto", role: .destructive) { point.status = .rejected }.disabled(point.status == .rejected)
            }
        }
        .navigationTitle(point.kind.name)
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("OK") { endEditing() } } }
        .task { image = photo.flatMap(Self.crop) }
    }

    /// Recorte do centro, onde estava a mira. A câmera grava deitada, e o aparelho estava em pé.
    private static func crop(_ url: URL) -> UIImage? {
        guard let full = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
        let w = CGFloat(full.width), h = CGFloat(full.height), side = min(w, h) * 0.4
        return full.cropping(to: CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side))
            .map { UIImage(cgImage: $0, scale: 1, orientation: .right) }
    }
}

private struct AddPointView: View {
    let room: Room
    let add: (ElectricalPoint) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind = ElectricalPoint.Kind.outlet
    @State private var wall: UUID?
    @State private var along = 0.5
    @State private var height = 0.3
    private let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2)).locale(Locale(identifier: "pt_BR"))
    private var chosen: Wall? { room.walls.first { $0.id == wall } ?? room.walls.first }
    private var valid: Bool { chosen.map { (0...$0.length.value).contains(along) } ?? false && (0...room.ceilingHeight.value + 0.05).contains(height) }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Tipo", selection: $kind) {
                    // Ponto de teto precisa de posição no plano, que só o scan dá.
                    ForEach(ElectricalPoint.Kind.allCases.filter { !$0.isOnCeiling }, id: \.self) { Text($0.name).tag($0) }
                }
                Picker("Parede", selection: Binding(get: { chosen?.id }, set: { wall = $0 })) {
                    ForEach(Array(room.walls.enumerated()), id: \.element.id) { i, w in
                        Text("\(wallTag(i)), \(metres(w.length)) m").tag(Optional(w.id))
                    }
                }
                Section {
                    LabeledContent("Distância do canto") {
                        TextField("Distância", value: $along, format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Altura do piso") {
                        TextField("Altura", value: $height, format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    HStack {
                        ForEach([("Baixa", 0.3), ("Média", 1.1), ("Alta", 2.1)], id: \.0) { name, h in
                            Button(name) { height = h }.buttonStyle(.bordered)
                        }
                    }
                } footer: {
                    Text(valid ? "O canto é o da esquerda, de frente para a parede, dentro do cômodo." : "A distância ou a altura não cabe na parede.")
                }
            }
            .navigationTitle("Novo ponto")
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("OK") { endEditing() } }
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Acrescentar") {
                        guard let chosen else { return }
                        // O contorno é anti-horário: de dentro, o início da parede fica à direita.
                        add(ElectricalPoint(kind: kind, wallID: chosen.id, along: chosen.length.value - along,
                                            height: Measure(height, .manual), status: .confirmed))
                        dismiss()
                    }.disabled(!valid)
                }
            }
        }
    }
}

extension ElectricalPoint.Kind {
    var icon: String {
        switch self {
        case .outlet: "powerplug.fill"
        case .lightSwitch: "lightswitch.on"
        case .switchOutlet: "poweroutlet.type.n.fill"
        case .ceilingLight: "lamp.ceiling.fill"
        case .sconce: "lamp.desk.fill"
        case .spot: "light.recessed.fill"
        case .ceilingFan: "fan.ceiling.fill"
        case .panel: "bolt.square.fill"
        case .airConditioner: "air.conditioner.horizontal.fill"
        case .blankPlate: "square.fill"
        case .sensor: "sensor.fill"
        case .raceway: "line.diagonal"
        }
    }
}

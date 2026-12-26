import LidarCore
import PDFKit
import SwiftUI

/// Revisão obrigatória antes do PDF, com conferência por trena.
struct ReviewView: View {
    let projectID: UUID
    @State var room: Room
    @Environment(Library.self) private var library
    @State private var pdf: SharedPDF?
    @State private var error: String?

    private struct SharedPDF: Identifiable { let id = UUID(); let url: URL }
    private let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2...3)).locale(Locale(identifier: "pt_BR"))

    var body: some View {
        Form {
            if let project = library.project(projectID), let data = try? FloorPlanPDF.render(project: project, room: room, preview: true) {
                Section { PDFThumbnail(data: data, title: "Planta") }
            }
            if !room.warnings.isEmpty {
                Section("Pendências") {
                    ForEach(room.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
            }
            Section {
                TextField("Nome", text: edit(\.name))
                measure("Pé-direito", $room.ceilingHeight)
                if let area = room.area { LabeledContent("Área", value: "\(metres(area)) m²") }
            } header: { Text("Cômodo") } footer: { Text("* deduzido, conferir em campo") }

            Section {
                ForEach($room.walls) { $wall in
                    let tag = wallTag(room.walls.firstIndex { $0.id == wall.id } ?? 0)
                    HStack {
                        Text("Parede \(tag)")
                        Spacer()
                        Text(metres(wall.length)).monospacedDigit()
                        TextField("trena", value: $wall.tapeLength, format: number)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                            .accessibilityLabel("Medida de trena da parede \(tag)")
                    }
                }
                if let r = TapeReport(room.walls) {
                    LabeledContent("Erro médio (\(r.count))", value: String(format: "%.1f cm", locale: Locale(identifier: "pt_BR"), r.meanError * 100))
                        .foregroundStyle(r.meanError <= 0.02 ? .green : .red)
                    LabeledContent("Maior erro", value: String(format: "%.1f cm", locale: Locale(identifier: "pt_BR"), r.maxError * 100))
                }
            } header: { Text("Paredes, em metros") } footer: {
                Text("Digite a medida da trena para conferir o app. Ela não altera a planta.")
            }

            Section {
                NavigationLink { ElectricalView(projectID: projectID, room: $room) } label: {
                    LabeledContent("Pontos elétricos", value: "\(room.electricalPoints.filter { $0.status != .rejected }.count)")
                }
                if room.electricalPoints.contains(where: { $0.status == .pending }) {
                    Label("Há pontos a confirmar.", systemImage: "questionmark.circle").foregroundStyle(.orange)
                }
            }

            if room.isClosed {
                Section { NavigationLink("Elevações das paredes") { ElevationsView(projectID: projectID, room: room) } }
            }

            if let q = Quantities(room) {
                Section {
                    LabeledContent("Piso", value: "\(metres(q.floorArea)) m²")
                    LabeledContent("Forro", value: "\(metres(q.ceilingArea)) m²")
                    LabeledContent("Paredes, sem os vãos", value: "\(metres(q.netWallArea)) m²")
                    LabeledContent("Rodapé", value: "\(metres(q.baseboard)) m")
                } header: { Text("Quantitativos") } footer: { Text("O forro supõe teto plano.") }
            }

            if room.walls.contains(where: { $0.coverage != nil }) {
                Section {
                    ForEach(Array(room.walls.enumerated()), id: \.element.id) { i, wall in
                        LabeledContent("Parede \(wallTag(i))", value: percent(wall.coverage))
                    }
                    LabeledContent("Teto", value: percent(room.ceilingCoverage))
                    LabeledContent("Piso", value: percent(room.floorCoverage))
                } header: { Text("Quanto foi visto") } footer: { Text("Áreas atrás e embaixo de móveis contam como não vistas.") }
            }

            Section("Portas e janelas") {
                let tags = Dictionary(uniqueKeysWithValues: FloorPlanPDF.tagged(room.openings).map { ($0.1.id, $0.0) })
                ForEach($room.openings) { $opening in
                    VStack {
                        Picker(tags[opening.id] ?? "", selection: $opening.kind) {
                            Text("Porta").tag(Opening.Kind.door)
                            Text("Janela").tag(Opening.Kind.window)
                            Text("Vão").tag(Opening.Kind.opening)
                        }
                        measure("Largura", $opening.width)
                        measure("Altura", $opening.height)
                        if opening.kind == .window { measure("Peitoril", $opening.sill) }
                    }
                }
                .onDelete { room.openings.remove(atOffsets: $0) }
                if room.openings.isEmpty { Text("Nenhum vão detectado.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // O teclado decimal não tem tecla de retorno, e o valor só entra quando o campo perde o foco.
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("OK") { endEditing() } }
            ToolbarItem(placement: .bottomBar) {
                Button("Concluir revisão e emitir PDF") {
                    endEditing()
                    Task { try? await Task.sleep(for: .seconds(0.1)); emit() }  // deixa o campo em edição gravar
                }.buttonStyle(.borderedProminent)
            }
        }
        .onDisappear { library.upsert(room, in: projectID) }
        .sheet(item: $pdf) { ShareSheet(url: $0.url) }
        .alert("Erro", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func percent(_ v: Double?) -> String { v.map { "\(Int(($0 * 100).rounded()))%" } ?? "sem dado" }

    private func edit<T>(_ path: WritableKeyPath<Room, T>) -> Binding<T> {
        Binding(get: { room[keyPath: path] }, set: { room[keyPath: path] = $0 })
    }

    /// Campo de medida. Valor digitado passa a ter origem manual.
    private func measure(_ title: String, _ m: Binding<Measure>) -> some View {
        LabeledContent(title + (m.wrappedValue.origin == .deduced ? "*" : "")) {
            TextField(title, value: Binding(get: { m.wrappedValue.value }, set: { v in
                guard v >= 0, v < 100, abs(v - m.wrappedValue.value) > 0.0005 else { return }
                m.wrappedValue = Measure(v, .manual)
            }), format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }

    private func emit() {
        guard let project = library.project(projectID) else { return }
        room.reviewedAt = Date()
        library.upsert(room, in: projectID)
        do {
            let safe = room.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            let url = library.store.url(projectID).appending(path: "Planta - \(safe).pdf")
            try FloorPlanPDF.render(project: project, room: room).write(to: url, options: .atomic)
            pdf = SharedPDF(url: url)
        } catch { self.error = error.localizedDescription }
    }
}

/// Prévia da primeira página dentro de um formulário; o toque abre em tela cheia, com zoom.
/// É imagem porque um PDFView na mesma tela tira o foco dos campos, e eles não aceitam digitação.
struct PDFThumbnail: View {
    let data: Data
    let title: String

    var body: some View {
        if let page = PDFDocument(data: data)?.page(at: 0) {
            NavigationLink {
                PDFPreview(data: data).ignoresSafeArea(edges: .bottom).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            } label: {
                Image(uiImage: page.thumbnail(of: CGSize(width: 1200, height: 1200), for: .mediaBox))
                    .resizable().scaledToFit().accessibilityLabel("Prévia: \(title)")
            }
        }
    }
}

struct PDFPreview: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        let document = PDFDocument(data: data)
        view.displayMode = document.map { $0.pageCount > 1 } == true ? .singlePageContinuous : .singlePage
        view.document = document
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Fecha o teclado, o que grava o campo em edição.
@MainActor func endEditing() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

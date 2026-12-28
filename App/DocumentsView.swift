import LidarCore
import simd
import SwiftUI

/// Tudo o que o app entrega, de um cômodo ou do projeto. Nada sai do aparelho sem o usuário compartilhar.
struct DocumentsView: View {
    let projectID: UUID
    var roomID: Room.ID?
    @Environment(Library.self) private var library
    @State private var floorID: Floor.ID?
    @State private var working: String?
    @State private var file: File?
    @State private var error: String?

    private struct File: Identifiable { let id = UUID(); let url: URL }

    var body: some View {
        if let saved = library.project(projectID) {
            let project = saved.current
            let room = roomID.flatMap { saved.room($0) }, floor = project.floors.first { $0.id == floorID } ?? project.floors.first { !$0.rooms.isEmpty } ?? project.floors[0]
            let scope = room.map { [$0] } ?? project.rooms, pending = scope.filter { $0.reviewedAt == nil }
            List {
                if !pending.isEmpty {
                    Section {
                        Label("Falta revisar: \(pending.map(\.name).joined(separator: ", ")). Abra o cômodo e toque em Concluir revisão.", systemImage: "exclamationmark.triangle").foregroundStyle(.attention)
                    }
                }
                if room == nil, project.floors.count > 1 {
                    Section { Picker("Andar", selection: Binding(get: { floor.id }, set: { floorID = $0 })) { ForEach(project.floors) { Text($0.name).tag($0.id) } } }
                }
                Section(room.map { "Desenhos de \($0.name)" } ?? "Planta única: \(floor.name)") {
                    let name = room?.name ?? floor.name
                    button("Planta baixa", "square.split.bottomrightquarter.fill", "PDF com cotas, área e pé-direito", "Planta - \(name).pdf") { try render(project, room, floor, .dimensions) }
                    button("Pontos elétricos", "powerplug.fill", "PDF com tomadas, interruptores e luzes", "Eletrica - \(name).pdf") { try render(project, room, floor, .electrical) }
                    button("Planta de forro", "light.recessed.fill", "PDF do teto, com luzes, vigas e moldura", "Forro - \(name).pdf") { try render(project, room, floor, .ceiling) }
                    button("DXF para CAD", "square.on.circle", color: .indigo, "Planta em metros, para AutoCAD e parecidos", "Planta - \(name).dxf") { try room.map { try DXF.render(project: project, room: $0) } ?? DXF.render(project: project, floor: floor) }
                }
                Section {
                    NavigationLink { SectionView(project: project, room: room) } label: { TileRow(icon: "rectangle.split.1x2.fill", title: "Corte", detail: "PDF, você escolhe onde passa") }
                    if let room, room.isClosed { button("Elevações das paredes", "rectangle.portrait.on.rectangle.portrait.fill", "PDF com uma página por parede e a foto dela", "Elevacoes - \(room.name).pdf") { try elevations(project, room) } }
                    if let room, room.isClosed { button("Elevações em DXF", "square.on.circle", color: .indigo, "Só as linhas, sem a foto", "Elevacoes - \(room.name).dxf") { try DXF.renderElevations(project: project, room: room) } }
                    button("Planilha de quantitativos", "tablecells.fill", color: .good, "CSV com piso, forro, paredes e rodapé", "Quantitativos - \(room?.name ?? project.name).csv") {
                        guard pending.isEmpty else { throw FloorPlanError.notReviewed }
                        return Data(Quantities.csv(scope).utf8)
                    }
                }
                if room == nil {
                    Section {
                        button("Relatório de vistoria", "doc.text.image.fill", "PDF com medidas, fotos e pendências", "Relatorio - \(project.name).pdf") { try report(project) }
                        button("Modelo IFC para BIM", "cube.fill", color: .indigo, "Projeto em 3D para Revit e Archicad", "\(project.name).ifc") { try IFC.render(project: project) }
                    } header: { Text("Projeto inteiro") } footer: { Text("As elevações saem na tela de cada cômodo. As paredes saem com 15 cm onde a espessura não foi medida nem digitada, porque o LiDAR só vê a face interna.") }
                }
            }
            .busy(working.map { "Montando \($0)…" })
            .navigationTitle("Documentos")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $file) { ShareSheet(url: $0.url) }
            .alert("Não foi possível emitir", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        }
    }

    private func button(_ title: String, _ icon: String, color: Color = .accentColor, _ detail: String, _ name: String, _ make: @escaping @Sendable () throws -> Data) -> some View {
        Button {
            working = title.lowercased()
            let url = library.store.url(projectID).appending(path: safeName(name))
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) { try make().write(to: url, options: .atomic) }.value
                    file = File(url: url)
                } catch { self.error = error.localizedDescription }
                working = nil
            }
        } label: { TileRow(icon: icon, color: color, title: title, detail: detail) }
    }

    private nonisolated func render(_ project: Project, _ room: Room?, _ floor: Floor, _ sheet: FloorPlanPDF.Sheet) throws -> Data {
        if let room { return try FloorPlanPDF.render(project: project, room: room, sheet: sheet) }
        return try FloorPlanPDF.render(project: project, floor: floor, sheet: sheet)
    }

    private var sessions: @Sendable (Room) -> RecordedSession? {
        let store = library.store, projectID = projectID
        return { room in room.sessionID.flatMap { try? RecordedSession(url: store.sessionURL(projectID, $0)) } }
    }
    private var elevations: @Sendable (Project, Room) throws -> Data {
        let sessions = sessions
        return { project, room in
            let session = sessions(room)
            return try FloorPlanPDF.renderElevations(project: project, room: room) { session?.wallPhoto($0) }
        }
    }
    private var report: @Sendable (Project) throws -> Data {
        let sessions = sessions
        return { project in
            try ReportPDF.render(project: project, photo: { room, wall in sessions(room)?.wallPhoto(wall) }, mark: { room, path in
                // A foto do ponto é gravada deitada, como sai da câmera.
                guard let url = sessions(room)?.url.appending(path: path), let image = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
                let up = UIImage(cgImage: image, scale: 1, orientation: .right), size = CGSize(width: 480, height: 480 * up.size.height / up.size.width)
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                return UIGraphicsImageRenderer(size: size, format: format).image { _ in up.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
            })
        }
    }
}

/// Nome de arquivo sem separador de pasta.
func safeName(_ s: String) -> String { s.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-") }

/// Escolhe onde passa o corte, com a prévia ao vivo.
struct SectionView: View {
    let project: Project
    let room: Room?
    @Environment(Library.self) private var library
    @State private var quarter = 0
    @State private var position = 0.5
    @State private var file: URL?
    @State private var error: String?

    var body: some View {
        let cut = cut
        Form {
            Section {
                if let data = try? render(cut, preview: true) { PDFThumbnail(data: data, title: "Corte") }
                else { Text(room == nil && project.floors.allSatisfy(\.placedRooms.isEmpty) ? "Posicione os cômodos na planta do andar primeiro." : "O corte não passa por nenhum cômodo fechado. Mova a posição.").foregroundStyle(.secondary) }
            }
            Section {
                Picker("Olhando para", selection: $quarter) { ForEach(0..<4, id: \.self) { Text(["Cima", "Esquerda", "Baixo", "Direita"][$0]).tag($0) } }.pickerStyle(.segmented)
                Slider(value: $position, in: 0.02...0.98) { Text("Posição do corte") }
            } footer: { Text("A linha laranja na planta pequena mostra por onde o corte passa, e a seta, para onde se olha.") }
            Section {
                Button("Emitir corte em PDF", systemImage: "square.and.arrow.up") {
                    do {
                        let url = library.store.url(project.id).appending(path: safeName("Corte - \(room?.name ?? project.name).pdf"))
                        try render(cut, preview: false).write(to: url, options: .atomic)
                        file = url
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
        .navigationTitle("Corte")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: .constant(file != nil), onDismiss: { file = nil }) { if let file { ShareSheet(url: file) } }
        .alert("Não foi possível emitir", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func render(_ cut: SectionCut, preview: Bool) throws -> Data {
        if let room { return try FloorPlanPDF.renderSection(project: project, room: room, cut: cut, preview: preview) }
        return try FloorPlanPDF.renderSection(project: project, cut: cut, preview: preview)
    }

    /// Alinhado à parede mais longa, que quase sempre é a direção da casa.
    private var cut: SectionCut {
        let walls = (room.map { [$0] } ?? project.floors.flatMap(\.placedRooms)).flatMap(\.walls)
        guard let d = walls.max(by: { $0.length.value < $1.length.value })?.direction else { return SectionCut(point: .zero, angle: 0) }
        // Entre 0 e 90 graus, para "cima" ser cima na planta pequena.
        var base = atan2(d.y, d.x).truncatingRemainder(dividingBy: .pi / 2)
        if base > .pi / 4 { base -= .pi / 2 } else if base < -.pi / 4 { base += .pi / 2 }
        let angle = base + Double(quarter) * .pi / 2, view = SIMD2(-sin(angle), cos(angle))
        let s = walls.flatMap { [simd_dot($0.start, view), simd_dot($0.end, view)] }, low = s.min()!, high = s.max()!
        return SectionCut(point: view * (low + (high - low) * position), angle: angle)
    }
}

/// Papel, escala e quem assina. Vale para todas as pranchas do projeto.
struct SheetStyleView: View {
    let projectID: UUID
    @Environment(Library.self) private var library

    var body: some View {
        Form {
            Section("Folha") {
                Picker("Papel", selection: style(\.paper)) { ForEach(SheetStyle.Paper.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Picker("Escala", selection: style(\.scale)) {
                    Text("Automática").tag(Int?.none)
                    ForEach(SheetStyle.scales, id: \.self) { Text("1:\($0)").tag(Optional($0)) }
                }
                TextField("Número da prancha, ex.: 01/03", text: style(\.number))
                TextField("Revisão", text: style(\.revision))
            }
            Section {
                TextField("Cliente", text: style(\.client))
                TextField("Responsável", text: style(\.author))
                TextField("Registro no CREA ou CAU", text: style(\.registry))
            } header: { Text("Carimbo") } footer: { Text("Campo vazio não aparece. Se a escala escolhida não couber no papel, sai a maior que cabe, e o carimbo diz qual é.") }
        }
        .navigationTitle("Prancha e responsável")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func style<T>(_ path: WritableKeyPath<SheetStyle, T>) -> Binding<T> {
        Binding(get: { (library.project(projectID)?.sheet ?? SheetStyle())[keyPath: path] }, set: { value in
            library.update(projectID) { p in
                var s = p.sheet ?? SheetStyle()
                s[keyPath: path] = value
                p.sheet = s
            }
        })
    }
}

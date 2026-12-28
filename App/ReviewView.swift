import LidarCore
import PDFKit
import RoomPlan
import SwiftUI

/// Revisão obrigatória antes do PDF, com conferência por trena.
struct ReviewView: View {
    let projectID: UUID
    @State var room: Room
    @Environment(Library.self) private var library
    @State private var pdf: SharedPDF?
    @State private var error: String?
    @State private var continuing = false
    @State private var working = false
    @State private var addingBeam = false
    @State private var addingStair = false

    private struct SharedPDF: Identifiable { let id = UUID(); let url: URL }
    private let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2...3)).locale(Locale(identifier: "pt_BR"))

    var body: some View {
        // Um desenho só para a tela e as partes: as letras das paredes estão nele.
        let plan = library.project(projectID).flatMap { try? FloorPlanPDF.render(project: $0, room: room, preview: true) }
        Form {
            if let plan { Section { PDFThumbnail(data: plan, title: "Planta", drawingOnly: true) } footer: { if let date = room.reviewedAt { StatusTag(text: "Revisado em \(date.formatted(date: .abbreviated, time: .omitted))", icon: "checkmark", color: .good) } } }
            if !room.warnings.isEmpty {
                Section("Pendências") {
                    ForEach(room.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
                    NavigationLink("Como resolver") { HelpView(topic: .refazer) }
                }
            }
            if room.walls.contains(where: { $0.gap != nil }) { suggestions }
            Section("Conferir") {
                TextField("Nome do cômodo", text: edit(\.name)).font(.headline)
                part("Paredes e trena", "ruler.fill", counted(room.walls.count, "parede", "paredes") + tapeSummary, alert: room.wallChecks.contains(where: \.alert) ? "Há parede para conferir" : nil) {
                    planSection(plan)
                    wallList
                    wallChecks
                }
                part("Portas e janelas", "door.left.hand.open", openingSummary) {
                    planSection(plan)
                    openings
                }
                part("Teto e vigas", "square.topthird.inset.filled", "Pé-direito de \(metres(room.ceilingHeight)) m" + (plaster ? ", com gesso" : ""),
                     alert: room.beams?.contains { $0.status == .pending } == true ? "Há viga a confirmar" : nil) {
                    ceiling
                    beams
                }
                NavigationLink { ElectricalView(projectID: projectID, room: $room) } label: {
                    let points = room.electricalPoints.filter { $0.status != .rejected }
                    TileRow(icon: "powerplug.fill", title: "Pontos elétricos", detail: points.isEmpty ? "Nenhum marcado" : counted(points.count, "ponto", "pontos"),
                            alert: points.contains { $0.status == .pending } ? "Há ponto a confirmar" : nil)
                }
                if room.isClosed || room.stairs?.isEmpty == false {
                    part("Escada", "stairs", room.stairs?.isEmpty == false ? counted(room.stairs!.count, "escada", "escadas") : "Só se houver uma neste cômodo") {
                        planSection(plan)
                        stairs
                    }
                }
            }
            Section("Observações") {
                TextField("Infiltração, trinca, o que combinar com o cliente", text: Binding(get: { room.notes ?? "" }, set: { room.notes = $0.isEmpty ? nil : $0 }), axis: .vertical)
                    .lineLimit(2...8)
            }
            Section("Ver e entregar") {
                if let project = library.project(projectID), !room.walls.isEmpty {
                    NavigationLink { ModelView(project: project, room: room) } label: { TileRow(icon: "cube.fill", title: "Ver em 3D", detail: "Paredes, portas, janelas, vigas e escada") }
                }
                if room.isClosed {
                    NavigationLink { ElevationsView(projectID: projectID, room: room) } label: { TileRow(icon: "photo.on.rectangle.angled.fill", title: "Elevações das paredes", detail: "Cada parede de frente, com foto") }
                }
                if let area = room.area {
                    part("Quantitativos", "sum", "Área de \(metres(area)) m²") { quantities }
                }
                if room.walls.contains(where: { $0.coverage != nil }) {
                    part("Quanto foi visto", "eye.fill", "Paredes, teto e piso que o LiDAR viu") { seen }
                }
                if saved != nil {
                    NavigationLink { DocumentsView(projectID: projectID, roomID: room.id) } label: { TileRow(icon: "doc.on.doc.fill", title: "Documentos deste cômodo", detail: "Elétrica, forro, corte, elevações, DXF e planilha") }
                }
            }
            if canContinue {
                Section {
                    Button("Continuar gravação", systemImage: "camera.viewfinder") {
                        endEditing()
                        Task { try? await Task.sleep(for: .seconds(0.1)); library.upsert(room, in: projectID); continuing = true }
                    }
                } footer: { Text("Comece repassando duas paredes já escaneadas, com o canto entre elas, e siga para o que faltou. O que você já editou é mantido.") }
            }
            if hasFrames {
                Section {
                    Button("Medir de novo", systemImage: "arrow.clockwise") {
                        endEditing()
                        Task { try? await Task.sleep(for: .seconds(0.1)); await remeasure() }
                    }
                } footer: { Text("Refaz a planta com a gravação que já está no aparelho, sem escanear. Use depois de atualizar o app. O que você já editou é mantido.") }
            }

            Section {
                NavigationLink("Algo não ficou bom? Veja como refazer") { HelpView(topic: .refazer) }
            }
        }
        .busy(working ? "Medindo de novo…" : nil)
        .navigationTitle(room.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // O teclado decimal não tem tecla de retorno, e o valor só entra quando o campo perde o foco.
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("OK") { endEditing() } }
            ToolbarItemGroup(placement: .bottomBar) {
                if room.reviewedAt == nil {
                    Button("Exportar PDF") { afterEditing(export) }
                    Spacer()
                    Button { afterEditing(conclude) } label: { BarLabel("Concluir revisão", "checkmark") }.buttonStyle(.borderedProminent)
                } else {
                    Button { afterEditing(export) } label: { BarLabel("Exportar PDF", "square.and.arrow.up") }.buttonStyle(.borderedProminent)
                }
            }
        }
        .onDisappear {
            save()
        }
        .fullScreenCover(isPresented: $continuing, onDismiss: { if let saved { room = saved } }) {
            ScanView(projectID: projectID, roomName: room.name, continuing: room)
        }
        .sheet(item: $pdf) { ShareSheet(url: $0.url) }
        .alert("Erro", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    /// Uma parte da revisão numa tela só dela. O resumo na linha diz se vale abrir.
    private func part<Content: View>(_ title: String, _ icon: String, _ detail: String, alert: String? = nil, @ViewBuilder _ content: @escaping () -> Content) -> some View {
        NavigationLink {
            Form { content() }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("OK") { endEditing() } } }
                .alert("Erro", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
                // Na tela, e não na seção: numa seção cada linha abriria a sua folha, e elas se fecham.
                .sheet(isPresented: $addingBeam) { AddBeamView(room: room) { room.beams = (room.beams ?? []) + [$0] } }
                .sheet(isPresented: $addingStair) { AddStairView(room: room) { room.stairs = (room.stairs ?? []) + [$0] } }
                .onDisappear(perform: save)
        } label: { TileRow(icon: icon, title: title, detail: detail, alert: alert) }
    }

    @ViewBuilder private func planSection(_ plan: Data?) -> some View { if let plan { Section { PDFThumbnail(data: plan, title: "Planta", drawingOnly: true) } } }

    /// Depois de uma continuação, o que está no projeto é mais novo que esta tela.
    private func save() {
        guard let saved, saved.sessionID == room.sessionID else { return }
        room.replacedPlacement = saved.replacedPlacement
        room.placement = saved.placement  // muda na planta do andar, e não aqui
        library.upsert(room, in: projectID)
    }

    private var tapeSummary: String {
        TapeReport(room.walls).map { String(format: ", %.1f cm de erro médio", locale: Locale(identifier: "pt_BR"), $0.meanError * 100) } ?? ", nenhuma medida com trena"
    }
    private var openingSummary: String {
        let kinds: [(Opening.Kind, String, String)] = [(.door, "porta", "portas"), (.window, "janela", "janelas"), (.opening, "vão", "vãos")]
        let found = kinds.compactMap { kind, one, many in let n = room.openings.count { $0.kind == kind }; return n > 0 ? counted(n, one, many) : nil }
        return found.isEmpty ? "Nenhuma detectada" : found.joined(separator: ", ")
    }

    private var ceiling: some View {
        Section {
            measure(plaster ? "Pé-direito até o gesso" : "Pé-direito", $room.ceilingHeight)
            Toggle("Teto com gesso", isOn: Binding(get: { plaster }, set: { room.hasPlasterCeiling = $0 }))
            if plaster {
                LabeledContent("Do gesso até a laje") {
                    TextField("ex.: 0,15", value: Binding(get: { room.plasterDrop }, set: { v in
                        if let v, !(0..<3).contains(v) { return }
                        room.plasterDrop = v
                    }), format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("Distância do gesso até a laje, em metros")
                }
                if let slab = room.slabHeight { LabeledContent("Altura até a laje", value: "\(metres(slab)) m") }
            }
            LabeledContent("Moldura do teto") {
                TextField("altura, ex.: 0,15", value: Binding(get: { room.mouldingHeight }, set: { v in
                    if let v, !(0..<1).contains(v) { return }
                    room.mouldingHeight = v == 0 ? nil : v
                }), format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityLabel("Altura da moldura do teto, em metros")
            }
        } footer: {
            Text("* deduzido, conferir em campo. O pé-direito vai até o teto plano; a moldura não entra na conta." + (plaster ? " O LiDAR não atravessa o gesso: meça a distância até a laje por uma abertura, ou deixe em branco." : ""))
        }
    }

    private var wallList: some View {
        Section {
            ForEach($room.walls) { $wall in
                let tag = wallTag(room.walls.firstIndex { $0.id == wall.id } ?? 0)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Parede \(tag)")
                        if let tape = wall.tapeLength {
                            let off = abs(tape - wall.length.value) * 100
                            Text(off < 0.05 ? "igual à trena" : String(format: "%.1f cm de diferença", locale: Locale(identifier: "pt_BR"), off))
                                .font(.caption.weight(.medium)).foregroundStyle(off <= 2 ? .good : .attention)
                        }
                    }
                    Spacer()
                    Text(metres(wall.length)).monospacedDigit()
                    TextField("trena", value: $wall.tapeLength, format: number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 84)
                        .padding(.vertical, 6).padding(.trailing, 8).background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 8))
                        .accessibilityLabel("Medida de trena da parede \(tag)")
                }
            }
            LabeledContent("Espessura") {
                TextField("0,15 assumida", value: thickness, format: number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    .accessibilityLabel("Espessura das paredes do cômodo, em metros")
            }
            if let r = TapeReport(room.walls) {
                LabeledContent("Erro médio (\(r.count))", value: String(format: "%.1f cm", locale: Locale(identifier: "pt_BR"), r.meanError * 100))
                    .foregroundStyle(r.meanError <= 0.02 ? .green : .red)
                LabeledContent("Maior erro", value: String(format: "%.1f cm", locale: Locale(identifier: "pt_BR"), r.maxError * 100))
            }
            if room.isClosed, room.walls.contains(where: { $0.inOutline && $0.tapeLength != nil && abs($0.tapeLength! - $0.length.value) > 0.001 }) {
                Button("Ajustar a planta pela trena", systemImage: "ruler") {
                    endEditing()
                    Task {
                        try? await Task.sleep(for: .seconds(0.1))
                        do { room = try room.adjustedToTape() } catch { self.error = error.localizedDescription }
                    }
                }
            }
        } header: { Text("Paredes, em metros") } footer: {
            Text("Digite a medida da trena, de canto a canto, para conferir o app. Ela só muda a planta se você tocar em Ajustar: as paredes vizinhas acompanham, e os ângulos ficam. Para desfazer, apague os números e toque em Medir de novo.\n\nA espessura vale para todas as paredes do cômodo: meça na lateral de uma porta. Em branco, o app usa a distância até o cômodo vizinho ou, sem vizinho, 15 cm.")
        }
    }

    @ViewBuilder private var wallChecks: some View {
        let checks = room.wallChecks
        if !checks.isEmpty {
            Section {
                ForEach(checks.filter(\.alert), id: \.text) { Label($0.text, systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
                let good = checks.filter { !$0.alert }
                if !good.isEmpty {
                    DisclosureGroup(good.count == 1 ? "1 conferência sem problema" : "\(good.count) conferências sem problema") { ForEach(good, id: \.text) { Text($0.text) } }
                }
            } header: { Text("Conferência das paredes") } footer: { Text("O app compara cada parede com a que está de frente para ela, e as vezes em que o sensor passou pela mesma parede.") }
        }
    }

    private var openings: some View {
        Section {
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
                    if opening.kind == .door {
                        let options = room.swings(of: opening)
                        Picker("Abre", selection: Binding(get: { options.firstIndex { $0.swing == opening.swing } }, set: { opening.swing = $0.map { options[$0].swing } })) {
                            Text("Não informado").tag(Int?.none)
                            ForEach(options.indices, id: \.self) { Text(options[$0].name).tag(Optional($0)) }
                        }
                    }
                }
            }
            .onDelete { room.removeOpenings(at: $0) }
            if room.openings.isEmpty { Text("Nenhum vão detectado.").foregroundStyle(.secondary) }
        } footer: {
            if room.openings.contains(where: { $0.kind == .door }) { Text("O sensor não vê para que lado a porta abre. Fique dentro do cômodo, de frente para a porta fechada, e escolha.") }
        }
    }

    @ViewBuilder private var quantities: some View {
        if let q = Quantities(room) {
            Section {
                LabeledContent("Piso", value: "\(metres(q.floorArea)) m²")
                LabeledContent(plaster ? "Forro de gesso" : "Forro", value: "\(metres(q.ceilingArea)) m²")
                LabeledContent("Paredes, sem os vãos", value: "\(metres(q.netWallArea)) m²")
                LabeledContent("Rodapé", value: "\(metres(q.baseboard)) m")
                if room.mouldingHeight != nil, let p = room.perimeter { LabeledContent("Moldura do teto", value: "\(metres(p)) m") }
            } footer: { Text("O forro supõe teto plano.") }
        }
    }

    private var seen: some View {
        Section {
            ForEach(Array(room.walls.enumerated()), id: \.element.id) { i, wall in
                LabeledContent("Parede \(wallTag(i))", value: percent(wall.coverage))
            }
            LabeledContent("Teto", value: percent(room.ceilingCoverage))
            LabeledContent("Piso", value: percent(room.floorCoverage))
        } footer: { Text("Áreas atrás e embaixo de móveis contam como não vistas.") }
    }

    /// Vigas achadas no teto. Só entram na entrega depois de confirmadas.
    @ViewBuilder private var beams: some View {
        let found = room.beams ?? []
        if room.isClosed || !found.isEmpty {
            Section {
                ForEach(Array(found.enumerated()), id: \.element.id) { i, beam in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Viga \(i + 1)").strikethrough(beam.status == .rejected)
                            Spacer()
                            switch beam.status {
                            case .pending: Text("A confirmar").font(.caption).foregroundStyle(.attention)
                            case .confirmed: Image(systemName: "checkmark.circle").foregroundStyle(.good).accessibilityLabel("Confirmada")
                            case .rejected: Text("Descartada").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(room.place(of: beam)).font(.subheadline).foregroundStyle(.secondary)
                        if beam.status != .rejected {
                            measure("Largura", beamMeasure(beam, \.width))
                            measure("Altura, do teto para baixo", beamMeasure(beam, \.drop))
                        }
                        HStack {
                            if beam.status != .confirmed { Button("Confirmar") { set(beam) { $0.status = .confirmed } }.buttonStyle(.borderedProminent) }
                            if beam.status != .rejected { Button("Descartar") { set(beam) { $0.status = .rejected } }.buttonStyle(.bordered) }
                        }
                    }
                }
                if room.isClosed { Button("Acrescentar viga", systemImage: "plus") { addingBeam = true } }
            } header: { Text("Vigas") } footer: {
                Text(found.contains { $0.status == .pending } ? "Em laranja na planta: vigas a confirmar. O PDF só sai depois que cada uma for confirmada ou descartada." : "O app mostra o volume que se vê no teto, e não avalia a estrutura.")
            }
        }
    }

    /// O sensor não entrega os degraus: a escada entra com as medidas da trena.
    @ViewBuilder private var stairs: some View {
        let typed = room.stairs ?? []
        if room.isClosed || !typed.isEmpty {
            Section {
                ForEach(typed) { s in
                    LabeledContent(s.label) { Text("sobe \(metres(s.climb)) m") }
                }
                .onDelete { room.stairs?.remove(atOffsets: $0) }
                if room.isClosed { Button("Acrescentar escada", systemImage: "plus") { addingStair = true } }
            } header: { Text("Escadas") } footer: {
                Text(typed.isEmpty ? "O scan não mede degraus. Digite as medidas de trena no cômodo de onde a escada sobe." : "Para corrigir, arraste a linha para a esquerda, exclua e acrescente de novo.")
            }
        }
    }

    private func set(_ beam: Beam, _ change: (inout Beam) -> Void) {
        guard let i = room.beams?.firstIndex(where: { $0.id == beam.id }) else { return }
        change(&room.beams![i])
    }
    private func beamMeasure(_ beam: Beam, _ path: WritableKeyPath<Beam, Measure>) -> Binding<Measure> {
        Binding(get: { beam[keyPath: path] }, set: { m in if m.value > 0 { set(beam) { $0[keyPath: path] = m } } })
    }

    /// Paredes que saíram mais baixas que as outras. Nada muda sem resposta.
    private var suggestions: some View {
        Section {
            ForEach($room.walls) { $wall in
                if let gap = wall.gap {
                    let tag = wallTag(room.walls.firstIndex { $0.id == wall.id } ?? 0)
                    VStack(alignment: .leading, spacing: 10) {
                        switch gap.answer {
                        case nil:
                            Text("A parede \(tag) saiu \(Int(((gap.below + gap.above) * 100).rounded())) cm mais baixa que as outras: \(place(gap)).")
                            HStack {
                                Button(gap.below > 0 ? (gap.above > 0 ? "Completar" : "Completar até o piso") : "Completar até o teto") { wall.gap?.answer = .complete }.buttonStyle(.borderedProminent)
                                Button("É baixa mesmo") { wall.gap?.answer = .short }.buttonStyle(.bordered)
                            }
                        case .complete:
                            LabeledContent("Parede \(tag): completada") { Button("Desfazer") { wall.gap?.answer = nil }.buttonStyle(.borderless) }
                        case .short:
                            LabeledContent("Parede \(tag): \(metres(room.span(of: wall).height)) m") { Button("Desfazer") { wall.gap?.answer = nil }.buttonStyle(.borderless) }
                        }
                    }
                }
            }
        } header: { Text("Sugestões de ajuste") } footer: { Text("A altura completada é deduzida, não medida. Escolha “É baixa mesmo” para meia-parede ou teto rebaixado.") }
    }
    private func place(_ gap: WallGap) -> String {
        [gap.below > 0 ? (gap.below <= 0.3 ? "começa acima do rodapé, e não na quina do chão" : "não chega ao piso") : nil, gap.above > 0 ? "não chega ao teto" : nil]
            .compactMap { $0 }.joined(separator: " e ")
    }

    /// Um valor só para o cômodo. Aparece preenchido quando foi digitado, e em branco volta à dedução.
    private var thickness: Binding<Double?> {
        let first = room.walls.first?.thickness, typed = first?.origin == .manual && room.walls.allSatisfy { $0.thickness == first } ? first?.value : nil
        return Binding(get: { typed }, set: { v in
            if let v, !(0.03...1).contains(v) { return }
            guard v != typed else { return }
            for i in room.walls.indices { room.walls[i].thickness = v.map { Measure($0, .manual) } }
        })
    }
    private var plaster: Bool { room.hasPlasterCeiling == true }
    private var saved: Room? { library.project(projectID)?.room(room.id) }
    private var hasFrames: Bool {
        guard let id = room.sessionID else { return false }
        return FileManager.default.fileExists(atPath: library.store.sessionURL(projectID, id).appending(path: "frames").path)
    }
    private func remeasure() async {
        working = true
        defer { working = false }
        do { room = try await library.remeasure(room, in: projectID) }
        catch { self.error = error.localizedDescription }
    }
    private var canContinue: Bool {
        guard RoomCaptureSession.isSupported, let id = room.sessionID else { return false }
        return (try? RecordedSession(url: library.store.sessionURL(projectID, id)))?.canContinue == true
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

    /// O campo em edição só grava o valor quando perde o foco.
    private func afterEditing(_ action: @escaping () -> Void) {
        endEditing()
        Task { try? await Task.sleep(for: .seconds(0.1)); action() }
    }

    private func conclude() {
        // Revisado quer dizer sem pergunta em aberto.
        guard room.beams?.contains(where: { $0.status == .pending }) != true else { error = FloorPlanError.pendingBeams.localizedDescription; return }
        room.reviewedAt = Date()
        library.upsert(room, in: projectID)
    }

    private func export() {
        guard room.reviewedAt != nil else { error = "Conclua a revisão antes de exportar o PDF."; return }
        library.upsert(room, in: projectID)
        guard let project = library.project(projectID) else { return }
        do {
            let safe = room.name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
            let url = library.store.url(projectID).appending(path: "Planta - \(safe).pdf")
            try FloorPlanPDF.render(project: project, room: room).write(to: url, options: .atomic)
            pdf = SharedPDF(url: url)
        } catch { self.error = error.localizedDescription }
    }
}

/// Viga que o scan não achou, de um lado a outro do cômodo.
private struct AddBeamView: View {
    let room: Room
    let done: (Beam) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var wall: Wall.ID?
    @State private var distance: Double?
    @State private var width: Double?
    @State private var drop: Double?
    @State private var refused = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Paralela à parede", selection: $wall) {
                        Text("Escolha").tag(Wall.ID?.none)
                        ForEach(room.outline) { w in Text(wallTag(room.walls.firstIndex { $0.id == w.id } ?? 0)).tag(Optional(w.id)) }
                    }
                    field("Distância até a viga", $distance)
                    field("Largura", $width)
                    field("Altura, do teto para baixo", $drop)
                } footer: { Text("Em metros. A distância vai da parede até a face mais próxima da viga; use 0 para viga encostada. As letras são as da prévia da planta.") }
                if refused { Label("Escolha a parede e preencha as três medidas. A viga tem de cair dentro do cômodo.", systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
            }
            .navigationTitle("Acrescentar viga")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Acrescentar") {
                        endEditing()
                        Task {
                            try? await Task.sleep(for: .seconds(0.1))
                            guard let wall, let distance, let width, let drop, let beam = room.beam(along: wall, distance: distance, width: width, drop: drop) else { refused = true; return }
                            done(beam)
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private func field(_ title: String, _ value: Binding<Double?>) -> some View {
        LabeledContent(title) {
            TextField("0,00", value: value, format: .number.precision(.fractionLength(2)).locale(Locale(identifier: "pt_BR")))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).accessibilityLabel("\(title), em metros")
        }
    }
}

/// Escada medida com a trena, encostada ou paralela a uma parede.
private struct AddStairView: View {
    let room: Room
    let done: (Stair) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var wall: Wall.ID?
    @State private var toRight = true
    @State private var corner: Double?
    @State private var distance: Double?
    @State private var width: Double?
    @State private var tread: Double?
    @State private var rise: Double?
    @State private var risers: Int?
    @State private var shape = Stair.Shape.straight
    @State private var firstRisers: Int?
    @State private var turnsLeft = false
    @State private var refused = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Formato", selection: $shape) {
                        Text("Reta").tag(Stair.Shape.straight)
                        Text("Em L, com patamar").tag(Stair.Shape.quarter)
                        Text("Em U, com patamar").tag(Stair.Shape.half)
                    }
                    count("Espelhos até o andar de cima", $risers)
                    if shape != .straight {
                        count("Espelhos até o patamar", $firstRisers)
                        Picker("No patamar, vira para a", selection: $turnsLeft) { Text("Direita").tag(false); Text("Esquerda").tag(true) }
                    }
                    field("Altura do espelho", $rise)
                    field("Piso, a parte onde se pisa", $tread)
                    field("Largura", $width)
                } header: { Text("Degraus") } footer: {
                    Text("Em metros. Espelho é a parte de pé do degrau. Conte todos, inclusive o último, que já chega no andar de cima." + (rise.flatMap { r in risers.map { " Total: \(metres(r * Double($0))) m." } } ?? ""))
                }
                Section {
                    Picker("Ao lado da parede", selection: $wall) {
                        Text("Escolha").tag(Wall.ID?.none)
                        ForEach(room.outline) { w in Text(wallTag(room.walls.firstIndex { $0.id == w.id } ?? 0)).tag(Optional(w.id)) }
                    }
                    Picker("Começa subindo para a", selection: $toRight) { Text("Direita").tag(true); Text("Esquerda").tag(false) }
                    field("Do canto esquerdo ao primeiro degrau", $corner)
                    field("Da parede até a escada", $distance)
                } header: { Text("Lugar") } footer: { Text("De dentro do cômodo, de frente para a parede. Em branco vale 0, a escada encostada. As letras são as da prévia da planta.") }
                if refused { Label("Confira a parede, os números e o lado. A escada tem de caber dentro do cômodo.", systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
            }
            .navigationTitle("Escada")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Acrescentar") {
                        endEditing()
                        Task {
                            try? await Task.sleep(for: .seconds(0.1))
                            guard let wall, let width, let tread, let rise, let risers,
                                  let stair = room.stair(along: wall, toRight: toRight, corner: corner ?? 0, distance: distance ?? 0, width: width, tread: tread, rise: rise, risers: risers,
                                                         shape: shape, firstRisers: firstRisers ?? 0, turnsLeft: turnsLeft) else { refused = true; return }
                            done(stair)
                            dismiss()
                        }
                    }
                }
            }
        }
    }

    private func field(_ title: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0,00", value: value, format: .number.precision(.fractionLength(2...3)).locale(Locale(identifier: "pt_BR")))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80).accessibilityLabel("\(title), em metros")
        }
    }
    private func count(_ title: String, _ value: Binding<Int?>) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField("0", value: value, format: .number).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 80).accessibilityLabel(title)
        }
    }
}

/// Prévia da primeira página dentro de um formulário; o toque abre em tela cheia, com zoom.
/// É imagem porque um PDFView na mesma tela tira o foco dos campos, e eles não aceitam digitação.
struct PDFThumbnail: View {
    let data: Data
    let title: String
    /// Sem o carimbo, que ocupa 73 mm à direita, as letras e cotas ficam legíveis na lista.
    var drawingOnly = false

    var body: some View {
        if let page = PDFDocument(data: data)?.page(at: 0) {
            NavigationLink {
                PDFPreview(data: data).ignoresSafeArea(edges: .bottom).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            } label: {
                Image(uiImage: image(page)).resizable().scaledToFit().clipShape(.rect(cornerRadius: 8))
                    .accessibilityLabel("Prévia: \(title)")
            }
        }
    }
}

extension PDFThumbnail {
    private func image(_ page: PDFPage) -> UIImage {
        let whole = page.thumbnail(of: CGSize(width: 1600, height: 1600), for: .mediaBox), paper = page.bounds(for: .mediaBox).width
        guard drawingOnly, let cg = whole.cgImage else { return whole }
        let k = Double(cg.width) / paper, edge = 8 / 25.4 * 72, block = 74 / 25.4 * 72
        return cg.cropping(to: CGRect(x: edge * k, y: edge * k, width: (paper - edge - block) * k, height: Double(cg.height) - 2 * edge * k)).map { UIImage(cgImage: $0) } ?? whole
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

struct ShareSheet: UIViewControllerRepresentable {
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

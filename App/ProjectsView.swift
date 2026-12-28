import LidarCore
import RoomPlan
import SwiftUI

struct ProjectsView: View {
    @Environment(Library.self) private var library
    @State private var path = NavigationPath()
    @State private var creating = false
    @State private var name = ""
    @State private var deleting: Project?

    var body: some View {
        @Bindable var library = library
        NavigationStack(path: $path) {
            List {
                if !RoomCaptureSession.isSupported {
                    TileRow(icon: "sensor.tag.radiowaves.forward", color: .attention, title: "Este aparelho não tem LiDAR",
                            detail: "Você pode abrir projetos, mas não escanear. É preciso um iPhone Pro a partir do 12 Pro ou um iPad Pro a partir de 2020.")
                }
                Section {
                    ForEach(library.projects) { project in
                        NavigationLink(value: project.id) { row(project) }
                            .swipeActions { Button("Excluir", systemImage: "trash", role: .destructive) { deleting = project } }
                    }
                }
                ForEach(library.failures, id: \.self) { Label($0, systemImage: "xmark.octagon").foregroundStyle(.red) }
            }
            .overlay {
                if library.projects.isEmpty, library.failures.isEmpty {
                    ContentUnavailableView {
                        Label("Comece pelo primeiro projeto", systemImage: "viewfinder")
                    } description: {
                        Text("Um projeto junta os cômodos de um imóvel. Você escaneia, confere com a trena e entrega a planta.")
                    } actions: {
                        Button("Novo projeto", systemImage: "plus", action: create).buttonStyle(.borderedProminent).controlSize(.large)
                        NavigationLink("Ver como funciona") { HelpView() }
                    }
                }
            }
            .navigationTitle("Projetos")
            .navigationDestination(for: UUID.self) { ProjectView(projectID: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { HelpView() } label: { Text("Ajuda") }
                }
                if !library.projects.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        Button(action: create) { BarLabel("Novo projeto", "plus") }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .alert("Novo projeto", isPresented: $creating) {
                TextField("Nome, ex.: Apartamento da Ana", text: $name)
                Button("Cancelar", role: .cancel) {}
                Button("Criar") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines), project = Project(name: trimmed.isEmpty ? "Projeto sem nome" : trimmed)
                    if library.save(project) { path.append(project.id) }
                }
            }
            .confirmationDialog("Excluir o projeto e todas as gravações dele?", isPresented: .constant(deleting != nil), titleVisibility: .visible) {
                Button("Excluir de vez", role: .destructive) { if let deleting { library.delete(deleting) }; deleting = nil }
                Button("Cancelar", role: .cancel) { deleting = nil }
            } message: { Text("Não é possível desfazer.") }
            .alert("Erro", isPresented: .constant(library.error != nil)) {
                Button("OK") { library.error = nil }
            } message: { Text(library.error ?? "") }
        }
    }

    private func create() { name = ""; creating = true }

    private func row(_ project: Project) -> some View {
        HStack(spacing: 14) {
            PlanThumb(rooms: project.portrait).frame(width: 72, height: 72)
            VStack(alignment: .leading, spacing: 4) {
                Text(project.name).font(.headline)
                Text(project.summary).font(.subheadline).foregroundStyle(.secondary)
                let rooms = project.current.rooms, pending = rooms.filter { $0.reviewedAt == nil }.count
                if pending > 0 { StatusTag(text: "\(pending) a revisar", icon: "pencil.line") }
                else if !rooms.isEmpty { StatusTag(text: "Revisado", icon: "checkmark", color: .good) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

struct ProjectView: View {
    @Environment(Library.self) private var library
    let projectID: UUID
    @State private var preparing = false
    @State private var scanName: ScanName?
    @State private var working = false
    @State private var recoverable: [RecordedSession] = []

    struct ScanName: Identifiable { let id = UUID(); let value: String; let floor: Floor.ID?; let near: Room? }
    @State private var deleting: Room?
    @State private var renaming = false
    @State private var newName = ""

    var body: some View {
        if let project = library.project(projectID) {
            List {
                Section {
                    if !project.portrait.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            PlanThumb(rooms: project.portrait, width: 5, margin: 44).frame(height: 190)
                            Text(project.summary).font(.title3.weight(.semibold))
                        }
                        .padding(.vertical, 6)
                    }
                    next(project)
                    if !project.portrait.isEmpty {
                        NavigationLink { ModelView(project: project) } label: { TileRow(icon: "cube.fill", title: "Ver em 3D", detail: "Gire e aproxime a planta com os dedos") }
                    }
                }
                ForEach(Array(zip(project.floors, project.levels)), id: \.0.id) { floor, level in
                    FloorSection(project: project, floor: floor, level: level, moving: { room, target in move(room, to: target) }, deleting: { deleting = $0 })
                }
                Section {
                    Button("Acrescentar andar", systemImage: "square.stack.3d.up") {
                        library.update(projectID) { $0.floors.append(Floor(name: $0.floors.count == 1 ? "Superior" : "\($0.floors.count)º andar")) }
                    }
                    ForEach(project.levelWarnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
                }
                if !project.rooms.isEmpty {
                    Section("Entregar") {
                        NavigationLink { DocumentsView(projectID: projectID) } label: { TileRow(icon: "doc.on.doc.fill", title: "Documentos", detail: "PDF, DXF, planilha, relatório e IFC") }
                        NavigationLink { SheetStyleView(projectID: projectID) } label: { TileRow(icon: "signature", title: "Prancha e responsável", detail: "Papel, escala e quem assina") }
                        NavigationLink { SiteView(projectID: projectID) } label: { TileRow(icon: "globe", title: "Site e link do cliente", detail: "O cliente vê a planta no navegador") }
                    }
                }
                Section("Dados do projeto") {
                    LabeledContent("Nome") { Button(project.name) { newName = project.name; renaming = true }.accessibilityHint("Muda o nome do projeto") }
                    TextField("Endereço", text: Binding(get: { library.project(projectID)?.address ?? "" }, set: { address in
                        guard var p = library.project(projectID) else { return }
                        p.address = address
                        library.save(p)
                    }))
                }
                if !recoverable.isEmpty {
                    Section("Scans interrompidos") {
                        ForEach(recoverable, id: \.manifest.id) { session in
                            Button("Recuperar scan de \(session.manifest.createdAt.formatted(date: .abbreviated, time: .shortened))") {
                                recover(session)
                            }
                        }
                    }
                }
                #if DEBUG && targetEnvironment(simulator)
                Section("Desenvolvimento") { Button("Criar cômodo de exemplo") { addExample() } }
                #endif
            }
            .busy(working ? "Processando…" : nil)
            .alert("Nome do projeto", isPresented: $renaming) {
                TextField("Nome", text: $newName)
                Button("Cancelar", role: .cancel) {}
                Button("Salvar") {
                    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { library.update(projectID) { $0.name = trimmed } }
                }
            }
            .navigationTitle(project.name)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button { preparing = true } label: { BarLabel("Escanear cômodo", "viewfinder") }
                        .buttonStyle(.borderedProminent)
                        .disabled(!RoomCaptureSession.isSupported || working)
                }
            }
            .sheet(isPresented: $preparing) {
                PrepareView(floors: project.floors, used: Set(project.rooms.map(\.name)), starts: project.rooms.filter(canStart)) { name, floor, near in
                    preparing = false
                    // A capa só abre depois de a folha fechar.
                    Task { try? await Task.sleep(for: .seconds(0.6)); scanName = ScanName(value: name, floor: floor, near: near) }
                }
            }
            .fullScreenCover(item: $scanName, onDismiss: refresh) { ScanView(projectID: projectID, roomName: $0.value, near: $0.near, floor: $0.floor) }
            .confirmationDialog("Excluir \(deleting?.name ?? "") e a gravação dele?", isPresented: .constant(deleting != nil), titleVisibility: .visible) {
                Button("Excluir de vez", role: .destructive) { if let deleting { library.delete(deleting, in: projectID) }; deleting = nil }
                Button("Cancelar", role: .cancel) { deleting = nil }
            } message: { Text("Não é possível desfazer.") }
            .onAppear(perform: refresh)
        } else {
            ContentUnavailableView("Projeto não encontrado", systemImage: "questionmark.folder")
        }
    }

    /// Uma coisa por vez: o próximo passo até a entrega.
    @ViewBuilder private func next(_ project: Project) -> some View {
        let rooms = project.current.rooms
        if rooms.isEmpty {
            TileRow(icon: "viewfinder", title: "Escaneie o primeiro cômodo", detail: "Toque em Escanear cômodo e dê uma volta devagar, com o iPhone virado para as paredes.")
        } else if let floor = project.floors.first(where: { !$0.repeats.isEmpty }) {
            NavigationLink { FloorView(projectID: projectID, floorID: floor.id) } label: { TileRow(icon: "square.on.square", color: .attention, title: "Escolha entre dois scans", detail: "Há dois scans do mesmo lugar em \(floor.name).") }
        } else if let room = rooms.first(where: { $0.reviewedAt == nil }) {
            NavigationLink { ReviewView(projectID: projectID, room: room) } label: { TileRow(icon: "pencil.and.ruler.fill", color: .attention, title: "Revise \(room.name)", detail: "Confira com a trena e toque em Concluir revisão.") }
        } else if rooms.count > 1, let floor = project.floors.first(where: { $0.rooms.contains { $0.placement == nil && $0.replacedPlacement == nil } }) {
            NavigationLink { FloorView(projectID: projectID, floorID: floor.id) } label: { TileRow(icon: "square.grid.2x2.fill", color: .attention, title: "Monte a planta do andar", detail: "Falta pôr um cômodo no lugar em \(floor.name).") }
        } else if let floor = project.floors.first(where: { !$0.overlaps.isEmpty }) {
            NavigationLink { FloorView(projectID: projectID, floorID: floor.id) } label: { TileRow(icon: "square.on.square.intersection.dashed", color: .attention, title: "Confira a planta do andar", detail: "Há cômodos um sobre o outro em \(floor.name).") }
        } else {
            NavigationLink { DocumentsView(projectID: projectID) } label: { TileRow(icon: "checkmark.seal.fill", color: .good, title: "Pronto para entregar", detail: "Tudo revisado. Abra os documentos.") }
        }
    }

    /// Só dá para partir de um cômodo que tem o mapa do aparelho.
    private func canStart(_ room: Room) -> Bool {
        guard let id = room.sessionID else { return false }
        return (try? RecordedSession(url: library.store.sessionURL(projectID, id)))?.canContinue == true
    }

    private func move(_ room: Room, to floor: Floor.ID) {
        library.update(projectID) { p in
            for i in p.floors.indices { p.floors[i].rooms.removeAll { $0.id == room.id } }
            p.upsert(room, floor: floor)
        }
    }

    private func refresh() {
        guard let project = library.project(projectID) else { return }
        recoverable = library.store.recoverableSessions(project)
    }

    private func recover(_ session: RecordedSession) {
        working = true
        Task {
            do { _ = try await library.process(session, name: "Cômodo recuperado", in: projectID) }
            catch { library.error = error.localizedDescription }
            working = false
            refresh()
        }
    }

    #if DEBUG
    private func addExample() {
        working = true
        Task {
            var s = SyntheticRoom()
            s.noise = 0.01
            s.surfaceError = 0.03
            do {
                let example = s
                var room = try await Task.detached { try await RoomProcessor().process(example.scan, frames: example, name: "Exemplo") }.value
                let wall = room.walls[0].id
                room.electricalPoints = [
                    ElectricalPoint(kind: .outlet, wallID: wall, along: 3, height: Measure(0.3, .measured), status: .confirmed),
                    ElectricalPoint(kind: .lightSwitch, wallID: wall, along: 1.7, height: Measure(1.1, .measured), status: .pending),
                    ElectricalPoint(kind: .ceilingLight, wallID: nil, ceilingPosition: SIMD2(1.3, 1.7), height: Measure(2.7, .measured), status: .confirmed),
                ]
                library.upsert(room, in: projectID)
            } catch { library.error = error.localizedDescription }
            working = false
        }
    }
    #endif
}

/// Cômodos de um andar, a planta dele e a altura do piso.
private struct FloorSection: View {
    let project: Project
    let floor: Floor
    let level: Measure
    let moving: (Room, Floor.ID) -> Void
    let deleting: (Room) -> Void
    @Environment(Library.self) private var library

    var body: some View {
        Section {
            ForEach(floor.rooms) { room in
                NavigationLink { ReviewView(projectID: project.id, room: room) } label: {
                    HStack(spacing: 14) {
                        PlanThumb(rooms: [room.placed ?? room]).frame(width: 60, height: 60)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(room.name).font(.headline)
                            Text(room.area.map { "\(metres($0)) m²" } ?? "Contorno aberto, sem área").font(.subheadline).foregroundStyle(.secondary)
                            room.tag
                        }
                    }
                    .padding(.vertical, 2).accessibilityElement(children: .combine)
                }
                .swipeActions { Button("Excluir", systemImage: "trash", role: .destructive) { deleting(room) } }
                .contextMenu {
                    ForEach(project.floors.filter { $0.id != floor.id }) { other in Button("Mover para \(other.name)") { moving(room, other.id) } }
                    Button("Excluir", role: .destructive) { deleting(room) }
                }
            }
            if floor.rooms.isEmpty {
                Text("Nenhum cômodo escaneado.").foregroundStyle(.secondary)
                if project.floors.count > 1 {
                    Button("Remover andar vazio", role: .destructive) { library.update(project.id) { p in p.floors.removeAll { $0.id == floor.id && $0.rooms.isEmpty } } }
                }
            } else {
                NavigationLink { FloorView(projectID: project.id, floorID: floor.id) } label: {
                    let loose = project.current.rooms.count > 1 ? floor.rooms.count - floor.placedRooms.count - floor.replaced.count : 0
                    TileRow(icon: "square.grid.2x2.fill", title: "Planta do andar", detail: "Junte os cômodos numa planta só",
                            alert: !floor.repeats.isEmpty ? "Há dois scans do mesmo lugar" : loose > 0 ? "\(counted(loose, "cômodo", "cômodos")) a posicionar" : nil)
                }
            }
            if project.floors.count > 1 {
                LabeledContent("Nome do andar") { TextField("Nome", text: Binding(get: { floor.name }, set: { name in edit { $0.name = name } })).multilineTextAlignment(.trailing) }
                if floor.id != project.floors[0].id {
                    LabeledContent("Altura do piso (m)" + (level.origin == .deduced ? "*" : "")) {
                        TextField("altura", value: Binding(get: { level.value }, set: { v in
                            guard abs(v) < 200, abs(v - level.value) > 0.0005 else { return }
                            edit { $0.level = Measure(v, .manual) }
                        }), format: .number.precision(.fractionLength(2))).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                }
            }
        } header: { Text(project.floors.count > 1 ? floor.name : "Cômodos") } footer: {
            if floor.id != project.floors[0].id, level.origin == .deduced {
                Text("* deduzido pelo teto de baixo mais 15 cm. Para medir, escaneie um cômodo daqui partindo de um do outro andar, ou digite a altura.")
            }
        }
    }

    private func edit(_ change: (inout Floor) -> Void) {
        library.update(project.id) { p in if let i = p.floors.firstIndex(where: { $0.id == floor.id }) { change(&p.floors[i]) } }
    }
}

struct PrepareView: View {
    let floors: [Floor]
    let used: Set<String>
    let starts: [Room]
    let start: (String, Floor.ID?, Room?) -> Void
    @State private var floor: Floor.ID?
    @State private var near: Room.ID?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    private let suggestions = ["Sala", "Corredor", "Cozinha", "Quarto", "Banheiro", "Escritório", "Área de serviço"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Cômodo") {
                    TextField("Nome", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(suggestions, id: \.self) { s in
                            let s = free(s)
                            Button(s) { name = s }.buttonStyle(.bordered).buttonBorderShape(.capsule).tint(name == s ? .accentColor : .secondary)
                        } }
                    }
                }
                if floors.count > 1 {
                    Section {
                        Picker("Andar", selection: $floor) { ForEach(floors) { Text($0.name).tag(Optional($0.id)) } }
                    }
                }
                if !starts.isEmpty {
                    Section {
                        Picker("Partir de", selection: $near) {
                            Text("Nenhum").tag(Room.ID?.none)
                            ForEach(starts) { Text($0.name).tag(Optional($0.id)) }
                        }
                    } footer: { Text("Partindo de um cômodo pronto, este já entra no lugar certo da planta, e a altura entre andares é medida. Comece dentro do cômodo escolhido.") }
                }
                let warnings = deviceWarnings()
                if !warnings.isEmpty {
                    Section("Atenção") {
                        ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.attention) }
                    }
                }
                Section("Antes de começar") {
                    TileRow(icon: "lightbulb.fill", title: "Acenda todas as luzes", detail: "Abra cortinas e afaste o que cobre as paredes.")
                    TileRow(icon: "figure.walk", title: "Ande devagar", detail: "Dê a volta e termine onde começou.")
                    TileRow(icon: "arrow.up.and.down", title: "Mostre piso e teto", detail: "Sempre junto com um trecho de parede.")
                    TileRow(icon: "powerplug.fill", title: "Marque tomadas e luzes", detail: "Mire de perto e toque em Marcar ponto.")
                    NavigationLink("Como escanear bem") { HelpView(topic: .escanear) }
                }
            }
            .navigationTitle("Preparar scan")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { floor = floor ?? floors.first?.id; if name.isEmpty { name = suggestions.first { !used.contains($0) } ?? free("Sala") } }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button { start(name.isEmpty ? "Cômodo" : name, floor, starts.first { $0.id == near }) } label: { BarLabel("Começar", "viewfinder") }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    /// Com "Quarto" já usado, sugere "Quarto 2".
    private func free(_ base: String) -> String {
        used.contains(base) ? (2...).lazy.map { "\(base) \($0)" }.first { !used.contains($0) }! : base
    }

    private func deviceWarnings() -> [String] {
        var out: [String] = []
        let free = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        if let free, free < 5_000_000_000 {
            out.append("Restam \(free.formatted(.byteCount(style: .file))) livres. Um scan longo ocupa vários gigabytes.")
        }
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        if battery >= 0, battery < 0.2, UIDevice.current.batteryState == .unplugged { out.append("Bateria abaixo de 20%.") }
        return out
    }
}

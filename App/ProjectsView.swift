import LidarCore
import RoomPlan
import SwiftUI

struct ProjectsView: View {
    @Environment(Library.self) private var library
    @State private var creating = false
    @State private var name = ""
    @State private var deleting: Project?

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            List {
                if !RoomCaptureSession.isSupported {
                    Label("Este aparelho não tem LiDAR. Você pode abrir projetos, mas não escanear. É preciso um iPhone Pro a partir do 12 Pro ou um iPad Pro a partir de 2020.",
                          systemImage: "exclamationmark.triangle")
                }
                ForEach(library.projects) { project in
                    NavigationLink(value: project.id) {
                        VStack(alignment: .leading) {
                            Text(project.name).font(.headline)
                            Text("\(project.rooms.count) cômodo(s) · \(project.createdAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions { Button("Excluir", role: .destructive) { deleting = project } }
                }
                ForEach(library.failures, id: \.self) { Label($0, systemImage: "xmark.octagon").foregroundStyle(.red) }
            }
            .overlay {
                if library.projects.isEmpty, library.failures.isEmpty {
                    ContentUnavailableView("Nenhum projeto", systemImage: "square.split.bottomrightquarter",
                                           description: Text("Crie um projeto para escanear o primeiro cômodo."))
                }
            }
            .navigationTitle("Projetos")
            .navigationDestination(for: UUID.self) { ProjectView(projectID: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { HelpView() } label: { Text("Ajuda") }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Novo projeto") { name = ""; creating = true }.buttonStyle(.borderedProminent)
                }
            }
            .alert("Novo projeto", isPresented: $creating) {
                TextField("Nome", text: $name)
                Button("Cancelar", role: .cancel) {}
                Button("Criar") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    library.save(Project(name: trimmed.isEmpty ? "Projeto sem nome" : trimmed))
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

    var body: some View {
        if let project = library.project(projectID) {
            List {
                Section("Dados") {
                    TextField("Endereço", text: Binding(get: { library.project(projectID)?.address ?? "" }, set: { address in
                        guard var p = library.project(projectID) else { return }
                        p.address = address
                        library.save(p)
                    }))
                }
                ForEach(Array(zip(project.floors, project.levels)), id: \.0.id) { floor, level in
                    FloorSection(project: project, floor: floor, level: level, moving: { room, target in move(room, to: target) }, deleting: { deleting = $0 })
                }
                Section {
                    Button("Acrescentar andar", systemImage: "square.stack.3d.up") {
                        library.update(projectID) { $0.floors.append(Floor(name: $0.floors.count == 1 ? "Superior" : "\($0.floors.count)º andar")) }
                    }
                    ForEach(project.levelWarnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                if !project.rooms.isEmpty {
                    Section("Entregar") {
                        NavigationLink { DocumentsView(projectID: projectID) } label: { Label("Documentos", systemImage: "doc.on.doc") }
                        NavigationLink { SheetStyleView(projectID: projectID) } label: { Label("Prancha e responsável", systemImage: "signature") }
                        NavigationLink { SiteView(projectID: projectID) } label: { Label("Site e link do cliente", systemImage: "globe") }
                    }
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
                #if DEBUG
                Section("Desenvolvimento") { Button("Criar cômodo de exemplo") { addExample() } }
                #endif
            }
            .disabled(working)
            .overlay { if working { ProgressView("Processando…").padding().background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
            .navigationTitle(project.name)
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button("Escanear cômodo") { preparing = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!RoomCaptureSession.isSupported || working)
                }
            }
            .sheet(isPresented: $preparing) {
                PrepareView(floors: project.floors, starts: project.rooms.filter(canStart)) { name, floor, near in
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
            if project.floors.count > 1 {
                TextField("Nome do andar", text: Binding(get: { floor.name }, set: { name in edit { $0.name = name } })).font(.headline)
                if floor.id != project.floors[0].id {
                    LabeledContent("Altura do piso (m)" + (level.origin == .deduced ? "*" : "")) {
                        TextField("altura", value: Binding(get: { level.value }, set: { v in
                            guard abs(v) < 200, abs(v - level.value) > 0.0005 else { return }
                            edit { $0.level = Measure(v, .manual) }
                        }), format: .number.precision(.fractionLength(2))).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                    }
                }
            }
            ForEach(floor.rooms) { room in
                NavigationLink { ReviewView(projectID: project.id, room: room) } label: {
                    VStack(alignment: .leading) {
                        Text(room.name).font(.headline)
                        Text(room.area.map { "\(metres($0)) m²" } ?? "Cômodo aberto").foregroundStyle(.secondary)
                        if room.replacedPlacement != nil { Text("Guardado: outro scan está no lugar").font(.caption).foregroundStyle(.secondary) }
                        else if room.reviewedAt == nil { Text("Falta revisar").font(.caption).foregroundStyle(.orange) }
                    }
                }
                .swipeActions { Button("Excluir", role: .destructive) { deleting(room) } }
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
                    VStack(alignment: .leading) {
                        Label("Planta do andar", systemImage: "square.grid.2x2")
                        let loose = floor.rooms.count - floor.placedRooms.count - floor.replaced.count
                        if loose > 0 { Text("\(loose) cômodo(s) a posicionar").font(.caption).foregroundStyle(.orange) }
                        if !floor.repeats.isEmpty { Text("Há dois scans do mesmo lugar").font(.caption).foregroundStyle(.orange) }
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
    let starts: [Room]
    let start: (String, Floor.ID?, Room?) -> Void
    @State private var floor: Floor.ID?
    @State private var near: Room.ID?
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Sala"
    private let suggestions = ["Sala", "Corredor", "Cozinha", "Quarto", "Banheiro", "Escritório", "Área de serviço"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Cômodo") {
                    TextField("Nome", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(suggestions, id: \.self) { s in Button(s) { name = s }.buttonStyle(.bordered) } }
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
                Section("Antes de começar") {
                    Label("Acenda todas as luzes.", systemImage: "lightbulb")
                    Label("Abra cortinas e afaste o que cobre as paredes.", systemImage: "curtains.open")
                    Label("Ande devagar e feche a volta no ponto de partida.", systemImage: "figure.walk")
                    Label("Para tomadas, interruptores e luzes, mire de perto e toque em Marcar ponto.", systemImage: "powerplug")
                    Label("Mostre piso e teto junto com um trecho de parede.", systemImage: "arrow.up.and.down")
                    NavigationLink { HelpView(topic: .escanear) } label: { Label("Como escanear bem", systemImage: "questionmark.circle") }
                }
                let warnings = deviceWarnings()
                if !warnings.isEmpty {
                    Section("Atenção") {
                        ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                }
            }
            .navigationTitle("Preparar scan")
            .onAppear { floor = floor ?? floors.first?.id }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button("Começar") { start(name.isEmpty ? "Cômodo" : name, floor, starts.first { $0.id == near }) }.buttonStyle(.borderedProminent)
                }
            }
        }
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

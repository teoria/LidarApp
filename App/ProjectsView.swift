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
                            Text("\(project.floors[0].rooms.count) cômodo(s) · \(project.createdAt.formatted(date: .abbreviated, time: .omitted))")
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
                ToolbarItem(placement: .bottomBar) {
                    Button("Novo projeto", systemImage: "plus") { name = ""; creating = true }.labelStyle(.titleAndIcon)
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

    struct ScanName: Identifiable { let id = UUID(); let value: String }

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
                Section("Cômodos") {
                    ForEach(project.floors[0].rooms) { room in
                        NavigationLink { ReviewView(projectID: projectID, room: room) } label: {
                            VStack(alignment: .leading) {
                                Text(room.name).font(.headline)
                                Text(room.area.map { "\(metres($0)) m²" } ?? "Cômodo aberto").foregroundStyle(.secondary)
                                if room.reviewedAt == nil { Text("Falta revisar").font(.caption).foregroundStyle(.orange) }
                            }
                        }
                    }
                    if project.floors[0].rooms.isEmpty { Text("Nenhum cômodo escaneado.").foregroundStyle(.secondary) }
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
                    Button("Escanear cômodo", systemImage: "camera.viewfinder") { preparing = true }
                        .labelStyle(.titleAndIcon).buttonStyle(.borderedProminent)
                        .disabled(!RoomCaptureSession.isSupported || working)
                }
            }
            .sheet(isPresented: $preparing) {
                PrepareView { name in
                    preparing = false
                    // A capa só abre depois de a folha fechar.
                    Task { try? await Task.sleep(for: .seconds(0.6)); scanName = ScanName(value: name) }
                }
            }
            .fullScreenCover(item: $scanName, onDismiss: refresh) { ScanView(projectID: projectID, roomName: $0.value) }
            .onAppear(perform: refresh)
        } else {
            ContentUnavailableView("Projeto não encontrado", systemImage: "questionmark.folder")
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

struct PrepareView: View {
    let start: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Sala"
    private let suggestions = ["Sala", "Cozinha", "Quarto", "Banheiro", "Escritório", "Área de serviço"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Cômodo") {
                    TextField("Nome", text: $name)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(suggestions, id: \.self) { s in Button(s) { name = s }.buttonStyle(.bordered) } }
                    }
                }
                Section("Antes de começar") {
                    Label("Acenda todas as luzes.", systemImage: "lightbulb")
                    Label("Abra cortinas e afaste o que cobre as paredes.", systemImage: "curtains.open")
                    Label("Ande devagar e feche a volta no ponto de partida.", systemImage: "figure.walk")
                    Label("Para tomadas, interruptores e luzes, mire de perto e toque em Marcar ponto.", systemImage: "powerplug")
                    Label("Mostre piso e teto junto com um trecho de parede.", systemImage: "arrow.up.and.down")
                }
                let warnings = deviceWarnings()
                if !warnings.isEmpty {
                    Section("Atenção") {
                        ForEach(warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                }
            }
            .navigationTitle("Preparar scan")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .bottomBar) {
                    Button("Começar") { start(name.isEmpty ? "Cômodo" : name) }.buttonStyle(.borderedProminent)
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

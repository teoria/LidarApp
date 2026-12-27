import LidarCore
import SwiftUI

@main
struct LidarApp: App {
    @State private var library = Library()
    var body: some Scene {
        WindowGroup {
            ProjectsView().environment(library).environment(\.locale, Locale(identifier: "pt_BR"))
        }
    }
}

/// Projetos em Documentos/Projetos. Toda mudança é gravada na hora.
@MainActor @Observable
final class Library {
    let store: ProjectStore
    private(set) var projects: [Project] = []
    private(set) var failures: [String] = []
    var error: String?

    init() {
        store = ProjectStore(root: URL.documentsDirectory.appending(path: "Projetos", directoryHint: .isDirectory))
        (projects, failures) = store.loadAll()
    }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    @discardableResult
    func save(_ project: Project) -> Bool {
        do {
            try store.save(project)
            // Os quadros brutos ficam no aparelho: fora do backup do iCloud.
            var sessions = store.sessionsURL(project.id)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try sessions.setResourceValues(values)
            if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i] = project } else { projects.insert(project, at: 0) }
            return true
        } catch {
            self.error = "Não foi possível salvar: \(error.localizedDescription)"
            return false
        }
    }

    func delete(_ project: Project) {
        do {
            try store.delete(project.id)
            projects.removeAll { $0.id == project.id }
        } catch { self.error = "Não foi possível excluir: \(error.localizedDescription)" }
    }

    /// Muda o projeto e grava.
    func update(_ projectID: UUID, _ change: (inout Project) -> Void) {
        guard var project = project(projectID) else { return }
        change(&project)
        save(project)
    }

    func upsert(_ room: Room, in projectID: UUID, floor: Floor.ID? = nil) {
        guard var project = project(projectID) else { return }
        project.upsert(room, floor: floor)
        guard save(project) else { return }
        guard let id = room.sessionID, let session = try? RecordedSession(url: store.sessionURL(projectID, id)) else { return }
        do { try session.writeReference(room) }
        catch { self.error = "As medidas de trena não foram gravadas na sessão: \(error.localizedDescription)" }
    }

    /// Tira o cômodo do projeto e só então apaga a gravação dele.
    func delete(_ room: Room, in projectID: UUID) {
        guard var project = project(projectID) else { return }
        for i in project.floors.indices { project.floors[i].rooms.removeAll { $0.id == room.id } }
        guard save(project), let id = room.sessionID, !project.rooms.contains(where: { $0.sessionID == id }) else { return }
        do { try FileManager.default.removeItem(at: store.sessionURL(projectID, id)) }
        catch { self.error = "A gravação não foi apagada: \(error.localizedDescription)" }
    }

    /// Processa a gravação e guarda o cômodo. Serve ao fim do scan, à continuação e à recuperação.
    func process(_ session: RecordedSession, name: String, in projectID: UUID) async throws -> Room {
        // Se a tela apagar no meio, o sistema suspende o app e o cômodo não é salvo.
        let app = UIApplication.shared, background = app.beginBackgroundTask()
        app.isIdleTimerDisabled = true
        defer {
            app.isIdleTimerDisabled = false
            app.endBackgroundTask(background)
        }
        // Gravação que completa um cômodo: junta com a dele, em vez de criar outro.
        if let old = session.manifest.continues.flatMap({ project(projectID)?.room($0) }),
           let base = old.sessionID.flatMap({ try? RecordedSession(url: store.sessionURL(projectID, $0)) }) {
            let (merged, room) = try await Task.detached(priority: .userInitiated) { try await base.completed(by: session, room: old) }.value
            upsert(room, in: projectID)
            guard project(projectID)?.rooms.contains(where: { $0.sessionID == merged.manifest.id }) == true else { return room }
            // Tudo o que havia nas duas está na gravação juntada, e o projeto já aponta para ela.
            for old in [base, session] { try? FileManager.default.removeItem(at: old.url) }
            return try await finish(merged, room, in: projectID)
        }
        let room = try await Task.detached(priority: .userInitiated) {
            try await session.process(name: name)
        }.value
        upsert(room, in: projectID, floor: session.manifest.floor)
        // Escaneado a partir de outro cômodo: já se sabe onde ele fica.
        if let near = session.manifest.near { update(projectID) { $0.link(room.id, near: near, origin: session.manifest.origin ?? .init()) } }
        return try await finish(session, project(projectID)?.room(room.id) ?? room, in: projectID)
    }

    func remeasure(_ room: Room, in projectID: UUID) async throws -> Room {
        guard let id = room.sessionID else { return room }
        let session = try RecordedSession(url: store.sessionURL(projectID, id))
        let new = try await Task.detached(priority: .userInitiated) { try await session.remeasured(room) }.value
        upsert(new, in: projectID)
        return try await finish(session, new, in: projectID)
    }

    private func finish(_ session: RecordedSession, _ room: Room, in projectID: UUID) async throws -> Room {
        // As fotos saem dos quadros brutos, então vêm antes de apagá-los. Sem elas o levantamento continua válido.
        do { try await Task.detached(priority: .userInitiated) { try await session.writeWallPhotos(of: room) }.value }
        catch { self.error = "As fotos das paredes não foram montadas: \(error.localizedDescription)" }
        // Só apaga o bruto depois de o cômodo estar salvo em disco.
        if session.manifest.policy.retention == .deleteAfterProcessing,
           project(projectID)?.room(room.id) != nil { try session.deleteRaw() }
        return room
    }
}

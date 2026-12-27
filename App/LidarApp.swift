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

    func upsert(_ room: Room, in projectID: UUID) {
        guard var project = project(projectID) else { return }
        if let i = project.floors[0].rooms.firstIndex(where: { $0.id == room.id }) { project.floors[0].rooms[i] = room }
        else { project.floors[0].rooms.append(room) }
        guard save(project) else { return }
        guard let id = room.sessionID, let session = try? RecordedSession(url: store.sessionURL(projectID, id)) else { return }
        do { try session.writeReference(room) }
        catch { self.error = "As medidas de trena não foram gravadas na sessão: \(error.localizedDescription)" }
    }

    /// Processa a gravação e guarda o cômodo. Serve ao fim do scan, à continuação e à recuperação.
    func process(_ session: RecordedSession, name: String, in projectID: UUID) async throws -> Room {
        // Gravação que completa um cômodo: junta com a dele, em vez de criar outro.
        if let old = session.manifest.continues.flatMap({ id in project(projectID)?.floors[0].rooms.first { $0.id == id } }),
           let base = old.sessionID.flatMap({ try? RecordedSession(url: store.sessionURL(projectID, $0)) }) {
            let (merged, room) = try await Task.detached(priority: .userInitiated) { try await base.completed(by: session, room: old) }.value
            upsert(room, in: projectID)
            guard project(projectID)?.floors[0].rooms.contains(where: { $0.sessionID == merged.manifest.id }) == true else { return room }
            // Tudo o que havia nas duas está na gravação juntada, e o projeto já aponta para ela.
            for old in [base, session] { try? FileManager.default.removeItem(at: old.url) }
            return try await finish(merged, room, in: projectID)
        }
        let room = try await Task.detached(priority: .userInitiated) {
            try await session.process(name: name)
        }.value
        upsert(room, in: projectID)
        return try await finish(session, room, in: projectID)
    }

    private func finish(_ session: RecordedSession, _ room: Room, in projectID: UUID) async throws -> Room {
        // As fotos saem dos quadros brutos, então vêm antes de apagá-los. Sem elas o levantamento continua válido.
        do { try await Task.detached(priority: .userInitiated) { try await session.writeWallPhotos(of: room) }.value }
        catch { self.error = "As fotos das paredes não foram montadas: \(error.localizedDescription)" }
        // Só apaga o bruto depois de o cômodo estar salvo em disco.
        if session.manifest.policy.retention == .deleteAfterProcessing,
           project(projectID)?.floors[0].rooms.contains(where: { $0.id == room.id }) == true { try session.deleteRaw() }
        return room
    }
}

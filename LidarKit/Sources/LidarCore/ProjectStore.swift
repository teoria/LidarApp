import Foundation

/// Lê e grava pacotes `<id>.lidarproj` dentro de uma pasta.
public struct ProjectStore: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public func url(_ id: UUID) -> URL {
        root.appending(path: "\(id.uuidString).lidarproj", directoryHint: .isDirectory)
    }
    public func sessionsURL(_ id: UUID) -> URL { url(id).appending(path: "sessions", directoryHint: .isDirectory) }
    public func sessionURL(_ project: UUID, _ session: UUID) -> URL {
        sessionsURL(project).appending(path: "\(session.uuidString).lidarsession", directoryHint: .isDirectory)
    }

    public func save(_ project: Project) throws {
        try FileManager.default.createDirectory(at: sessionsURL(project.id), withIntermediateDirectories: true)
        try JSON.encoder.encode(project).write(to: url(project.id).appending(path: "project.json"), options: .atomic)
    }

    public func load(_ url: URL) throws -> Project {
        try readVersioned(Project.self, at: url.appending(path: "project.json"), supported: Project.currentFormat)
    }

    /// Um projeto ilegível não esconde os outros: volta em `failures`.
    public func loadAll() -> (projects: [Project], failures: [String]) {
        var projects: [Project] = [], failures: [String] = []
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "lidarproj" {
            do { projects.append(try load(file)) }
            catch { failures.append("\(file.lastPathComponent): \(error.localizedDescription)") }
        }
        return (projects.sorted { $0.createdAt > $1.createdAt }, failures)
    }

    public func delete(_ id: UUID) throws { try FileManager.default.removeItem(at: url(id)) }

    /// Sessões gravadas que não viraram cômodo, por queda do app ou erro no processamento.
    /// Junção que não chegou ao projeto, com as duas gravações originais ainda no disco: não traz nada de novo.
    private func isLeftover(_ session: RecordedSession, among files: [URL]) -> Bool {
        files.contains { FileManager.default.fileExists(atPath: session.url.appending(path: "roomplan-\($0.deletingPathExtension().lastPathComponent).json").path) }
    }

    public func recoverableSessions(_ project: Project) -> [RecordedSession] {
        let used = Set(project.floors.flatMap(\.rooms).compactMap(\.sessionID))
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsURL(project.id), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "lidarsession" }
            .compactMap { try? RecordedSession(url: $0) }
            .filter { !used.contains($0.manifest.id) && (try? $0.surfaces()) != nil && !isLeftover($0, among: files) }
            .sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }
}

import LidarCore
import SwiftUI

/// Prévia das elevações, uma página por parede, com a foto montada a partir da gravação.
struct ElevationsView: View {
    let projectID: UUID
    let room: Room
    @Environment(Library.self) private var library
    @State private var data: Data?
    @State private var failure: String?

    var body: some View {
        Group {
            if let data {
                PDFPreview(data: data).ignoresSafeArea(edges: .bottom).accessibilityLabel("Prévia das elevações")
            } else if let failure {
                ContentUnavailableView("Sem elevações", systemImage: "rectangle.slash", description: Text(failure))
            } else { ProgressView("Montando as elevações…") }
        }
        .navigationTitle("Elevações")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard let project = library.project(projectID) else { return }
            let url = room.sessionID.map { library.store.sessionURL(projectID, $0) }, room = room
            do {
                data = try await Task.detached {
                    let session = url.flatMap { try? RecordedSession(url: $0) }
                    return try FloorPlanPDF.renderElevations(project: project, room: room, preview: true) { session?.wallPhoto($0) }
                }.value
            } catch { failure = error.localizedDescription }
        }
    }
}

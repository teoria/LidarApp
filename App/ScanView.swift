import LidarCore
import RoomPlan
import SwiftUI

struct ScanView: View {
    let projectID: UUID
    let roomName: String
    @Environment(Library.self) private var library
    @State private var controller: ScanController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller { ScanContent(controller: controller, projectID: projectID) }
        }
        .task {
            guard controller == nil else { return }
            let c = ScanController(library: library, projectID: projectID, roomName: roomName)
            controller = c
            await c.start()
        }
    }
}

private struct ScanContent: View {
    let controller: ScanController
    let projectID: UUID
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var leaving = false

    var body: some View {
        switch controller.phase {
        case .starting: ProgressView("Preparando a câmera…").tint(.white).foregroundStyle(.white)
        case .scanning: scanning
        case .finishing: ProgressView("Medindo as paredes…").tint(.white).foregroundStyle(.white)
        case .cameraDenied:
            message("O app precisa da câmera para escanear.", "camera.fill") {
                Button("Abrir Ajustes") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
        case .failed(let text): message(text, "exclamationmark.triangle") { EmptyView() }
        case .done(let id):
            if let room = library.project(projectID)?.floors[0].rooms.first(where: { $0.id == id }) {
                NavigationStack {
                    ReviewView(projectID: projectID, room: room)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
                }
            } else { message("O cômodo não foi salvo. Recupere o scan na tela do projeto.", "exclamationmark.triangle") { EmptyView() } }
        }
    }

    private var scanning: some View {
        ZStack {
            CaptureView(view: controller.view).ignoresSafeArea()
            VStack(spacing: 12) {
                if let text = controller.hint ?? (controller.depthMissing ? "Sem dados de profundidade. As medidas sairão como deduzidas." : nil) {
                    Text(text).font(.headline).padding().background(.thinMaterial, in: .rect(cornerRadius: 12))
                        .accessibilityAddTraits(.updatesFrequently)
                }
                Spacer()
                HStack {
                    Button("Sair") { leaving = true }.buttonStyle(.bordered)
                    Spacer()
                    Label("\(controller.frameCount)", systemImage: "record.circle").foregroundStyle(.red)
                        .accessibilityLabel("Gravando, \(controller.frameCount) quadros")
                    Spacer()
                    Button("Finalizar") { Task { await controller.finish() } }.buttonStyle(.borderedProminent)
                }
                .controlSize(.large).padding().background(.thinMaterial, in: .rect(cornerRadius: 16))
            }
            .padding()
        }
        .confirmationDialog("Sair sem gerar a planta?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sair", role: .destructive) { controller.abandon(); dismiss() }
            Button("Continuar escaneando", role: .cancel) {}
        } message: { Text("A gravação fica no projeto e pode ser recuperada depois.") }
    }

    private func message(_ text: String, _ icon: String, @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 16) {
            Image(systemName: icon).font(.largeTitle)
            Text(text).multilineTextAlignment(.center)
            action()
            Button("Fechar") { dismiss() }
        }
        .foregroundStyle(.white).buttonStyle(.bordered).padding()
    }
}

private struct CaptureView: UIViewRepresentable {
    let view: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

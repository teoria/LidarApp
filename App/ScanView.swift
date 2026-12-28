import ARKit
import LidarCore
import RoomPlan
import SwiftUI

struct ScanView: View {
    let projectID: UUID
    let roomName: String
    var continuing: Room?
    var near: Room?
    var floor: Floor.ID?
    @Environment(Library.self) private var library
    @State private var controller: ScanController?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let controller { ScanContent(controller: controller, projectID: projectID) }
        }
        .task {
            guard controller == nil else { return }
            let c = ScanController(library: library, projectID: projectID, roomName: roomName, continuing: continuing, near: near, floor: floor)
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
    @State private var closing = false

    var body: some View {
        switch controller.phase {
        // A vista de captura precisa estar na tela antes de a sessão começar.
        case .starting, .scanning: scanning
        case .locating, .walking: locating
        case .finishing:
            VStack(spacing: 16) {
                ProgressView().controlSize(.large)
                Text("Medindo as paredes…").font(.title3.weight(.semibold))
                Text("Pode levar alguns minutos. Deixe o app aberto.").font(.subheadline).foregroundStyle(.white.opacity(0.75))
            }
            .tint(.white).foregroundStyle(.white).multilineTextAlignment(.center).padding()
        case .cameraDenied:
            message("O app precisa da câmera para escanear.", "camera.fill") {
                Button("Abrir Ajustes") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
        case .failed(let text): message(text, "exclamationmark.triangle") { EmptyView() }
        case .done where controller.continuing != nil:
            Color.clear.onAppear { dismiss() }  // volta para a revisão que abriu este scan
        case .done(let id):
            if let room = library.project(projectID)?.room(id) {
                NavigationStack {
                    ReviewView(projectID: projectID, room: room)
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } } }
                }
            } else { message("O cômodo não foi salvo. Recupere o scan na tela do projeto.", "exclamationmark.triangle") { EmptyView() } }
        }
    }

    private var locating: some View {
        ZStack {
            CameraPreview(session: controller.arSession).ignoresSafeArea()
            VStack {
                Text(controller.hint ?? (controller.phase == .walking ? "Lugar reconhecido. Vá até o outro cômodo sem cobrir a câmera, também pela escada, e toque em Começar aqui." : "Procurando o cômodo…")).font(.headline).padding().background(.thinMaterial, in: .rect(cornerRadius: 16))
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer()
                HStack {
                    Button("Sair") { controller.abandon(); dismiss() }.buttonStyle(.bordered)
                    if controller.phase == .walking {
                        Spacer()
                        Button("Começar aqui") { controller.begin() }.buttonStyle(.borderedProminent).disabled(!controller.canBegin)
                    }
                }
                    .controlSize(.large).padding().background(.thinMaterial, in: .rect(cornerRadius: 16))
            }
            .padding()
        }
    }

    /// O RoomPlan desenha o 3D do cômodo no pé da própria vista. Por isso ela termina onde os botões começam, sem nada por cima.
    private var scanning: some View {
        VStack(spacing: 0) {
            ZStack {
                CaptureView(view: controller.view).ignoresSafeArea(edges: .top)
                if controller.showsSeen { SeenOverlay(controller: controller).ignoresSafeArea(edges: .top) }
                // A mira fica no centro da imagem da câmera, que é de onde a marcação mede.
                Image(systemName: "plus.viewfinder").font(.largeTitle.weight(.light)).foregroundStyle(.white).shadow(radius: 2).accessibilityHidden(true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea(edges: .top)
            }
            .overlay(alignment: .top) {
                HStack(alignment: .top) {
                    if let text = controller.markNotice ?? controller.hint ?? (controller.depthMissing ? "Sem dados de profundidade. As medidas sairão como deduzidas." : nil) {
                        Text(text).font(.headline).padding().background(.thinMaterial, in: .rect(cornerRadius: 16))
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    Spacer(minLength: 0)
                    Minimap(walls: controller.sketch.walls, openEnds: controller.sketch.openEnds).frame(width: 100, height: 100)
                }
                .padding()
            }
            VStack(spacing: 12) {
                HStack {
                    Label("\(controller.frameCount)", systemImage: "record.circle").foregroundStyle(.red)
                        .accessibilityLabel("Gravando, \(controller.frameCount) quadros")
                    Spacer()
                    Toggle("Visto", systemImage: "paintbrush", isOn: Binding(get: { controller.showsSeen }, set: { controller.showsSeen = $0 }))
                        .toggleStyle(.button).accessibilityHint("Pinta de verde o que o LiDAR já viu")
                    Menu {
                        ForEach(ElectricalPoint.Kind.allCases, id: \.self) { kind in
                            Button(kind.name, systemImage: kind.icon) { Task { await controller.mark(kind) } }
                        }
                    } label: {
                        Label(controller.markCount == 0 ? "Marcar ponto" : "Marcar ponto (\(controller.markCount))", systemImage: "powerplug")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Marca a tomada, o interruptor ou a luz que está na mira")
                }
                HStack {
                    Button("Sair") { leaving = true }.buttonStyle(.bordered)
                    Spacer()
                    Button { if controller.isFarFromStart { closing = true } else { Task { await controller.finish() } } } label: { BarLabel("Finalizar", "checkmark") }.buttonStyle(.borderedProminent)
                        .disabled(controller.phase != .scanning)
                }
                .controlSize(.large)
            }
            .padding([.horizontal, .top]).padding(.bottom, 8)
            .background(.black).environment(\.colorScheme, .dark)
        }
        .confirmationDialog("Sair sem gerar a planta?", isPresented: $leaving, titleVisibility: .visible) {
            Button("Sair", role: .destructive) { controller.abandon(); dismiss() }
            Button("Continuar escaneando", role: .cancel) {}
        } message: { Text("A gravação fica no projeto e pode ser recuperada depois.") }
        .confirmationDialog("Volte para perto de onde começou", isPresented: $closing, titleVisibility: .visible) {
            Button("Continuar escaneando", role: .cancel) {}
            Button("Finalizar assim mesmo") { Task { await controller.finish() } }
        } message: { Text("Ao ver de novo as primeiras paredes, o app corrige a posição que o iPhone perdeu no caminho.") }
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

/// Planta que cresce durante o scan. As pontas soltas mostram onde o cômodo ainda não fechou.
private struct Minimap: View {
    let walls: [(SIMD2<Double>, SIMD2<Double>)]
    let openEnds: [SIMD2<Double>]

    var body: some View {
        Canvas { context, size in
            let points = walls.flatMap { [$0.0, $0.1] }
            guard let first = points.first else { return }
            let low = points.reduce(first) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }
            let high = points.reduce(first) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
            let k = (min(size.width, size.height) - 20) / max(high.x - low.x, high.y - low.y, 1)
            func at(_ p: SIMD2<Double>) -> CGPoint {
                let q = p - (low + high) / 2
                return CGPoint(x: size.width / 2 + q.x * k, y: size.height / 2 - q.y * k)
            }
            for wall in walls {
                context.stroke(Path { $0.move(to: at(wall.0)); $0.addLine(to: at(wall.1)) }, with: .color(.primary), lineWidth: 2.5)
            }
            for end in openEnds {
                let p = at(end)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.orange))
            }
        }
        .background(.thinMaterial, in: .rect(cornerRadius: 16))
        .accessibilityElement()
        .accessibilityLabel(walls.isEmpty ? "Minimapa vazio" : "\(walls.count) paredes, " + (openEnds.isEmpty ? "cômodo fechado" : "\(openEnds.count) pontas abertas"))
    }
}

/// Pinta de verde o que a profundidade já viu. O que continua sem ponto falta escanear.
private struct SeenOverlay: View {
    let controller: ScanController

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15)) { time in
            Canvas { context, size in
                _ = time.date
                guard let camera = controller.arSession.currentFrame?.camera else { return }
                let orientation = controller.view.window?.windowScene?.interfaceOrientation ?? .portrait
                let eye = camera.transform.columns.3, forward = -camera.transform.columns.2
                var dots = Path()
                for p in controller.seen.points {
                    let v = p - SIMD3(eye.x, eye.y, eye.z), depth = simd_dot(v, SIMD3(forward.x, forward.y, forward.z))
                    guard depth > 0.3, depth < 5 else { continue }
                    let q = camera.projectPoint(p, orientation: orientation, viewportSize: size)
                    guard q.x > 0, q.y > 0, q.x < size.width, q.y < size.height else { continue }
                    let r = CGFloat(min(9, 14 / depth))
                    dots.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
                }
                context.fill(dots, with: .color(.green.opacity(0.45)))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Só a câmera, enquanto o RoomPlan ainda não começou.
private struct CameraPreview: UIViewRepresentable {
    let session: ARSession
    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        return view
    }
    func updateUIView(_ view: ARSCNView, context: Context) {}
    /// A vista pausa a sessão que tem ao sair. A do scan precisa continuar.
    static func dismantleUIView(_ view: ARSCNView, coordinator: ()) { view.session = ARSession() }
}

private struct CaptureView: UIViewRepresentable {
    let view: RoomCaptureView
    func makeUIView(context: Context) -> RoomCaptureView { view }
    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}
}

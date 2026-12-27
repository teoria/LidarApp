import ARKit
import AVFoundation
import LidarCore
import RoomPlan
import SwiftUI

/// Conduz um scan: RoomPlan na tela, gravação em disco e, no fim, o processamento.
@MainActor @Observable
final class ScanController: NSObject {
    enum Phase: Equatable { case starting, locating, walking, scanning, finishing, done(Room.ID), failed(String), cameraDenied }

    private(set) var phase = Phase.starting
    private(set) var hint: String?
    private(set) var depthMissing = false
    private(set) var frameCount = 0
    private(set) var markCount = 0
    private(set) var sketch: (walls: [(SIMD2<Double>, SIMD2<Double>)], openEnds: [SIMD2<Double>]) = ([], [])
    /// Resposta curta à última marcação.
    private(set) var markNotice: String?

    @ObservationIgnored let arSession = ARSession()
    @ObservationIgnored private(set) lazy var view = RoomCaptureView(frame: .zero, arSession: arSession)
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let projectID: UUID
    @ObservationIgnored private let roomName: String
    /// Cômodo já feito que este scan completa.
    @ObservationIgnored let continuing: Room?
    /// Cômodo de onde se parte para escanear outro nas mesmas coordenadas.
    @ObservationIgnored private let near: Room?
    @ObservationIgnored private let floor: Floor.ID?
    /// O que a profundidade já viu, para pintar sobre a câmera.
    @ObservationIgnored private(set) var seen = SeenCells()
    var showsSeen = false
    @ObservationIgnored private var known = SurfaceScan(surfaces: [])
    /// Leva as coordenadas em que o aparelho se localizou para as do cômodo de partida. Vazio num scan solto.
    @ObservationIgnored private var located: GravityTransform?
    /// Leva as coordenadas deste scan para as do cômodo de partida.
    @ObservationIgnored private var origin = GravityTransform()
    @ObservationIgnored private var watch: OriginWatch?
    @ObservationIgnored private let policy = RecordingPolicy()
    @ObservationIgnored private var recorder: SessionRecorder?
    @ObservationIgnored private var source: ARFrameSource?
    @ObservationIgnored private var recording: Task<Void, Never>?
    @ObservationIgnored private var housekeeping: Task<Void, Never>?
    @ObservationIgnored private var lastSurfaces = Date.distantPast
    @ObservationIgnored private var meshSizes: [UUID: Int] = [:]
    @ObservationIgnored private var recordingError: Error?
    @ObservationIgnored private var startedAt: SIMD3<Float>?
    /// Longe de onde o scan começou. Ver de novo as primeiras paredes é o que deixa o app desfazer a deriva do aparelho.
    var isFarFromStart: Bool {
        guard continuing == nil, frameCount > 100, let a = startedAt, let m = arSession.currentFrame?.camera.transform.columns.3 else { return false }
        return simd_distance(SIMD2(a.x, a.z), SIMD2(m.x, m.z)) > 2
    }

    init(library: Library, projectID: UUID, roomName: String, continuing: Room? = nil, near: Room? = nil, floor: Floor.ID? = nil) {
        self.library = library
        self.projectID = projectID
        self.roomName = roomName
        self.continuing = continuing
        self.near = near
        self.floor = floor
    }

    func start() async {
        guard phase == .starting, recorder == nil else { return }
        guard await AVCaptureDevice.requestAccess(for: .video) else { phase = .cameraDenied; return }
        do {
            let info = Bundle.main.infoDictionary
            var manifest = SessionManifest(
                device: Self.model, systemVersion: UIDevice.current.systemVersion,
                appVersion: info?["CFBundleShortVersionString"] as? String ?? "?", policy: policy)
            manifest.continues = continuing?.id
            manifest.near = near?.id
            manifest.floor = floor
            if let continuing {
                guard try await locate(in: continuing) else { return }
            } else if let near {
                guard try await locate(in: near) else { return }
                known = SurfaceScan(surfaces: [])
                sketch = ([], [])
                // O caminho até o outro cômodo é só rastreado; o RoomPlan começa quando o usuário chega lá.
                phase = .walking
                while phase == .walking {
                    try await Task.sleep(for: .seconds(0.2))
                    updateTracking()
                    if let camera = arSession.currentFrame?.camera, case .normal = camera.trackingState { canBegin = true } else { canBegin = false }
                }
                guard phase == .starting else { return }
                hint = nil
            }
            let recorder = try SessionRecorder(in: library.store.sessionsURL(projectID), manifest: manifest)
            self.recorder = recorder
            view.captureSession.delegate = self
            var configuration = RoomCaptureSession.Configuration()
            configuration.isCoachingEnabled = false  // os avisos deste app já fazem esse papel, em português
            if located != nil { watch = OriginWatch(arSession) }  // antes de o RoomPlan assumir
            view.captureSession.run(configuration: configuration)
            UIApplication.shared.isIdleTimerDisabled = true
            phase = .scanning
            await recorder.event("inicio", roomName)
        } catch { phase = .failed("Não foi possível começar a gravação: \(error.localizedDescription)") }
    }

    /// Carrega o mapa da gravação anterior e espera o aparelho se reconhecer nele. Só assim as duas usam as mesmas coordenadas.
    /// Falso quando o usuário saiu.
    private func locate(in room: Room) async throws -> Bool {
        guard let id = room.sessionID else { throw StoreError.missingSurfaces }
        let session = try RecordedSession(url: library.store.sessionURL(projectID, id))
        known = try session.surfaces()
        sketch = RoomProcessor().sketch(known)
        let data = try Data(contentsOf: session.url.appending(path: "worldmap"))
        guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else { throw CocoaError(.fileReadCorruptFile) }
        let configuration = ARWorldTrackingConfiguration()
        configuration.initialWorldMap = map
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics.insert(.sceneDepth) }
        phase = .locating
        UIApplication.shared.isIdleTimerDisabled = true
        arSession.run(configuration, options: [.resetTracking, .removeExistingAnchors])
        let start = Date()
        while phase == .locating {
            try await Task.sleep(for: .seconds(0.2))
            // O primeiro segundo pode vir como normal antes de a relocalização começar.
            if Date().timeIntervalSince(start) > 1, let camera = arSession.currentFrame?.camera, case .normal = camera.trackingState {
                located = session.manifest.map ?? GravityTransform()
                hint = nil
                return true
            }
            hint = Date().timeIntervalSince(start) < 25
                ? "Aponte para uma parte do cômodo que já foi escaneada e ande devagar."
                : "Ainda não reconheci o lugar. Vá para onde o primeiro scan começou, com a mesma luz."
        }
        return false
    }

    private(set) var canBegin = false
    /// Chegou ao cômodo novo.
    func begin() {
        guard phase == .walking, canBegin else { return }
        phase = .starting
    }

    func finish() async {
        guard phase == .scanning, let recorder else { return }
        phase = .finishing
        // O mapa só pode ser pedido com a sessão rodando.
        if let map = try? await arSession.currentWorldMap(),
           let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true) {
            try? await recorder.write(data, to: "worldmap")
        } else { await recorder.event("worldmap", "indisponível") }
        await saveMesh(all: true)
        view.captureSession.stop()  // continua em didEndWith
    }

    /// Sai sem processar. A gravação fica em disco e aparece como recuperável.
    func abandon() {
        if phase == .locating || phase == .walking {
            phase = .finishing
            arSession.pause()
            UIApplication.shared.isIdleTimerDisabled = false
            return
        }
        guard phase == .scanning || phase == .starting else { return }
        view.captureSession.delegate = nil
        view.captureSession.stop()
        let recorder = recorder
        Task {
            await stopRecording()
            UIApplication.shared.isIdleTimerDisabled = false
            await recorder?.event("abandonado")
            try? await recorder?.close()
        }
    }

    /// Marca o ponto elétrico que está na mira, no centro da tela.
    func mark(_ kind: ElectricalPoint.Kind) async {
        guard phase == .scanning, let recorder, let frame = arSession.currentFrame.map(Frame.init) else { return }
        do {
            let done = try await recorder.mark(kind, in: frame)
            if done { markCount += 1 }
            markNotice = done ? "\(kind.name) marcado." : "Não deu para medir a distância. Aproxime-se e mire de frente."
            UINotificationFeedbackGenerator().notificationOccurred(done ? .success : .error)
        } catch { markNotice = "O ponto não foi gravado: \(error.localizedDescription)" }
        let shown = markNotice
        try? await Task.sleep(for: .seconds(3))
        if markNotice == shown { markNotice = nil }
    }

    // MARK: Gravação

    /// O RoomPlan escolhe a configuração do ARKit. Pede profundidade e malha se elas não vierem.
    private func startRecording() async {
        guard let recorder, recording == nil, !starting else { return }
        starting = true
        if let current = arSession.configuration as? ARWorldTrackingConfiguration {
            let hadDepth = current.frameSemantics.contains(.sceneDepth), hadMesh = !current.sceneReconstruction.isEmpty
            await recorder.event("configuracao", "RoomPlan: profundidade=\(hadDepth) malha=\(hadMesh)")
            if !hadDepth || !hadMesh, let wanted = current.copy() as? ARWorldTrackingConfiguration {
                if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { wanted.frameSemantics.insert(.sceneDepth) }
                if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
                    wanted.sceneReconstruction = .meshWithClassification
                }
                arSession.run(wanted)  // sem opções de reinício: mantém o rastreamento e as âncoras
            }
        } else { await recorder.event("configuracao", arSession.configuration.map { "\(type(of: $0))" } ?? "vazia") }
        if let located, let watch {
            // O RoomPlan zera a posição logo depois de avisar que começou. Só grava depois disso, para não misturar coordenadas.
            for _ in 0..<20 where watch.tracker.jumps == 0 { try? await Task.sleep(for: .seconds(0.1)) }
            guard phase == .scanning else { return }
            let tracker = watch.tracker
            jumps = tracker.jumps
            origin = located.after(tracker.shift)
            await recorder.event("origem", "saltos=\(tracker.jumps) \(origin)")
            do { try await recorder.setOrigin(origin) } catch { return recordingFailed(error) }
        }

        let source = ARFrameSource(session: arSession, framesPerSecond: policy.framesPerSecond)
        self.source = source
        recording = Task.detached { [weak self] in
            do { for try await frame in source.frames() { try await recorder.record(frame) } }
            catch {
                await recorder.event("erro", "\(error)")
                await self?.recordingFailed(error)
            }
        }
        housekeeping = Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                seconds += 1
                self.frameCount = await recorder.frameCount
                self.depthMissing = seconds >= 5 && source.counters.withDepth == 0
                self.updateTracking()
                if seconds % 15 == 0 { await self.saveMesh(all: false) }
                if let watch = self.watch, watch.tracker.jumps != self.jumps {
                    self.lostOrigin()
                    return
                }
                if let frame = self.arSession.currentFrame.map(Frame.init) {
                    if self.startedAt == nil, frame.tracking == .normal { self.startedAt = SIMD3(frame.pose.columns.3.x, frame.pose.columns.3.y, frame.pose.columns.3.z) }
                    self.seen.add(frame)
                }
            }
        }
    }

    @ObservationIgnored private var starting = false
    @ObservationIgnored private var jumps = 0

    /// A origem mudou com a gravação em curso: o começo e o fim dela não encaixariam.
    private func lostOrigin() {
        view.captureSession.delegate = nil
        view.captureSession.stop()
        phase = .failed("O aparelho perdeu a posição no meio do scan. Tente de novo. O que já estava pronto não foi alterado.")
        Task {
            await recorder?.event("origem", "salto durante a gravação")
            await stopRecording()
            UIApplication.shared.isIdleTimerDisabled = false
            try? await recorder?.close()
        }
    }

    private func recordingFailed(_ error: Error) {
        recordingError = error
        source?.stop()
        hint = "A gravação parou: \(error.localizedDescription) Finalize o scan."
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    private func stopRecording() async {
        watch?.stop()
        housekeeping?.cancel()
        source?.stop()
        await recording?.value
        if let counters = source?.counters {
            await recorder?.event("quadros", "perdidos=\(counters.dropped) comProfundidade=\(counters.withDepth)")
        }
    }

    private func saveMesh(all: Bool) async {
        guard let recorder, let anchors = arSession.currentFrame?.anchors.compactMap({ $0 as? ARMeshAnchor }) else { return }
        for anchor in anchors {
            let size = anchor.geometry.vertices.count
            guard all || meshSizes[anchor.identifier] != size else { continue }
            meshSizes[anchor.identifier] = size
            try? await recorder.write(MeshChunk(anchor))
        }
        for id in Set(meshSizes.keys).subtracting(anchors.map(\.identifier)) {
            meshSizes[id] = nil
            await recorder.removeMesh(id)
        }
        if all { await recorder.event("malha", "ancoras=\(anchors.count)") }
    }

    private var trackingLost = false
    private func updateTracking() {
        guard recordingError == nil, let state = arSession.currentFrame?.camera.trackingState else { return }
        var lost: String?
        switch state {
        case .normal: break
        case .notAvailable: lost = "Rastreamento perdido. Volte para uma área já escaneada."
        case .limited(.relocalizing): lost = "Retomando. Aponte para uma área já escaneada."
        case .limited(.initializing): break
        case .limited: lost = "Rastreamento fraco. Mova mais devagar e mostre mais detalhes do cômodo."
        @unknown default: break
        }
        if lost != nil, !trackingLost { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        if lost != nil || trackingLost { hint = lost }
        trackingLost = lost != nil
    }

    // MARK: Fim do scan

    private func ended(_ data: CapturedRoomData, error: Error?) async {
        guard let recorder else { return }
        phase = .finishing
        await stopRecording()
        if let error { await recorder.event("fimComErro", "\(error)") }
        do {
            let room = try await RoomBuilder(options: []).capturedRoom(from: data)
            try await recorder.write(SurfaceScan(room))
            try await recorder.write(JSONEncoder().encode(room), to: "roomplan.json")
        } catch {
            // Segue com as superfícies gravadas durante o scan.
            await recorder.event("roomBuilder", "\(error)")
        }
        do {
            await recorder.event("fim")
            try await recorder.close()
            let room = try await library.process(RecordedSession(url: recorder.url), name: roomName, in: projectID)
            phase = .done(room.id)
        } catch {
            let cause = Self.message(error: recordingError) ?? error.localizedDescription
            UIApplication.shared.isIdleTimerDisabled = false
            phase = .failed("O scan não gerou uma planta. \(cause) A gravação foi mantida no projeto.")
        }
    }

    private static func message(error: Error?) -> String? { error?.localizedDescription }

    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

extension ScanController: RoomCaptureSessionDelegate {
    nonisolated func captureSession(_ session: RoomCaptureSession, didStartWith configuration: RoomCaptureSession.Configuration) {
        Task { @MainActor in await startRecording() }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        Task { @MainActor in
            guard phase == .scanning, Date().timeIntervalSince(lastSurfaces) > 2 else { return }
            lastSurfaces = Date()
            let scan = SurfaceScan(room)
            sketch = RoomProcessor().sketch(known.merged(with: near == nil ? scan.transformed(by: origin) : scan))
            try? await recorder?.write(scan)
        }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        let text: String? = switch instruction {
        case .moveCloseToWall: "Aproxime-se da parede."
        case .moveAwayFromWall: "Afaste-se da parede."
        case .slowDown: "Mova mais devagar."
        case .turnOnLight: "Acenda mais luzes."
        case .lowTexture: "Pouco detalhe nesta área. Mostre um canto ou um móvel junto."
        case .normal: nil
        @unknown default: nil
        }
        Task { @MainActor in if !trackingLost, recordingError == nil { hint = text } }
    }

    nonisolated func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: (any Error)?) {
        Task { @MainActor in await ended(data, error: error) }
    }
}

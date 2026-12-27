import ARKit
import LidarCore
import RoomPlan

/// Quadros da sessão ao vivo. Consulta `currentFrame` em vez de ser delegate, para não disputar a sessão com o RoomPlan.
final class ARFrameSource: FrameSource, @unchecked Sendable {  // o estado mutável só é tocado em `queue`
    private let session: ARSession
    private let interval: Double
    private let queue = DispatchQueue(label: "quadros", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var continuation: AsyncThrowingStream<Frame, Error>.Continuation?
    private var lastTimestamp = 0.0
    private var dropped = 0
    private var withDepth = 0

    init(session: ARSession, framesPerSecond: Double) {
        self.session = session
        interval = 1 / framesPerSecond
    }

    var counters: (dropped: Int, withDepth: Int) { queue.sync { (dropped, withDepth) } }

    func frames() -> AsyncThrowingStream<Frame, Error> {
        // Um quadro na espera: segurar mais buffers da câmera faz o ARKit parar de entregar.
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            queue.async { [self] in
                self.continuation = continuation
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now(), repeating: interval)
                timer.setEventHandler { [weak self] in self?.tick() }
                self.timer = timer
                timer.resume()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            continuation?.finish()
            continuation = nil
        }
    }

    private func tick() {
        guard let frame = session.currentFrame else { return }
        // Aparelho quente: metade dos quadros, antes que o sistema encerre o scan.
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        guard frame.timestamp - lastTimestamp >= (hot ? interval * 1.9 : interval * 0.5) else { return }
        lastTimestamp = frame.timestamp
        let converted = Frame(frame)
        if converted.depth != nil { withDepth += 1 }
        if case .dropped? = continuation?.yield(converted) { dropped += 1 }
    }
}

/// Acompanha a posição quadro a quadro, fora da fila principal, que trava enquanto o RoomPlan inicia.
final class OriginWatch: @unchecked Sendable {  // o estado mutável só é tocado em `queue`
    private let queue = DispatchQueue(label: "origem", qos: .userInteractive)
    private let timer: DispatchSourceTimer
    private var state = OriginTracker()

    init(_ session: ARSession) {
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 120)
        timer.setEventHandler { [weak self] in
            guard let self, let frame = session.currentFrame else { return }
            state.add(frame.camera.transform, at: frame.timestamp)
        }
        timer.resume()
    }
    deinit { timer.cancel() }

    var tracker: OriginTracker { queue.sync { state } }
    func stop() { timer.cancel() }
}

extension Frame {
    init(_ f: ARFrame) {
        let tracking: Tracking = switch f.camera.trackingState {
        case .normal: .normal
        case .limited: .limited
        case .notAvailable: .unavailable
        }
        self.init(timestamp: f.timestamp, pose: f.camera.transform, intrinsics: f.camera.intrinsics,
                  imageSize: SIMD2(Int(f.camera.imageResolution.width), Int(f.camera.imageResolution.height)),
                  tracking: tracking, depth: f.sceneDepth.flatMap(Depth.init), image: .pixels(f.capturedImage))
    }
}

extension Frame.Depth {
    init?(_ data: ARDepthData) {
        let map = data.depthMap, width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32,
              let conf = data.confidenceMap, CVPixelBufferGetWidth(conf) == width, CVPixelBufferGetHeight(conf) == height,
              let values = Self.copy(map, as: Float.self), let confidence = Self.copy(conf, as: UInt8.self) else { return nil }
        self.init(width: width, height: height, values: values, confidence: confidence)
    }

    /// Copia linha a linha: o buffer pode ter folga no fim de cada uma.
    private static func copy<T>(_ buffer: CVPixelBuffer, as: T.Type) -> [T]? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        return (0..<CVPixelBufferGetHeight(buffer)).flatMap { row in
            UnsafeBufferPointer(start: (base + row * stride).assumingMemoryBound(to: T.self), count: width)
        }
    }
}

extension MeshChunk {
    init(_ anchor: ARMeshAnchor) {
        let g = anchor.geometry, v = g.vertices, f = g.faces
        var vertices: [Float] = []
        vertices.reserveCapacity(v.count * 3)
        for i in 0..<v.count {
            let p = (v.buffer.contents() + v.offset + i * v.stride).assumingMemoryBound(to: Float.self)
            vertices += [p[0], p[1], p[2]]
        }
        let n = f.count * f.indexCountPerPrimitive, raw = f.buffer.contents()
        let indices: [UInt32] = f.bytesPerIndex == 4
            ? Array(UnsafeBufferPointer(start: raw.assumingMemoryBound(to: UInt32.self), count: n))
            : UnsafeBufferPointer(start: raw.assumingMemoryBound(to: UInt16.self), count: n).map(UInt32.init)
        let classes = g.classification.map { c in
            (0..<c.count).map { (c.buffer.contents() + c.offset + $0 * c.stride).load(as: UInt8.self) }
        } ?? []
        self.init(id: anchor.identifier, transform: anchor.transform, vertices: vertices, indices: indices, classes: classes)
    }
}

extension SurfaceScan {
    init(_ room: CapturedRoom) {
        self.init(surfaces: (room.walls + room.doors + room.windows + room.openings).map { s in
            let kind: Surface.Kind = switch s.category {
            case .wall: .wall
            case .door: .door
            case .window: .window
            default: .opening
            }
            let t = s.transform
            return Surface(id: s.identifier, kind: kind, parentID: s.parentIdentifier,
                           center: SIMD3(t.columns.3.x, t.columns.3.y, t.columns.3.z),
                           xAxis: SIMD3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
                           width: s.dimensions.x, height: s.dimensions.y, isCurved: s.curve != nil)
        })
    }
}

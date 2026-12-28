import CoreVideo
import Foundation
import simd

/// Cômodo virtual com medidas conhecidas. Alimenta os testes e o projeto de exemplo do app.
public struct SyntheticRoom: FrameSource {
    /// Cantos da face interna no plano da planta, em ordem anti-horária.
    public var corners: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(4.2, 0), SIMD2(4.2, 1.8), SIMD2(2.6, 1.8), SIMD2(2.6, 3.4), SIMD2(0, 3.4)]
    public var height = 2.7
    /// Quanto o rodapé avança, até 10 cm do piso.
    public var baseboard = 0.0
    /// Desvio padrão do ruído da profundidade, em metros.
    public var noise = 0.0
    /// Erro das paredes entregues pelo RoomPlan simulado.
    public var surfaceError = 0.0
    public var positions = [SIMD2(1.3, 1.0), SIMD2(3.2, 0.9), SIMD2(1.3, 2.5)]
    public var seed: UInt64 = 1
    /// Pixels da imagem por pixel da profundidade. Zero não gera imagem.
    public var imageScale = 0
    /// Armário encostado na segunda parede, com 60 cm de fundo, 1 m de largura a partir do canto e 1,5 m de altura.
    public var cabinet = false
    /// Viga de 20 cm de largura por 30 de altura, atravessando o cômodo com o eixo neste y da planta.
    public var beam: Double?
    /// Exposição da câmera em cada ponto de visada: multiplica as cores. Vazio, é sempre 1.
    public var exposure: [Double] = []
    /// Segundos entre um ponto de visada e o próximo.
    public var pause = 0.0
    /// Quanto o aparelho erra a própria posição a partir de cada ponto de visada. Os dados chegam deslocados disso.
    public var drift: [SIMD2<Double>] = []
    /// Erro de largura dos vãos entregues pelo RoomPlan simulado.
    public var openingError = 0.0
    /// Caixilho rente à parede: o RoomPlan simulado o inclui na janela, e a profundidade só vê o miolo aberto.
    public var windowFrame = 0.0
    /// Além da parede há outro cômodo: o raio que passa por um vão bate a esta distância. Vazio, não volta nada.
    public var beyond: Double?
    /// Vãos que existem, mas que o RoomPlan simulado não entrega.
    public var hidesOpenings = false
    private let ids = (0..<16).map { UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", $0))! }
    private static let floorY = -1.4
    public init() {}

    private func edge(_ i: Int) -> (a: SIMD2<Double>, b: SIMD2<Double>) { (corners[i], corners[(i + 1) % corners.count]) }
    private static func world(_ p: SIMD2<Double>, _ y: Double) -> SIMD3<Float> { SIMD3(Float(p.x), Float(y), Float(-p.y)) }

    /// Porta de 0,80 x 2,10 na primeira parede e janela de 1,20 x 1,00 com peitoril de 1,10 na última.
    public var scan: SurfaceScan {
        var out: [SurfaceScan.Surface] = []
        for i in corners.indices {
            let (a, b) = edge(i), d = simd_normalize(b - a), n = SIMD2(-d.y, d.x)
            let error = surfaceError * (i % 2 == 0 ? 1 : -1)
            out.append(.init(id: ids[i], kind: .wall, parentID: nil,
                             center: Self.world((a + b) / 2 + n * error, Self.floorY + height / 2),
                             xAxis: Self.world(d, 0), width: Float(simd_distance(a, b)), height: Float(height), isCurved: false))
        }
        func opening(_ id: Int, _ kind: SurfaceScan.Surface.Kind, wall: Int, center: Double, _ w: Double, _ h: Double, sill: Double) {
            let (a, b) = edge(wall), d = simd_normalize(b - a)
            out.append(.init(id: ids[id], kind: kind, parentID: ids[wall],
                             center: Self.world(a + d * center, Self.floorY + sill + h / 2),
                             xAxis: Self.world(d, 0), width: Float(w), height: Float(h), isCurved: false))
        }
        guard !hidesOpenings else { return SurfaceScan(surfaces: out) }
        opening(14, .door, wall: 0, center: 1.0 + openingError / 2, 0.8 + openingError, 2.1 + openingError, sill: 0)
        opening(15, .window, wall: corners.count - 1, center: 1.7, 1.2 - openingError + 2 * windowFrame, 1.0 + 2 * windowFrame, sill: 1.1 - windowFrame)
        return SurfaceScan(surfaces: out)
    }

    public func frames() -> AsyncThrowingStream<Frame, Error> {
        var views: [(SIMD2<Double>, yaw: Double, pitch: Double)] = []
        for p in positions {
            for pitch in [-0.6, 0.0, 0.6] {
                for k in 0..<10 { views.append((p, Double(k) * .pi / 5, pitch)) }
            }
        }
        nonisolated(unsafe) var next = 0
        return AsyncThrowingStream { [views] in
            guard next < views.count else { return nil }
            defer { next += 1 }
            let (p, yaw, pitch) = views[next]
            return render(p, yaw, pitch, index: next)
        }
    }

    private func render(_ p: SIMD2<Double>, _ yaw: Double, _ pitch: Double, index: Int) -> Frame {
        let w = 128, h = 96, focal = 105.0
        let forward = SIMD3(cos(pitch) * sin(yaw), sin(pitch), -cos(pitch) * cos(yaw))
        let right = SIMD3(cos(yaw), 0, sin(yaw)), up = simd_cross(right, forward)
        let origin = SIMD3(p.x, 0, -p.y)
        var random = SplitMix(state: seed &+ UInt64(index) &* 7919)
        var values = [Float](repeating: 0, count: w * h), confidence = [UInt8](repeating: 0, count: w * h)
        for v in 0..<h {
            for u in 0..<w {
                let x = (Double(u) + 0.5 - Double(w) / 2) / focal, y = (Double(v) + 0.5 - Double(h) / 2) / focal
                let ray = forward + right * x - up * y  // profundidade ao longo do eixo da câmera = parâmetro do raio
                guard let depth = hit(origin, ray).depth else { continue }
                let gauss = (0..<12).reduce(-6.0) { sum, _ in sum + random.unit() }
                values[v * w + u] = Float(depth + gauss * noise)
                confidence[v * w + u] = depth < 5 ? 2 : 0
            }
        }
        func f(_ v: SIMD3<Double>, _ last: Float) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), last) }
        let s = max(1, imageScale), focus = Float(focal * Double(s)), wide = w * s, high = h * s
        let stop = (index - 1) / 30, error = drift.indices.contains(stop) ? drift[stop] : .zero
        return Frame(timestamp: Double(index) / 5 + Double(stop) * pause, pose: simd_float4x4(columns: (f(right, 0), f(up, 0), f(-forward, 0), f(origin + SIMD3(error.x, 0, -error.y), 1))),
                     intrinsics: simd_float3x3(columns: (SIMD3(focus, 0, 0), SIMD3(0, focus, 0), SIMD3(Float(wide) / 2, Float(high) / 2, 1))),
                     imageSize: SIMD2(wide, high), tracking: .normal, depth: .init(width: w, height: h, values: values, confidence: confidence),
                     image: imageScale > 0 ? picture(origin, forward, right, up, wide, high, focal * Double(s), exposure.indices.contains(stop) ? exposure[stop] : 1).map { .pixels($0) } : nil)
    }

    private func picture(_ o: SIMD3<Double>, _ forward: SIMD3<Double>, _ right: SIMD3<Double>, _ up: SIMD3<Double>,
                         _ w: Int, _ h: Int, _ focal: Double, _ gain: Double) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = CVPixelBufferGetBaseAddress(buffer)!, stride = CVPixelBufferGetBytesPerRow(buffer)
        for v in 0..<h {
            for u in 0..<w {
                let ray = forward + right * ((Double(u) + 0.5 - Double(w) / 2) / focal) - up * ((Double(v) + 0.5 - Double(h) / 2) / focal)
                let at = hit(o, ray), c = color(wall: at.wall, along: at.along, y: at.y)
                let p = base + v * stride + 4 * u
                p.storeBytes(of: UInt8(min(255, Double(c.z) * gain)), toByteOffset: 0, as: UInt8.self)
                p.storeBytes(of: UInt8(min(255, Double(c.y) * gain)), toByteOffset: 1, as: UInt8.self)
                p.storeBytes(of: UInt8(min(255, Double(c.x) * gain)), toByteOffset: 2, as: UInt8.self)
                p.storeBytes(of: 255, toByteOffset: 3, as: UInt8.self)
            }
        }
        return buffer
    }

    /// Azulejo de 30 cm com um tom por parede, mais claro para o fim dela. `along` parte do início. Armário é -1.
    func color(wall: Int?, along: Double, y: Double) -> SIMD3<UInt8> {
        guard let wall else { return SIMD3(150, 150, 150) }
        if wall < 0 { return SIMD3(200, 30, 30) }
        if isOpening(wall, along, y) { return y < 1.1 || wall == 0 ? SIMD3(120, 80, 50) : SIMD3(170, 205, 235) }
        let odd = (Int((along / 0.3).rounded(.down)) + Int((y / 0.3).rounded(.down))) % 2 != 0
        return SIMD3(UInt8(min(255, 120 + along * 25)), odd ? 200 : 160, UInt8(90 + wall * 20))
    }

    private func isOpening(_ wall: Int, _ along: Double, _ y: Double) -> Bool {
        (wall == 0 && abs(along - 1) < 0.4 && y < 2.1) || (wall == corners.count - 1 && abs(along - 1.7) < 0.6 && y > 1.1 && y < 2.1)
    }

    /// `depth` vazia no vão: o LiDAR não devolve nada ali.
    private func hit(_ o: SIMD3<Double>, _ ray: SIMD3<Double>) -> (depth: Double?, wall: Int?, along: Double, y: Double) {
        var best = ray.y < 0 ? (Self.floorY - o.y) / ray.y : ray.y > 0 ? (Self.floorY + height - o.y) / ray.y : .infinity
        let p = SIMD2(o.x, -o.z), r = SIMD2(ray.x, -ray.z)
        var wall: Int?, along = 0.0
        for inset in baseboard > 0 ? [0, baseboard] : [0] {
            for i in corners.indices {
                let (a, b) = edge(i), d = simd_normalize(b - a), n = SIMD2(-d.y, d.x)
                let facing = simd_dot(r, n)
                guard facing < 0 else { continue }
                let t = simd_dot(a + n * inset - p, n) / facing
                let s = simd_dot(p + r * t - a, d), y = o.y + ray.y * t - Self.floorY
                guard t > 0, t < best, s >= 0, s <= simd_distance(a, b), inset == 0 || y < 0.1 else { continue }
                (best, wall, along) = (t, i, s)
            }
        }
        if cabinet {
            // Caixa alinhada aos eixos, pela segunda parede: teste das três faixas.
            let a = corners[1], low = SIMD3(a.x - 0.6, a.y, 0), high = SIMD3(a.x, a.y + 1, 1.5)
            let from = SIMD3(p.x, p.y, o.y - Self.floorY), dir = SIMD3(r.x, r.y, ray.y)
            let t0 = (low - from) / dir, t1 = (high - from) / dir
            let near = simd_min(t0, t1).max(), far = simd_max(t0, t1).min()
            if near > 0, near < far, near < best { return (near, -1, 0, 0) }
        }
        if let beam {
            let low = SIMD3(-50, beam - 0.1, height - 0.3), high = SIMD3(50, beam + 0.1, height + 1)
            let from = SIMD3(p.x, p.y, o.y - Self.floorY), dir = SIMD3(r.x, r.y, ray.y)
            let t0 = (low - from) / dir, t1 = (high - from) / dir
            let near = simd_min(t0, t1).max(), far = simd_max(t0, t1).min()
            if near > 0, near < far, near < best { return (near, -1, 0, 0) }
        }
        let y = o.y + ray.y * best - Self.floorY
        if let wall, isOpening(wall, along, y) { return (beyond.map { best + $0 / simd_length(r) }, wall, along, y) }
        return (best.isFinite ? best : nil, wall, along, y)
    }
}

private struct SplitMix {
    var state: UInt64
    mutating func unit() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

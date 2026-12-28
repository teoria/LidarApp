import Foundation
import simd

/// Movimento que mantém a vertical: giro em torno do eixo vertical e translação.
/// O ARKit já alinha a vertical pela gravidade, então resolver só isto é mais estável que os seis graus de liberdade.
/// Coordenadas: x e y da planta, z para cima.
public struct GravityTransform: Codable, Sendable, Equatable {
    /// Radianos, anti-horário visto de cima.
    public var yaw = 0.0
    public var translation = SIMD3<Double>.zero
    public init(yaw: Double = 0, translation: SIMD3<Double> = .zero) {
        self.yaw = yaw
        self.translation = translation
    }

    public func rotate(_ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(v.x * cos(yaw) - v.y * sin(yaw), v.x * sin(yaw) + v.y * cos(yaw), v.z)
    }
    public func callAsFunction(_ p: SIMD3<Double>) -> SIMD3<Double> { rotate(p) + translation }
    public func callAsFunction(_ p: SIMD2<Double>) -> SIMD2<Double> {
        let q = self(SIMD3(p, 0))
        return SIMD2(q.x, q.y)
    }
    /// Aplica `first` e depois este.
    public func after(_ first: GravityTransform) -> GravityTransform {
        GravityTransform(yaw: yaw + first.yaw, translation: self(first.translation))
    }
}

/// Percebe quando a origem das coordenadas muda no meio do caminho. Ao assumir a sessão, o RoomPlan troca a posição
/// do aparelho e mantém a direção; sem isto, o scan novo não encaixa no antigo. A posição nova nem sempre é zero.
public struct OriginTracker: Sendable {
    /// Leva as coordenadas atuais para as do começo.
    public private(set) var shift = GravityTransform()
    public private(set) var jumps = 0
    private var last: (pose: simd_float4x4, time: Double)?
    private let toZero: Bool
    /// `toZero`: só conta o salto que cai perto do zero. Serve a quadros esparsos, em que um passo largo parece salto.
    public init(toZero: Bool = false) { self.toZero = toZero }

    public mutating func add(_ pose: simd_float4x4, at time: Double) {
        defer { last = (pose, time) }
        guard let last, time > last.time, time - last.time < 1 else { return }
        let old = last.pose.columns.3, new = pose.columns.3, moved = Double(simd_distance(old, new)), elapsed = time - last.time
        guard moved > 0.08 + 2 * elapsed else { return }  // mais longe do que alguém anda nesse tempo
        guard !toZero || simd_length(SIMD3(new.x, new.y, new.z)) < 0.3 else { return }
        let m = last.pose * pose.inverse
        var yaw = Double(atan2(-m.columns.0.z, m.columns.0.x))
        if abs(yaw) < 0.03 + 2.1 * elapsed { yaw = 0 }  // é a mão girando entre um quadro e outro
        let turn = GravityTransform(yaw: yaw), p = SIMD3(Double(new.x), -Double(new.z), Double(new.y))
        shift = shift.after(GravityTransform(yaw: yaw, translation: SIMD3(Double(old.x), -Double(old.z), Double(old.y)) - turn(p)))
        jumps += 1
    }
}

extension Room {
    /// Leva o cômodo para o sistema de coordenadas de outro scan.
    public func transformed(by t: GravityTransform) -> Room {
        var room = self
        for i in room.walls.indices {
            room.walls[i].start = t(walls[i].start)
            room.walls[i].end = t(walls[i].end)
        }
        for i in room.electricalPoints.indices where electricalPoints[i].wallID == nil {
            room.electricalPoints[i].ceilingPosition = t(electricalPoints[i].ceilingPosition)
        }
        room.beams = beams?.map { b in
            var b = b
            (b.start, b.end) = (t(b.start), t(b.end))
            return b
        }
        room.stairs = stairs?.map { $0.transformed(by: t) }
        room.floorLevel += t.translation.z
        return room
    }
}

/// Pequeno trecho de superfície: posição e normal.
public struct Surfel: Sendable {
    public var position: SIMD3<Double>
    public var normal: SIMD3<Double>

    /// Um por célula de `cell` metros, a partir dos triângulos da malha.
    public static func sample(_ mesh: [MeshChunk], cell: Double = 0.05) -> [Surfel] {
        var sums: [SIMD3<Int32>: (SIMD3<Double>, SIMD3<Double>, Double)] = [:], order: [SIMD3<Int32>] = []
        for chunk in mesh {
            let count = chunk.vertices.count / 3
            let points = (0..<count).map { i -> SIMD3<Double> in
                let w = chunk.transform * SIMD4(chunk.vertices[3 * i], chunk.vertices[3 * i + 1], chunk.vertices[3 * i + 2], 1)
                return SIMD3(Double(w.x), -Double(w.z), Double(w.y))
            }
            for t in stride(from: 0, to: chunk.indices.count - 2, by: 3) {
                let i = (0..<3).map { Int(chunk.indices[t + $0]) }
                guard i.allSatisfy({ $0 < count }) else { continue }
                let cross = simd_cross(points[i[1]] - points[i[0]], points[i[2]] - points[i[0]]), area = simd_length(cross) / 2
                guard area > 1e-8 else { continue }
                let center = (points[i[0]] + points[i[1]] + points[i[2]]) / 3, key = SIMD3<Int32>((center / cell).rounded(.down))
                if sums[key] == nil { order.append(key) }  // ordem fixa: o resultado não muda entre execuções
                let old = sums[key] ?? (.zero, .zero, 0)
                sums[key] = (old.0 + center * area, old.1 + cross / 2, old.2 + area)
            }
        }
        return order.compactMap { key in
            let (p, n, a) = sums[key]!
            // Numa quina as normais se cancelam, e a média não representa superfície nenhuma.
            return simd_length(n) > 0.9 * a ? Surfel(position: p / a, normal: simd_normalize(n)) : nil
        }
    }
}

/// Refino da emenda entre dois scans por ICP ponto a plano. Parte de um alinhamento já próximo, o da relocalização.
public struct ScanAligner: Sendable {
    public enum Failure: LocalizedError, Equatable {
        case tooLittleOverlap, ambiguous, didNotSettle
        public var errorDescription: String? {
            switch self {
            case .tooLittleOverlap: "Os dois scans têm pouca área em comum. Escaneie de novo uma parte já capturada."
            case .ambiguous: "A área em comum não define a posição. Inclua duas paredes em ângulo e o piso."
            case .didNotSettle: "O alinhamento não estabilizou. Marque pontos em comum nos dois scans."
            }
        }
    }
    public struct Result: Sendable {
        public var transform: GravityTransform
        /// Distância típica entre as superfícies depois do ajuste, em metros.
        public var residual: Double
        /// Fração do scan novo que encontrou par no antigo.
        public var overlap: Double
    }

    public var startDistance = 0.30
    public var endDistance = 0.05
    public var minOverlap = 0.15
    /// Residual acima disto indica que as superfícies casadas não são as mesmas.
    public var maxResidual = 0.03
    public init() {}

    public func align(_ source: [Surfel], to target: [Surfel], from initial: GravityTransform = .init()) throws(Failure) -> Result {
        guard source.count >= 50, target.count >= 50 else { throw .tooLittleOverlap }
        let cell = startDistance
        func key(_ p: SIMD3<Double>) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }
        var grid: [SIMD3<Int32>: [Int]] = [:]
        for (i, s) in target.enumerated() { grid[key(s.position), default: []].append(i) }

        func pairs(_ t: GravityTransform, within reach: Double) -> [(p: SIMD3<Double>, q: Surfel)] {
            source.compactMap { s in
                let p = t(s.position), n = t.rotate(s.normal), k = key(p)
                var best: Int?, bestDistance = reach * reach
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    for i in grid[k &+ SIMD3(dx, dy, dz)] ?? [] {
                        let d = simd_distance_squared(target[i].position, p)
                        // A normal separa os dois lados de uma parede e a parede do piso.
                        if d < bestDistance, simd_dot(target[i].normal, n) > 0.8 { (best, bestDistance) = (i, d) }
                    }
                } } }
                return best.map { (p, target[$0]) }
            }
        }

        var t = initial, reach = startDistance, settled = false
        for _ in 0..<60 {
            let matched = pairs(t, within: reach)
            guard Double(matched.count) >= Double(source.count) * minOverlap else { throw .tooLittleOverlap }
            // Giro em torno do centro dos pares, para não misturar giro e translação.
            let center = matched.reduce(SIMD3<Double>()) { $0 + $1.p } / Double(matched.count)
            let radius = max(0.1, sqrt(matched.reduce(0) { $0 + simd_length_squared(SIMD2($1.p.x - center.x, $1.p.y - center.y)) } / Double(matched.count)))
            var a = simd_double4x4(), b = SIMD4<Double>()
            for (p, q) in matched {
                let r = p - center, n = q.normal
                let j = SIMD4(n.x, n.y, n.z, (r.x * n.y - r.y * n.x) / radius), e = simd_dot(n, q.position - p)
                a += simd_double4x4(columns: (j * j.x, j * j.y, j * j.z, j * j.w))
                b += j * e
            }
            a = a * (1 / Double(matched.count))
            b /= Double(matched.count)
            // Inverso da diagonal da inversa: quanta informação resta sobre cada direção. Uma parede só não fixa o deslize ao longo dela.
            let inverse = a.inverse
            guard abs(a.determinant) > 1e-12, (0..<4).allSatisfy({ inverse[$0][$0] > 0 && 1 / inverse[$0][$0] > 0.005 }) else { throw .ambiguous }
            let x = inverse * b, turn = x.w / radius
            let step = GravityTransform(yaw: turn), moved = step.rotate(t.translation - center) + center + SIMD3(x.x, x.y, x.z)
            t = GravityTransform(yaw: t.yaw + turn, translation: moved)
            let small = simd_length(SIMD3(x.x, x.y, x.z)) < 1e-4 && abs(turn) < 1e-4
            if small, reach <= endDistance { settled = true; break }
            reach = max(endDistance, reach * 0.8)
        }
        guard settled else { throw .didNotSettle }
        let final = pairs(t, within: endDistance)
        guard Double(final.count) >= Double(source.count) * minOverlap else { throw .tooLittleOverlap }
        let residual = median(final.map { abs(simd_dot($0.q.normal, $0.q.position - $0.p)) })
        guard residual <= maxResidual else { throw .didNotSettle }
        return Result(transform: t, residual: residual, overlap: Double(final.count) / Double(source.count))
    }
}

/// Relação vertical entre dois andares no mesmo sistema de coordenadas.
public struct FloorStack: Codable, Sendable, Equatable {
    /// Altura piso a piso.
    public var floorToFloor: Double
    /// Do forro de baixo ao piso de cima. Inclui laje, contrapiso e forro.
    public var slab: Double
    public var warning: String?

    public init(lower: Room, upper: Room) {
        self.init(floorToFloor: upper.floorLevel - lower.floorLevel, ceiling: lower.ceilingHeight.value)
    }

    public init(floorToFloor: Double, ceiling: Double) {
        self.floorToFloor = floorToFloor
        slab = floorToFloor - ceiling
        // Faixa larga de propósito: o objetivo é pegar deriva de um palmo, não julgar a obra.
        if slab < 0.05 { warning = "O piso de cima ficou colado ou abaixo do teto de baixo. Refaça o trecho da escada." }
        else if slab > 0.80 { warning = "Há \(metres(slab)) m entre o teto de baixo e o piso de cima. Confira a altura da escada com trena." }
    }
}

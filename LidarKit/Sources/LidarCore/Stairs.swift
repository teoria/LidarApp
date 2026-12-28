import Foundation
import simd

/// Escada digitada na revisão. O LiDAR a vê, mas o RoomPlan não a entrega, então as medidas são sempre de trena.
public struct Stair: Codable, Sendable, Identifiable {
    public enum Shape: String, Codable, Sendable, CaseIterable { case straight = "reta", quarter = "L", half = "U" }
    public var id: UUID
    /// Meio da borda do primeiro degrau, e o rumo de quem começa a subir.
    public var start: SIMD2<Double>
    public var direction: SIMD2<Double>
    public var width: Measure
    /// Piso: fundo de um degrau.
    public var tread: Measure
    /// Espelho: altura de um degrau.
    public var rise: Measure
    /// Quantos espelhos até o andar de cima. O último já chega nele, e por isso há um piso a menos.
    public var risers: Int
    public var shape: Shape
    /// Espelhos até o patamar, na escada em L ou em U.
    public var firstRisers: Int
    /// No patamar, quem sobe vira à esquerda.
    public var turnsLeft: Bool

    public init(id: UUID = UUID(), start: SIMD2<Double>, direction: SIMD2<Double>, width: Double, tread: Double, rise: Double, risers: Int,
                shape: Shape = .straight, firstRisers: Int = 0, turnsLeft: Bool = false) {
        self.id = id
        self.start = start
        self.direction = direction
        self.width = Measure(width, .manual)
        self.tread = Measure(tread, .manual)
        self.rise = Measure(rise, .manual)
        self.risers = risers
        self.shape = shape
        self.firstRisers = firstRisers
        self.turnsLeft = turnsLeft
    }

    /// Do piso ao andar de cima.
    public var climb: Double { rise.value * Double(risers) }
    public var label: String { "Escada \(risers) x \(metres(rise)), piso \(metres(tread))" }

    /// Pisos de baixo para cima, patamar incluído, em ordem anti-horária. O de índice `i` fica a `i + 1` espelhos do chão.
    var steps: [[SIMD2<Double>]] {
        let u = direction, v = SIMD2(-u.y, u.x), w = width.value, t = tread.value, side = turnsLeft ? 1.0 : -1
        /// Retângulo a partir do meio de um lado, avançando em `d`.
        func box(_ p: SIMD2<Double>, _ d: SIMD2<Double>, _ depth: Double, _ width: Double) -> [SIMD2<Double>] {
            let n = SIMD2(-d.y, d.x) * width / 2
            return [p - n, p - n + d * depth, p + n + d * depth, p + n]
        }
        func flight(_ p: SIMD2<Double>, _ d: SIMD2<Double>, _ count: Int) -> [[SIMD2<Double>]] { (0..<max(0, count)).map { box(p + d * (Double($0) * t), d, t, w) } }
        guard shape != .straight else { return flight(start, u, risers - 1) }
        let first = min(max(firstRisers, 1), risers - 1), corner = start + u * (Double(first - 1) * t), rest = risers - 1 - first
        let landing = shape == .quarter ? box(corner, u, w, w) : box(corner + v * (side * w / 2), u, w, 2 * w)
        let second = shape == .quarter ? flight(corner + (u + v * side) * w / 2, v * side, rest) : flight(corner + v * (side * w), -u, rest)
        return flight(start, u, first - 1) + [landing] + second
    }

    /// Caminho de quem sobe, do primeiro degrau à chegada.
    var path: [SIMD2<Double>] {
        let u = direction, v = SIMD2(-u.y, u.x) * (turnsLeft ? 1.0 : -1), w = width.value, t = tread.value
        guard shape != .straight else { return [start, start + u * (Double(risers - 1) * t)] }
        let first = min(max(firstRisers, 1), risers - 1), turn = start + u * (Double(first - 1) * t + w / 2), rest = Double(risers - 1 - first) * t
        if shape == .quarter { return [start, turn, turn + v * (w / 2 + rest)] }
        return [start, turn, turn + v * w, turn + v * w - u * (w / 2 + rest)]
    }

    func transformed(by t: GravityTransform) -> Stair {
        var s = self
        s.start = t(start)
        s.direction = t(start + direction) - s.start
        return s
    }
}

extension Room {
    /// Escada paralela a uma parede, como quem está dentro do cômodo de frente para ela. `corner` vai do canto esquerdo ao primeiro degrau.
    /// Vazio quando a medida é impossível ou a escada sai de um cômodo fechado.
    public func stair(along wall: Wall.ID, toRight: Bool, corner: Double, distance: Double, width: Double, tread: Double, rise: Double, risers: Int,
                      shape: Stair.Shape, firstRisers: Int, turnsLeft: Bool) -> Stair? {
        guard let w = walls.first(where: { $0.id == wall }), w.length.value > 0.01, corner >= 0, distance >= 0, (0.3...5).contains(width), (0.1...1).contains(tread), (0.05...0.5).contains(rise),
              (2...60).contains(risers), shape == .straight || (1..<risers).contains(firstRisers) else { return nil }
        // De dentro, o início da parede do contorno fica à direita.
        let into = inward(w), startAtRight = simd_dot(into, SIMD2(-w.direction.y, w.direction.x)) > 0
        let left = startAtRight ? w.end : w.start, right = startAtRight ? -w.direction : w.direction
        let stair = Stair(start: left + right * corner + into * (distance + width / 2), direction: toRight ? right : -right, width: width, tread: tread, rise: rise, risers: risers,
                          shape: shape, firstRisers: firstRisers, turnsLeft: turnsLeft)
        guard isClosed else { return stair }
        let polygon = outline.map(\.start)
        // 5 cm de folga: a escada encosta na parede, e as duas medidas têm erro.
        let fits = stair.steps.joined().allSatisfy { p in contains(polygon, p) || outline.contains { LidarCore.distance(p, $0.start, $0.end) < 0.05 } }
        return fits ? stair : nil
    }
}

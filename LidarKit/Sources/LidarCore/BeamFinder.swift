import Foundation
import simd

/// Alturas vistas por cima, em quadradinhos de 5 cm, para achar vigas e rebaixos.
struct BeamFinder {
    private static let cell = 0.05, bin = 0.02
    private let low: SIMD2<Double>, base: Double, columns: Int, rows: Int, bins: Int
    private var counts: [UInt16]

    init(_ low: SIMD2<Double>, _ high: SIMD2<Double>, floorY: Double, ceilingY: Double) {
        self.low = low
        // Abaixo de 1,90 m não é viga: é móvel, porta ou gente.
        base = max(floorY + 1.9, ceilingY - 0.9)
        bins = max(1, Int(((ceilingY + 0.6 - base) / Self.bin).rounded()))
        // ponytail: até 1 milhão de quadradinhos (2500 m²). Acima disso a procura é desligada.
        let c = max(1, Int(((high.x - low.x) / Self.cell).rounded(.up))), r = max(1, Int(((high.y - low.y) / Self.cell).rounded(.up)))
        (columns, rows) = c * r <= 1_000_000 ? (c, r) : (0, 0)
        counts = Array(repeating: 0, count: columns * rows * bins)
    }

    mutating func add(_ p: SIMD2<Double>, _ y: Double) {
        let h = Int(((y - base) / Self.bin).rounded(.down)), q = ((p - low) / Self.cell).rounded(.down)
        guard h >= 0, h < bins, q.x >= 0, q.y >= 0, q.x < Double(columns), q.y < Double(rows) else { return }
        let i = (Int(q.y) * columns + Int(q.x)) * bins + h
        counts[i] &+= counts[i] == .max ? 0 : 1
    }

    /// Faixas planas e compridas, mais baixas que o teto. `axis` é a direção das paredes. A moldura que corre junto da parede não conta.
    /// `lowered` é a área, em m², de rebaixos largos demais para ser viga.
    func beams(ceiling: Double, polygon: [SIMD2<Double>], axis: SIMD2<Double>) -> (beams: [Beam], lowered: Double) {
        var level = [Double?](repeating: nil, count: columns * rows)
        for i in level.indices {
            let c = counts[(i * bins)..<((i + 1) * bins)], total = c.reduce(0) { $0 + Int($1) }
            guard total >= 4, let top = c.indices.max(by: { c[$0] < c[$1] }) else { continue }
            // Face de baixo: os pontos se juntam numa altura só. Numa parede eles se espalham.
            let window = c[max(c.startIndex, top - 1)..<min(c.endIndex, top + 2)]
            let same = window.reduce(0) { $0 + Int($1) }
            guard Double(same) > 0.6 * Double(total) else { continue }
            let mean = zip(window.indices, window).reduce(0.0) { $0 + (Double($1.0 - i * bins) + 0.5) * Double($1.1) } / Double(same)
            let y = base + mean * Self.bin
            if (0.08...0.85).contains(ceiling - y), contains(polygon, center(i)) { level[i] = y }
        }
        var seen = [Bool](repeating: false, count: level.count), out: [Beam] = [], lowered = 0.0
        let across = SIMD2(-axis.y, axis.x)
        /// Uma faixa só: viga, moldura ou rebaixo. Falso quando a forma não é nenhum dos três.
        func take(_ group: [Int]) -> Bool {
            guard group.count >= 20 else { return false }
            let points = group.map(center), area = Double(group.count) * Self.cell * Self.cell
            func range(_ d: SIMD2<Double>) -> (Double, Double) {
                let v = points.map { simd_dot($0, d) }.sorted(), cut = v.count / 50  // 2% de cada lado: respingo na borda
                return (v[cut] - Self.cell / 2, v[v.count - 1 - cut] + Self.cell / 2)
            }
            var (d, n) = (axis, across), a = range(d), b = range(n)
            if b.1 - b.0 > a.1 - a.0 { (d, n, a, b) = (n, d, b, a) }
            let long = a.1 - a.0, wide = b.1 - b.0
            guard area > 0.55 * long * wide else { return false }
            let drop = ceiling - median(group.map { level[$0]! })
            if wide > 0.8 { lowered += area; return true }
            guard long >= 0.8, long > 2 * wide else { return false }
            var start = d * a.0 + n * (b.0 + b.1) / 2, end = d * a.1 + n * (b.0 + b.1) / 2
            // Faixa baixa e estreita encostada na parede em todo o comprimento: moldura, e não viga.
            let hugging = [start, (start + end) / 2, end].allSatisfy { distance($0, polygon) < wide / 2 + 0.12 }
            if hugging, wide < 0.25, drop < 0.25 { return true }
            // A viga vai até a parede: a ponta perto dela encosta.
            start = extended(start, -d, polygon)
            end = extended(end, d, polygon)
            out.append(Beam(id: UUID(), start: start, end: end, width: Measure(wide, .deduced), drop: Measure(drop, .measured), status: .pending))
            return true
        }
        for first in level.indices where level[first] != nil && !seen[first] {
            var group = [first], next = 0
            seen[first] = true
            while next < group.count {
                let i = group[next], x = i % columns, y = i / columns
                next += 1
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < columns && ny < rows {
                    let j = ny * columns + nx
                    if !seen[j], let a = level[i], let b = level[j], abs(a - b) < 0.05 { seen[j] = true; group.append(j) }
                }
            }
            guard group.count >= 20 else { continue }
            if take(group) { continue }
            // Vigas que se cruzam ou se encontram vêm juntas: separa em faixas retas, numa direção e na outra.
            let strips = self.strips(group, axis) + self.strips(group, across)
            if strips.filter({ take($0) }).isEmpty { lowered += Double(group.count) * Self.cell * Self.cell }
        }
        return (out, lowered)
    }

    /// Pedaços compridos do grupo na direção `d`: os quadradinhos com 80 cm ou mais de vizinhos seguidos nela.
    private func strips(_ group: [Int], _ d: SIMD2<Double>) -> [[Int]] {
        let n = SIMD2(-d.y, d.x)
        func split(_ items: [Int], _ value: (Int) -> Double, _ gap: Double) -> [[Int]] {
            var out: [[Int]] = [], last = -Double.infinity
            for (i, v) in items.map({ ($0, value($0)) }).sorted(by: { $0.1 < $1.1 }) {
                if v - last > gap { out.append([]) }
                out[out.count - 1].append(i)
                last = v
            }
            return out
        }
        func along(_ i: Int) -> Double { simd_dot(center(i), d) }
        func side(_ i: Int) -> Double { simd_dot(center(i), n) }
        let rows = Dictionary(grouping: group) { Int((side($0) / Self.cell).rounded(.down)) }.values
        let long = rows.flatMap { split($0, along, 3 * Self.cell) }.filter { along($0[$0.count - 1]) - along($0[0]) >= 0.8 }.flatMap { $0 }
        return split(long, side, 1.5 * Self.cell).flatMap { split($0, along, 0.3) }
    }

    private func center(_ i: Int) -> SIMD2<Double> { low + (SIMD2(Double(i % columns), Double(i / columns)) + 0.5) * Self.cell }
    private func distance(_ p: SIMD2<Double>, _ polygon: [SIMD2<Double>]) -> Double {
        polygon.indices.map { e in
            let a = polygon[e], b = polygon[(e + 1) % polygon.count]
            return simd_distance(p, a + (b - a) * min(max(simd_dot(p - a, b - a) / max(simd_length_squared(b - a), 1e-12), 0), 1))
        }.min() ?? .infinity
    }
    private func extended(_ p: SIMD2<Double>, _ d: SIMD2<Double>, _ polygon: [SIMD2<Double>]) -> SIMD2<Double> {
        let reach = polygon.indices.compactMap { e -> Double? in
            let a = polygon[e], v = polygon[(e + 1) % polygon.count] - a, cross = d.x * v.y - d.y * v.x
            guard abs(cross) > 1e-9 else { return nil }
            let t = ((a.x - p.x) * v.y - (a.y - p.y) * v.x) / cross, s = ((a.x - p.x) * d.y - (a.y - p.y) * d.x) / cross
            return (0...1).contains(s) && t > -0.1 && t < 0.3 ? t : nil
        }.min { abs($0) < abs($1) }
        return reach.map { p + d * $0 } ?? p
    }
}

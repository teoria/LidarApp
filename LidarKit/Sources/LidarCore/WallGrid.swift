import Foundation
import simd

/// O que a profundidade viu na face de uma parede, em quadradinhos. Serve para achar a borda de portas e janelas.
struct WallGrid {
    static let cell = 0.025
    private static let depth = 0.02
    private let half: Double, bottom: Double, band: Double
    private let columns: Int, rows: Int, layers: Int
    /// Pontos por quadradinho e por distância à parede do RoomPlan.
    private var solid: [UInt16]
    /// Raios que atravessaram a parede e bateram mais longe.
    private var through: [UInt16]

    init(half: Double, bottom: Double, height: Double, band: Double) {
        self.half = half
        self.bottom = bottom
        self.band = band
        columns = max(1, Int((2 * half / Self.cell).rounded(.up)))
        rows = max(1, Int((height / Self.cell).rounded(.up)))
        layers = max(1, Int((2 * band / Self.depth).rounded()))
        solid = Array(repeating: 0, count: columns * rows * layers)
        through = Array(repeating: 0, count: columns * rows)
    }

    private func index(_ s: Double, _ y: Double) -> Int? {
        let c = Int(((s + half) / Self.cell).rounded(.down)), r = Int(((y - bottom) / Self.cell).rounded(.down))
        return c >= 0 && c < columns && r >= 0 && r < rows ? r * columns + c : nil
    }
    mutating func hit(_ s: Double, _ y: Double, _ t: Double) {
        guard let i = index(s, y) else { return }
        let k = i * layers + min(layers - 1, max(0, Int((t + band) / Self.depth)))
        solid[k] &+= solid[k] == .max ? 0 : 1
    }
    mutating func pass(_ s: Double, _ y: Double) {
        guard let i = index(s, y) else { return }
        through[i] &+= through[i] == .max ? 0 : 1
    }

    /// Quadradinhos cheios na face ajustada. `t` dá a distância da face ao plano do RoomPlan em cada `s`.
    func face(_ t: (Double) -> Double) -> Face {
        var full = [Bool](repeating: false, count: columns * rows)
        for c in 0..<columns {
            let at = (t((Double(c) + 0.5) * Self.cell - half) + band) / Self.depth
            let from = max(0, Int((at - 1.5).rounded(.down))), to = min(layers - 1, Int((at + 1.5).rounded(.down)))
            guard from <= to else { continue }
            for r in 0..<rows {
                let i = r * columns + c
                full[i] = (from...to).reduce(0) { $0 + Int(solid[i * layers + $1]) } >= 2
            }
        }
        return Face(full: full, open: through.indices.map { !full[$0] && through[$0] >= 2 }, columns: columns, rows: rows)
    }

    struct Face {
        var full: [Bool], open: [Bool]
        let columns: Int, rows: Int

        /// Fração cheia de cada coluna, entre duas alturas, ou de cada linha, entre duas posições. Em metros a partir do canto de baixo do início.
        private func profile(vertical: Bool, _ from: Double, _ to: Double) -> [Double] {
            let count = vertical ? columns : rows, other = vertical ? rows : columns
            let a = max(0, Int((from / cell).rounded(.up))), b = min(other, Int((to / cell).rounded(.down)))
            guard b - a >= 4 else { return [] }
            return (0..<count).map { i in
                Double((a..<b).filter { full[vertical ? $0 * columns + i : i * columns + $0] }.count) / Double(b - a)
            }
        }

        /// Borda perto de `guess`, onde a parede cheia de um lado dá lugar ao vão do outro. Nula sem contraste claro.
        /// `rising`: o lado cheio vem depois da borda.
        func edge(near guess: Double, rising: Bool, vertical: Bool, _ from: Double, _ to: Double, reach: Double = 0.12) -> Double? {
            let p = profile(vertical: vertical, from, to), w = 5
            var best: (at: Int, step: Double)?
            for i in max(w, Int((guess - reach) / cell))...max(w, Int((guess + reach) / cell)) where i + w <= p.count {
                let before = p[(i - w)..<i].reduce(0, +) / Double(w), after = p[i..<(i + w)].reduce(0, +) / Double(w)
                let (inside, outside) = rising ? (before, after) : (after, before)
                if outside > 0.6, inside < 0.3, outside - inside > best?.step ?? 0.5 { best = (i, outside - inside) }
            }
            guard let i = best?.at else { return nil }
            // Dentro do quadradinho: onde o perfil cruza a metade do degrau.
            let low = i - w, high = i + w - 1, a = p[low..<i].reduce(0, +) / Double(w), b = p[i...high].reduce(0, +) / Double(w), middle = (a + b) / 2
            for k in max(low, i - 2)..<min(high, i + 2) where (p[k] - middle) * (p[k + 1] - middle) <= 0 && p[k] != p[k + 1] {
                return (Double(k) + 0.5 + (middle - p[k]) / (p[k + 1] - p[k])) * cell
            }
            return Double(i) * cell
        }

        /// Trechos em que os raios atravessam a parede do joelho à altura de uma porta: passagem que o RoomPlan não marcou.
        func passages(height: Double) -> [(from: Double, to: Double)] {
            let a = Int(0.3 / cell), b = min(rows, Int(min(1.9, height - 0.3) / cell))
            guard b - a > 20 else { return [] }
            let free = (0..<columns).map { c in
                let column = (a..<b).filter { open[$0 * columns + c] }.count, wall = (a..<b).filter { full[$0 * columns + c] }.count
                return Double(column) > 0.6 * Double(b - a) && Double(wall) < 0.1 * Double(b - a)
            }
            var out: [(Double, Double)] = [], start: Int?
            for c in 0...columns {
                if c < columns, free[c] { start = start ?? c }
                // Uma ou duas colunas sem dado não partem a passagem.
                else if let s = start, !free[min(c, columns)..<min(c + 3, columns)].contains(true) {
                    if Double(c - s) * cell >= 0.55 { out.append((Double(s) * cell, Double(c) * cell)) }
                    start = nil
                }
            }
            return out
        }
        private var cell: Double { WallGrid.cell }
    }
}

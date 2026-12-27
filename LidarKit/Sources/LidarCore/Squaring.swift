import Foundation
import simd

/// Esquadro e paralelismo. Só corrige o que cabe no erro do sensor: parede torta de verdade continua torta e vira aviso.
struct Squaring {
    struct Check { var other: Int, angle: Double, drift: Double, adjusted: Bool }
    /// Folga na ponta da parede, em metros: a base, mais metade do que as passagens discordam, até o teto.
    var base = 0.008, limit = 0.025
    /// Parede sem profundidade: vale o desenho do RoomPlan, que já vem quase em esquadro.
    var unfitted = 0.05

    /// Endireita as retas e diz, por parede, como ela estava em relação à oposta.
    func apply(_ lines: inout [WallLine], spread: [Double], skipping: Set<Int>) -> [Int: Check] {
        let used = lines.indices.filter { !skipping.contains($0) && length(lines[$0]) > 0.05 }
        let before = lines, angles = lines.map(angle)
        var tolerance = lines.map { _ in unfitted }
        for i in used where lines[i].fitted { tolerance[i] = min(limit, base + spread[i] / 2) }
        func fits(_ i: Int, _ d: Double) -> Bool { abs(d) < 0.053 && abs(sin(d)) * length(lines[i]) / 2 <= tolerance[i] }  // 3 graus

        // Eixo que mais metros de parede seguem, a menos de 90 graus de giro.
        let trusted = used.filter { lines[$0].fitted }, voters = trusted.isEmpty ? used : trusted
        func near(_ axis: Double) -> [Int] { voters.filter { abs(turn(angles[$0], axis, .pi / 2)) < 0.053 } }
        func weight(_ walls: [Int]) -> Double { walls.reduce(0) { $0 + length(lines[$1]) } }
        var straight = Set<Int>()
        if let best = voters.max(by: { weight(near(angles[$0])) < weight(near(angles[$1])) }) {
            let group = near(angles[best])
            let axis = angles[best] + group.reduce(0) { $0 + turn(angles[$1], angles[best], .pi / 2) * length(lines[$1]) } / weight(group)
            for i in used {
                let d = turn(angles[i], axis, .pi / 2)
                if fits(i, d) { rotate(&lines[i], -d); straight.insert(i) }
            }
        }
        var checks: [Int: Check] = [:]
        for i in used {
            guard let j = opposite(i, before, used) else { continue }
            // Paredes oblíquas, mas paralelas entre si.
            let d = turn(angles[i], angles[j], .pi)
            if j > i, !straight.contains(i), !straight.contains(j) {
                let a = length(lines[i]), b = length(lines[j]), di = -d * b / (a + b), dj = d * a / (a + b)
                if fits(i, di), fits(j, dj) { rotate(&lines[i], di); rotate(&lines[j], dj); straight.formUnion([i, j]) }
            }
            guard before[i].fitted, before[j].fitted else { continue }
            checks[i] = Check(other: j, angle: abs(d) * 180 / .pi, drift: abs(sin(d)) * min(length(before[i]), length(before[j])), adjusted: false)
        }
        for i in checks.keys { checks[i]!.adjusted = abs(turn(angle(lines[i]), angle(lines[checks[i]!.other]), .pi)) < 1e-6 }
        return checks
    }

    /// Dois trechos seguidos da mesma face, a menos de 3 cm um do outro: ficam na mesma reta.
    func flush(_ lines: inout [WallLine], gap: Double, skipping: Set<Int>) {
        for i in lines.indices where !skipping.contains(i) {
            for j in lines.indices where j > i && !skipping.contains(j) && abs(turn(angle(lines[i]), angle(lines[j]), .pi)) < 0.02 {
                let ends = [lines[i].start, lines[i].end].flatMap { a in [lines[j].start, lines[j].end].map { (a, $0) } }
                guard let (a, b) = ends.min(by: { simd_distance($0.0, $0.1) < simd_distance($1.0, $1.1) }), simd_distance(a, b) <= gap else { continue }
                let d = simd_normalize(lines[i].end - lines[i].start), n = SIMD2(-d.y, d.x), off = simd_dot(b - a, n)
                guard abs(off) > 1e-9, abs(off) < 0.03 else { continue }
                let share = length(lines[j]) / (length(lines[i]) + length(lines[j]))
                shift(&lines[i], n * off * share)
                shift(&lines[j], n * off * (share - 1))
            }
        }
    }

    /// A mais próxima das que ficam de frente: quase paralela, a mais de 50 cm e com sobreposição.
    private func opposite(_ i: Int, _ lines: [WallLine], _ used: [Int]) -> Int? {
        let a = lines[i], l = length(a), d = (a.end - a.start) / l, n = SIMD2(-d.y, d.x)
        return used.compactMap { j -> (Int, Double)? in
            let b = lines[j]
            guard j != i, abs(turn(angle(a), angle(b), .pi)) < 0.17 else { return nil }
            let s = [simd_dot(b.start - a.start, d), simd_dot(b.end - a.start, d)], away = abs(simd_dot((b.start + b.end) / 2 - a.start, n))
            guard away > 0.5, min(l, s.max()!) - max(0, s.min()!) > 0.3 * min(l, length(b)) else { return nil }
            return (j, away)
        }.min { $0.1 < $1.1 }?.0
    }

    private func length(_ l: WallLine) -> Double { simd_distance(l.start, l.end) }
    private func angle(_ l: WallLine) -> Double { atan2(l.end.y - l.start.y, l.end.x - l.start.x) }
    /// Menor giro de `b` até `a`, sabendo que a direção se repete a cada `period`.
    private func turn(_ a: Double, _ b: Double, _ period: Double) -> Double { (a - b).remainder(dividingBy: period) }
    private func shift(_ l: inout WallLine, _ v: SIMD2<Double>) { l.start += v; l.end += v }
    private func rotate(_ l: inout WallLine, _ by: Double) {
        let m = (l.start + l.end) / 2, r = simd_double2x2(columns: (SIMD2(cos(by), sin(by)), SIMD2(-sin(by), cos(by))))
        (l.start, l.end) = (m + r * (l.start - m), m + r * (l.end - m))
    }
}

import Foundation
import simd

/// Desfaz a deriva do aparelho usando as próprias paredes. O iPhone perde alguns centímetros da posição enquanto anda:
/// a mesma parede, vista de novo, aparece deslocada. Cada parede, o piso e o teto são marcos fixos; o que muda é onde o aparelho achava que estava.
struct DriftSolver {
    /// Um marco visto num intervalo: quanto ele apareceu longe do plano de referência.
    struct Sighting { var slot: Int, mark: Int, offset: Double }
    var sensor = 0.007, step = 0.005, prior = 0.10, plane = 0.03

    /// Erro de posição por intervalo, na direção das normais dos marcos. Mínimos quadrados robustos:
    /// o erro muda devagar, e os marcos ficam perto de onde o RoomPlan os pôs, o que impede o cômodo de escorregar inteiro.
    /// `gaps`: quantos intervalos se passaram desde o anterior. Quanto mais tempo, mais o erro pode ter mudado.
    func solve(_ sightings: [Sighting], normals: [SIMD2<Double>], gaps: [Double]) -> [SIMD2<Double>] {
        let slots = gaps.count
        let n = 2 * slots + normals.count
        var x = [Double](repeating: 0, count: n)
        for round in 0..<6 {
            var a = [Double](repeating: 0, count: n * n), b = [Double](repeating: 0, count: n)
            func add(_ i: Int, _ j: Int, _ v: Double) { a[max(i, j) * n + min(i, j)] += v }
            for s in sightings {
                let m = normals[s.mark], i = 2 * s.slot, w = 2 * slots + s.mark
                let left = s.offset - x[w] - m.x * x[i] - m.y * x[i + 1]
                // Uma cortina ou um móvel no lugar da parede perde peso em vez de puxar o resto.
                let k = (round == 0 ? 1 : 1 / (1 + left * left / 0.0004)) / (sensor * sensor)
                add(i, i, k * m.x * m.x); add(i + 1, i + 1, k * m.y * m.y); add(i, i + 1, k * m.x * m.y)
                add(w, w, k); add(w, i, k * m.x); add(w, i + 1, k * m.y)
                b[i] += k * m.x * s.offset; b[i + 1] += k * m.y * s.offset; b[w] += k * s.offset
            }
            for i in 0..<2 * slots {
                add(i, i, 1 / (prior * prior))
                if i >= 2 { let k = 1 / (step * step * max(1, gaps[i / 2])); add(i, i, k); add(i - 2, i - 2, k); add(i, i - 2, -k) }
            }
            for i in 2 * slots..<n { add(i, i, 1 / (plane * plane)) }
            guard Self.cholesky(&a, &b, n) else { return Array(repeating: .zero, count: slots) }
            x = b
        }
        return (0..<slots).map { SIMD2(x[2 * $0], x[2 * $0 + 1]) }
    }

    /// Resolve no lugar um sistema simétrico positivo, com a metade de baixo de `a` preenchida.
    private static func cholesky(_ a: inout [Double], _ b: inout [Double], _ n: Int) -> Bool {
        a.withUnsafeMutableBufferPointer { a in
            for j in 0..<n {
                for k in 0..<j where a[j * n + k] != 0 { a[j * n + j] -= a[j * n + k] * a[j * n + k] }
                guard a[j * n + j] > 0 else { return false }
                a[j * n + j].formSquareRoot()
                for i in (j + 1)..<max(n, j + 1) {
                    var sum = a[i * n + j]
                    for k in 0..<j { sum -= a[i * n + k] * a[j * n + k] }
                    a[i * n + j] = sum / a[j * n + j]
                }
            }
            for i in 0..<n { for k in 0..<i { b[i] -= a[i * n + k] * b[k] }; b[i] /= a[i * n + i] }
            for i in stride(from: n - 1, through: 0, by: -1) { for k in (i + 1)..<max(n, i + 1) { b[i] -= a[k * n + i] * b[k] }; b[i] /= a[i * n + i] }
            return true
        }
    }
}

/// Correção de posição ao longo da gravação.
struct DriftCorrection: Codable {
    /// Hora do meio de cada intervalo.
    var times: [Double]
    /// Erro no plano da planta e na altura, por intervalo.
    var errors: [SIMD3<Double>]
    var largest: Double { errors.map(simd_length).max() ?? 0 }

    /// O que tirar da posição, no mundo do ARKit, naquela hora.
    private func error(at time: Double) -> SIMD3<Float> {
        guard let next = times.firstIndex(where: { $0 >= time }) ?? times.indices.last else { return .zero }
        let before = max(0, next - 1), span = times[next] - times[before]
        // Entre duas gravações, ou depois de uma pausa, vale o intervalo mais perto: não há caminho a interpolar.
        let share = span > 10 ? (time - times[before] < span / 2 ? 0 : 1) : span > 0 ? min(1, max(0, (time - times[before]) / span)) : 1
        let e = errors[before] + (errors[next] - errors[before]) * share
        return SIMD3(Float(e.x), Float(e.z), Float(-e.y))
    }
    func apply(to frame: Frame) -> Frame {
        var frame = frame
        frame.pose.columns.3 -= SIMD4(error(at: frame.timestamp), 0)
        return frame
    }
    /// O ponto marcado anda junto com as paredes. Marcação antiga não guarda a hora e fica onde estava.
    func apply(to mark: ElectricalMark) -> ElectricalMark {
        guard let time = mark.timestamp else { return mark }
        var mark = mark
        mark.position -= error(at: time)
        return mark
    }
}

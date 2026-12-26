import Foundation
import Testing
import simd
@testable import LidarCore

/// Malha do cômodo sintético em quadrados de 10 cm, vista a partir de outro sistema de coordenadas.
/// `keep` recebe a posição verdadeira, e `jitter` simula o relevo da malha do ARKit.
private func mesh(_ s: SyntheticRoom = .init(), seenFrom t: GravityTransform = .init(), jitter: Double = 0, phase: Double = 0,
                  keep: (SIMD3<Double>) -> Bool = { _ in true }) -> [MeshChunk] {
    var vertices: [Float] = []
    let step = 0.1
    func quad(_ o: SIMD3<Double>, _ u: SIMD3<Double>, _ v: SIMD3<Double>) {
        let c = o + (u + v) / 2
        guard keep(c) else { return }
        let n = simd_normalize(simd_cross(u, v)), wave = sin(c.x * 37 + c.y * 53 + c.z * 71 + phase * 10) * jitter
        for p in [o, o + u, o + u + v, o, o + u + v, o + v] {
            let q = p + n * wave
            // Inverso de t: o ponto como o segundo scan o gravou.
            let r = GravityTransform(yaw: -t.yaw).rotate(q - t.translation)
            vertices += [Float(r.x), Float(r.z), Float(-r.y)]
        }
    }
    for i in s.corners.indices {
        let a = s.corners[i], b = s.corners[(i + 1) % s.corners.count], d = simd_normalize(b - a)
        for x in stride(from: phase, to: simd_distance(a, b) - step, by: step) {
            for z in stride(from: phase, to: s.height - step, by: step) {
                // Normal para dentro do cômodo.
                quad(SIMD3(a + d * x, z), SIMD3(0, 0, step), SIMD3(d * step, 0))
            }
        }
    }
    for x in stride(from: phase, to: 4.2, by: step) {
        for y in stride(from: phase, to: 3.4, by: step) where contains(s.corners, SIMD2(x + step / 2, y + step / 2)) {
            quad(SIMD3(x, y, 0), SIMD3(step, 0, 0), SIMD3(0, step, 0))
        }
    }
    return [MeshChunk(id: UUID(), transform: matrix_identity_float4x4, vertices: vertices,
                      indices: (0..<UInt32(vertices.count / 3)).map { $0 }, classes: [])]
}

private let truth = GravityTransform(yaw: 0.05, translation: SIMD3(0.12, -0.08, 0.06))

private func cornerError(_ t: GravityTransform) -> Double {
    // Leva pontos do segundo scan ao primeiro e compara com a posição verdadeira.
    SyntheticRoom().corners.map { c in
        let seen = GravityTransform(yaw: -truth.yaw).rotate(SIMD3(c, 1) - truth.translation)
        return simd_distance(t(seen), SIMD3(c, 1))
    }.max()!
}

@Test func alignsPartialRescan() throws {
    let old = Surfel.sample(mesh(jitter: 0.005) { $0.x < 3.0 })
    let new = Surfel.sample(mesh(seenFrom: truth, jitter: 0.005, phase: 0.03) { $0.x > 1.2 })
    let result = try ScanAligner().align(new, to: old)
    #expect(cornerError(.init()) > 0.10)
    #expect(cornerError(result.transform) < 0.01, "\(result) \(cornerError(result.transform))")
    #expect(result.residual < 0.01)
    #expect(result.overlap > 0.4 && result.overlap < 0.9)
}

@Test func refusesAmbiguousOrDisjointScans() {
    let full = Surfel.sample(mesh())
    // Uma parede e o piso não fixam o deslize ao longo da parede.
    let wall = Surfel.sample(mesh(seenFrom: truth, phase: 0.03) { $0.y < 0.8 && $0.x > 0.5 && $0.x < 3.7 })
    #expect(throws: ScanAligner.Failure.ambiguous) { try ScanAligner().align(wall, to: full) }
    let away = Surfel.sample(mesh(seenFrom: GravityTransform(translation: SIMD3(20, 0, 0))))
    #expect(throws: ScanAligner.Failure.tooLittleOverlap) { try ScanAligner().align(away, to: full) }
}

@Test func movesRoomAndStacksFloors() async throws {
    let s = SyntheticRoom(), lower = try await RoomProcessor().process(s.scan, frames: s, name: "Térreo")
    let up = GravityTransform(yaw: 0.3, translation: SIMD3(1, 2, 2.85)), upper = lower.transformed(by: up)
    #expect(abs(upper.area!.value - lower.area!.value) < 1e-9)
    #expect(zip(upper.walls, lower.walls).allSatisfy { abs($0.length.value - $1.length.value) < 1e-9 })
    let stack = FloorStack(lower: lower, upper: upper)
    #expect(abs(stack.floorToFloor - 2.85) < 1e-9 && abs(stack.slab - 0.15) < 0.01 && stack.warning == nil)
    #expect(FloorStack(lower: lower, upper: lower.transformed(by: .init(translation: SIMD3(0, 0, 2.6)))).warning != nil)
}

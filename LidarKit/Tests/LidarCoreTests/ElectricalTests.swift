import Foundation
import PDFKit
import Testing
import simd
@testable import LidarCore

private func room(_ s: SyntheticRoom = .init()) async throws -> Room {
    try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
}
/// Mundo do ARKit a partir da planta e da altura do piso (o piso sintético fica em -1,4).
private func world(_ x: Double, _ y: Double, _ h: Double) -> SIMD3<Float> { SIMD3(Float(x), Float(h - 1.4), Float(-y)) }

@Test func coverageTellsSeenFromVerified() async throws {
    let full = try await room()
    #expect(full.walls.allSatisfy { $0.coverage! > 0.9 }, "\(full.walls.map(\.coverage))")
    #expect(full.ceilingCoverage! > 0.7)

    // Um só ponto de vista, longe da parede da direita: ela é vista, mas não verificada.
    var corner = SyntheticRoom()
    corner.positions = [SIMD2(0.5, 0.9)]
    let partial = try await room(corner)
    let right = partial.walls.first { min($0.start.x, $0.end.x) > 4.1 }!
    #expect(right.coverage! > 0.7)
    #expect(!right.isElectricallyVerified)

    // De dentro do braço de cima, a parede do recorte (y = 1,8) fica escondida.
    corner.positions = [SIMD2(1.3, 3.0)]
    let hidden = try await room(corner)
    #expect(hidden.walls.first { $0.start.y > 1.7 && $0.end.y > 1.7 && max($0.start.x, $0.end.x) > 4 }?.coverage == 0)
    #expect(hidden.warnings.contains { $0.hasPrefix("Pouco vista") }, "\(hidden.warnings)")
}

@Test func userMarkFromFrameLandsOnWall() async throws {
    let s = SyntheticRoom(), r = try await room(s)
    // Quadro 10: primeira posição, na horizontal, olhando para -z, que é a parede de cima da planta (y = 3,4).
    var frames: [Frame] = []
    for try await f in s.frames() { frames.append(f) }
    let p = try #require(frames[10].worldPoint(at: SIMD2(64, 48)))
    #expect(simd_distance(p, world(1.3, 3.4, 1.4)) < 0.02, "\(p)")
    let point = try #require(ElectricalLocator().locate([.init(kind: .lightSwitch, position: p, source: .user)], in: r).points.first)
    #expect(simd_distance(point.position(in: r)!, SIMD2(1.3, 3.4)) < 0.02)
    #expect(abs(point.height.value - 1.4) < 0.02)
    #expect(point.status == .confirmed)
}

@Test func groupsRepeatedDetections() async throws {
    let r = try await room()
    func detection(_ k: ElectricalPoint.Kind, _ x: Double, _ h: Double) -> ElectricalMark { .init(kind: k, position: world(x, 0.02, h), source: .detector) }
    let marks = [
        detection(.outlet, 2.00, 0.30), detection(.outlet, 2.03, 0.32), detection(.switchOutlet, 1.98, 0.29),  // um ponto
        detection(.outlet, 3.00, 0.30), detection(.outlet, 3.01, 0.30),                                          // só 2 quadros
        ElectricalMark(kind: .outlet, position: world(3.5, 0, 0.3), source: .user),                              // vizinhas
        ElectricalMark(kind: .outlet, position: world(3.6, 0, 0.3), source: .user),
        ElectricalMark(kind: .ceilingLight, position: world(1.3, 1.5, 2.68), source: .user),
        ElectricalMark(kind: .outlet, position: world(1.3, 1.5, 0.7), source: .user),                            // no meio do cômodo
    ]
    let (points, unplaced) = ElectricalLocator().locate(marks, in: r)
    #expect(points.count == 4)
    #expect(unplaced == 1)
    let detected = try #require(points.first { $0.status == .pending })
    #expect(detected.kind == .outlet && detected.observations == 3)
    #expect(points.filter { $0.wallID == nil }.map(\.kind) == [.ceilingLight])
}

@Test func electricalSheetNeedsEveryPointReviewed() async throws {
    var r = try await room()
    r.reviewedAt = Date()
    let marks = (0..<3).map { _ in ElectricalMark(kind: .outlet, position: world(2, 0, 0.3), source: .detector) }
    r.electricalPoints = ElectricalLocator().locate(marks, in: r).points
    let project = Project(name: "Casa")
    #expect(throws: FloorPlanError.self) { try FloorPlanPDF.render(project: project, room: r, sheet: .electrical) }
    r.electricalPoints[0].status = .confirmed
    let text = PDFDocument(data: try FloorPlanPDF.render(project: project, room: r, sheet: .electrical))?.string ?? ""
    for s in ["PONTOS ELÉTRICOS", "Tomada, baixa", "h 0,30", "Não representa fiação"] { #expect(text.contains(s), "falta \(s)") }
}

@Test func regressionGates() async throws {
    var r = try await room()
    for i in r.walls.indices { r.walls[i].tapeLength = r.walls[i].length.value + 0.01 }
    let base = EnvironmentMetrics(room: r, reference: Reference(r), seconds: 1)
    #expect(regressions(from: ["sala": base], to: ["sala": base]).isEmpty)

    var worse = r
    for i in worse.walls.indices { worse.walls[i].tapeLength! += 0.03 }
    worse.isClosed = false
    let failures = regressions(from: ["sala": base, "cozinha": base], to: ["sala": .init(room: worse, reference: Reference(worse), seconds: 3)])
    #expect(failures.count == 5, "\(failures)")  // média, piora, deixou de fechar, tempo e ambiente que sumiu

    let a = Reference.Point(kind: .outlet, position: SIMD3(0, 0, 0.3)), far = Reference.Point(kind: .outlet, position: SIMD3(0.2, 0, 0.3))
    let score = DetectionScore(found: [a, a, far], expected: [a, .init(kind: .panel, position: a.position)])
    #expect(score.hits == 1 && score.recall == 0.5)
}

@Test func sketchShowsOpenEnds() {
    var scan = SyntheticRoom().scan
    #expect(RoomProcessor().sketch(scan).openEnds.isEmpty)
    scan.surfaces.remove(at: 2)
    #expect(RoomProcessor().sketch(scan).openEnds.count == 2)
}

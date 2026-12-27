import Foundation
import Testing
import simd
@testable import LidarCore

private let expected = [4.2, 1.8, 1.6, 1.6, 2.6, 3.4]

private func lengths(_ room: Room) -> [Double] {
    // O contorno pode começar em qualquer parede; a de 4,2 m vem primeiro.
    let l = room.outline.map(\.length.value)
    guard let first = l.indices.max(by: { l[$0] < l[$1] }) else { return [] }
    return Array(l[first...] + l[..<first])
}

private func maxError(_ room: Room) -> Double {
    zip(lengths(room), expected).map { abs($0 - $1) }.max() ?? .infinity
}

@Test func measuresNoisyRoomWithin2cm() async throws {
    var s = SyntheticRoom()
    s.noise = 0.01
    s.surfaceError = 0.04  // sem o ajuste, o erro das paredes seria de até 8 cm
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    #expect(room.isClosed)
    #expect(room.outline.count == 6)
    #expect(maxError(room) < 0.02, "\(lengths(room))")
    #expect(room.walls.allSatisfy { $0.lengthOrigin == .measured })
    #expect(abs(room.ceilingHeight.value - 2.7) < 0.02)
    #expect(room.ceilingHeight.origin == .measured)
    #expect(abs(room.area!.value - 11.72) < 0.15)
    #expect(room.warnings.isEmpty, "\(room.warnings)")
    // Sem a profundidade o mesmo cômodo reprova: o acerto vem do ajuste, não do RoomPlan simulado.
    #expect(maxError(try await RoomProcessor().process(s.scan, frames: NoFrames(), name: "Sala")) > 0.05)
}

@Test func baseboardDoesNotShrinkRoom() async throws {
    var s = SyntheticRoom()
    s.baseboard = 0.02
    s.noise = 0.003
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    #expect(maxError(room) < 0.005, "\(lengths(room))")
    #expect(abs(room.ceilingHeight.value - 2.7) < 0.005)
}

@Test func planIsNotMirrored() async throws {
    let s = SyntheticRoom()
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    #expect(signedArea(room.outline.map(\.start)) > 0)
    #expect(room.outline.contains { simd_distance($0.start, SIMD2(4.2, 1.8)) < 0.01 })
    let door = try #require(room.openings.first { $0.kind == .door })
    #expect(abs(door.center - 1.0) < 0.01)
    let window = try #require(room.openings.first { $0.kind == .window })
    #expect(abs(window.sill.value - 1.1) < 0.02)
}

@Test func missingWallLeavesRoomOpen() async throws {
    let s = SyntheticRoom()
    var scan = s.scan
    scan.surfaces.remove(at: 2)
    let room = try await RoomProcessor().process(scan, frames: s, name: "Sala")
    #expect(!room.isClosed)
    #expect(room.area == nil)
    #expect(room.walls.count == 5)
    #expect(!room.warnings.isEmpty)
}

struct NoFrames: FrameSource {
    func frames() -> AsyncThrowingStream<Frame, Error> { AsyncThrowingStream { nil } }
}

@Test func withoutDepthEverythingIsDeduced() async throws {
    let room = try await RoomProcessor().process(SyntheticRoom().scan, frames: NoFrames(), name: "Sala")
    #expect(room.isClosed)
    #expect(room.walls.allSatisfy { $0.lengthOrigin == .deduced })
    #expect(room.ceilingHeight.origin == .deduced)
    #expect(room.area?.origin == .deduced)
}

@Test func tapeReport() {
    var a = Wall(id: UUID(), start: .zero, end: SIMD2(3, 0), lengthOrigin: .measured, inOutline: true), b = a
    #expect(TapeReport([a, b]) == nil)
    a.tapeLength = 3.01
    b.tapeLength = 2.97
    let r = TapeReport([a, b])!
    #expect(abs(r.meanError - 0.02) < 1e-9 && abs(r.maxError - 0.03) < 1e-9)
}

@Test func tapeMovesWallAndNeighboursFollow() async throws {
    var room = try await RoomProcessor().process(SyntheticRoom().scan, frames: NoFrames(), name: "Sala")
    #expect(throws: TapeFitError.noTape) { try room.adjustedToTape() }
    let door = room.openings.firstIndex { $0.kind == .door }!, host = room.walls.firstIndex { $0.id == room.openings[door].wallID }!
    let before = room.walls.map(\.length.value), fromCorner = before[host] - room.openings[door].center
    room.openings[door].center = 3.2  // perto do fim da parede de 4,20
    room.walls[host].tapeLength = 4.30
    let fit = try room.adjustedToTape(), loop = fit.outline
    #expect(abs(fit.walls[host].length.value - 4.30) < 0.001 && fit.walls[host].lengthOrigin == .manual)
    #expect(abs(fit.openings[door].center - 3.3) < 0.001 && fromCorner > 0)
    for i in loop.indices {
        #expect(simd_distance(loop[i].end, loop[(i + 1) % loop.count].start) < 1e-9)
        #expect(simd_dot(loop[i].direction, room.outline[i].direction) > 1 - 1e-9)
    }
    // Os 10 cm vão para as duas paredes opostas; as perpendiculares não mudam.
    let others = fit.walls.indices.filter { $0 != host }.map { fit.walls[$0].length.value - before[$0] }
    #expect(abs(others.reduce(0, +) - 0.10) < 0.002, "\(others)")
    #expect(TapeReport(fit.walls) == nil)
    // A viga vai de parede a parede antes e depois.
    room.beams = [room.beam(along: room.walls[host].id, distance: 0.6, width: 0.2, drop: 0.3)!]
    let beam = try room.adjustedToTape().beams![0]
    #expect(abs(simd_distance(beam.start, beam.end) - 4.30) < 0.001 && abs(simd_distance(room.beams![0].start, room.beams![0].end) - 4.20) < 0.001)
    room.walls[host].tapeLength = 42  // vírgula esquecida
    #expect(throws: TapeFitError.inconsistent) { try room.adjustedToTape() }
}

@Test func shortWallIsSuggestedAndNotChangedAlone() async throws {
    var scan = SyntheticRoom().scan
    let whole = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    #expect(whole.walls.allSatisfy { $0.gap == nil })
    // A parede de 1,60 m só começa em cima do rodapé, a 12 cm do chão.
    let i = scan.surfaces.firstIndex { abs($0.width - 1.6) < 0.01 && $0.kind == .wall }!, id = scan.surfaces[i].id
    scan.surfaces[i].height -= 0.12
    scan.surfaces[i].center.y += 0.06
    var room = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    let w = room.walls.firstIndex { $0.id == id }!
    #expect(room.walls.filter { $0.gap != nil }.map(\.id) == [id])
    #expect(abs(room.walls[w].gap!.below - 0.12) < 0.001 && room.walls[w].gap!.above == 0 && room.walls[w].gap!.answer == nil)
    let full = Quantities(whole)!.grossWallArea.value
    #expect(abs(Quantities(room)!.grossWallArea.value - full) < 0.001 && Quantities(room)!.grossWallArea.origin == .deduced)
    room.walls[w].gap!.answer = .complete
    #expect(abs(Quantities(room)!.grossWallArea.value - full) < 0.001)
    room.walls[w].gap!.answer = .short
    #expect(abs(Quantities(room)!.grossWallArea.value - (full - 1.6 * 0.12)) < 0.001)
    #expect(room.keepingEdits(of: room).walls[w].gap?.answer == .short)
    #expect(try !FloorPlanPDF.renderElevations(project: Project(name: "T"), room: room, preview: true).isEmpty)
}

@Test func wallSeenAgainIsNotDraggedByTheLongerPass() async throws {
    // Três passagens; na última o aparelho se acha 6 cm para o lado. A parede não pode sair 6 cm fora, e a diferença aparece.
    var s = SyntheticRoom()
    s.noise = 0.004
    s.pause = 10
    s.positions = [SIMD2(1.3, 1.0), SIMD2(1.4, 1.1), SIMD2(1.3, 2.5)]
    s.drift = [.zero, .zero, SIMD2(0.06, 0)]
    var alone = ProcessingParameters()
    alone.correctsDrift = false
    let room = try await RoomProcessor(parameters: alone).process(s.scan, frames: s, name: "Sala")
    let left = try #require(room.walls.first { abs($0.start.x) < 0.1 && abs($0.end.x) < 0.1 })
    #expect(abs(left.start.x) < 0.012, "\(left.start)")
    #expect(left.visits?.count == 3 && abs((left.visits?.spread ?? 0) - 0.06) < 0.012, "\(String(describing: left.visits))")
    #expect(room.warnings.contains { $0.contains("entre uma passagem e outra") })
}

@Test func driftIsUndoneWithTheWallsThemselves() async throws {
    // O aparelho vai se perdendo: 5 cm no fim. As paredes vistas de novo dizem quanto.
    var s = SyntheticRoom()
    s.noise = 0.006
    s.pause = 20
    s.positions = [SIMD2(1.3, 1.0), SIMD2(1.4, 1.1), SIMD2(1.3, 2.5), SIMD2(1.2, 1.2)]
    s.drift = [.zero, SIMD2(0.02, 0.01), SIMD2(0.035, 0.02), SIMD2(0.05, -0.02)]
    var parameters = ProcessingParameters()
    parameters.correctsDrift = false
    let raw = try await RoomProcessor(parameters: parameters).process(s.scan, frames: s, name: "Sala")
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    func spread(_ r: Room) -> Double { r.walls.compactMap(\.visits?.spread).max() ?? 0 }
    #expect(spread(raw) > 0.04 && spread(room) < 0.012, "\(spread(raw)) \(spread(room))")
    #expect(maxError(room) < 0.012, "\(lengths(room))")
}

@Test func almostParallelWallsAreSquaredAndCrookedOnesAreKept() async throws {
    // 5 mm fora do paralelo cabe no erro do sensor.
    var s = SyntheticRoom()
    s.corners = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(0, 3.005)]
    s.positions = [SIMD2(1.3, 1.0), SIMD2(2.7, 2.0)]
    s.noise = 0.004
    var room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala"), w = room.outline
    #expect(room.isClosed && w.allSatisfy { $0.opposite?.adjusted == true })
    for i in 0..<4 { #expect(abs(simd_dot(w[i].direction, w[(i + 1) % 4].direction)) < 1e-9) }
    #expect(!room.warnings.contains { $0.contains("paralelas") })
    // 12 cm é torto de verdade: fica como está, com aviso.
    s.corners[3] = SIMD2(0, 3.12)
    room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    w = room.outline
    let left = try #require(w.first { abs($0.start.x) < 0.02 && abs($0.end.x) < 0.02 })
    #expect(abs(left.length.value - 3.12) < 0.02, "\(left.length)")
    #expect(room.warnings.filter { $0.contains("não estão paralelas") }.count == 1, "\(room.warnings)")
}

@Test func openingEdgesComeFromDepth() async throws {
    var s = SyntheticRoom()
    s.noise = 0.004
    s.openingError = 0.08
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    let door = try #require(room.openings.first { $0.kind == .door }), window = try #require(room.openings.first { $0.kind == .window })
    #expect(abs(door.width.value - 0.8) < 0.025 && door.width.origin == .measured, "\(door)")
    #expect(abs(door.height.value - 2.1) < 0.025 && abs(door.center - 1) < 0.015, "\(door)")
    #expect(abs(window.width.value - 1.2) < 0.025 && abs(window.sill.value - 1.1) < 0.02, "\(window)")
}

@Test func flushWindowFrameStaysInTheWindow() async throws {
    var s = SyntheticRoom()
    s.noise = 0.004
    s.windowFrame = 0.07
    let window = try #require(try await RoomProcessor().process(s.scan, frames: s, name: "Sala").openings.first { $0.kind == .window })
    #expect(abs(window.width.value - 1.34) < 0.01 && window.width.origin == .deduced, "\(window)")
    #expect(abs(window.height.value - 1.14) < 0.01 && window.height.origin == .deduced, "\(window)")
}

@Test func passageMissedByRoomPlanIsFound() async throws {
    var s = SyntheticRoom()
    s.noise = 0.004
    s.hidesOpenings = true
    s.beyond = 1
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    // A porta vira vão a conferir; a janela, com peitoril, não é passagem.
    #expect(room.openings.count == 1 && room.openings[0].kind == .opening)
    #expect(abs(room.openings[0].width.value - 0.8) < 0.08 && abs(room.openings[0].center - 1) < 0.05, "\(room.openings)")
    #expect(room.warnings.contains { $0.contains("só o LiDAR viu") })
}

@Test func beamIsFoundAndWaitsForConfirmation() async throws {
    var s = SyntheticRoom()
    s.corners = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(0, 3)]
    s.positions = [SIMD2(1.0, 0.8), SIMD2(3.0, 0.8), SIMD2(1.0, 2.4), SIMD2(3.0, 2.4)]
    s.noise = 0.004
    #expect(try await RoomProcessor().process(s.scan, frames: s, name: "Sala").beams == nil)
    s.beam = 1.6
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala"), beam = try #require(room.beams?.first)
    #expect(room.beams?.count == 1 && beam.status == .pending)
    #expect(abs(beam.width.value - 0.2) < 0.06 && abs(beam.drop.value - 0.3) < 0.02, "\(beam)")
    #expect(abs(simd_distance(beam.start, beam.end) - 4) < 0.05 && abs(beam.start.y - 1.6) < 0.03, "\(beam)")
}

@Test func offsetSegmentsGetAStepInsteadOfALeaningWall() async throws {
    // Um pilar de 12 cm que o RoomPlan não entregou: os dois trechos continuam paralelos.
    var scan = SyntheticRoom().scan
    let i = scan.surfaces.firstIndex { $0.kind == .wall && abs($0.width - 4.2) < 0.01 }!
    var a = scan.surfaces[i], b = a
    (a.width, b.width) = (2, 2.2)
    a.center.x = 1
    b.center.x = 3.1
    b.center.z -= 0.12
    b.id = UUID()
    scan.surfaces[i] = a
    scan.surfaces.append(b)
    let room = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    #expect(room.isClosed && room.outline.count == 8)
    #expect(room.outline.contains { abs($0.length.value - 0.12) < 0.005 })
    #expect(room.outline.allSatisfy { min(abs($0.direction.x), abs($0.direction.y)) < 0.001 })
}

@Test func crossingBeamsAreSeparated() {
    let box = [SIMD2(0.0, 0), SIMD2(4, 0), SIMD2(4, 4), SIMD2(0, 4)]
    for yaw in [0.0, 0.4] {
        let axis = SIMD2(cos(yaw), sin(yaw)), side = SIMD2(-axis.y, axis.x), polygon = box.map { axis * $0.x + side * $0.y }
        var finder = BeamFinder(SIMD2(-3, -3), SIMD2(6, 6), floorY: 0, ceilingY: 2.7)
        // Duas vigas de 20 cm em cruz, a 30 cm do teto.
        for u in stride(from: 0.01, to: 4, by: 0.02) { for v in stride(from: 1.91, to: 2.1, by: 0.02) {
            finder.add(axis * u + side * v, 2.4)
            finder.add(axis * v + side * u, 2.4)
        } }
        let (beams, lowered) = finder.beams(ceiling: 2.7, polygon: polygon, axis: axis)
        #expect(beams.count == 2 && lowered == 0, "\(yaw) \(beams.count) \(lowered)")
        #expect(beams.allSatisfy { abs(simd_distance($0.start, $0.end) - 4) < 0.1 && abs($0.width.value - 0.2) < 0.08 }, "\(beams)")
    }
}

@Test func windowAboveDoorIsKept() async throws {
    let s = SyntheticRoom()
    var scan = s.scan, top = scan.surfaces.first { $0.kind == .door }!
    top.id = UUID()
    top.kind = .window
    top.height = 0.3
    top.center.y += 2.1 / 2 + 0.1 + 0.15
    scan.surfaces.append(top)
    #expect(try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala").openings.count == 3)
}

@Test func twoPiecesOfOneWallAreNotARoom() async throws {
    var scan = SyntheticRoom().scan
    var a = scan.surfaces.first { $0.kind == .wall && abs($0.width - 4.2) < 0.01 }!, b = a
    (a.width, b.width) = (0.6, 0.6)
    a.center.x = 0.3
    b.center.x = 0.9
    b.center.z -= 0.04
    b.id = UUID()
    scan.surfaces = [a, b]
    let room = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    #expect(!room.isClosed && Set(room.walls.map(\.id)).count == room.walls.count)
}

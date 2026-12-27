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

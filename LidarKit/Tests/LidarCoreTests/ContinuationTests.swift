import Foundation
import PDFKit
import simd
import Testing
@testable import LidarCore

private func record(_ s: SyntheticRoom, walls: Set<Int>, moved m: simd_float4x4 = matrix_identity_float4x4, in dir: URL,
                    mark: SIMD3<Float>? = nil) async throws -> RecordedSession {
    let recorder = try SessionRecorder(in: dir, manifest: .init(device: "t", systemVersion: "0", appVersion: "0"))
    var scan = s.scan
    let kept = Set(scan.surfaces.enumerated().filter { $1.kind == .wall && walls.contains($0) }.map(\.element.id))
    scan.surfaces.removeAll { $0.kind == .wall ? !kept.contains($0.id) : !kept.contains($0.parentID!) }
    // O segundo scan chega com outros identificadores, como no RoomPlan.
    if m != matrix_identity_float4x4 {
        let ids = Dictionary(uniqueKeysWithValues: scan.surfaces.map { ($0.id, UUID()) })
        for i in scan.surfaces.indices {
            scan.surfaces[i].id = ids[scan.surfaces[i].id]!
            scan.surfaces[i].parentID = scan.surfaces[i].parentID.flatMap { ids[$0] }
        }
    }
    try await recorder.write(scan.transformed(by: m))
    for try await var frame in s.frames() {
        frame.pose = m * frame.pose
        try await recorder.record(frame)
    }
    try await recorder.write(Data([1]), to: "worldmap")
    try await recorder.close()
    if let mark {
        let p = m * SIMD4(mark, 1)
        let line = try JSON.encoder.encode(ElectricalMark(kind: .outlet, position: SIMD3(p.x, p.y, p.z), source: .user))
        try (line + Data("\n".utf8)).write(to: recorder.url.appending(path: "marks.jsonl"))
    }
    return try RecordedSession(url: recorder.url)
}

@Test func secondRecordingCompletesRoomAndKeepsEdits() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var s = SyntheticRoom()
    s.noise = 0.005
    s.positions = [SIMD2(1.3, 1.0)]
    let first = try await record(s, walls: [0, 1, 5], in: dir)
    var old = try await first.process(name: "Sala")
    #expect(!old.isClosed)
    #expect(first.canContinue)
    old.name = "Sala de estar"
    old.hasPlasterCeiling = true
    old.plasterDrop = 0.15
    old.mouldingHeight = 0.12
    old.walls[0].tapeLength = 4.21
    let door = old.openings.firstIndex { $0.kind == .door }!
    old.openings[door].kind = .opening
    old.openings[door].width = Measure(0.9, .manual)
    old.openings.removeAll { $0.kind == .window }
    old.electricalPoints = [ElectricalPoint(kind: .lightSwitch, wallID: old.walls[0].id, along: 1.7, height: Measure(1.1, .manual), status: .confirmed)]
    let place = old.electricalPoints[0].position(in: old)!

    s.positions = [SIMD2(3.2, 0.9), SIMD2(1.3, 2.5)]
    let drift = GravityTransform(yaw: 0.017, translation: SIMD3(0.04, -0.03, 0.02))
    let second = try await record(s, walls: [1, 2, 3, 4], moved: drift.world, in: dir, mark: SIMD3(4.2, -1.1, -1.0))
    let (session, room) = try await first.completed(by: second, room: old)

    #expect(room.isClosed, "\(room.warnings)")
    #expect(abs((room.area?.value ?? 0) - 11.72) < 0.15)
    #expect(room.walls.count == 6)
    #expect(room.id == old.id && room.name == "Sala de estar" && room.sessionID == session.manifest.id)
    #expect(room.walls.first { $0.id == old.walls[0].id }?.tapeLength == 4.21)
    #expect(room.openings.count == 1 && room.openings[0].kind == .opening && room.openings[0].width == Measure(0.9, .manual))
    #expect(abs(room.slabHeight!.value - 2.85) < 0.02 && room.mouldingHeight == 0.12)
    #expect(room.electricalPoints.map(\.kind) == [.lightSwitch, .outlet])
    #expect(simd_distance(room.electricalPoints[0].position(in: room)!, place) < 0.02)
    #expect(!room.warnings.contains { $0.contains("Emenda") }, "\(room.warnings)")
    #expect(try session.frameCount() == 90)
    #expect(session.canContinue)
    // As duas começam na mesma hora, como quando o iPhone reinicia: na juntada, a segunda vem depois.
    let times = try session.poseLines().map(\.timestamp)
    #expect(zip(times, times.dropFirst()).allSatisfy { $0 < $1 })
    // As originais seguem inteiras até quem chamou salvar.
    #expect(try first.frameCount() == 30 && second.frameCount() == 60)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).allSatisfy { $0.hasSuffix(".lidarsession") })
}

@Test func markFollowsTheCorrectedWalls() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var s = SyntheticRoom()
    s.noise = 0.006
    s.pause = 20
    s.positions = [SIMD2(1.3, 1.0), SIMD2(1.4, 1.1), SIMD2(1.3, 2.5), SIMD2(1.2, 1.2)]
    s.drift = [.zero, SIMD2(0.02, 0.01), SIMD2(0.035, 0.02), SIMD2(0.05, -0.02)]
    let session = try await record(s, walls: Set(0..<6), in: dir)
    // Tomada a 1,90 m do canto, marcada no fim, quando o aparelho se achava 5 cm para o lado.
    var mark = ElectricalMark(kind: .outlet, position: SIMD3(1.95, -1.1, 0.02), source: .user)
    mark.timestamp = try session.poseLines().last?.timestamp
    try (JSON.encoder.encode(mark) + Data("\n".utf8)).write(to: session.url.appending(path: "marks.jsonl"))
    let room = try await session.process(name: "Sala"), p = try #require(room.electricalPoints.first?.position(in: room))
    #expect(abs(p.x - 1.9) < 0.015, "\(p)")
    #expect(session.drift() != nil)
}

@Test func beamsSurviveRemeasuring() {
    func beam(_ y: Double, _ status: ElectricalPoint.Status) -> Beam { Beam(id: UUID(), start: SIMD2(0, y), end: SIMD2(4, y), width: Measure(0.1, .deduced), drop: Measure(0.3, .measured), status: status) }
    var old = Room(name: "Sala", walls: [], openings: [], ceilingHeight: Measure(2.7, .measured), isClosed: false), new = old
    old.beams = [beam(1, .rejected), beam(1.4, .confirmed), beam(3, .confirmed)]
    new.beams = [beam(1.38, .pending), beam(1.02, .pending)]
    let kept = new.keepingEdits(of: old).beams ?? []
    #expect(kept.map(\.status) == [.confirmed, .rejected, .confirmed] && kept.last?.start.y == 3)
    new.beams = nil
    #expect(new.keepingEdits(of: old).beams?.count == 2)  // a descartada não volta
}

@Test func deletedPassageStaysDeleted() async throws {
    var s = SyntheticRoom()
    s.noise = 0.004
    s.hidesOpenings = true
    s.beyond = 1
    let fresh = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    var old = fresh
    #expect(old.openings.map(\.isPassage) == [true])
    old.openings[0].kind = .door
    old.openings[0].id = Opening.passageID(old.openings[0].wallID, 2)  // da outra vez havia outra antes dela
    var again = fresh.keepingEdits(of: old)
    #expect(again.openings.map(\.id) == old.openings.map(\.id) && again.openings[0].kind == .door)
    // Uma medição que não a viu não apaga o que o usuário editou.
    var blind = fresh
    blind.openings = []
    #expect(blind.keepingEdits(of: old).openings.count == 1)
    old.removeOpenings(at: [0])
    again = fresh.keepingEdits(of: old)
    #expect(again.openings.isEmpty && !again.warnings.contains { $0.contains("só o LiDAR viu") })
}

@Test func ceilingAboveMouldingIsFound() async throws {
    let s = SyntheticRoom()
    var scan = s.scan
    // O RoomPlan termina as paredes na moldura, 20 cm abaixo do teto.
    for i in scan.surfaces.indices where scan.surfaces[i].kind == .wall {
        scan.surfaces[i].height -= 0.2
        scan.surfaces[i].center.y -= 0.1
    }
    let room = try await RoomProcessor().process(scan, frames: s, name: "Sala")
    #expect(abs(room.ceilingHeight.value - 2.7) < 0.01 && room.ceilingHeight.origin == .measured)
}

@Test func plasterCeilingShowsBothHeights() async throws {
    let s = SyntheticRoom()
    var room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    #expect(room.slabHeight == nil)
    room.hasPlasterCeiling = true
    #expect(room.slabHeight == nil)
    room.plasterDrop = 0.15
    #expect(Quantities.csv([room]).contains("Forro de gesso"))
    // Projeto gravado antes desta versão não tem os campos.
    var json = try JSONSerialization.jsonObject(with: JSON.encoder.encode(room)) as! [String: Any]
    json["hasPlasterCeiling"] = nil
    json["plasterDrop"] = nil
    json["mouldingHeight"] = nil
    #expect(try JSON.decoder.decode(Room.self, from: JSONSerialization.data(withJSONObject: json)).slabHeight == nil)
}

@Test func mouldingIsDrawnWithoutChangingHeight() async throws {
    let s = SyntheticRoom()
    var room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    #expect(!Quantities.csv([room]).contains("Moldura"))
    let height = room.ceilingHeight, area = Quantities(room)!.netWallArea
    room.mouldingHeight = 0.15
    #expect(room.ceilingHeight == height && Quantities(room)!.netWallArea == area)
    #expect(Quantities.csv([room]).contains("Moldura do teto;15,20;m"))
    let pdf = try PDFDocument(data: FloorPlanPDF.renderElevations(project: Project(name: "T"), room: room, preview: true))
    #expect(pdf?.page(at: 0)?.string?.contains("moldura 0,15") == true)
}

/// Posições de uma gravação real no iPhone: o RoomPlan zerou a origem entre o primeiro quadro e o segundo.
@Test func originJumpIsMeasured() {
    func pose(_ x: Float, _ y: Float, _ z: Float, _ yaw: Double) -> simd_float4x4 {
        var m = GravityTransform(yaw: yaw * .pi / 180).world
        m.columns.3 = SIMD4(x, y, z, 1)
        return m
    }
    var tracker = OriginTracker()
    tracker.add(pose(2.15, 0.735, -0.85, -15), at: 910.47)
    tracker.add(pose(2.192, 0.735, -0.85, -19.5), at: 910.67)
    #expect(tracker.jumps == 0)
    tracker.add(pose(0.029, -0.007, 0.004, -29.6), at: 910.87)
    tracker.add(pose(0.047, -0.005, 0.018, -37.7), at: 911.07)
    #expect(tracker.jumps == 1 && tracker.shift.yaw == 0)
    #expect(simd_distance(tracker.shift.translation, SIMD3(2.163, 0.854, 0.742)) < 1e-3)
    // A posição nova nem sempre é zero.
    var far = OriginTracker()
    far.add(pose(2.4, 0.2, -3.0, 10), at: 1)
    far.add(pose(1.36, -0.03, -1.15, 10.4), at: 1 + 1.0 / 60)
    #expect(far.jumps == 1 && far.shift.yaw == 0)
    // Andar rápido não é salto.
    var walk = OriginTracker()
    for i in 0..<60 { walk.add(pose(Float(i) * 0.03 - 0.9, 0, 0, Double(i)), at: Double(i) / 60) }
    #expect(walk.jumps == 0)
}

@Test func continuationSurvivesOriginReset() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var s = SyntheticRoom()
    s.noise = 0.005
    s.positions = [SIMD2(1.3, 1.0)]
    let first = try await record(s, walls: [0, 1, 5], in: dir), old = try await first.process(name: "Sala")
    s.positions = [SIMD2(3.2, 0.9), SIMD2(1.3, 2.5)]
    // O scan novo está 2,3 m fora; a origem anotada erra 4 cm, e o ajuste tira o resto.
    let away = GravityTransform(translation: SIMD3(2.16, 0.85, 0.74)), back = GravityTransform(translation: -away.translation + SIMD3(0.03, 0.02, 0.01))
    let second = try await record(s, walls: [1, 2, 3, 4], moved: away.world, in: dir)
    var manifest = second.manifest
    manifest.origin = back
    try JSON.encoder.encode(manifest).write(to: second.url.appending(path: "manifest.json"))
    let (session, room) = try await first.completed(by: RecordedSession(url: second.url), room: old)
    #expect(room.isClosed && room.walls.count == 6, "\(room.warnings)")
    #expect(abs((room.area?.value ?? 0) - 11.72) < 0.15)
    // O mapa que ficou é o do scan novo.
    #expect(simd_distance(session.manifest.map!.translation, -away.translation) < 0.02)

    // Sem o projeto atualizado, só as originais aparecem para recuperar.
    let store = ProjectStore(root: dir), project = Project(name: "T"), folder = store.sessionsURL(project.id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for x in [first, second, session] { try FileManager.default.copyItem(at: x.url, to: folder.appending(path: x.url.lastPathComponent)) }
    try Data("{}".utf8).write(to: folder.appending(path: "\(session.url.lastPathComponent)/roomplan-\(second.manifest.id.uuidString).json"))
    #expect(Set(store.recoverableSessions(project).map(\.manifest.id)) == [first.manifest.id, second.manifest.id])
}

/// Como na Sala real: a ponta do corredor não foi vista, um lado parou antes, e a mesma parede veio duas vezes.
@Test func shortGapClosesAsDeducedAndTwinWallGoesAway() async throws {
    var s = SyntheticRoom()
    s.corners = [SIMD2(0, 0), SIMD2(4, 0), SIMD2(4, 3), SIMD2(1, 3), SIMD2(1, 6), SIMD2(0, 6)]
    var scan = s.scan
    let walls = scan.surfaces.filter { $0.kind == .wall }
    scan.surfaces.removeAll { $0.id == walls[4].id }
    let side = scan.surfaces.firstIndex { $0.id == walls[3].id }!  // lado direito, 60 cm mais curto
    scan.surfaces[side].width -= 0.6
    scan.surfaces[side].center.z += 0.3
    var twin = walls[5]
    twin.id = UUID()
    twin.width = 2
    twin.center.x += 0.04
    scan.surfaces.append(twin)
    let room = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    #expect(room.isClosed && room.walls.count == 6, "\(room.warnings)")
    #expect(abs(room.area!.value - 15) < 0.01 && room.area!.origin == .deduced)
    let end = room.walls.first { w in !walls.contains { $0.id == w.id } }!
    #expect(abs(end.length.value - 1) < 0.01 && end.lengthOrigin == .deduced && end.coverage == nil)
    #expect(room.warnings.contains { $0.contains("Falta a parede") && $0.contains("1,00 m") })
    // Medir de novo não troca o identificador, que segura a trena e os pontos.
    let again = try await RoomProcessor().process(scan, frames: NoFrames(), name: "Sala")
    #expect(again.walls.map(\.id) == room.walls.map(\.id))
}

@Test func remeasuringKeepsTheTapeFit() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await record(SyntheticRoom(), walls: Set(0..<6), in: dir)
    var room = try await session.process(name: "Sala")
    let a = room.walls[0].id, b = room.walls[1].id
    room.walls[0].tapeLength = room.walls[0].length.value + 0.05
    let target = room.walls[0].tapeLength!
    room = try room.adjustedToTape()
    room.walls[1].tapeLength = room.walls[1].length.value + 0.05  // digitada depois, sem tocar em Ajustar
    let free = room.walls[1].length.value
    var again = try await session.remeasured(room)
    #expect(abs(again.walls.first { $0.id == a }!.length.value - target) < 0.002)
    let other = again.walls.first { $0.id == b }!
    #expect(abs(other.length.value - free) < 0.01 && other.lengthOrigin != .manual && other.tapeLength != nil, "\(other)")
    // Sem o número da trena, medir de novo desfaz o ajuste.
    again.walls[again.walls.firstIndex { $0.id == a }!].tapeLength = nil
    #expect(try await session.remeasured(again).walls.first { $0.id == a }!.length.value < target - 0.03)
}

@Test func pauseDuringRecordingIsReported() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let session = try await record(SyntheticRoom(), walls: Set(0..<6), in: dir)
    #expect(try session.interruption() == nil)
    let file = session.url.appending(path: "poses.jsonl")
    var lines = try session.poseLines()
    for i in lines.indices where i > 20 { lines[i].timestamp += 28 }
    try lines.reduce(into: Data()) { $0 += try JSONEncoder().encode($1) + Data("\n".utf8) }.write(to: file)
    #expect(try await session.process(name: "Sala").warnings.contains { $0.contains("Interrupção de 28 s") })
}

/// A posição do aparelho falhou por completo: outro lugar, outra altura e outro giro. As paredes bastam.
@Test func continuationFitsByWallsWhenOriginIsWrong() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    var s = SyntheticRoom()
    s.noise = 0.005
    s.positions = [SIMD2(1.3, 1.0)]
    let first = try await record(s, walls: [0, 1, 5], in: dir), old = try await first.process(name: "Sala")
    s.positions = [SIMD2(3.2, 0.9), SIMD2(1.3, 2.5)]
    let away = GravityTransform(yaw: 1.1, translation: SIMD3(-3.1, 1.7, 0.4))
    let second = try await record(s, walls: [0, 1, 2, 3, 4], moved: away.world, in: dir)
    let (_, room) = try await first.completed(by: second, room: old)
    #expect(room.isClosed && room.walls.count == 6, "\(room.warnings)")
    #expect(abs((room.area?.value ?? 0) - 11.72) < 0.15 && !room.warnings.contains { $0.contains("Emenda") })
}

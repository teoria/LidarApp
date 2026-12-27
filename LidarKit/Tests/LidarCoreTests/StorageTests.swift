import CoreVideo
import Foundation
import PDFKit
import Testing
import simd
@testable import LidarCore

private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "lidar-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func smallRoom() -> SyntheticRoom {
    var s = SyntheticRoom()
    s.noise = 0.005
    return s
}

private func recorded(_ s: SyntheticRoom, in dir: URL) async throws -> RecordedSession {
    let recorder = try SessionRecorder(in: dir, manifest: .init(device: "teste", systemVersion: "0", appVersion: "0"))
    try await recorder.write(s.scan)
    for try await f in s.frames() { try await recorder.record(f) }
    try await recorder.close()
    return try RecordedSession(url: recorder.url)
}

@Test func replayMatchesLiveAndSurvivesCrash() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let s = smallRoom(), session = try await recorded(s, in: dir)
    #expect(try session.frameCount() == 90)
    let live = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    let replay = try await RoomProcessor().process(session.surfaces(), frames: session, name: "Sala")
    #expect(live.walls.map(\.start) == replay.walls.map(\.start))
    #expect(live.ceilingHeight == replay.ceilingHeight)

    // Queda no meio da escrita: a última linha fica cortada.
    let poses = session.url.appending(path: "poses.jsonl")
    try Data(contentsOf: poses).dropLast(40).write(to: poses)
    #expect(try session.frameCount() == 89)
    let recovered = try await RoomProcessor().process(session.surfaces(), frames: session, name: "Sala")
    #expect(recovered.isClosed)

    try session.deleteRaw()
    #expect(try session.frameCount() == 0)
    #expect(try session.mesh().isEmpty)
}

@Test func recordsImageAndMesh() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32BGRA, nil, &buffer)
    let frame = Frame(timestamp: 1, pose: matrix_identity_float4x4, intrinsics: matrix_identity_float3x3,
                      imageSize: SIMD2(64, 48), tracking: .limited, depth: nil, image: .pixels(buffer!))
    let recorder = try SessionRecorder(in: dir, manifest: .init(device: "t", systemVersion: "0", appVersion: "0"))
    for _ in 0..<3 { try await recorder.record(frame) }
    let mesh = MeshChunk(id: UUID(), transform: matrix_identity_float4x4, vertices: [0, 0, 0, 1, 0, 0, 0, 1, 0], indices: [0, 1, 2], classes: [1])
    try await recorder.write(mesh)
    try await recorder.close()

    let session = try RecordedSession(url: recorder.url)
    #expect(try session.mesh() == [mesh])
    var images = 0
    for try await f in session.frames() {
        #expect(f.tracking == .limited)
        if case .file(let url)? = f.image, FileManager.default.fileExists(atPath: url.path) { images += 1 }
    }
    #expect(images == 2)  // a cada 2 quadros: 0 e 2
}

@Test func storeRoundTripRecoveryAndNewerFormat() async throws {
    let dir = try temporary()
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ProjectStore(root: dir)
    var project = Project(name: "Apartamento")
    try store.save(project)
    let session = try await recorded(smallRoom(), in: store.sessionsURL(project.id))
    #expect(store.recoverableSessions(project).map(\.manifest.id) == [session.manifest.id])

    let room = try await RoomProcessor().process(session.surfaces(), frames: NoFrames(), name: "Sala", sessionID: session.manifest.id)
    project.floors[0].rooms = [room]
    try store.save(project)
    #expect(store.recoverableSessions(project).isEmpty)
    #expect(store.loadAll().projects.first?.floors[0].rooms[0].walls.count == 6)

    var newer = Project(name: "Futuro")
    newer.formatVersion = 99
    try store.save(newer)
    #expect(store.loadAll().projects.count == 1)
    #expect(store.loadAll().failures.count == 1)
    #expect(throws: StoreError.newerFormat(found: 99, supported: 1)) { try store.load(store.url(newer.id)) }
}

@Test func pdfHasScaleDimensionsAndHonestLabels() async throws {
    let s = smallRoom()
    var room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    let project = Project(name: "Apartamento 12")
    for i in room.openings.indices { room.openings[i].width.origin = .deduced }  // o asterisco é o que se confere aqui
    #expect(throws: FloorPlanError.self) { try FloorPlanPDF.render(project: project, room: room) }
    #expect(PDFDocument(data: try FloorPlanPDF.render(project: project, room: room, preview: true))?.string?.contains("PRÉVIA") == true)
    room.reviewedAt = Date()
    let pdf = try #require(PDFDocument(data: FloorPlanPDF.render(project: project, room: room)))
    #expect(pdf.pageCount == 1)
    let size = pdf.page(at: 0)!.bounds(for: .mediaBox).size
    #expect(abs(size.width - 841.89) < 0.1 && abs(size.height - 595.28) < 0.1)
    let text = pdf.string ?? ""
    for expected in ["Apartamento 12", "Escala 1:25", "4,20", "3,40", "0,80*", "Área:", "conferir em campo", "Norte não medido"] {
        #expect(text.contains(expected), "falta \(expected)")
    }
    var open = room
    open.isClosed = false
    let openText = PDFDocument(data: try FloorPlanPDF.render(project: project, room: open))?.string ?? ""
    #expect(openText.contains("CÔMODO ABERTO"))
}

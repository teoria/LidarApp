import CoreGraphics
import Foundation
import Testing
import simd
@testable import LidarCore

/// Cor da foto em metros a partir do início da parede e do piso. Vazia onde não foi vista.
private func sample(_ photo: WallPhoto, along: Double, y: Double, _ wall: Wall, _ height: Double) -> SIMD3<Double>? {
    let x = min(photo.width - 1, Int((wall.length.value - along) * 200)), v = min(photo.height - 1, Int((height - y) * 200))
    let i = 4 * (v * photo.width + x)
    guard photo.pixels[i + 3] > 0 else { return nil }
    return SIMD3(Double(photo.pixels[i]), Double(photo.pixels[i + 1]), Double(photo.pixels[i + 2]))
}

@Test func wallPhotoIsFrontalAndNotMirrored() async throws {
    var s = SyntheticRoom()
    s.imageScale = 4
    s.cabinet = true
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    let photos = try await WallPhotographer().photograph(room, frames: s)
    #expect(photos.count == 6)
    for photo in photos {
        let wall = try #require(room.walls.first { $0.id == photo.wallID })
        let i = try #require(s.corners.indices.min { simd_distance(s.corners[$0], wall.start) < simd_distance(s.corners[$1], wall.start) })
        var total = 0, right = 0
        // Centros dos azulejos e pontos a 3 cm das juntas: pega espelhamento e deslocamento.
        for along in stride(from: 0.33, to: wall.length.value - 0.1, by: 0.12) {
            for y in stride(from: 0.33, to: 2.6, by: 0.12) {
                let near = [along / 0.3, y / 0.3].contains { abs($0 - $0.rounded()) < 0.09 }
                guard !near, let c = sample(photo, along: along, y: y, wall, room.ceilingHeight.value) else { continue }
                let truth = s.color(wall: i, along: along, y: y)
                total += 1
                if simd_distance(c, SIMD3(Double(truth.x), Double(truth.y), Double(truth.z))) < 25 { right += 1 }
            }
        }
        #expect(total > 20 && Double(right) > 0.95 * Double(total), "parede \(i): \(right) de \(total), visto \(photo.seen)")
    }
    // O armário não pode aparecer pintado na parede: o que ele esconde fica vazio.
    let hidden = try #require(photos.first { p in room.walls.first { $0.id == p.wallID }.map { simd_distance($0.start, s.corners[1]) < 0.1 } ?? false })
    let wall = try #require(room.walls.first { $0.id == hidden.wallID })
    #expect(sample(hidden, along: 0.5, y: 0.5, wall, 2.7) == nil)
    #expect(hidden.seen < 0.8)
}

@Test func elevationsNeedReviewAndSurviveRawDeletion() async throws {
    var s = SyntheticRoom()
    s.imageScale = 2
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let recorder = try SessionRecorder(in: folder, manifest: .init(device: "teste", systemVersion: "-", appVersion: "-"))
    try await recorder.write(s.scan)
    for try await frame in s.frames() { try await recorder.record(frame) }
    try await recorder.close()
    let session = try RecordedSession(url: recorder.url)
    var room = try await session.process(name: "Sala")
    try await session.writeWallPhotos(of: room)
    try session.deleteRaw()
    #expect(room.walls.allSatisfy { session.wallPhoto($0.id) != nil })

    let project = Project(name: "Casa")
    #expect(throws: FloorPlanError.self) { try FloorPlanPDF.renderElevations(project: project, room: room) }
    room.reviewedAt = Date()
    let data = try FloorPlanPDF.renderElevations(project: project, room: room, photo: session.wallPhoto)
    let pdf = try #require(CGDataProvider(data: data as CFData).flatMap(CGPDFDocument.init))
    #expect(pdf.numberOfPages == 6)
}

/// Quadros com exposições diferentes não podem deixar degraus de cor na parede.
@Test func wallPhotoEvensOutExposure() async throws {
    var s = SyntheticRoom()
    s.imageScale = 4
    s.exposure = [1, 0.7, 0.85]
    let room = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    for photo in try await WallPhotographer().photograph(room, frames: s) {
        let wall = try #require(room.walls.first { $0.id == photo.wallID })
        let i = try #require(s.corners.indices.min { simd_distance(s.corners[$0], wall.start) < simd_distance(s.corners[$1], wall.start) })
        // Quanto a foto está mais clara ou escura que a parede, no centro de cada azulejo.
        var gains: [Double] = []
        for along in stride(from: 0.15, to: wall.length.value - 0.1, by: 0.3) {
            for y in stride(from: 0.15, to: 2.6, by: 0.3) {
                guard let c = sample(photo, along: along, y: y, wall, room.ceilingHeight.value) else { continue }
                gains.append(c.y / Double(s.color(wall: i, along: along, y: y).y))
            }
        }
        gains.sort()
        let middle = gains[gains.count / 2], spread = (gains[gains.count * 9 / 10] - gains[gains.count / 10]) / middle
        #expect(spread < 0.05 && (0.65...1.05).contains(middle), "parede \(i): \(spread), \(middle)")
    }
}

import Foundation
import Testing
import simd
@testable import LidarCore

private func room() async throws -> Room {
    let s = SyntheticRoom()
    return try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
}

@Test func quantitiesDiscountOpenings() async throws {
    var r = try await room()
    #expect(Quantities(r)?.netWallArea.origin == .measured)
    r.openings[0].width.origin = .deduced
    let q = try #require(Quantities(r))
    #expect(abs(q.floorArea.value - 11.72) < 0.02)
    #expect(abs(q.grossWallArea.value - 15.2 * 2.7) < 0.05)
    #expect(abs(q.netWallArea.value - (15.2 * 2.7 - 0.8 * 2.1 - 1.2 * 1.0)) < 0.05)
    #expect(abs(q.baseboard.value - (15.2 - 0.8)) < 0.02)
    #expect(q.floorArea.origin == .measured && q.netWallArea.origin == .deduced && q.ceilingArea.origin == .deduced)
    #expect(q.doors == 1 && q.windows == 1)

    r.name = "=SOMA(A1);\"x\""
    let csv = Quantities.csv([r])
    #expect(csv.contains("\"'=SOMA(A1);\"\"x\"\"\";Piso;\(metres(q.floorArea.value));m²;medido"))
    r.isClosed = false
    #expect(Quantities(r) == nil)
}

@Test func dxfKeepsMeasuresAndSurvivesHostileNames() async throws {
    var r = try await room()
    #expect(throws: FloorPlanError.self) { try DXF.render(project: Project(name: "x"), room: r) }
    r.reviewedAt = Date()
    r.name = "Sala\r\n0\r\nEOF"
    let text = try #require(String(data: DXF.render(project: Project(name: "Casa São João"), room: r), encoding: .windowsCP1252))
    let lines = text.components(separatedBy: "\r\n").dropLast()
    #expect(lines.count % 2 == 0)
    // Grupos: código inteiro nas linhas pares, valor nas ímpares.
    let groups = stride(from: 0, to: lines.count, by: 2).map { (Int(lines[$0].trimmingCharacters(in: .whitespaces)), lines[$0 + 1]) }
    #expect(groups.allSatisfy { $0.0 != nil })
    #expect(groups.filter { $0.0 == 0 && $0.1 == "EOF" }.count == 1)
    #expect(text.contains("Casa São João"))
}

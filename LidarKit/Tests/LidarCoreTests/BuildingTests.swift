import Foundation
import PDFKit
import simd
import Testing
@testable import LidarCore

private func room(_ name: String, width: Double = 4, depth: Double = 3, height: Double = 2.7, yaw: Double = 0, shift: SIMD3<Double> = .zero) -> Room {
    let p = [SIMD2(0, 0), SIMD2(width, 0), SIMD2(width, depth), SIMD2(0, depth)]
    let walls = p.indices.map { Wall(id: UUID(), start: p[$0], end: p[($0 + 1) % 4], lengthOrigin: .measured, inOutline: true) }
    // Porta na parede de baixo, a 1 m do início; janela na de cima.
    var r = Room(name: name, walls: walls, openings: [
        Opening(id: UUID(), wallID: walls[0].id, kind: .door, center: 1, width: Measure(0.8, .deduced), height: Measure(2.1, .deduced), sill: Measure(0, .deduced)),
        Opening(id: UUID(), wallID: walls[2].id, kind: .window, center: 2, width: Measure(1.2, .deduced), height: Measure(1, .deduced), sill: Measure(1.1, .deduced)),
    ], ceilingHeight: Measure(height, .measured), isClosed: true)
    r.electricalPoints = [ElectricalPoint(kind: .outlet, wallID: walls[1].id, along: 1, height: Measure(0.3, .measured), status: .confirmed),
                          ElectricalPoint(kind: .ceilingLight, wallID: nil, ceilingPosition: SIMD2(1.5, 1), height: Measure(height, .measured), status: .confirmed)]
    r.reviewedAt = Date(timeIntervalSince1970: 0)
    // Cada gravação tem a própria origem.
    return r.transformed(by: GravityTransform(yaw: yaw, translation: shift))
}

/// Sala e quarto ligados pela porta, e um andar de cima.
func sampleBuilding() -> Project {
    var project = Project(name: "Casa d'Ávila; nº 1"), sala = room("Sala", shift: SIMD3(7, -2, -1.4)), quarto = room("Quarto", width: 3, yaw: 0.7, shift: SIMD3(1, 9, -1.2))
    sala.placement = GravityTransform()
    quarto.placement = quarto.placement(joining: quarto.openings[0].id, to: sala, at: sala.openings[0].id, thickness: 0.15)
    sala.notes = "Infiltração perto da janela.\nPiso de taco solto."
    sala.mouldingHeight = 0.15
    sala.warnings = ["Pouco vista: parede B."]
    project.floors[0].rooms = [sala, quarto]
    project.floors.append(Floor(name: "Superior"))
    var suite = room("Suíte", shift: SIMD3(7, -2, 1.5))
    suite.hasPlasterCeiling = true
    project.floors[1].rooms = [suite]
    project.link(suite.id, near: sala.id)
    var style = SheetStyle()
    style.author = "Ana Souza"; style.registry = "CAU A0000-0"; style.client = "João"; style.number = "01/03"
    project.sheet = style
    return project
}

@Test func roomsJoinThroughDoor() {
    let project = sampleBuilding(), floor = project.floors[0], sala = floor.placedRooms[0], quarto = floor.placedRooms[1]
    func door(_ r: Room) -> SIMD2<Double> { r.walls[0].start + r.walls[0].direction * r.openings[0].center }
    #expect(abs(simd_distance(door(sala), door(quarto)) - 0.15) < 1e-9)
    #expect(abs(simd_dot(sala.walls[0].direction, quarto.walls[0].direction) + 1) < 1e-9)
    #expect(abs(sala.floorLevel - quarto.floorLevel) < 1e-9)
    #expect(floor.overlaps.isEmpty)
    var moved = floor
    moved.rooms[1].placement = moved.rooms[0].placement
    moved.rooms[1].placement!.translation += SIMD3(6, -10, 0)
    #expect(moved.overlaps.count == 1)
}

@Test func levelsComeFromSharedCoordinates() {
    var project = sampleBuilding()
    #expect(abs(project.levels[1].value - 2.9) < 1e-9 && project.levels[1].origin == .measured)
    #expect(project.levelWarnings.isEmpty)
    project.floors[1].level = Measure(4.2, .manual)
    #expect(project.levelWarnings.count == 1)
    project.link(project.floors[1].rooms[0].id, near: project.floors[0].rooms[0].id)
    #expect(project.levels[1] == Measure(4.2, .manual))
    // Mesmo com a origem zerada no meio da escada, o cômodo cai no lugar certo.
    var moved = project, suite = moved.floors[1].rooms[0]
    let origin = GravityTransform(yaw: 0.4, translation: SIMD3(3, 1, 2)), expected = suite.placed!
    let c = GravityTransform(yaw: -0.4), back = GravityTransform(yaw: -0.4, translation: -c.rotate(origin.translation))
    suite = suite.transformed(by: back)
    suite.placement = nil
    moved.floors[1].rooms[0] = suite
    moved.floors[1].level = nil
    moved.link(suite.id, near: moved.floors[0].rooms[0].id, origin: origin)
    #expect(simd_distance(moved.floors[1].placedRooms[0].walls[1].end, expected.walls[1].end) < 1e-9)
    #expect(abs(moved.levels[1].value - 2.9) < 1e-9)
    project.floors[1].level = nil
    #expect(abs(project.levels[1].value - 2.85) < 1e-9 && project.levels[1].origin == .deduced)
}

@Test func freeSpotDoesNotOverlap() {
    var project = sampleBuilding(), extra = room("Cozinha", yaw: 0.3)
    extra.placement = project.freeSpot(for: extra)
    project.floors[0].rooms.append(extra)
    #expect(project.floors[0].overlaps.isEmpty)
}

@Test func sectionCutsDoorAndWindow() {
    let r = room("Sala"), spans = r.spans(SectionCut(point: SIMD2(1, 0), angle: .pi / 2))
    #expect(spans.count == 1 && abs(spans[0].from) < 1e-9 && abs(spans[0].to - 3) < 1e-9)
    #expect(spans[0].fromOpening?.kind == .door && spans[0].toOpening == nil)
    // Corte que passa exatamente por uma parede não quebra o pareamento.
    #expect(r.spans(SectionCut(point: SIMD2(0, 0), angle: 0)).count <= 1)
    #expect(r.spans(SectionCut(point: SIMD2(9, 9), angle: 0)).isEmpty)
}

@Test func documentsRender() throws {
    let project = sampleBuilding(), floor = project.floors[0], sala = floor.placedRooms[0]
    func string(_ d: Data) -> String { PDFDocument(data: d)?.string ?? "" }
    let plan = try string(FloorPlanPDF.render(project: project, floor: floor))
    #expect(plan.contains("Área útil: 21,00 m²") && plan.contains("Sala") && plan.contains("Quarto") && plan.contains("CAU A0000-0"))
    let ceiling = try string(FloorPlanPDF.render(project: project, floor: floor, sheet: .ceiling))
    #expect(ceiling.contains("PLANTA DE FORRO") && ceiling.contains("1,00") && ceiling.contains("1,50"))
    let cut = SectionCut(point: sala.walls[0].start + SIMD2(1, 0), angle: .pi / 2)
    let section = try string(FloorPlanPDF.renderSection(project: project, cut: cut))
    #expect(section.contains("Suíte") && section.contains("Sala") && section.contains("Quarto") && section.contains("+2,90"))
    let report = try string(ReportPDF.render(project: project))
    #expect(report.contains("Infiltração") && report.contains("Pouco vista") && report.contains("Suíte"))
    let dxf = try String(data: DXF.render(project: project, floor: floor), encoding: .windowsCP1252)
    #expect(dxf?.contains("Quarto") == true)

    var big = project
    big.sheet?.paper = .a3
    big.sheet?.scale = 50
    let page = try PDFDocument(data: FloorPlanPDF.render(project: big, floor: floor))!
    let width = page.page(at: 0)!.bounds(for: .mediaBox).width, content = page.string ?? ""
    #expect(abs(width - 1190.55) < 1 && content.contains("Escala 1:50 em A3"))
    // Escala que não cabe cede para a que cabe.
    big.sheet?.scale = 1
    let refitted = try string(FloorPlanPDF.render(project: big, floor: floor))
    #expect(!refitted.contains("1:1 "))

    var pending = project
    pending.floors[0].rooms[0].electricalPoints[0].status = .pending
    #expect(throws: FloorPlanError.pendingPoints) { try IFC.render(project: pending) }
    pending.floors[0].rooms[0].placement = nil
    pending.floors[0].rooms[0].electricalPoints[0].status = .confirmed
    #expect(throws: FloorPlanError.notPlaced) { try IFC.render(project: pending) }
}

@Test func ifcIsWellFormed() throws {
    let s = try String(decoding: IFC.render(project: sampleBuilding()), as: UTF8.self)
    let lines = s.split(separator: "\n").filter { $0.hasPrefix("#") }
    let ids = lines.map { $0.prefix { $0 != "=" } }
    #expect(Set(ids).count == ids.count)
    // Toda referência aponta para uma linha anterior.
    var known = Set<Substring>()
    for (id, l) in zip(ids, lines) {
        for ref in l.dropFirst(id.count).matches(of: /#\d+/) { #expect(known.contains(ref.output)) }
        known.insert(id)
    }
    #expect(s.utf8.allSatisfy { $0 < 128 })
    #expect(s.contains("Casa d''\\X2\\00C1\\X0\\vila; n\\X2\\00BA\\X0\\ 1"))
    #expect(lines.filter { $0.contains("=IFCSPACE(") }.count == 3 && lines.filter { $0.contains("=IFCDOOR(") }.count == 3)
    let guids = s.matches(of: /\('([0-9A-Za-z_$]{22})',/).map(\.output.1)
    #expect(guids.count > 100 && Set(guids).count == guids.count)
    let ones = IFC.compress(UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!)
    #expect(ones == "3" + String(repeating: "$", count: 21))
}

/// Grava uma amostra de cada arquivo em `AMOSTRAS`, para o CI abrir com bibliotecas de fora.
@Test func writeSamples() throws {
    guard let path = ProcessInfo.processInfo.environment["AMOSTRAS"] else { return }
    let dir = URL(filePath: path, directoryHint: .isDirectory), project = sampleBuilding(), floor = project.floors[0]
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let cut = SectionCut(point: floor.placedRooms[0].walls[0].start + SIMD2(1, 0), angle: .pi / 2)
    for (name, data) in try [("casa.ifc", IFC.render(project: project)), ("terreo.dxf", DXF.render(project: project, floor: floor)),
                             ("planta.pdf", FloorPlanPDF.render(project: project, floor: floor)), ("forro.pdf", FloorPlanPDF.render(project: project, floor: floor, sheet: .ceiling)),
                             ("eletrica.pdf", FloorPlanPDF.render(project: project, floor: floor, sheet: .electrical)),
                             ("corte.pdf", FloorPlanPDF.renderSection(project: project, cut: cut)), ("relatorio.pdf", ReportPDF.render(project: project))] {
        try data.write(to: dir.appending(path: name))
    }
    // Projeto para abrir no app, com o quarto ainda fora da planta.
    var loose = project
    loose.floors[0].rooms[1].placement = nil
    try ProjectStore(root: dir).save(loose)
}

@Test func seenCellsGrowAndSettle() async throws {
    var s = SyntheticRoom(), cells = SeenCells()
    s.positions = [SIMD2(1.3, 1.0)]
    for try await f in s.frames() { cells.add(f) }
    let once = cells.count
    for try await f in s.frames() { cells.add(f) }
    #expect(once > 200 && cells.count == once)
}

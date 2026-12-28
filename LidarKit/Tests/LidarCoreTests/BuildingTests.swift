import CoreGraphics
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
    // Viga encostada na parede do fundo, sobre a janela.
    r.beams = [Beam(id: UUID(), start: SIMD2(0, depth - 0.1), end: SIMD2(width, depth - 0.1), width: Measure(0.2, .measured), drop: Measure(0.3, .deduced), status: .confirmed)]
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
    sala.openings[0].swing = DoorSwing(hingeAtStart: true, inward: true)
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

/// Cômodo em L dos testes de medição, com porta e janela, já revisado.
func sampleL() -> Room {
    let p = SyntheticRoom().corners
    let walls = p.indices.map { Wall(id: UUID(), start: p[$0], end: p[($0 + 1) % p.count], lengthOrigin: $0 == 3 ? .deduced : .measured, inOutline: true) }
    var r = Room(name: "Sala em L", walls: walls, openings: [
        Opening(id: UUID(), wallID: walls[0].id, kind: .door, center: 1, width: Measure(0.8, .deduced), height: Measure(2.1, .deduced), sill: Measure(0, .deduced)),
        Opening(id: UUID(), wallID: walls[5].id, kind: .window, center: 1.7, width: Measure(1.2, .deduced), height: Measure(1, .deduced), sill: Measure(1.1, .deduced)),
    ], ceilingHeight: Measure(2.7, .measured), isClosed: true)
    r.openings[0].swing = DoorSwing(hingeAtStart: false, inward: false)
    // Uma viga atravessa a sala, a outra corre encostada na parede E.
    r.beams = [r.beam(along: walls[0].id, distance: 1.2, width: 0.2, drop: 0.35), r.beam(along: walls[4].id, distance: 0, width: 0.15, drop: 0.25)].compactMap { $0 }
    r.reviewedAt = Date(timeIntervalSince1970: 0)
    return r
}

/// Em metros quadrados. Contornos internos têm o sentido contrário e descontam.
private func area(_ path: CGPath) -> Double {
    var sum = 0.0, points: [SIMD2<Double>] = []
    path.applyWithBlock { e in
        switch e.pointee.type {
        case .moveToPoint: points = [SIMD2(e.pointee.points[0].x, e.pointee.points[0].y) / 1000]
        case .addLineToPoint: points.append(SIMD2(e.pointee.points[0].x, e.pointee.points[0].y) / 1000)
        default: if !points.isEmpty { sum += signedArea(points) }; points = []
        }
    }
    return abs(sum)
}

@Test func wallsGrowOutwardWithoutOverlap() {
    // Sozinha: 15 cm deduzidos em volta, cantos em esquadria.
    var l = sampleL(), bodies = wallBodies([l])
    #expect(bodies[0].allSatisfy { $0.thickness == Measure(0.15, .deduced) })
    let holes = (0.8 + 1.2) * 0.15
    #expect(abs(area(wallMass([l], bodies)) - (15.2 * 0.15 + 4 * 0.15 * 0.15 - holes)) < 1e-4)
    for i in l.walls.indices { l.walls[i].thickness = Measure(0.2, .manual) }
    #expect(wallBodies([l])[0][0].thickness == Measure(0.2, .manual))

    // Duas faces frente a frente: o vazio é medido, e cada cômodo desenha metade.
    let floor = sampleBuilding().floors[0], rooms = floor.placedRooms
    bodies = wallBodies(rooms)
    // O quarto cobre metade da parede da sala: ela inteira não foi medida.
    #expect(bodies[0][0].thickness.origin == .deduced)
    #expect(abs(bodies[0][0].piece(at: 1).depth - 0.075) < 1e-9 && abs(bodies[0][0].piece(at: 3.9).depth - 0.15) < 1e-9)
    #expect(bodies[0][1].thickness.origin == .deduced)
    let parts = bodies.joined().reduce(0) { $0 + abs(signedArea($1.footprint)) }
    let whole = area(wallMass(rooms.map { var r = $0; r.openings = []; return r }, bodies))
    #expect(parts > 3 && abs(parts - whole) < 1e-4, "\(parts) \(whole)")  // sem sobreposição nem buraco

    // Pilar de 20 cm: as duas laterais dividem o vazio, e a ponta não vira do avesso.
    let p = [SIMD2(0.0, 0), SIMD2(1, 0), SIMD2(1, 0.5), SIMD2(1.2, 0.5), SIMD2(1.2, 0), SIMD2(3, 0), SIMD2(3, 2), SIMD2(0, 2)]
    let pillar = Room(name: "Pilar", walls: p.indices.map { Wall(id: UUID(), start: p[$0], end: p[($0 + 1) % 8], lengthOrigin: .measured, inOutline: true) }, openings: [], ceilingHeight: Measure(2.7, .measured), isClosed: true)
    let own = wallBodies([pillar])[0]
    #expect(abs(own[1].thickness.value - 0.2) < 1e-9 && own[2].footprint.count == 3)
    #expect(own.flatMap(\.footprint).allSatisfy { !contains(p, $0 + SIMD2(1e-6, 1e-6)) || $0.y < 1e-3 || $0.y > 0.499 })
}

@Test func thicknessReachesSingleRoomSheets() throws {
    var project = sampleBuilding()
    let sala = project.floors[0].rooms[0]
    // Quarto deslizado até ficar todo atrás da sala: a folha só dele usa o vazio medido. A da sala não, porque sobra parede.
    var slid = project
    slid.floors[0].rooms[1].placement!.translation += SIMD3(project.floors[0].placedRooms[0].walls[0].direction, 0)
    #expect(slid.measuringWalls(of: slid.floors[0].rooms[1]).walls.compactMap { $0.thickness?.origin } == [.measured])
    #expect(project.measuringWalls(of: sala).walls.allSatisfy { $0.thickness == nil })
    // Encaixe com o valor padrão não vira medida.
    project.floors[0].rooms[1].placement = nil
    let quarto = project.floors[0].rooms[1]
    let joined = project.join(quarto.id, quarto.openings[0].id, to: sala.id, sala.openings[0].id, thickness: Measure(0.15, .deduced))
    #expect(joined)
    #expect(project.floors[0].rooms[1].placement != nil && project.measuringWalls(of: sala).walls[0].thickness == nil)
    let bodies = wallBodies(project.floors[0].placedRooms)
    #expect(bodies[0][0].thickness.origin == .deduced && abs(bodies[0][0].piece(at: 1).depth - 0.075) < 1e-9)

    // Arrastado 10 cm para longe, o valor assumido no encaixe deixa de valer: manda o vazio.
    var dragged = project
    let a = dragged.floors[0].placedRooms[0]
    let away = a.inward(a.walls[0]) * -0.1
    dragged.floors[0].rooms[1].placement!.translation += SIMD3(away, 0)
    #expect(abs(wallBodies(dragged.floors[0].placedRooms)[0][0].piece(at: 1).depth - 0.125) < 1e-6)

    let dxf = try #require(String(data: DXF.render(project: project, floor: project.floors[0]), encoding: .windowsCP1252))
    #expect(dxf.contains("8\r\nPAREDES-EXTERNA") && dxf.contains("15 cm assumida"))
    let plan = PDFDocument(data: try FloorPlanPDF.render(project: project, room: sala))?.string ?? ""
    #expect(plan.contains("assumida") && !plan.contains("A espessura não foi medida"))
}

@Test func beamsFollowTheRoomAndNeedAnswer() throws {
    var l = sampleL()
    // Paralela à parede A, a 1,20 m: vai de um lado a outro, na parte larga do L.
    let across = try #require(l.beams?.first)
    #expect(l.beams?.count == 2 && abs(simd_distance(across.start, across.end) - 4.2) < 1e-9 && abs(across.start.y - 1.3) < 1e-9)
    #expect(l.place(of: across) == "a 1,20 m da parede A, 4,20 m de comprimento" && l.place(of: l.beams![1]).hasPrefix("encostada na parede E"))
    #expect(l.beam(along: l.walls[0].id, distance: 9, width: 0.2, drop: 0.3) == nil && l.beam(along: l.walls[0].id, distance: 1, width: 0.2, drop: 3) == nil)
    // Cortada de través, o corte vê a largura; enviesada, mais; de longe, nada.
    let e = try #require(across.extent(from: SIMD2(1, 0), along: SIMD2(0, 1), within: 1e-6))
    #expect(abs(e.from - 1.2) < 1e-5 && abs(e.to - 1.4) < 1e-5)
    let skew = try #require(across.extent(from: SIMD2(1, 0), along: simd_normalize(SIMD2(1, 1)), within: 1e-6))
    #expect(abs(skew.to - skew.from - 0.2 * 2.0.squareRoot()) < 1e-4)
    #expect(across.extent(from: .zero, along: SIMD2(1, 0), within: 0.1) == nil)

    let project = Project(name: "Casa"), cut = SectionCut(point: SIMD2(1, 0), angle: .pi / 2)
    func string(_ d: Data) -> String { PDFDocument(data: d)?.string ?? "" }
    for text in try [string(FloorPlanPDF.render(project: project, room: l)), string(FloorPlanPDF.render(project: project, room: l, sheet: .ceiling)),
                     string(FloorPlanPDF.renderSection(project: project, room: l, cut: cut)), string(FloorPlanPDF.renderElevations(project: project, room: l))] {
        #expect(text.contains("Viga 0,20 x 0,35"))
    }
    #expect(Quantities.csv([l]).contains("Vigas;2;un"))
    l.beams![0].status = .pending
    #expect(throws: FloorPlanError.pendingBeams) { try FloorPlanPDF.render(project: project, room: l) }
    #expect(throws: FloorPlanError.pendingBeams) { try FloorPlanPDF.renderSection(project: project, room: l, cut: cut) }
    #expect(throws: FloorPlanError.pendingBeams) { try FloorPlanPDF.renderElevations(project: project, room: l) }
    #expect(throws: FloorPlanError.pendingBeams) { try DXF.render(project: project, room: l) }
    #expect(try string(FloorPlanPDF.render(project: project, room: l, preview: true)).contains("Viga 0,20 x 0,35"))
    #expect(throws: Never.self) { try FloorPlanPDF.render(project: project, room: l, sheet: .electrical) }
    l.beams![0].status = .rejected
    #expect(try !string(FloorPlanPDF.render(project: project, room: l)).contains("0,35"))
}

@Test func doorLeafOpensToTheChosenSide() throws {
    var l = sampleL(), door = l.openings[0]
    // Porta de 0,60 a 1,40 na parede de baixo. De dentro, o início da parede fica à direita.
    let options = l.swings(of: door)
    #expect(options.map(\.name) == ["Para dentro, dobradiça à esquerda", "Para dentro, dobradiça à direita", "Para fora, dobradiça à esquerda", "Para fora, dobradiça à direita"])
    let expected = [(SIMD2(1.4, 0), SIMD2(1.4, 0.8)), (SIMD2(0.6, 0), SIMD2(0.6, 0.8)), (SIMD2(1.4, -0.15), SIMD2(1.4, -0.95)), (SIMD2(0.6, -0.15), SIMD2(0.6, -0.95))]
    for (option, (hinge, tip)) in zip(options, expected) {
        door.swing = option.swing
        l.openings[0] = door
        let leaf = try #require(l.leaf(door, through: 0.15))
        #expect(simd_distance(leaf.hinge, hinge) < 1e-9 && simd_distance(leaf.tip, tip) < 1e-9 && abs(simd_distance(leaf.jamb, hinge) - 0.8) < 1e-9)
        // O arco vai da folha ao batente em 90 graus, e não pelos outros 270.
        let dxf = try #require(String(data: DXF.render(project: Project(name: "x"), room: l), encoding: .windowsCP1252))
        let arc = try #require(dxf.firstMatch(of: /ARC\r\n8\r\nPORTAS[\s\S]*?\r\n50\r\n([-\d.]+)\r\n51\r\n([-\d.]+)/))
        #expect(abs((Double(arc.2)! - Double(arc.1)! + 360).truncatingRemainder(dividingBy: 360) - 90) < 1e-3)
    }
    #expect(swingNote([l]).contains("foi informado na revisão"))
    l.openings[0].swing = nil
    #expect(l.leaf(l.openings[0], through: 0.15) == nil && swingNote([l]).contains("não é informado"))
    #expect(swingNote(sampleBuilding().floors[0].rooms).contains("só nas portas"))
}

@Test func wallChecksReadAsSentences() throws {
    var project = sampleBuilding(), r = project.floors[0].rooms[0]
    #expect(r.wallChecks.isEmpty)
    let id = r.walls.map(\.id)
    r.walls[0].opposite = OppositeCheck(wallID: id[2], angle: -0.8, drift: 0.04, adjusted: true)
    r.walls[2].opposite = OppositeCheck(wallID: id[0], angle: 0.8, drift: 0.04, adjusted: true)
    r.walls[1].opposite = OppositeCheck(wallID: id[3], angle: 2.4, drift: 0.09, adjusted: false)
    r.walls[0].visits = WallVisits(count: 3, spread: 0.012)
    r.walls[1].visits = WallVisits(count: 1, spread: 0)
    r.walls[3].visits = WallVisits(count: 2, spread: 0.05)
    #expect(r.wallChecks.map(\.text) == [
        "Parede A: paralela à C (o app corrigiu 0,8°).",
        "Parede B: 2,4° fora do paralelo com a D, 9 cm na ponta. Confira a diagonal com a trena.",
        "Parede A: vista 3 vezes, diferença de até 1,2 cm.",
        "Parede D: vista 2 vezes, diferença de até 5,0 cm. Confira com a trena.",
    ])
    #expect(r.wallChecks.map(\.alert) == [false, true, false, true])
    project.upsert(r)
    let data = try ReportPDF.render(project: project)
    #expect(PDFDocument(data: data)?.string?.contains("Conferência das paredes") == true)
    if let path = ProcessInfo.processInfo.environment["AMOSTRAS"] { try data.write(to: URL(filePath: path).appending(path: "relatorio-conferencia.pdf")) }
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
    let dir = URL(filePath: path, directoryHint: .isDirectory)
    var project = sampleBuilding()
    // Em U, no canto da parede C da sala, com 7 espelhos até o patamar e 7 dali ao andar de cima.
    let sala = project.floors[0].rooms[0]
    project.floors[0].rooms[0].stairs = [try #require(sala.stair(along: sala.walls[2].id, toRight: true, corner: 0.9, distance: 0, width: 0.8, tread: 0.25, rise: 0.18, risers: 14, shape: .half, firstRisers: 7, turnsLeft: false))]
    let floor = project.floors[0]
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let cut = SectionCut(point: floor.placedRooms[0].walls[0].start + SIMD2(1, 0), angle: .pi / 2)
    for (name, data) in try [("casa.ifc", IFC.render(project: project)), ("terreo.dxf", DXF.render(project: project, floor: floor)),
                             ("planta.pdf", FloorPlanPDF.render(project: project, floor: floor)), ("superior.pdf", FloorPlanPDF.render(project: project, floor: project.floors[1])), ("forro.pdf", FloorPlanPDF.render(project: project, floor: floor, sheet: .ceiling)),
                             ("eletrica.pdf", FloorPlanPDF.render(project: project, floor: floor, sheet: .electrical)),
                             ("corte.pdf", FloorPlanPDF.renderSection(project: project, cut: cut)), ("relatorio.pdf", ReportPDF.render(project: project))] {
        try data.write(to: dir.appending(path: name))
    }
    let l = sampleL()
    var pending = l
    for i in pending.beams!.indices { pending.beams![i].status = .pending }
    var own = Project(name: "Casa em L")
    own.floors[0].rooms = [l]
    for (name, data) in try [("l-planta.pdf", FloorPlanPDF.render(project: own, room: l)), ("l-forro.pdf", FloorPlanPDF.render(project: own, room: l, sheet: .ceiling)),
                             ("l-corte.pdf", FloorPlanPDF.renderSection(project: own, room: l, cut: SectionCut(point: SIMD2(1, 0), angle: .pi / 2))),
                             ("l-elevacoes.pdf", FloorPlanPDF.renderElevations(project: own, room: l)), ("l-planta.dxf", DXF.render(project: own, room: l)), ("l-elevacoes.dxf", DXF.renderElevations(project: own, room: l)),
                             ("l-previa.pdf", FloorPlanPDF.render(project: own, room: pending, preview: true))] {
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

@Test func wallCornersHaveNoSeam() async throws {
    let s = SyntheticRoom()
    let base = try await RoomProcessor().process(s.scan, frames: s, name: "Sala")
    for degrees in stride(from: 0.0, to: 90, by: 3.7) {
        var room = base
        room.openings = []
        let a = degrees * .pi / 180
        func turn(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)) + SIMD2(1.2345, -3.21) }
        for i in room.walls.indices { room.walls[i].start = turn(room.walls[i].start); room.walls[i].end = turn(room.walls[i].end) }
        var length = 0.0, start = CGPoint.zero, last = CGPoint.zero
        wallMass([room], wallBodies([room])).applyWithBlock { e in
            let p = e.pointee.type == .closeSubpath ? start : e.pointee.points[0]
            if e.pointee.type == .moveToPoint { start = p } else { length += hypot(p.x - last.x, p.y - last.y) / 1000 }
            last = p
        }
        // Cantos retos: a face de fora tem 8 espessuras a mais que a de dentro. Um risco somaria 42 cm.
        let inside = room.walls.map(\.length.value).reduce(0, +)
        #expect(abs(length - (2 * inside + 8 * 0.15)) < 0.05, "\(degrees)° \(length) \(inside)")
    }
}

@Test func stairsKeepShapeAndFollowTheRoom() throws {
    var l = sampleL()
    // Encostada na parede A, de 4,20 m, subindo para a direita de quem a olha: 14 espelhos, 13 pisos de 28 cm.
    func make(_ shape: Stair.Shape, _ risers: Int = 14, corner: Double = 0.2, first: Int = 0, left: Bool = false) -> Stair? {
        l.stair(along: l.walls[0].id, toRight: true, corner: corner, distance: 0, width: 0.8, tread: 0.28, rise: 0.18, risers: risers, shape: shape, firstRisers: first, turnsLeft: left)
    }
    let straight = try #require(make(.straight))
    #expect(straight.steps.count == 13 && abs(straight.climb - 2.52) < 1e-9)
    // De dentro, o fim da parede A fica à esquerda: a escada parte dele e volta para o início.
    #expect(simd_distance(straight.start, SIMD2(4, 0.4)) < 1e-9 && simd_distance(straight.path[1], SIMD2(4 - 13 * 0.28, 0.4)) < 1e-9)
    #expect(make(.straight, 20) == nil && make(.straight, 1) == nil && make(.quarter, 10, first: 10) == nil)  // não cabe, ou número impossível
    for shape in Stair.Shape.allCases {
        let s = try #require(make(shape, 9, first: 5))
        #expect(s.steps.count == 8 && s.steps.allSatisfy { signedArea($0) > 0 })
        // O caminho passa por dentro de todos os pisos, e nenhum piso cobre outro.
        let landing = shape == .straight ? 0.28 * 0.8 : shape == .quarter ? 0.8 * 0.8 : 0.8 * 1.6
        #expect(abs(s.steps.reduce(0) { $0 + signedArea($1) } - (7 * 0.28 * 0.8 + landing)) < 1e-9)
        for (i, a) in s.steps.enumerated() { for b in s.steps.dropFirst(i + 1) { #expect(!contains(a, b.reduce(.zero, +) / 4)) } }
    }
    // Subindo para oeste, a esquerda é o sul, onde está a parede A: virar para lá sai do cômodo.
    #expect(make(.quarter, 9, first: 5, left: true) == nil)

    l.stairs = [try #require(make(.half, 9, first: 5))]
    let moved = l.transformed(by: GravityTransform(yaw: .pi / 2, translation: SIMD3(1, 2, 0)))
    #expect(simd_distance(moved.stairs![0].direction, SIMD2(0, -1)) < 1e-9 && moved.keepingEdits(of: moved).stairs?.count == 1)
    var again = l
    again.stairs = nil
    #expect(again.keepingEdits(of: l).stairs?.count == 1)

    let project = Project(name: "Casa")
    #expect(PDFDocument(data: try FloorPlanPDF.render(project: project, room: l))?.string?.contains("SOBE") == true)
    #expect(String(data: try DXF.render(project: project, room: l), encoding: .windowsCP1252)!.contains("8\r\nESCADAS"))
    #expect(Quantities.csv([l]).contains("Degraus da escada (0,18 x 0,28);9;un;manual"))
}

@Test func elevationsInDXFMirrorTheWalls() throws {
    var l = sampleL()
    let project = Project(name: "Casa"), wall = l.walls[0], length = wall.length.value
    // Vão a 1 m do início da parede: de dentro, o início fica à direita.
    l.openings = [Opening(id: UUID(), wallID: wall.id, kind: .window, center: 1, width: Measure(0.8, .measured), height: Measure(1, .measured), sill: Measure(1.1, .measured))]
    let s = try #require(String(data: try DXF.renderElevations(project: project, room: l), encoding: .windowsCP1252))
    let x = String(format: "%.6f", length - 1.4), y = String(format: "%.6f", 1.1)
    #expect(s.contains("8\r\nJANELAS\r\n10\r\n\(x)\r\n20\r\n\(y)") || s.contains("11\r\n\(x)\r\n21\r\n\(y)"))
    #expect(s.contains("ELEVAÇÃO A") && s.contains("0,80 x 1,00 / 1,10"))
    l.reviewedAt = nil
    #expect(throws: FloorPlanError.notReviewed) { try DXF.renderElevations(project: project, room: l) }
}

@Test func betterOfTwoScansStays() throws {
    var project = sampleBuilding()
    #expect(project.floors[0].repeats.isEmpty)
    var again = project.floors[0].rooms[0]
    again.id = UUID()
    again.name = "Sala de novo"
    for i in again.walls.indices { again.walls[i].coverage = 0.95 }
    for i in project.floors[0].rooms[0].walls.indices { project.floors[0].rooms[0].walls[i].coverage = 0.6 }
    project.floors[0].rooms.append(again)
    let old = project.floors[0].rooms[0].id, area = project.floors[0].placedRooms.count
    #expect(project.floors[0].repeats.map { [$0.better.id, $0.worse.id] } == [[again.id, old]])
    // Um scan que não fechou perde de um que fechou, mesmo mais visto. A sala, retangular, ainda é reconhecida.
    project.floors[0].rooms[2].isClosed = false
    #expect(project.floors[0].repeats.map(\.better.id) == [old])
    project.floors[0].rooms[2].isClosed = true

    project.setAside(old)
    #expect(project.floors[0].placedRooms.count == area - 1 && project.floors[0].repeats.isEmpty && project.rooms.count == 4)
    #expect(project.current.rooms.count == 3 && project.current.rooms.contains { $0.id == again.id })
    // Sem o corte, o IFC recusaria o cômodo fora da planta e a planilha contaria a sala duas vezes.
    #expect(throws: Never.self) { try IFC.render(project: project.current) }
    project = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(project))
    // Continuar a gravação do guardado não o traz de volta sozinho.
    #expect(again.keepingEdits(of: project.room(old)!).replacedPlacement != nil)
    project.bringBack(old)
    #expect(project.floors[0].placedRooms.count == area && project.floors[0].repeats.count == 1)
}

private func volume(_ solids: [Solid], _ kind: Solid.Kind) -> Double { solids.filter { $0.kind == kind }.reduce(0) { $0 + abs(signedArea($1.outline)) * $1.height } }

@Test func solidsMatchThePlan() {
    // As paredes em 3D são a planta vezes o pé-direito, menos a porta e a janela.
    let room = sampleL(), all = solids([room]), plan = wallBodies([room])[0].reduce(0) { $0 + abs(signedArea($1.footprint)) }
    let gaps = room.openings.reduce(0) { $0 + $1.width.value * $1.height.value * Wall.standardThickness }
    #expect(abs(volume(all, .wall) - (plan * 2.7 - gaps)) < 1e-6)
    #expect(all.filter { $0.kind == .door }.count == 1 && all.filter { $0.kind == .window }.count == 1 && all.filter { $0.kind == .beam }.count == 2)
    #expect(abs(volume(all, .floor) - (room.area!.value + 0.8 * Wall.standardThickness) * 0.05) < 1e-6)
    // Cortado, nada passa da altura pedida, e as vigas somem.
    let low = solids([room], cut: 1.2)
    #expect(low.allSatisfy { $0.base + $0.height < 1.2 + 1e-9 } && !low.contains { $0.kind == .beam })
}

@Test func sharedWallIsOpenOnBothSides() throws {
    // Só a sala viu a porta: a metade da parede que é do quarto também abre.
    let rooms = sampleBuilding().floors[0].placedRooms, door = try #require(rooms[0].openings.first { $0.kind == .door })
    var blind = rooms
    blind[1].openings.removeAll { $0.kind == .door }
    let w = try #require(rooms[0].walls.first { $0.id == door.wallID }), out = -rooms[0].inward(w), p = w.start + w.direction * door.center
    func filled(_ s: [Solid]) -> Bool {
        s.contains { s in s.kind == .wall && s.base < 1 && s.base + s.height > 1 && [0.03, 0.12].contains { contains(s.outline, p + out * $0) } }
    }
    #expect(!filled(solids(rooms)) && !filled(solids(blind)))
    blind[0].openings.removeAll { $0.kind == .door }
    #expect(filled(solids(blind)))
}

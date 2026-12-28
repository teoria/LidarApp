import CoreGraphics
import Foundation
import simd

/// Planta em DXF R12 (AC1009), em metros, com camadas. O R12 é o que mais programas abrem.
/// Ele não tem variável de unidade, então a unidade vai num texto dentro do desenho.
public enum DXF {
    fileprivate static let layers: [(name: String, color: Int, dashed: Bool)] = [
        ("PAREDES", 7, false), ("PAREDES-DEDUZIDAS", 30, true), ("PAREDES-EXTERNA", 9, false), ("PORTAS", 3, false), ("JANELAS", 5, false), ("VAOS", 8, true), ("VIGAS", 40, true), ("ESCADAS", 4, false),
        ("COTAS", 1, false), ("COTAS-DEDUZIDAS", 30, false), ("TEXTOS", 7, false), ("ELETRICA", 6, false),
    ]

    public static func render(project: Project, room: Room) throws -> Data { try render(project, [project.measuringWalls(of: room)], note: "") }

    /// Planta única do andar.
    public static func render(project: Project, floor: Floor) throws -> Data {
        guard !floor.placedRooms.isEmpty else { throw FloorPlanError.notPlaced }
        return try render(project, floor.placedRooms, note: "\(floor.name). ")
    }

    private static func render(_ project: Project, _ rooms: [Room], note: String) throws -> Data {
        guard rooms.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
        guard rooms.allSatisfy(\.pointsAreConfirmed) else { throw FloorPlanError.pendingPoints }
        guard rooms.allSatisfy(\.beamsAreConfirmed) else { throw FloorPlanError.pendingBeams }
        guard let first = rooms.lazy.flatMap(\.walls).first else { throw FloorPlanError.nothingToDraw }
        var cad = Drawing(low: first.start, high: first.start)
        let bodies = wallBodies(rooms)
        for (a, b) in outerEdges(wallMass(rooms, bodies), rooms.flatMap(\.walls)) { cad.line(a, b, "PAREDES-EXTERNA") }
        for (room, bodies) in zip(rooms, bodies) {
            for (wall, solid) in zip(room.walls, bodies) where wall.length.value > 1e-6 {
                let d = wall.direction, n = SIMD2(-d.y, d.x)
                let layer = wall.lengthOrigin == .deduced ? "PAREDES-DEDUZIDAS" : "PAREDES"
                var from = 0.0
                for (o, a, b) in room.holes(in: wall) {
                    cad.line(wall.start + d * min(from, a), wall.start + d * a, layer)
                    let own = o.layer
                    for out in [0, solid.through(a, b)] { cad.line(wall.start + d * a + solid.outward * out, wall.start + d * b + solid.outward * out, own) }
                    if let leaf = room.leaf(o, through: solid.through(a, b)) {
                        cad.line(leaf.hinge, leaf.tip, own)
                        let t = leaf.tip - leaf.hinge, j = leaf.jamb - leaf.hinge, angles = [t, j].map { atan2($0.y, $0.x) * 180 / .pi }
                        // O arco do DXF é sempre anti-horário.
                        let (from, to) = t.x * j.y - t.y * j.x > 0 ? (angles[0], angles[1]) : (angles[1], angles[0])
                        cad.arc(leaf.hinge, simd_length(t), from, to, own)
                    }
                    let sill = o.kind == .window ? " / \(metres(o.sill))" : ""
                    cad.text("\(metres(o.width)) x \(metres(o.height))\(sill)", wall.start + d * (a + b) / 2 + n * 0.12, own, size: 0.07, angle: reading(d))
                    from = max(from, b)
                }
                cad.line(wall.start + d * from, wall.end, layer)
                // Cota fora do cômodo, ou só o número por dentro quando há vizinhos.
                let dimension = wall.lengthOrigin == .deduced ? "COTAS-DEDUZIDAS" : "COTAS", clear = solid.pieces.map(\.depth).max()!, off = n * -(clear + 0.25)
                if rooms.count > 1 {
                    cad.text(metres(wall.length), (wall.start + wall.end) / 2 + n * 0.25, dimension, size: 0.08, angle: reading(d))
                    continue
                }
                cad.line(wall.start + off, wall.end + off, dimension)
                for end in [wall.start, wall.end] { cad.line(end + n * -(clear + 0.05), end + n * -(clear + 0.32), dimension) }
                let angle = reading(d), up = SIMD2(-sin(angle * .pi / 180), cos(angle * .pi / 180))
                cad.text(metres(wall.length), (wall.start + wall.end) / 2 + off + up * 0.03, dimension, angle: angle)
            }
            for beam in room.drawnBeams {
                let p = beam.footprint
                cad.line(p[0], p[1], "VIGAS")
                cad.line(p[2], p[3], "VIGAS")
                // Junto a uma parede, o texto passa para depois da medida do vão e da cota.
                let middle = (beam.start + beam.end) / 2, wall = room.walls.map { distance(middle, $0.start, $0.end) }.min() ?? .infinity
                var side = SIMD2(-beam.direction.y, beam.direction.x)
                if simd_dot(room.labelSpot() - middle, side) < 0 { side = -side }
                cad.text(beam.label, wall < beam.width.value / 2 + 0.2 ? middle + side * (0.45 - wall) : middle - SIMD2(0, 0.03), "VIGAS", size: 0.07, angle: reading(beam.direction))
            }
            for stair in room.stairs ?? [] {
                for s in stair.steps { for i in s.indices { cad.line(s[i], s[(i + 1) % s.count], "ESCADAS") } }
                let path = stair.path, d = simd_normalize(path[path.count - 1] - path[path.count - 2]), n = SIMD2(-d.y, d.x), tip = path[path.count - 1]
                for (a, b) in zip(path, path.dropFirst()) + [(tip, tip - d * 0.12 + n * 0.06), (tip, tip - d * 0.12 - n * 0.06)] { cad.line(a, b, "ESCADAS") }
                cad.text("SOBE \(stair.label)", path[0] - stair.direction * 0.15, "ESCADAS", size: 0.07, angle: reading(SIMD2(-stair.direction.y, stair.direction.x)))
            }
            for mark in room.electricalPoints where mark.status != .rejected {
                guard let p = mark.position(in: room) else { continue }
                cad.circle(p, "ELETRICA")
                cad.text("\(mark.kind.name) h \(metres(mark.height))", p + SIMD2(0, 0.08), "ELETRICA", size: 0.07)
            }
            let middle = room.labelSpot(points: true)
            cad.text(room.name, middle, "TEXTOS", size: 0.18)
            if let area = room.area { cad.text("A = \(metres(area)) m2", middle - SIMD2(0, 0.22), "TEXTOS") }
            cad.text("PD = \(metres(room.ceilingHeight)) m", middle - SIMD2(0, 0.38), "TEXTOS")
        }
        let notes = ["\(project.name). Unidade: metro. * = deduzido, conferir em campo.",
                     "Erro esperado de 1 a 2 cm em cada cômodo. \(note)Cotas da face interna. \(thicknessNote(bodies))",
                     "Não representa fiação, tubulação nem estrutura embutida."]
        let foot = cad.low.y
        for (i, note) in notes.enumerated() { cad.text(note, SIMD2((cad.low.x + cad.high.x) / 2, foot - 0.4 - Double(i) * 0.18), "TEXTOS") }

        return try cad.file()
    }

    /// Elevações das paredes do contorno, lado a lado e vistas de dentro do cômodo, em metros e com o piso em y = 0.
    /// Só linhas: a foto não vai, porque o R12 não leva imagem dentro do arquivo.
    public static func renderElevations(project: Project, room: Room) throws -> Data {
        guard room.reviewedAt != nil else { throw FloorPlanError.notReviewed }
        guard room.pointsAreConfirmed else { throw FloorPlanError.pendingPoints }
        guard room.beamsAreConfirmed else { throw FloorPlanError.pendingBeams }
        let height = room.ceilingHeight, walls = room.outline.filter { $0.length.value > 0.05 }
        guard !walls.isEmpty, height.value > 0 else { throw FloorPlanError.nothingToDraw }
        func ink(_ o: Origin) -> String { o == .deduced ? "COTAS-DEDUZIDAS" : "COTAS" }
        var cad = Drawing(low: .zero, high: .zero), offset = 0.0
        for wall in walls {
            let length = wall.length.value, left = offset
            offset += length + 1.2
            // De dentro, o fim da parede fica à esquerda.
            func at(_ along: Double, _ y: Double) -> SIMD2<Double> { SIMD2(left + length - along, y) }
            func box(_ from: Double, _ to: Double, _ low: Double, _ high: Double, _ layer: String) {
                let p = [at(from, low), at(to, low), at(to, high), at(from, high)]
                for i in p.indices { cad.line(p[i], p[(i + 1) % 4], layer) }
            }
            func dimension(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ m: Measure) {
                let d = simd_normalize(b - a), n = SIMD2(-d.y, d.x)
                cad.line(a, b, ink(m.origin))
                for e in [a, b] { cad.line(e - (d + n) * 0.03, e + (d + n) * 0.03, ink(m.origin)) }
                cad.text(metres(m), (a + b) / 2 + n * 0.03, ink(m.origin), size: 0.08, angle: reading(d))
            }
            let span = room.span(of: wall), short = wall.gap?.answer == .short
            box(0, length, span.bottom, span.bottom + span.height.value, wall.lengthOrigin == .deduced ? "PAREDES-DEDUZIDAS" : "PAREDES")
            if let gap = wall.gap, !short {
                for (missing, y) in [(gap.below, gap.below), (gap.above, height.value - gap.above)] where missing > 0 {
                    cad.line(at(0, y), at(length, y), "PAREDES-DEDUZIDAS")
                    cad.text("completada \(metres(missing))*", at(0.6, y + 0.03), "PAREDES-DEDUZIDAS", size: 0.06)
                }
            }
            var stops = [0, length]
            for (o, a, b) in room.holes(in: wall) where b > a {
                let own = o.layer, top = min(height.value, o.sill.value + o.height.value)
                box(a, b, o.sill.value, top, own)
                stops += [a, b]
                cad.text("\(metres(o.width)) x \(metres(o.height))\(o.kind == .window ? " / \(metres(o.sill))" : "")", at((a + b) / 2, (o.sill.value + top) / 2), own, size: 0.07)
            }
            if let m = room.mouldingHeight, m > 0, m < height.value {
                cad.line(at(0, height.value - m), at(length, height.value - m), "TEXTOS")
                cad.text("moldura \(metres(m))", at(length - 0.4, height.value - m - 0.09), "TEXTOS", size: 0.06)
            }
            for beam in room.drawnBeams {
                guard let e = beam.extent(from: wall.start, along: wall.direction, within: 0.1), min(e.to, length) - max(e.from, 0) > 0.02 else { continue }
                let low = max(0, height.value - beam.drop.value)
                box(max(e.from, 0), min(e.to, length), low, height.value, "VIGAS")
                cad.text(beam.label, at((max(e.from, 0) + min(e.to, length)) / 2, low - 0.1), "VIGAS", size: 0.06)
            }
            for p in room.electricalPoints where p.status == .confirmed && p.wallID == wall.id {
                cad.circle(at(p.along, p.height.value), "ELETRICA")
                cad.text("\(p.kind.name) h \(metres(p.height))", at(p.along, p.height.value + 0.08), "ELETRICA", size: 0.06)
            }
            // Só o trecho de fora a fora é medido; a posição do vão vem do RoomPlan.
            let cuts = stops.sorted().reduce(into: [Double]()) { if $1 - ($0.last ?? -1) > 0.01 { $0.append($1) } }
            if cuts.count > 2 { for (a, b) in zip(cuts, cuts.dropFirst()) { dimension(at(b, -0.2), at(a, -0.2), Measure(b - a, .deduced)) } }
            dimension(at(length, -0.45), at(0, -0.45), wall.length)
            dimension(at(length, 0) - SIMD2(0.25, 0), at(length, height.value) - SIMD2(0.25, 0), height)
            cad.text("ELEVAÇÃO \(wallTag(room.walls.firstIndex { $0.id == wall.id }!))", at(length / 2, height.value + 0.15), "TEXTOS", size: 0.15)
        }
        for (i, note) in ["\(project.name). \(room.name). Vista de dentro do cômodo. Unidade: metro. * = deduzido, conferir em campo.",
                          "Não representa fiação, tubulação nem estrutura embutida. Não use para decidir onde furar, cortar ou demolir."].enumerated() {
            cad.text(note, SIMD2((offset - 1.2) / 2, -0.9 - Double(i) * 0.18), "TEXTOS")
        }
        return try cad.file()
    }

    /// Lados do corpo das paredes que não são face interna: a face externa e as laterais dos vãos.
    private static func outerEdges(_ mass: CGPath, _ walls: [Wall]) -> [(SIMD2<Double>, SIMD2<Double>)] {
        var out: [(SIMD2<Double>, SIMD2<Double>)] = [], first = SIMD2<Double>.zero, last = first
        func edge(_ p: SIMD2<Double>) {
            let middle = (last + p) / 2
            let inner = walls.contains { w in
                let v = middle - w.start, s = simd_dot(v, w.direction)
                return w.length.value > 0.01 && s > 0 && s < w.length.value && simd_distance(v, w.direction * s) < 0.002
            }
            if !inner, simd_distance(last, p) > 0.001 { out.append((last, p)) }
            last = p
        }
        mass.applyWithBlock { e in
            func point() -> SIMD2<Double> { SIMD2(e.pointee.points[0].x, e.pointee.points[0].y) / 1000 }
            switch e.pointee.type {
            case .moveToPoint: first = point(); last = first
            case .addLineToPoint: edge(point())
            case .closeSubpath: edge(first)
            default: break  // paredes só têm lados retos
            }
        }
        return out
    }

    /// Ângulo em graus, sempre legível da esquerda para a direita ou de baixo para cima.
    private static func reading(_ d: SIMD2<Double>) -> Double {
        var a = atan2(d.y, d.x) * 180 / .pi
        if a > 90.5 { a -= 180 } else if a <= -89.5 { a += 180 }
        return a
    }
}

private extension Opening {
    var layer: String { switch kind { case .door: "PORTAS"; case .window: "JANELAS"; case .opening: "VAOS" } }
}

/// Desenho em construção: entidades, limites e o arquivo final.
private struct Drawing {
    var low, high: SIMD2<Double>
    private var body = ""
    init(low: SIMD2<Double>, high: SIMD2<Double>) { (self.low, self.high) = (low, high) }

    func pair(_ code: Int, _ value: String) -> String { "\(code)\r\n\(value)\r\n" }
    func number(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }
    func point(_ p: SIMD2<Double>, _ i: Int = 0) -> String {
        pair(10 + i, number(p.x)) + pair(20 + i, number(p.y)) + pair(30 + i, "0.0")
    }
    mutating func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ layer: String) {
        guard simd_distance(a, b) > 1e-6 else { return }
        (low, high) = (simd_min(low, simd_min(a, b)), simd_max(high, simd_max(a, b)))
        body += pair(0, "LINE") + pair(8, layer) + point(a) + point(b, 1)
    }
    mutating func text(_ s: String, _ p: SIMD2<Double>, _ layer: String, size: Double = 0.10, angle: Double = 0) {
        // Quebra de linha num nome partiria o arquivo no meio de um grupo.
        let clean = String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.prefix(250))
        body += pair(0, "TEXT") + pair(8, layer) + point(p) + pair(40, number(size)) + pair(1, clean)
            + pair(50, number(angle)) + pair(72, "1") + point(p, 1)  // 72 = 1: centrado no segundo ponto
    }
    mutating func arc(_ centre: SIMD2<Double>, _ radius: Double, _ from: Double, _ to: Double, _ layer: String) {
        body += pair(0, "ARC") + pair(8, layer) + point(centre) + pair(40, number(radius)) + pair(50, number(from)) + pair(51, number(to))
    }
    mutating func circle(_ p: SIMD2<Double>, _ layer: String) { body += pair(0, "CIRCLE") + pair(8, layer) + point(p) + pair(40, "0.05") }

    func file() throws -> Data {
        var out = pair(0, "SECTION") + pair(2, "HEADER") + pair(9, "$ACADVER") + pair(1, "AC1009")
            + pair(9, "$DWGCODEPAGE") + pair(3, "ANSI_1252")
            + pair(9, "$EXTMIN") + point(low) + pair(9, "$EXTMAX") + point(high) + pair(0, "ENDSEC")
        out += pair(0, "SECTION") + pair(2, "TABLES")
            + pair(0, "TABLE") + pair(2, "LTYPE") + pair(70, "2")
            + pair(0, "LTYPE") + pair(2, "CONTINUOUS") + pair(70, "0") + pair(3, "") + pair(72, "65") + pair(73, "0") + pair(40, "0.0")
            + pair(0, "LTYPE") + pair(2, "DASHED") + pair(70, "0") + pair(3, "") + pair(72, "65") + pair(73, "2") + pair(40, "0.15")
            + pair(49, "0.1") + pair(49, "-0.05") + pair(0, "ENDTAB")
            + pair(0, "TABLE") + pair(2, "LAYER") + pair(70, "\(DXF.layers.count)")
        for l in DXF.layers {
            out += pair(0, "LAYER") + pair(2, l.name) + pair(70, "0") + pair(62, "\(l.color)") + pair(6, l.dashed ? "DASHED" : "CONTINUOUS")
        }
        out += pair(0, "ENDTAB") + pair(0, "ENDSEC") + pair(0, "SECTION") + pair(2, "ENTITIES") + body + pair(0, "ENDSEC") + pair(0, "EOF")
        guard let data = out.data(using: .windowsCP1252, allowLossyConversion: true) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        return data
    }
}

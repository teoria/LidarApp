import CoreGraphics
import Foundation
import simd

/// Planta em DXF R12 (AC1009), em metros, com camadas. O R12 é o que mais programas abrem.
/// Ele não tem variável de unidade, então a unidade vai num texto dentro do desenho.
public enum DXF {
    private static let layers: [(name: String, color: Int, dashed: Bool)] = [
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
        var low = first.start, high = first.start
        var body = ""
        func pair(_ code: Int, _ value: String) -> String { "\(code)\r\n\(value)\r\n" }
        func number(_ v: Double) -> String { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), v) }
        func point(_ p: SIMD2<Double>, _ i: Int = 0) -> String {
            pair(10 + i, number(p.x)) + pair(20 + i, number(p.y)) + pair(30 + i, "0.0")
        }
        func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ layer: String) {
            guard simd_distance(a, b) > 1e-6 else { return }
            (low, high) = (simd_min(low, simd_min(a, b)), simd_max(high, simd_max(a, b)))
            body += pair(0, "LINE") + pair(8, layer) + point(a) + point(b, 1)
        }
        func text(_ s: String, _ p: SIMD2<Double>, _ layer: String, size: Double = 0.10, angle: Double = 0) {
            // Quebra de linha num nome partiria o arquivo no meio de um grupo.
            let clean = String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.prefix(250))
            body += pair(0, "TEXT") + pair(8, layer) + point(p) + pair(40, number(size)) + pair(1, clean)
                + pair(50, number(angle)) + pair(72, "1") + point(p, 1)  // 72 = 1: centrado no segundo ponto
        }

        let bodies = wallBodies(rooms)
        for (a, b) in outerEdges(wallMass(rooms, bodies), rooms.flatMap(\.walls)) { line(a, b, "PAREDES-EXTERNA") }
        for (room, bodies) in zip(rooms, bodies) {
            for (wall, solid) in zip(room.walls, bodies) where wall.length.value > 1e-6 {
                let d = wall.direction, n = SIMD2(-d.y, d.x)
                let layer = wall.lengthOrigin == .deduced ? "PAREDES-DEDUZIDAS" : "PAREDES"
                var from = 0.0
                for (o, a, b) in room.holes(in: wall) {
                    line(wall.start + d * min(from, a), wall.start + d * a, layer)
                    let own = switch o.kind { case .door: "PORTAS"; case .window: "JANELAS"; case .opening: "VAOS" }
                    for out in [0, solid.through(a, b)] { line(wall.start + d * a + solid.outward * out, wall.start + d * b + solid.outward * out, own) }
                    if let leaf = room.leaf(o, through: solid.through(a, b)) {
                        line(leaf.hinge, leaf.tip, own)
                        let t = leaf.tip - leaf.hinge, j = leaf.jamb - leaf.hinge, angles = [t, j].map { atan2($0.y, $0.x) * 180 / .pi }
                        // O arco do DXF é sempre anti-horário.
                        let (from, to) = t.x * j.y - t.y * j.x > 0 ? (angles[0], angles[1]) : (angles[1], angles[0])
                        body += pair(0, "ARC") + pair(8, own) + point(leaf.hinge) + pair(40, number(simd_length(t))) + pair(50, number(from)) + pair(51, number(to))
                    }
                    let sill = o.kind == .window ? " / \(metres(o.sill))" : ""
                    text("\(metres(o.width)) x \(metres(o.height))\(sill)", wall.start + d * (a + b) / 2 + n * 0.12, own, size: 0.07, angle: reading(d))
                    from = max(from, b)
                }
                line(wall.start + d * from, wall.end, layer)
                // Cota fora do cômodo, ou só o número por dentro quando há vizinhos.
                let dimension = wall.lengthOrigin == .deduced ? "COTAS-DEDUZIDAS" : "COTAS", clear = solid.pieces.map(\.depth).max()!, off = n * -(clear + 0.25)
                if rooms.count > 1 {
                    text(metres(wall.length), (wall.start + wall.end) / 2 + n * 0.25, dimension, size: 0.08, angle: reading(d))
                    continue
                }
                line(wall.start + off, wall.end + off, dimension)
                for end in [wall.start, wall.end] { line(end + n * -(clear + 0.05), end + n * -(clear + 0.32), dimension) }
                let angle = reading(d), up = SIMD2(-sin(angle * .pi / 180), cos(angle * .pi / 180))
                text(metres(wall.length), (wall.start + wall.end) / 2 + off + up * 0.03, dimension, angle: angle)
            }
            for beam in room.drawnBeams {
                let p = beam.footprint
                line(p[0], p[1], "VIGAS")
                line(p[2], p[3], "VIGAS")
                // Junto a uma parede, o texto passa para depois da medida do vão e da cota.
                let middle = (beam.start + beam.end) / 2, wall = room.walls.map { distance(middle, $0.start, $0.end) }.min() ?? .infinity
                var side = SIMD2(-beam.direction.y, beam.direction.x)
                if simd_dot(room.labelSpot() - middle, side) < 0 { side = -side }
                text(beam.label, wall < beam.width.value / 2 + 0.2 ? middle + side * (0.45 - wall) : middle - SIMD2(0, 0.03), "VIGAS", size: 0.07, angle: reading(beam.direction))
            }
            for stair in room.stairs ?? [] {
                for s in stair.steps { for i in s.indices { line(s[i], s[(i + 1) % s.count], "ESCADAS") } }
                let path = stair.path, d = simd_normalize(path[path.count - 1] - path[path.count - 2]), n = SIMD2(-d.y, d.x), tip = path[path.count - 1]
                for (a, b) in zip(path, path.dropFirst()) + [(tip, tip - d * 0.12 + n * 0.06), (tip, tip - d * 0.12 - n * 0.06)] { line(a, b, "ESCADAS") }
                text("SOBE \(stair.label)", path[0] - stair.direction * 0.15, "ESCADAS", size: 0.07, angle: reading(SIMD2(-stair.direction.y, stair.direction.x)))
            }
            for mark in room.electricalPoints where mark.status != .rejected {
                guard let p = mark.position(in: room) else { continue }
                body += pair(0, "CIRCLE") + pair(8, "ELETRICA") + point(p) + pair(40, "0.05")
                text("\(mark.kind.name) h \(metres(mark.height))", p + SIMD2(0, 0.08), "ELETRICA", size: 0.07)
            }
            let middle = room.labelSpot(points: true)
            text(room.name, middle, "TEXTOS", size: 0.18)
            if let area = room.area { text("A = \(metres(area)) m2", middle - SIMD2(0, 0.22), "TEXTOS") }
            text("PD = \(metres(room.ceilingHeight)) m", middle - SIMD2(0, 0.38), "TEXTOS")
        }
        let notes = ["\(project.name). Unidade: metro. * = deduzido, conferir em campo.",
                     "Erro esperado de 1 a 2 cm em cada cômodo. \(note)Cotas da face interna. \(thicknessNote(bodies))",
                     "Não representa fiação, tubulação nem estrutura embutida."]
        for (i, note) in notes.enumerated() { text(note, SIMD2((low.x + high.x) / 2, low.y - 0.4 - Double(i) * 0.18), "TEXTOS") }

        var out = pair(0, "SECTION") + pair(2, "HEADER") + pair(9, "$ACADVER") + pair(1, "AC1009")
            + pair(9, "$DWGCODEPAGE") + pair(3, "ANSI_1252")
            + pair(9, "$EXTMIN") + point(low) + pair(9, "$EXTMAX") + point(high) + pair(0, "ENDSEC")
        out += pair(0, "SECTION") + pair(2, "TABLES")
            + pair(0, "TABLE") + pair(2, "LTYPE") + pair(70, "2")
            + pair(0, "LTYPE") + pair(2, "CONTINUOUS") + pair(70, "0") + pair(3, "") + pair(72, "65") + pair(73, "0") + pair(40, "0.0")
            + pair(0, "LTYPE") + pair(2, "DASHED") + pair(70, "0") + pair(3, "") + pair(72, "65") + pair(73, "2") + pair(40, "0.15")
            + pair(49, "0.1") + pair(49, "-0.05") + pair(0, "ENDTAB")
            + pair(0, "TABLE") + pair(2, "LAYER") + pair(70, "\(layers.count)")
        for l in layers {
            out += pair(0, "LAYER") + pair(2, l.name) + pair(70, "0") + pair(62, "\(l.color)") + pair(6, l.dashed ? "DASHED" : "CONTINUOUS")
        }
        out += pair(0, "ENDTAB") + pair(0, "ENDSEC") + pair(0, "SECTION") + pair(2, "ENTITIES") + body + pair(0, "ENDSEC") + pair(0, "EOF")
        guard let data = out.data(using: .windowsCP1252, allowLossyConversion: true) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
        return data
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

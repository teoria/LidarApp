import Foundation
import simd

/// Planta em DXF R12 (AC1009), em metros, com camadas. O R12 é o que mais programas abrem.
/// Ele não tem variável de unidade, então a unidade vai num texto dentro do desenho.
public enum DXF {
    private static let layers: [(name: String, color: Int, dashed: Bool)] = [
        ("PAREDES", 7, false), ("PAREDES-DEDUZIDAS", 30, true), ("PORTAS", 3, false), ("JANELAS", 5, false), ("VAOS", 8, true),
        ("COTAS", 1, false), ("COTAS-DEDUZIDAS", 30, false), ("TEXTOS", 7, false), ("ELETRICA", 6, false),
    ]

    public static func render(project: Project, room: Room) throws -> Data { try render(project, [room], note: "Face interna das paredes; espessura não medida.") }

    /// Planta única do andar.
    public static func render(project: Project, floor: Floor) throws -> Data {
        guard !floor.placedRooms.isEmpty else { throw FloorPlanError.notPlaced }
        return try render(project, floor.placedRooms, note: "\(floor.name). Face interna das paredes; o vazio entre cômodos é a parede.")
    }

    private static func render(_ project: Project, _ rooms: [Room], note: String) throws -> Data {
        guard rooms.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
        guard rooms.allSatisfy(\.pointsAreConfirmed) else { throw FloorPlanError.pendingPoints }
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

        for room in rooms {
            for wall in room.walls where wall.length.value > 1e-6 {
                let d = wall.direction, n = SIMD2(-d.y, d.x), length = wall.length.value
                let layer = wall.lengthOrigin == .deduced ? "PAREDES-DEDUZIDAS" : "PAREDES"
                var from = 0.0
                let holes = room.openings.filter { $0.wallID == wall.id }.map { o in
                    (o, max(0, min(length, o.center - o.width.value / 2)), max(0, min(length, o.center + o.width.value / 2)))
                }.sorted { $0.1 < $1.1 }
                for (o, a, b) in holes {
                    line(wall.start + d * min(from, a), wall.start + d * a, layer)
                    let own = switch o.kind { case .door: "PORTAS"; case .window: "JANELAS"; case .opening: "VAOS" }
                    line(wall.start + d * a, wall.start + d * b, own)
                    let sill = o.kind == .window ? " / \(metres(o.sill))" : ""
                    text("\(metres(o.width)) x \(metres(o.height))\(sill)", wall.start + d * (a + b) / 2 + n * 0.12, own, size: 0.07, angle: reading(d))
                    from = max(from, b)
                }
                line(wall.start + d * from, wall.end, layer)
                // Cota fora do cômodo, ou só o número por dentro quando há vizinhos.
                let dimension = wall.lengthOrigin == .deduced ? "COTAS-DEDUZIDAS" : "COTAS", off = n * -0.35
                if rooms.count > 1 {
                    text(metres(wall.length), (wall.start + wall.end) / 2 + n * 0.25, dimension, size: 0.08, angle: reading(d))
                    continue
                }
                line(wall.start + off, wall.end + off, dimension)
                for end in [wall.start, wall.end] { line(end + n * -0.10, end + n * -0.42, dimension) }
                text(metres(wall.length), (wall.start + wall.end) / 2 + n * -0.42, dimension, angle: reading(d))
            }
            for mark in room.electricalPoints where mark.status != .rejected {
                guard let p = mark.position(in: room) else { continue }
                body += pair(0, "CIRCLE") + pair(8, "ELETRICA") + point(p) + pair(40, "0.05")
                text("\(mark.kind.name) h \(metres(mark.height))", p + SIMD2(0, 0.08), "ELETRICA", size: 0.07)
            }
            let middle = room.isClosed ? interiorPoint(room.outline.map(\.start)) : room.walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(max(1, room.walls.count))
            text(room.name, middle, "TEXTOS", size: 0.18)
            if let area = room.area { text("A = \(metres(area)) m2", middle - SIMD2(0, 0.22), "TEXTOS") }
            text("PD = \(metres(room.ceilingHeight)) m", middle - SIMD2(0, 0.38), "TEXTOS")
        }
        let notes = ["\(project.name). Unidade: metro. * = deduzido, conferir em campo.",
                     "Erro esperado de 1 a 2 cm em cada cômodo. \(note)",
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

    /// Ângulo em graus, sempre legível da esquerda para a direita ou de baixo para cima.
    private static func reading(_ d: SIMD2<Double>) -> Double {
        var a = atan2(d.y, d.x) * 180 / .pi
        if a > 90.5 { a -= 180 } else if a <= -89.5 { a += 180 }
        return a
    }
}

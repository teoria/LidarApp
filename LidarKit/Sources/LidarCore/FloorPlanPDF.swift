import CoreGraphics
import CoreText
import Foundation
import simd

public enum FloorPlanError: LocalizedError {
    case notReviewed, nothingToDraw, pendingPoints, pendingBeams, notPlaced
    public var errorDescription: String? {
        switch self {
        case .notReviewed: "Revise o cômodo antes de emitir a planta."
        case .pendingPoints: "Há pontos elétricos a confirmar. Confirme ou descarte cada um na revisão."
        case .pendingBeams: "Há vigas a confirmar. Confirme ou descarte cada uma na revisão."
        case .notPlaced: "Posicione os cômodos na planta do andar antes de emitir."
        case .nothingToDraw: "Não há paredes para desenhar."
        }
    }
}

/// Número em metros com vírgula. Dado deduzido leva asterisco.
public func metres(_ m: Measure) -> String { metres(m.value) + (m.origin == .deduced ? "*" : "") }
public func metres(_ v: Double) -> String {
    String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v).replacingOccurrences(of: ".", with: ",")
}

/// Pranchas vetoriais em paisagem. Só CoreGraphics e CoreText, para rodar igual no aparelho e no Mac.
public struct FloorPlanPDF {
    public enum Sheet: Sendable {
        case dimensions, electrical, ceiling
        var title: String { switch self { case .dimensions: "PLANTA BAIXA"; case .electrical: "PONTOS ELÉTRICOS"; case .ceiling: "PLANTA DE FORRO" } }
    }
    static let scales = [20, 25, 50, 75, 100, 125, 200, 250, 500]
    static let mm = 72 / 25.4
    static let deducedColor = CGColor(srgbRed: 0.72, green: 0.33, blue: 0, alpha: 1)
    static let black = CGColor(gray: 0, alpha: 1), gray = CGColor(gray: 0.45, alpha: 1)

    /// Planta de um cômodo. `preview` marca a folha como prévia, dá letra às paredes e dispensa a revisão. Não serve para entrega.
    public static func render(project: Project, room: Room, sheet kind: Sheet = .dimensions, date: Date = Date(), preview: Bool = false) throws -> Data {
        try render(project, [project.measuringWalls(of: room)], floor: nil, kind, date, preview)
    }

    /// Planta única do andar, com os cômodos já posicionados.
    public static func render(project: Project, floor: Floor, sheet kind: Sheet = .dimensions, date: Date = Date(), preview: Bool = false) throws -> Data {
        guard !floor.placedRooms.isEmpty else { throw FloorPlanError.notPlaced }
        return try render(project, floor.placedRooms, floor: floor, kind, date, preview)
    }

    private static func render(_ project: Project, _ rooms: [Room], floor: Floor?, _ kind: Sheet, _ date: Date, _ preview: Bool) throws -> Data {
        if !preview {
            guard rooms.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
            guard kind == .dimensions || rooms.allSatisfy(\.pointsAreConfirmed) else { throw FloorPlanError.pendingPoints }
            // A planta de pontos não mostra vigas.
            guard kind == .electrical || rooms.allSatisfy(\.beamsAreConfirmed) else { throw FloorPlanError.pendingBeams }
        }
        let walls = rooms.flatMap(\.walls)
        guard let longest = walls.max(by: { $0.length.value < $1.length.value }), longest.length.value > 0 else {
            throw FloorPlanError.nothingToDraw
        }
        // No andar de cima aparece a escada que chega nele.
        let below = floor.flatMap { f in project.floors.firstIndex { $0.id == f.id } }.map { $0 > 0 ? project.floors[$0 - 1].placedRooms : [] } ?? []
        let climbing = kind == .dimensions ? rooms.flatMap { $0.stairs ?? [] } : [], arriving = kind == .dimensions ? below.flatMap { $0.stairs ?? [] } : []
        let style = project.sheet ?? SheetStyle(), subject = floor?.name ?? rooms[0].name
        let (data, c) = try document("\(kind.title.capitalized(with: Locale(identifier: "pt_BR"))): \(subject)", style.page)
        c.beginPDFPage(nil)

        // A parede mais longa fica na horizontal.
        let d = longest.direction
        func turned(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x * d.x + p.y * d.y, -p.x * d.y + p.y * d.x) }
        let bodies = wallBodies(rooms), mass = wallMass(rooms, bodies)
        var ends = walls.flatMap { [turned($0.start), turned($0.end)] } + bodies.joined().flatMap(\.footprint).map(turned)
        // A folha de uma porta que abre para fora também tem de caber.
        if kind != .ceiling {
            for (room, own) in zip(rooms, bodies) { for (w, body) in zip(room.walls, own) { for hole in room.holes(in: w) {
                if let leaf = room.leaf(hole.opening, through: body.through(hole.from, hole.to)) { ends.append(turned(leaf.tip)) }
            } } }
        }
        ends += (climbing + arriving).flatMap(\.steps).joined().map(turned)
        let low = ends.reduce(ends[0], simd_min), high = ends.reduce(ends[0], simd_max)
        let (sheet, block, area) = frame(style, c)
        let scale = style.fitting(high - low, in: area.size), k = 1000 / Double(scale) * mm
        func at(_ p: SIMD2<Double>) -> CGPoint {
            let q = turned(p) - (low + high) / 2
            return CGPoint(x: area.midX + q.x * k, y: area.midY + q.y * k)
        }

        // Paredes com corpo. As faces internas vêm por cima, na cor da origem da medida.
        let o = at(.zero), east = at(SIMD2(1, 0)), north = at(SIMD2(0, 1))
        var toPage = CGAffineTransform(a: (east.x - o.x) / 1000, b: (east.y - o.y) / 1000, c: (north.x - o.x) / 1000, d: (north.y - o.y) / 1000, tx: o.x, ty: o.y)
        if let shape = mass.copy(using: &toPage) {
            c.addPath(shape)
            c.setFillColor(CGColor(gray: 0.88, alpha: 1))
            c.setStrokeColor(kind == .dimensions ? black : gray)
            c.setLineWidth(0.7)
            c.drawPath(using: .fillStroke)
        }

        for s in arriving { draw(s, up: false, at, c) }
        for s in climbing { draw(s, up: true, at, c) }

        // Numeração única na folha. Cada vão fica com o cômodo dele: identificadores podem se repetir entre cômodos.
        var tags: [(String, Opening)] = [], next = 0
        let numbered = tagged(rooms.flatMap(\.openings))
        for (room, bodies) in zip(rooms, bodies) {
            let own = Array(numbered[next..<next + room.openings.count])
            next += own.count
            tags += own
            for (wall, body) in zip(room.walls, bodies) { draw(wall, body, room, at, c, kind) }
            if kind != .electrical { for beam in room.drawnBeams { draw(beam, room, k, at, c) } }
            switch kind {
            case .dimensions:
                for (wall, body) in zip(room.walls, bodies) { if floor == nil { dimension(wall, body.pieces.map(\.depth).max()! * k, at, c) } else { along(wall, room, metres(wall.length), 6.5, color(wall.lengthOrigin), at, c) } }
                for (tag, o) in own { if let w = room.walls.first(where: { $0.id == o.wallID }) { label(tag, o, w, at, c) } }
            case .electrical:
                for point in room.electricalPoints where point.status != .rejected { draw(point, room, at, c, kind) }
            case .ceiling:
                for point in room.electricalPoints where point.status != .rejected && point.wallID == nil {
                    offsets(point, room, at, c)
                    draw(point, room, at, c, kind)
                }
            }
            if kind == .electrical, floor == nil { continue }
            if kind == .ceiling {
                // Encostado na parede: o meio do cômodo é das luzes.
                if let wall = room.walls.max(by: { $0.length.value < $1.length.value }) {
                    along(wall, room, "\(room.name)  PD \(metres(room.ceilingHeight))\(room.hasPlasterCeiling == true ? "  gesso" : "")", 7.5, black, at, c)
                }
                continue
            }
            let p = at(room.labelSpot(points: kind == .electrical, arriving: arriving))
            if room.isClosed || floor != nil { text(room.name, p.offset(0, 5), floor == nil ? 11 : 9, bold: true, align: 0.5, width: 60 * mm, c) }
            if kind != .electrical, let area = room.area {
                text("A = \(metres(area)) m²", p.offset(0, -7), 9, color: color(area.origin), align: 0.5, c)
                text("PD = \(metres(room.ceilingHeight)) m", p.offset(0, -18), 9, color: color(room.ceilingHeight.origin), align: 0.5, c)
            }
        }

        if preview {
            if floor == nil {
                for (i, w) in walls.enumerated() {
                    // Fora dos vãos, para não cair sobre a letra deles.
                    let holes = rooms[0].holes(in: w), s = [0.2, 0.8, 0.5, 0.08, 0.92].map { $0 * w.length.value }.first { s in holes.allSatisfy { s < $0.from - 6 / k || s > $0.to + 6 / k } } ?? w.length.value * 0.2
                    let p = at(w.start + w.direction * s), n = normal(at(w.start), at(w.end))
                    text(wallTag(i), p.offset(n.x * 9, n.y * 9 - 3), 9, bold: true, color: gray, align: 0.5, c)
                }
            }
            if !rooms.allSatisfy({ $0.reviewedAt != nil }) { previewStamp(sheet, c) }
        }
        titleBlock(block, project, rooms, floor, kind, tags, thicknessNote(bodies), scale, style, date, c)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    // MARK: Folha

    static func document(_ title: String, _ page: CGSize) throws -> (NSMutableData, CGContext) {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        let info = [kCGPDFContextTitle: title, kCGPDFContextCreator: "LidarApp"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data), let c = CGContext(consumer: consumer, mediaBox: &box, info) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return (data, c)
    }

    /// Moldura da folha e do carimbo, e a área livre para o desenho.
    static func frame(_ style: SheetStyle, margin: CGFloat = 18, _ c: CGContext) -> (sheet: CGRect, block: CGRect, area: CGRect) {
        let sheet = CGRect(x: 7 * mm, y: 7 * mm, width: style.page.width - 14 * mm, height: style.page.height - 14 * mm)
        let block = CGRect(x: sheet.maxX - 66 * mm, y: sheet.minY, width: 66 * mm, height: sheet.height)
        c.setStrokeColor(black)
        c.setLineWidth(1)
        c.stroke(sheet)
        c.stroke(block)
        return (sheet, block, CGRect(x: sheet.minX, y: sheet.minY, width: block.minX - sheet.minX, height: sheet.height).insetBy(dx: 18 * mm, dy: margin * mm))
    }

    static func previewStamp(_ sheet: CGRect, _ c: CGContext) {
        text("PRÉVIA, NÃO REVISADA", CGPoint(x: sheet.minX + 4 * mm, y: sheet.minY + 4 * mm), 10, bold: true, color: deducedColor, c)
    }

    /// Linhas de projeto e responsável, iguais em toda prancha.
    static func identity(_ project: Project, _ style: SheetStyle, _ date: Date) -> [String] {
        [(project.address, ""), (style.client, "Cliente: "), (style.author, "Responsável: "), (style.registry, "Registro: "), (style.number, "Prancha: "), (style.revision, "Revisão: ")]
            .filter { !$0.0.isEmpty }.map { $0.1 + $0.0 } + ["Data: \(day(date))"]
    }

    // MARK: Desenho

    private static func draw(_ wall: Wall, _ body: WallBody, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext, _ kind: Sheet) {
        let electrical = kind == .electrical
        // Na planta de pontos a cor diz se a parede foi verificada, e não a origem da medida.
        let stroke = electrical ? (wall.isElectricallyVerified ? gray : deducedColor) : color(wall.lengthOrigin)
        let thick: CGFloat = kind == .dimensions ? 1.4 : 1, solid: [CGFloat] = electrical && !wall.isElectricallyVerified ? [6, 3] : []
        let length = wall.length.value, d = wall.direction
        /// `out`: distância da face interna, para fora.
        func line(_ a: Double, _ b: Double, _ width: CGFloat, out: Double = 0, dash: [CGFloat] = []) {
            guard b > a else { return }
            c.setLineWidth(width)
            c.setLineDash(phase: 0, lengths: dash)
            c.strokeLineSegments(between: [at(wall.start + d * a + body.outward * out), at(wall.start + d * b + body.outward * out)])
            c.setLineDash(phase: 0, lengths: [])
        }
        c.setStrokeColor(stroke)
        var from = 0.0
        for (o, a, b) in room.holes(in: wall) {
            line(from, a, thick, dash: solid)
            c.setStrokeColor(kind == .dimensions ? black : gray)
            let far = body.through(a, b)
            switch o.kind {
            // Peitoril nas duas faces e o vidro no meio.
            case .window: for out in [0, far * 0.42, far * 0.58, far] { line(a, b, 0.5, out: out) }
            case .door, .opening: for out in [0, far] { line(a, b, 0.4, out: out, dash: [3, 2]) }
            }
            // A planta de forro mostra o teto, e a folha não chega lá.
            if kind != .ceiling, let leaf = room.leaf(o, through: far) {
                let h = at(leaf.hinge), t = at(leaf.tip), j = at(leaf.jamb), from = atan2(t.y - h.y, t.x - h.x), to = atan2(j.y - h.y, j.x - h.x)
                c.setLineWidth(1.2)
                c.strokeLineSegments(between: [h, t])
                c.setLineWidth(0.4)
                c.addArc(center: h, radius: hypot(t.x - h.x, t.y - h.y), startAngle: from, endAngle: to, clockwise: sin(to - from) < 0)
                c.strokePath()
            }
            c.setStrokeColor(stroke)
            from = max(from, b)
        }
        line(from, length, thick, dash: solid)
    }

    /// Duas linhas tracejadas, porque a viga está acima do plano da planta.
    private static func draw(_ beam: Beam, _ room: Room, _ k: Double, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let p = beam.footprint.map(at), pending = beam.status == .pending
        c.setStrokeColor(pending ? deducedColor : black)
        c.setLineWidth(0.7)
        c.setLineDash(phase: 0, lengths: [6, 3])
        c.strokeLineSegments(between: [p[0], p[1], p[2], p[3]])
        c.setLineDash(phase: 0, lengths: [])
        // No meio, ou fora dele quando outra viga cruza ali.
        let others = room.drawnBeams.filter { $0.id != beam.id }
        let spot = [0.5, 0.25, 0.75].map { beam.start + (beam.end - beam.start) * $0 }.first { s in others.allSatisfy { distance(s, $0.start, $0.end) > 0.6 } } ?? (beam.start + beam.end) / 2
        let q = at(spot), wide = beam.width.value * k, angle = reading(at(beam.start), at(beam.end)), clear = at(room.labelSpot())
        // Dentro das linhas quando cabe. Junto a uma parede ficam a cota e a letra do vão, e o texto passa para o lado do cômodo.
        let wall = room.walls.map { distance(spot, $0.start, $0.end) }.min() ?? .infinity, tight = wall < beam.width.value / 2 + 0.2
        let shift = max(wide / 2 + 3, tight ? 20 - wall * k : 0)
        let above = (clear.x - q.x) * -sin(angle) + (clear.y - q.y) * cos(angle) > 0
        c.saveGState()
        c.translateBy(x: q.x, y: q.y)
        c.rotate(by: angle)
        text(beam.label, CGPoint(x: 0, y: wide >= 10 && !tight ? -2.3 : above ? shift : -shift - 5), 6.5, color: pending ? deducedColor : color(beam.origin), align: 0.5, c)
        c.restoreGState()
    }

    /// Pisos e a seta de quem sobe ou, no andar de cima, de quem desce.
    private static func draw(_ stair: Stair, up: Bool, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        c.setStrokeColor(up ? black : gray)
        c.setLineWidth(0.5)
        for step in stair.steps {
            c.addLines(between: step.map(at))
            c.closePath()
        }
        c.strokePath()
        let path = (up ? stair.path : stair.path.reversed()).map(at), a = path[path.count - 2], b = path[path.count - 1], angle = atan2(b.y - a.y, b.x - a.x)
        c.setLineWidth(0.8)
        c.addLines(between: path)
        for side in [2.6, -2.6] { c.addLines(between: [b, CGPoint(x: b.x + 6 * cos(angle + side), y: b.y + 6 * sin(angle + side))]) }
        c.strokePath()
        plate(up ? "SOBE" : "DESCE", path[0].offset((path[1].x - path[0].x) * 0.25, (path[1].y - path[0].y) * 0.25 - 2.3), 6.5, up ? black : gray, c)
    }

    /// Cota do lado de fora. O contorno é anti-horário, então fora é a direita da parede.
    private static func dimension(_ wall: Wall, _ depth: CGFloat, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let a = at(wall.start), b = at(wall.end), n = normal(a, b), off = depth + 7 * mm
        let p = a.offset(-n.x * off, -n.y * off), q = b.offset(-n.x * off, -n.y * off)
        c.setStrokeColor(gray)
        c.setLineWidth(0.4)
        for (e, f) in [(a, p), (b, q)] {
            c.strokeLineSegments(between: [e.offset(-n.x * (depth + 4), -n.y * (depth + 4)), f.offset(-n.x * 4, -n.y * 4)])
        }
        c.strokeLineSegments(between: [p, q])
        c.setLineWidth(1)
        for e in [p, q] { c.strokeLineSegments(between: [e.offset(-2.5, -2.5), e.offset(2.5, 2.5)]) }

        c.saveGState()
        c.translateBy(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
        c.rotate(by: reading(a, b))
        text(metres(wall.length), CGPoint(x: 0, y: 2.5), 8.5, color: color(wall.lengthOrigin), align: 0.5, c)
        c.restoreGState()
    }

    /// Texto junto à parede, por dentro, no maior trecho sem vão. Numa planta de vários cômodos a cota de fora cairia no vizinho.
    private static func along(_ wall: Wall, _ room: Room, _ s: String, _ size: CGFloat, _ ink: CGColor, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let length = wall.length.value, holes = room.holes(in: wall).map { ($0.from, $0.to) }
        var best = (0.0, 0.0), from = 0.0
        for (a, b) in holes + [(length, length)] {
            if a - from > best.1 - best.0 { best = (from, a) }
            from = max(from, b)
        }
        let a = at(wall.start + wall.direction * best.0), b = at(wall.start + wall.direction * best.1), n = normal(at(wall.start), at(wall.end))
        guard hypot(b.x - a.x, b.y - a.y) > textWidth(s, size) + 4 else { return }
        c.saveGState()
        c.translateBy(x: (a.x + b.x) / 2 + n.x * 7, y: (a.y + b.y) / 2 + n.y * 7)
        c.rotate(by: reading(a, b))
        plate(s, CGPoint(x: 0, y: -2.3), size, ink, c)  // pode cair sobre a linha de uma viga
        c.restoreGState()
    }

    /// Ângulo de leitura: da esquerda para a direita, ou de baixo para cima.
    private static func reading(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let angle = atan2(b.y - a.y, b.x - a.x)
        return angle > .pi / 2 + 0.01 ? angle - .pi : angle <= -.pi / 2 + 0.01 ? angle + .pi : angle
    }

    /// Distância de um ponto do teto à parede mais próxima e à mais próxima em ângulo com ela.
    private static func offsets(_ point: ElectricalPoint, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        for f in feet(point, room) {
            tie(at(point.ceilingPosition), at(f.foot), metres(Measure(f.distance, point.height.origin == .manual ? .manual : .deduced)), deducedColor, c)
        }
    }

    private static func feet(_ point: ElectricalPoint, _ room: Room) -> [(foot: SIMD2<Double>, distance: Double)] {
        let p = point.ceilingPosition
        // Só paredes de frente para o ponto: a perpendicular cai dentro delas.
        let feet = room.walls.compactMap { w -> (foot: SIMD2<Double>, distance: Double, direction: SIMD2<Double>)? in
            let s = simd_dot(p - w.start, w.direction)
            guard w.length.value > 0.05, s >= 0, s <= w.length.value else { return nil }
            let foot = w.start + w.direction * s
            return (foot, simd_distance(foot, p), w.direction)
        }.sorted { $0.distance < $1.distance }
        guard let first = feet.first else { return [] }
        return [first, feet.first { abs(simd_dot($0.direction, first.direction)) < 0.5 }].compactMap { $0 }.filter { $0.distance > 0.05 }.map { ($0.foot, $0.distance) }
    }

    // MARK: Pontos elétricos

    private static func draw(_ point: ElectricalPoint, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext, _ kind: Sheet) {
        guard let position = point.position(in: room) else { return }
        let p = at(position), wall = room.walls.first { $0.id == point.wallID }
        // No teto o texto fica do lado oposto ao da cota.
        let n = wall.map { normal(at($0.start), at($0.end)) } ?? CGPoint(x: 0, y: kind == .ceiling && feet(point, room).contains { at($0.foot).y > p.y + 5 } ? -1 : 1)
        let ink = point.status == .confirmed ? black : deducedColor
        symbol(point.kind, height: point.height.value, wall == nil ? p : p.offset(n.x, n.y), n, ink, c)
        var note = "h \(metres(point.height))"
        if !point.circuit.isEmpty { note += " c\(point.circuit)" }
        if !point.voltage.isEmpty { note += " \(point.voltage)" }
        // O texto fica além do símbolo, para dentro do cômodo.
        let reach: CGFloat = wall == nil ? 15 : 24
        let spot = p.offset(n.x * reach, n.y * reach - 2.5)
        if wall == nil { plate(note, spot, 6.5, ink, c) } else { text(note, spot, 6.5, color: ink, align: 0.5 - n.x * 0.5, c) }
    }

    /// Símbolos usuais do mercado brasileiro, sempre com legenda. `n` aponta da parede para o cômodo.
    private static func symbol(_ kind: ElectricalPoint.Kind, height: Double, _ p: CGPoint, _ n: CGPoint, _ ink: CGColor, _ c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        c.setStrokeColor(ink)
        c.setFillColor(ink)
        c.setLineWidth(0.8)
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: atan2(n.y, n.x) - .pi / 2)  // agora +y entra no cômodo
        func triangle(_ x: CGFloat) {
            let path = CGMutablePath()
            path.addLines(between: [CGPoint(x: x - 5, y: 4), CGPoint(x: x + 5, y: 4), CGPoint(x: x, y: 13)])
            path.closeSubpath()
            // Baixa vazia, média meio cheia, alta cheia.
            c.saveGState()
            c.addPath(path)
            c.clip()
            if height >= 1.6 { c.fill(CGRect(x: x - 5, y: 4, width: 10, height: 9)) }
            else if height >= 0.8 { c.fill(CGRect(x: x - 5, y: 4, width: 5, height: 9)) }
            c.restoreGState()
            c.addPath(path)
            c.strokePath()
            c.strokeLineSegments(between: [CGPoint(x: x, y: 0), CGPoint(x: x, y: 4)])
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ letter: String = "", radius: CGFloat = 5) {
            c.strokeEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
            upright(letter, x, y)
        }
        func upright(_ s: String, _ x: CGFloat, _ y: CGFloat) {
            c.saveGState()
            c.translateBy(x: x, y: y)
            c.rotate(by: .pi / 2 - atan2(n.y, n.x))
            text(s, CGPoint(x: 0, y: -2.2), 6, color: ink, align: 0.5, c)
            c.restoreGState()
        }
        func box(_ letters: String) {
            c.stroke(CGRect(x: -6, y: 2, width: 12, height: 10))
            upright(letters, 0, 7)
        }
        switch kind {
        case .outlet: triangle(0)
        case .lightSwitch: circle(0, 7, "S")
        case .switchOutlet: triangle(-5.5); circle(5.5, 7, "S")
        case .ceilingLight: circle(0, 0, radius: 7); c.strokeLineSegments(between: [CGPoint(x: -7, y: 0), CGPoint(x: 7, y: 0)])
        case .sconce: circle(0, 9); c.strokeLineSegments(between: [.zero, CGPoint(x: 0, y: 4), CGPoint(x: -5, y: 9), CGPoint(x: 5, y: 9)])
        case .spot: circle(0, 0, radius: 4); c.fillEllipse(in: CGRect(x: -1.5, y: -1.5, width: 3, height: 3))
        case .ceilingFan: circle(0, 0, "V", radius: 7)
        case .panel: c.stroke(CGRect(x: -9, y: 1, width: 18, height: 7)); c.fill(CGRect(x: -9, y: 1, width: 9, height: 7))
        case .airConditioner: box("AC")
        case .blankPlate: box("PC")
        case .sensor: circle(0, 7, "SP")
        case .raceway: box("CN")
        }
    }

    private static func electricalLegend(_ r: CGRect, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ walls: [Wall],
                                         _ points: [ElectricalPoint], _ c: CGContext) {
        var y = top
        text("Legenda", CGPoint(x: x, y: y - 8), 8, bold: true, c)
        y -= 26
        func entry(_ kind: ElectricalPoint.Kind, _ height: Double, _ name: String, _ count: Int) {
            guard count > 0 else { return }
            symbol(kind, height: height, CGPoint(x: x + 12, y: kind.isOnCeiling ? y + 4 : y - 3), CGPoint(x: 0, y: 1), black, c)
            text("\(count)  \(name)", CGPoint(x: x + 28, y: y + 1), 8, width: width - 28, c)
            y -= 19
        }
        for kind in ElectricalPoint.Kind.allCases {
            let same = points.filter { $0.kind == kind }
            if kind == .outlet || kind == .switchOutlet {
                entry(kind, 0.3, "\(kind.name), baixa", same.filter { $0.height.value < 0.8 }.count)
                entry(kind, 1.1, "\(kind.name), média", same.filter { (0.8..<1.6).contains($0.height.value) }.count)
                entry(kind, 2, "\(kind.name), alta", same.filter { $0.height.value >= 1.6 }.count)
            } else { entry(kind, 1, kind.name, same.count) }
        }
        if points.isEmpty { text("Nenhum ponto marcado.", CGPoint(x: x, y: y), 8, c); y -= 14 }
        if points.contains(where: { $0.status == .pending }) {
            text("Em laranja: ponto a confirmar", CGPoint(x: x, y: y), 8, color: deducedColor, width: width, c)
            y -= 14
        }
        if walls.contains(where: { !$0.isElectricallyVerified }) {
            c.setStrokeColor(deducedColor)
            c.setLineWidth(1.2)
            c.setLineDash(phase: 0, lengths: [6, 3])
            c.strokeLineSegments(between: [CGPoint(x: x, y: y + 3), CGPoint(x: x + 24, y: y + 3)])
            c.setLineDash(phase: 0, lengths: [])
            text("Parede não verificada", CGPoint(x: x + 28, y: y), 8, color: deducedColor, width: width - 28, c)
        }
        paragraph("""
        Mostra só pontos visíveis. Não representa fiação embutida, eletrodutos, circuitos nem carga. Não use este desenho para decidir onde furar, cortar ou demolir.

        Parede não verificada pode ter pontos que o app não viu. Circuito e tensão só aparecem quando informados pelo usuário.

        Posições com erro esperado de alguns centímetros. A responsabilidade técnica é do profissional que assina.
        """, CGRect(x: x, y: r.minY + 3 * mm, width: width, height: 42 * mm), c)
    }

    private static func label(_ tag: String, _ o: Opening, _ w: Wall, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let p = at(w.start + w.direction * o.center), n = normal(at(w.start), at(w.end))
        plate(tag, p.offset(n.x * 10, n.y * 10 - 3), 8, bold: true, black, c)
    }

    private static func titleBlock(_ r: CGRect, _ project: Project, _ rooms: [Room], _ floor: Floor?, _ kind: Sheet, _ tags: [(String, Opening)], _ thickness: String,
                                   _ scale: Int, _ style: SheetStyle, _ date: Date, _ c: CGContext) {
        let x = r.minX + 4 * mm, width = r.width - 8 * mm
        var y = r.maxY - 7 * mm
        func row(_ s: String, _ size: CGFloat = 8, bold: Bool = false, color: CGColor = black, gap: CGFloat = 4) {
            text(s, CGPoint(x: x, y: y - size), size, bold: bold, color: color, width: width, c)
            y -= size + gap
        }
        row(kind.title, 13, bold: true, gap: 8)
        row(project.name, 10, bold: true)
        for line in identity(project, style, date) { row(line) }
        row(floor.map { "Andar: \($0.name)" } ?? "Cômodo: \(rooms[0].name)")
        row("Escala 1:\(scale) em \(style.paper.rawValue). \(kind == .electrical ? "Alturas" : "Cotas") em metros.")
        row("Norte não medido.", gap: 10)

        let points = rooms.flatMap(\.electricalPoints).filter { $0.status != .rejected }
        if kind == .electrical { return electricalLegend(r, x, y, width, rooms.flatMap(\.walls), points, c) }

        let notesTop = r.minY + 73 * mm
        /// Linhas que cabem antes das notas; o resto vira "e mais".
        func list(_ title: String, _ items: [(String, CGColor)]) {
            guard !items.isEmpty else { return }
            row(title, bold: true)
            let room = max(0, Int((y - notesTop - 14) / 12)), shown = items.count <= room ? items.count : max(0, room - 1)
            for (s, ink) in items.prefix(shown) { row(s, color: ink) }
            if shown < items.count { row("e mais \(items.count - shown), ver no app") }
        }
        if floor != nil {
            let closed = rooms.compactMap(\.area)
            if !closed.isEmpty { row("Área útil: \(metres(closed.reduce(0) { $0 + $1.value })) m²", bold: true) }
            if closed.count < rooms.count { row("\(rooms.count - closed.count) cômodo(s) aberto(s), fora da soma", color: deducedColor) }
            y -= 6
            list("Cômodos (área / pé-direito)", rooms.map { room in
                ("\(room.name)  \(room.area.map { "\(metres($0)) m²" } ?? "aberto") / \(metres(room.ceilingHeight)) m", color(room.area?.origin ?? .deduced))
            })
            y -= 6
        } else {
            let room = rooms[0]
            if let area = room.area, let perimeter = room.perimeter {
                row("Área: \(metres(area)) m²", color: color(area.origin))
                row("Perímetro: \(metres(perimeter)) m", color: color(perimeter.origin))
            } else {
                row("CÔMODO ABERTO: área não calculada", bold: true, color: deducedColor)
            }
            let plaster = room.hasPlasterCeiling == true
            row("Pé-direito\(plaster ? " até o gesso" : ""): \(metres(room.ceilingHeight)) m", color: color(room.ceilingHeight.origin))
            if plaster { row(room.slabHeight.map { "Altura até a laje: \(metres($0)) m" } ?? "Altura até a laje não informada.") }
            if let m = room.mouldingHeight, m > 0 { row("Moldura do teto: \(metres(m)) m de altura") }
            y -= 6
        }
        if kind == .ceiling {
            let onCeiling = points.filter { $0.wallID == nil }
            list("Pontos no teto", ElectricalPoint.Kind.allCases.compactMap { k in
                let n = onCeiling.filter { $0.kind == k }.count
                return n > 0 ? ("\(n)  \(k.name)", black) : nil
            })
            if onCeiling.isEmpty { row("Nenhum ponto marcado no teto.") }
        } else {
            for s in rooms.flatMap({ $0.stairs ?? [] }) { row("\(s.label), largura \(metres(s.width)) m", 7) }
            list("Vãos (largura x altura / peitoril)", tags.map { tag, o in
                ("\(tag)  \(metres(o.width)) x \(metres(o.height))" + (o.kind == .window ? " / \(metres(o.sill))" : ""), color(o.width.origin))
            })
        }

        y = notesTop
        row("Origem das medidas", bold: true)
        row("4,20   medido pelo LiDAR ou digitado")
        row("4,20*  deduzido, conferir em campo", color: deducedColor, gap: 8)
        let notes = """
        Erro esperado de 1 a 2 cm\(floor == nil ? "" : " dentro de cada cômodo; entre cômodos pode ser maior"). Confira com trena as medidas críticas, como marcenaria e esquadrias.

        \(rooms.contains { !$0.drawnBeams.isEmpty } ? "Tracejado: viga, largura x altura abaixo do teto. " : "")\(kind == .ceiling ? "O teto é representado plano fora das vigas indicadas. O que há acima do forro não foi medido." : "As cotas são da face interna das paredes. \(thickness) \(swingNote(rooms))")

        Este desenho não representa fiação, tubulação nem estrutura embutida. A responsabilidade técnica é do profissional que assina.
        """
        paragraph(notes, CGRect(x: x, y: r.minY + 3 * mm, width: width, height: y - r.minY - 3 * mm), c)
    }

    static func paragraph(_ notes: String, _ box: CGRect, _ c: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 7, nil)
        let string = NSAttributedString(string: notes, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): gray,
        ])
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string), CFRange(), CGPath(rect: box, transform: nil), nil), c)
    }

    // MARK: Auxiliares

    static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.dateFormat = "dd/MM/yyyy"
        return format.string(from: date)
    }

    static func textWidth(_ s: String, _ size: CGFloat) -> CGFloat {
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    /// P1, P2 para portas, J1 para janelas, V1 para vãos.
    public static func tagged(_ openings: [Opening]) -> [(String, Opening)] {
        var count: [Opening.Kind: Int] = [:]
        return openings.map { o in
            count[o.kind, default: 0] += 1
            let letter = switch o.kind { case .door: "P"; case .window: "J"; case .opening: "V" }
            return ("\(letter)\(count[o.kind]!)", o)
        }
    }

    static func color(_ origin: Origin) -> CGColor { origin == .deduced ? deducedColor : black }

    /// Normal à esquerda de a→b: para dentro do cômodo.
    static func normal(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let l = max(hypot(b.x - a.x, b.y - a.y), .leastNonzeroMagnitude)
        return CGPoint(x: -(b.y - a.y) / l, y: (b.x - a.x) / l)
    }

    static func text(_ s: String, _ p: CGPoint, _ size: CGFloat, bold: Bool = false, color: CGColor = black,
                             align: CGFloat = 0, width: CGFloat = .infinity, _ c: CGContext) {
        let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font as Any,
                          NSAttributedString.Key(kCTForegroundColorAttributeName as String): color as Any]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes))
        if CTLineGetTypographicBounds(line, nil, nil, nil) > width {
            let dots = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            line = CTLineCreateTruncatedLine(line, width, .end, dots) ?? line
        }
        c.textPosition = CGPoint(x: p.x - align * CTLineGetTypographicBounds(line, nil, nil, nil), y: p.y)
        CTLineDraw(line, c)
    }
}

extension CGPoint {
    func offset(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}

func distance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let t = min(max(simd_dot(p - a, b - a) / max(simd_length_squared(b - a), 1e-12), 0), 1)
    return simd_distance(p, a + (b - a) * t)
}

/// Ponto interno mais afastado das paredes, e das linhas a evitar, numa grade. O centroide cai fora num cômodo em L.
func interiorPoint(_ polygon: [SIMD2<Double>], avoiding lines: [(SIMD2<Double>, SIMD2<Double>)] = []) -> SIMD2<Double> {
    guard let first = polygon.first else { return .zero }
    let low = polygon.reduce(first, simd_min), high = polygon.reduce(first, simd_max)
    var best = first, bestDistance = -1.0
    for i in 1..<40 {
        for j in 1..<40 {
            let p = low + (high - low) * SIMD2(Double(i), Double(j)) / 40
            let free = (lines + polygon.indices.map { (polygon[$0], polygon[($0 + 1) % polygon.count]) }).reduce(Double.infinity) { min($0, distance(p, $1.0, $1.1)) }
            if free > bestDistance, contains(polygon, p) { (best, bestDistance) = (p, free) }
        }
    }
    return best
}

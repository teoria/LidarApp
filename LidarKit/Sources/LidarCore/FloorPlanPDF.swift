import CoreGraphics
import CoreText
import Foundation
import simd

public enum FloorPlanError: LocalizedError {
    case notReviewed, nothingToDraw
    public var errorDescription: String? {
        switch self {
        case .notReviewed: "Revise o cômodo antes de emitir a planta."
        case .nothingToDraw: "Não há paredes para desenhar."
        }
    }
}

/// Número em metros com vírgula. Dado deduzido leva asterisco.
public func metres(_ m: Measure) -> String { metres(m.value) + (m.origin == .deduced ? "*" : "") }
public func metres(_ v: Double) -> String {
    String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v).replacingOccurrences(of: ".", with: ",")
}

/// Planta baixa cotada em A4 paisagem, vetorial. Só CoreGraphics e CoreText, para rodar igual no aparelho e no Mac.
public struct FloorPlanPDF {
    public enum Sheet: Sendable { case dimensions, electrical }
    static let scales = [20, 25, 50, 75, 100, 125, 200, 250, 500]
    static let mm = 72 / 25.4
    static let page = CGSize(width: 297 * mm, height: 210 * mm)
    static let deducedColor = CGColor(srgbRed: 0.72, green: 0.33, blue: 0, alpha: 1)
    static let black = CGColor(gray: 0, alpha: 1), gray = CGColor(gray: 0.45, alpha: 1)

    /// `preview` marca a folha como prévia, dá letra às paredes e dispensa a revisão. Não serve para entrega.
    public static func render(project: Project, room: Room, sheet kind: Sheet = .dimensions, date: Date = Date(), preview: Bool = false) throws -> Data {
        let points = room.electricalPoints.filter { $0.status != .rejected }
        guard preview || (room.reviewedAt != nil && (kind == .dimensions || points.allSatisfy { $0.status == .confirmed })) else { throw FloorPlanError.notReviewed }
        guard let longest = room.walls.max(by: { $0.length.value < $1.length.value }), longest.length.value > 0 else {
            throw FloorPlanError.nothingToDraw
        }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        let info = [kCGPDFContextTitle: "\(kind == .dimensions ? "Planta baixa" : "Pontos elétricos"): \(room.name)", kCGPDFContextCreator: "LidarApp"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data), let c = CGContext(consumer: consumer, mediaBox: &box, info) else {
            throw CocoaError(.fileWriteUnknown)
        }
        c.beginPDFPage(nil)

        // A parede mais longa fica na horizontal.
        let d = longest.direction
        func turned(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x * d.x + p.y * d.y, -p.x * d.y + p.y * d.x) }
        let ends = room.walls.flatMap { [turned($0.start), turned($0.end)] }
        let low = ends.reduce(ends[0], simd_min), high = ends.reduce(ends[0], simd_max)
        let size = high - low

        let sheet = CGRect(x: 7 * mm, y: 7 * mm, width: page.width - 14 * mm, height: page.height - 14 * mm)
        let block = CGRect(x: sheet.maxX - 66 * mm, y: sheet.minY, width: 66 * mm, height: sheet.height)
        let area = CGRect(x: sheet.minX, y: sheet.minY, width: block.minX - sheet.minX, height: sheet.height).insetBy(dx: 18 * mm, dy: 18 * mm)
        let scale = scales.first { s in
            size.x * 1000 / Double(s) * mm <= area.width && size.y * 1000 / Double(s) * mm <= area.height
        } ?? scales.last!
        let k = 1000 / Double(scale) * mm
        func at(_ p: SIMD2<Double>) -> CGPoint {
            let q = turned(p) - (low + high) / 2
            return CGPoint(x: area.midX + q.x * k, y: area.midY + q.y * k)
        }

        c.setStrokeColor(black)
        c.setLineWidth(1)
        c.stroke(sheet)
        c.stroke(block)

        for wall in room.walls { draw(wall, room, at, c, electrical: kind == .electrical) }
        if kind == .dimensions { for wall in room.walls { dimension(wall, at, c) } }
        let tags = tagged(room.openings)
        if kind == .dimensions { for (tag, o) in tags { if let w = room.walls.first(where: { $0.id == o.wallID }) { label(tag, o, w, at, c) } } }
        else { for point in points { draw(point, room, at, c) } }

        if preview {
            for (i, w) in room.walls.enumerated() {
                let p = at(w.start + w.direction * w.length.value * 0.2), n = normal(at(w.start), at(w.end))
                text(wallTag(i), p.offset(n.x * 9, n.y * 9 - 3), 9, bold: true, color: gray, align: 0.5, c)
            }
            text("PRÉVIA, NÃO REVISADA", CGPoint(x: sheet.minX + 4 * mm, y: sheet.minY + 4 * mm), 10, bold: true, color: deducedColor, c)
        }
        if kind == .dimensions, let area = room.area {
            let p = at(interiorPoint(room.outline.map(\.start)))
            text(room.name, p.offset(0, 5), 11, bold: true, align: 0.5, width: 60 * mm, c)
            text("A = \(metres(area)) m²", p.offset(0, -7), 9, color: color(area.origin), align: 0.5, c)
            text("PD = \(metres(room.ceilingHeight)) m", p.offset(0, -18), 9, color: color(room.ceilingHeight.origin), align: 0.5, c)
        }
        titleBlock(block, project, room, kind, tags, points, scale, date, c)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    // MARK: Desenho

    private static func draw(_ wall: Wall, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext,
                             electrical: Bool) {
        // Na planta de pontos a cor diz se a parede foi verificada, e não a origem da medida.
        let stroke = electrical ? (wall.isElectricallyVerified ? gray : deducedColor) : color(wall.lengthOrigin)
        let thick: CGFloat = electrical ? 1.2 : 2.2, solid: [CGFloat] = electrical && !wall.isElectricallyVerified ? [6, 3] : []
        let length = wall.length.value, d = wall.direction
        let openings = room.openings.filter { $0.wallID == wall.id }.map { o in
            (o, max(0, min(length, o.center - o.width.value / 2)), max(0, min(length, o.center + o.width.value / 2)))
        }.sorted { $0.1 < $1.1 }
        func line(_ a: Double, _ b: Double, _ width: CGFloat, dash: [CGFloat] = []) {
            guard b > a else { return }
            c.setLineWidth(width)
            c.setLineDash(phase: 0, lengths: dash)
            c.strokeLineSegments(between: [at(wall.start + d * a), at(wall.start + d * b)])
            c.setLineDash(phase: 0, lengths: [])
        }
        c.setStrokeColor(stroke)
        var from = 0.0
        for (o, a, b) in openings {
            line(from, a, thick, dash: solid)
            c.setStrokeColor(black)
            switch o.kind {
            case .window: line(a, b, 0.6)
            case .door, .opening: line(a, b, 0.5, dash: [3, 2])
            }
            // Ombreiras.
            let n = normal(at(wall.start), at(wall.end))
            c.setLineWidth(0.8)
            for s in [a, b] {
                let p = at(wall.start + d * s)
                c.strokeLineSegments(between: [p.offset(n.x * 3, n.y * 3), p.offset(-n.x * 3, -n.y * 3)])
            }
            if o.kind == .window {
                let p = at(wall.start + d * a), q = at(wall.start + d * b)
                c.strokeLineSegments(between: [p.offset(n.x * 2, n.y * 2), q.offset(n.x * 2, n.y * 2)])
            }
            c.setStrokeColor(stroke)
            from = max(from, b)
        }
        line(from, length, thick, dash: solid)
    }

    /// Cota do lado de fora. O contorno é anti-horário, então fora é a direita da parede.
    private static func dimension(_ wall: Wall, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let a = at(wall.start), b = at(wall.end), n = normal(a, b), off = 9 * mm
        let p = a.offset(-n.x * off, -n.y * off), q = b.offset(-n.x * off, -n.y * off)
        c.setStrokeColor(gray)
        c.setLineWidth(0.4)
        for (e, f) in [(a, p), (b, q)] {
            c.strokeLineSegments(between: [e.offset(-n.x * 5, -n.y * 5), f.offset(-n.x * 4, -n.y * 4)])
        }
        c.strokeLineSegments(between: [p, q])
        c.setLineWidth(1)
        for e in [p, q] { c.strokeLineSegments(between: [e.offset(-2.5, -2.5), e.offset(2.5, 2.5)]) }

        var angle = atan2(b.y - a.y, b.x - a.x)
        // Leitura da esquerda para a direita, ou de baixo para cima.
        if angle > .pi / 2 + 0.01 { angle -= .pi } else if angle <= -.pi / 2 + 0.01 { angle += .pi }
        c.saveGState()
        c.translateBy(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
        c.rotate(by: angle)
        text(metres(wall.length), CGPoint(x: 0, y: 2.5), 8.5, color: color(wall.lengthOrigin), align: 0.5, c)
        c.restoreGState()
    }

    // MARK: Pontos elétricos

    private static func draw(_ point: ElectricalPoint, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        guard let position = point.position(in: room) else { return }
        let p = at(position), wall = room.walls.first { $0.id == point.wallID }
        let n = wall.map { normal(at($0.start), at($0.end)) } ?? CGPoint(x: 0, y: 1)
        let ink = point.status == .confirmed ? black : deducedColor
        symbol(point.kind, height: point.height.value, wall == nil ? p : p.offset(n.x, n.y), n, ink, c)
        var note = "h \(metres(point.height))"
        if !point.circuit.isEmpty { note += " c\(point.circuit)" }
        if !point.voltage.isEmpty { note += " \(point.voltage)" }
        // O texto fica além do símbolo, para dentro do cômodo.
        let reach: CGFloat = wall == nil ? 15 : 24
        text(note, p.offset(n.x * reach, n.y * reach - 2.5), 6.5, color: ink, align: 0.5 - n.x * 0.5, c)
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

    private static func electricalLegend(_ r: CGRect, _ x: CGFloat, _ top: CGFloat, _ width: CGFloat, _ room: Room,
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
        if room.walls.contains(where: { !$0.isElectricallyVerified }) {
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
        text(tag, p.offset(n.x * 10, n.y * 10 - 3), 8, bold: true, align: 0.5, c)
    }

    private static func titleBlock(_ r: CGRect, _ project: Project, _ room: Room, _ kind: Sheet, _ tags: [(String, Opening)],
                                   _ points: [ElectricalPoint], _ scale: Int, _ date: Date, _ c: CGContext) {
        let x = r.minX + 4 * mm, width = r.width - 8 * mm
        var y = r.maxY - 7 * mm
        func row(_ s: String, _ size: CGFloat = 8, bold: Bool = false, color: CGColor = black, gap: CGFloat = 4) {
            text(s, CGPoint(x: x, y: y - size), size, bold: bold, color: color, width: width, c)
            y -= size + gap
        }
        row(kind == .dimensions ? "PLANTA BAIXA" : "PONTOS ELÉTRICOS", 13, bold: true, gap: 8)
        row(project.name, 10, bold: true)
        if !project.address.isEmpty { row(project.address) }
        row("Cômodo: \(room.name)")
        row("Data: \(day(date))")
        row("Escala 1:\(scale) em A4. \(kind == .dimensions ? "Cotas" : "Alturas") em metros.")
        row("Norte não medido.", gap: 10)

        if kind == .electrical { return electricalLegend(r, x, y, width, room, points, c) }

        if let area = room.area, let perimeter = room.perimeter {
            row("Área: \(metres(area)) m²", color: color(area.origin))
            row("Perímetro: \(metres(perimeter)) m", color: color(perimeter.origin))
        } else {
            row("CÔMODO ABERTO: área não calculada", bold: true, color: deducedColor)
        }
        let plaster = room.hasPlasterCeiling == true, moulding = room.mouldingHeight.flatMap { $0 > 0 ? $0 : nil }
        row("Pé-direito\(plaster ? " até o gesso" : ""): \(metres(room.ceilingHeight)) m", color: color(room.ceilingHeight.origin), gap: plaster || moulding != nil ? 4 : 10)
        if plaster { row(room.slabHeight.map { "Altura até a laje: \(metres($0)) m" } ?? "Altura até a laje não informada.", gap: moulding != nil ? 4 : 10) }
        if let moulding { row("Moldura do teto: \(metres(moulding)) m de altura", gap: 10) }

        if !tags.isEmpty {
            row("Vãos (largura x altura / peitoril)", bold: true)
            // ponytail: mostra só os vãos que cabem no carimbo; segunda página se um cômodo real passar de 12.
            for (tag, o) in tags.prefix(12) {
                row("\(tag)  \(metres(o.width)) x \(metres(o.height))" + (o.kind == .window ? " / \(metres(o.sill))" : ""),
                    color: color(o.width.origin))
            }
            if tags.count > 12 { row("e mais \(tags.count - 12), ver no app") }
        }

        y = r.minY + 73 * mm
        row("Origem das medidas", bold: true)
        row("4,20   medido pelo LiDAR ou digitado")
        row("4,20*  deduzido, conferir em campo", color: deducedColor, gap: 8)
        let notes = """
        Erro esperado de 1 a 2 cm. Confira com trena as medidas críticas, como marcenaria e esquadrias.

        O desenho mostra a face interna das paredes. A espessura não foi medida. O sentido de abertura das portas não é informado.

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
    private static func normal(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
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

private extension CGPoint {
    func offset(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}

/// Ponto interno mais afastado das paredes numa grade. O centroide cai fora num cômodo em L.
func interiorPoint(_ polygon: [SIMD2<Double>]) -> SIMD2<Double> {
    guard let first = polygon.first else { return .zero }
    let low = polygon.reduce(first, simd_min), high = polygon.reduce(first, simd_max)
    var best = first, bestDistance = -1.0
    for i in 1..<40 {
        for j in 1..<40 {
            let p = low + (high - low) * SIMD2(Double(i), Double(j)) / 40
            var distance = Double.infinity
            for e in polygon.indices {
                let a = polygon[e], b = polygon[(e + 1) % polygon.count]
                let t = min(max(simd_dot(p - a, b - a) / max(simd_length_squared(b - a), 1e-12), 0), 1)
                distance = min(distance, simd_distance(p, a + (b - a) * t))
            }
            if distance > bestDistance, contains(polygon, p) { (best, bestDistance) = (p, distance) }
        }
    }
    return best
}

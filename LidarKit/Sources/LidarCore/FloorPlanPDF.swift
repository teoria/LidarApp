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
    static let scales = [20, 25, 50, 75, 100, 125, 200, 250, 500]
    private static let mm = 72 / 25.4
    private static let page = CGSize(width: 297 * mm, height: 210 * mm)
    private static let deducedColor = CGColor(srgbRed: 0.72, green: 0.33, blue: 0, alpha: 1)
    private static let black = CGColor(gray: 0, alpha: 1), gray = CGColor(gray: 0.45, alpha: 1)

    /// `preview` marca a folha como prévia, dá letra às paredes e dispensa a revisão. Não serve para entrega.
    public static func render(project: Project, room: Room, date: Date = Date(), preview: Bool = false) throws -> Data {
        guard preview || room.reviewedAt != nil else { throw FloorPlanError.notReviewed }
        guard let longest = room.walls.max(by: { $0.length.value < $1.length.value }), longest.length.value > 0 else {
            throw FloorPlanError.nothingToDraw
        }
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: page)
        let info = [kCGPDFContextTitle: "Planta baixa: \(room.name)", kCGPDFContextCreator: "LidarApp"] as CFDictionary
        guard let consumer = CGDataConsumer(data: data), let c = CGContext(consumer: consumer, mediaBox: &box, info) else {
            throw CocoaError(.fileWriteUnknown)
        }
        c.beginPDFPage(nil)

        // A parede mais longa fica na horizontal.
        let d = longest.direction
        func turned(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x * d.x + p.y * d.y, -p.x * d.y + p.y * d.x) }
        let points = room.walls.flatMap { [turned($0.start), turned($0.end)] }
        let low = points.reduce(points[0], simd_min), high = points.reduce(points[0], simd_max)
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

        for wall in room.walls { draw(wall, room, at, c) }
        for wall in room.walls { dimension(wall, at, c) }
        let tags = tagged(room.openings)
        for (tag, o) in tags { if let w = room.walls.first(where: { $0.id == o.wallID }) { label(tag, o, w, at, c) } }

        if preview {
            for (i, w) in room.walls.enumerated() {
                let p = at(w.start + w.direction * w.length.value * 0.2), n = normal(at(w.start), at(w.end))
                text(wallTag(i), p.offset(n.x * 9, n.y * 9 - 3), 9, bold: true, color: gray, align: 0.5, c)
            }
            text("PRÉVIA, NÃO REVISADA", CGPoint(x: sheet.minX + 4 * mm, y: sheet.minY + 4 * mm), 10, bold: true, color: deducedColor, c)
        }
        if let area = room.area {
            let p = at(interiorPoint(room.outline.map(\.start)))
            text(room.name, p.offset(0, 5), 11, bold: true, align: 0.5, width: 60 * mm, c)
            text("A = \(metres(area)) m²", p.offset(0, -7), 9, color: color(area.origin), align: 0.5, c)
            text("PD = \(metres(room.ceilingHeight)) m", p.offset(0, -18), 9, color: color(room.ceilingHeight.origin), align: 0.5, c)
        }
        titleBlock(block, project, room, tags, scale, date, c)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    // MARK: Desenho

    private static func draw(_ wall: Wall, _ room: Room, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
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
        c.setStrokeColor(color(wall.lengthOrigin))
        var from = 0.0
        for (o, a, b) in openings {
            line(from, a, 2.2)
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
            c.setStrokeColor(color(wall.lengthOrigin))
            from = max(from, b)
        }
        line(from, length, 2.2)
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

    private static func label(_ tag: String, _ o: Opening, _ w: Wall, _ at: (SIMD2<Double>) -> CGPoint, _ c: CGContext) {
        let p = at(w.start + w.direction * o.center), n = normal(at(w.start), at(w.end))
        text(tag, p.offset(n.x * 10, n.y * 10 - 3), 8, bold: true, align: 0.5, c)
    }

    private static func titleBlock(_ r: CGRect, _ project: Project, _ room: Room, _ tags: [(String, Opening)],
                                   _ scale: Int, _ date: Date, _ c: CGContext) {
        let x = r.minX + 4 * mm, width = r.width - 8 * mm
        var y = r.maxY - 7 * mm
        func row(_ s: String, _ size: CGFloat = 8, bold: Bool = false, color: CGColor = black, gap: CGFloat = 4) {
            text(s, CGPoint(x: x, y: y - size), size, bold: bold, color: color, width: width, c)
            y -= size + gap
        }
        row("PLANTA BAIXA", 13, bold: true, gap: 8)
        row(project.name, 10, bold: true)
        if !project.address.isEmpty { row(project.address) }
        row("Cômodo: \(room.name)")
        let format = DateFormatter()
        format.locale = Locale(identifier: "pt_BR")
        format.dateFormat = "dd/MM/yyyy"
        row("Data: \(format.string(from: date))")
        row("Escala 1:\(scale) em A4. Cotas em metros.")
        row("Norte não medido.", gap: 10)

        if let area = room.area, let perimeter = room.perimeter {
            row("Área: \(metres(area)) m²", color: color(area.origin))
            row("Perímetro: \(metres(perimeter)) m", color: color(perimeter.origin))
        } else {
            row("CÔMODO ABERTO: área não calculada", bold: true, color: deducedColor)
        }
        row("Pé-direito: \(metres(room.ceilingHeight)) m", color: color(room.ceilingHeight.origin), gap: 10)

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
        let font = CTFontCreateWithName("Helvetica" as CFString, 7, nil)
        let string = NSAttributedString(string: notes, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): gray,
        ])
        let box = CGRect(x: x, y: r.minY + 3 * mm, width: width, height: y - r.minY - 3 * mm)
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(string), CFRange(), CGPath(rect: box, transform: nil), nil), c)
    }

    // MARK: Auxiliares

    /// A, B, ..., Z, A1, B1: a letra da parede na prévia e na lista de revisão.
    public static func wallTag(_ i: Int) -> String {
        String(UnicodeScalar(UInt8(65 + i % 26))) + (i < 26 ? "" : "\(i / 26)")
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

    private static func color(_ origin: Origin) -> CGColor { origin == .deduced ? deducedColor : black }

    /// Normal à esquerda de a→b: para dentro do cômodo.
    private static func normal(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let l = max(hypot(b.x - a.x, b.y - a.y), .leastNonzeroMagnitude)
        return CGPoint(x: -(b.y - a.y) / l, y: (b.x - a.x) / l)
    }

    private static func text(_ s: String, _ p: CGPoint, _ size: CGFloat, bold: Bool = false, color: CGColor = black,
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
            var inside = false, distance = Double.infinity
            for e in polygon.indices {
                let a = polygon[e], b = polygon[(e + 1) % polygon.count]
                if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
                let t = min(max(simd_dot(p - a, b - a) / max(simd_length_squared(b - a), 1e-12), 0), 1)
                distance = min(distance, simd_distance(p, a + (b - a) * t))
            }
            if inside, distance > bestDistance { (best, bestDistance) = (p, distance) }
        }
    }
    return best
}

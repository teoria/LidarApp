import CoreGraphics
import Foundation
import simd

/// Plano vertical de corte. Quem lê o desenho olha para a esquerda da direção.
public struct SectionCut: Sendable, Equatable {
    public var point: SIMD2<Double>
    /// Radianos, na planta.
    public var angle: Double
    public init(point: SIMD2<Double>, angle: Double) {
        self.point = point
        self.angle = angle
    }
    var along: SIMD2<Double> { SIMD2(cos(angle), sin(angle)) }
    var view: SIMD2<Double> { SIMD2(-sin(angle), cos(angle)) }
}

/// Trecho do corte dentro de um cômodo, em metros ao longo do corte.
struct SectionSpan {
    var from: Double, to: Double
    /// Vão cortado em cada ponta, quando há.
    var fromOpening: Opening?, toOpening: Opening?
    /// Parede cortada em cada ponta: índice em `walls` e distância do início dela.
    var fromWall: (index: Int, along: Double), toWall: (index: Int, along: Double)
}

extension Room {
    func spans(_ cut: SectionCut) -> [SectionSpan] {
        var hits: [(s: Double, opening: Opening?, wall: (index: Int, along: Double))] = []
        for (i, w) in walls.enumerated() where isClosed && w.inOutline {
            // Lado do plano com meio-aberto: um canto exatamente no corte conta uma vez.
            let a = simd_dot(w.start - cut.point, cut.view), b = simd_dot(w.end - cut.point, cut.view)
            guard (a < 0) != (b < 0) else { continue }
            let t = a / (a - b), along = t * w.length.value
            hits.append((simd_dot(w.start + (w.end - w.start) * t - cut.point, cut.along),
                         openings.first { $0.wallID == w.id && abs($0.center - along) <= $0.width.value / 2 }, (i, along)))
        }
        hits.sort { $0.s < $1.s }
        return stride(from: 0, to: hits.count - 1, by: 2).map { i in
            SectionSpan(from: hits[i].s, to: hits[i + 1].s, fromOpening: hits[i].opening, toOpening: hits[i + 1].opening, fromWall: hits[i].wall, toWall: hits[i + 1].wall)
        }
    }
}

extension FloorPlanPDF {
    /// Corte de um cômodo.
    public static func renderSection(project: Project, room: Room, cut: SectionCut, date: Date = Date(), preview: Bool = false) throws -> Data {
        try section(project, [(Measure(0, .measured), [project.measuringWalls(of: room)])], room.name, cut, date, preview)
    }

    /// Corte do prédio, com os cômodos posicionados de todos os andares.
    public static func renderSection(project: Project, cut: SectionCut, date: Date = Date(), preview: Bool = false) throws -> Data {
        let storeys = zip(project.levels, project.floors).map { ($0, $1.placedRooms) }
        guard storeys.contains(where: { !$0.1.isEmpty }) else { throw FloorPlanError.notPlaced }
        return try section(project, storeys, "todos os andares", cut, date, preview)
    }

    private static func section(_ project: Project, _ storeys: [(level: Measure, rooms: [Room])], _ subject: String, _ cut: SectionCut,
                                _ date: Date, _ preview: Bool) throws -> Data {
        let all = storeys.flatMap(\.rooms)
        guard preview || all.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
        guard preview || all.allSatisfy(\.beamsAreConfirmed) else { throw FloorPlanError.pendingBeams }
        let bodies = storeys.map { wallBodies($0.rooms) }
        /// Espessura que o corte atravessa: cresce quando ele passa enviesado pela parede.
        func thickness(_ body: WallBody, _ s: Double) -> (own: Double, through: Double) {
            let p = body.piece(at: s), slope = max(1 / 3, abs(simd_dot(body.outward, cut.along)))
            return (p.depth / slope, p.through / slope)
        }
        let parts = zip(storeys, bodies).flatMap { storey, bodies in zip(storey.rooms, bodies).flatMap { room, own in room.spans(cut).map { span in
            (level: storey.level, room: room, span: span, before: thickness(own[span.fromWall.index], span.fromWall.along), after: thickness(own[span.toWall.index], span.toWall.along))
        } } }
        guard let left = parts.map({ $0.span.from - $0.before.own }).min(), let right = parts.map({ $0.span.to + $0.after.own }).max(),
              let bottom = parts.map(\.level.value).min(), let top = parts.map({ $0.level.value + $0.room.ceilingHeight.value }).max(), top > bottom else {
            throw FloorPlanError.nothingToDraw
        }
        let style = project.sheet ?? SheetStyle()
        let (data, c) = try document("Corte: \(subject)", style.page)
        c.beginPDFPage(nil)
        let (sheet, block, area) = frame(style, margin: 24, c)
        let scale = style.fitting(SIMD2(right - left, top - bottom), in: area.size), k = 1000 / Double(scale) * mm
        func at(_ s: Double, _ z: Double) -> CGPoint { CGPoint(x: area.midX + (s - (left + right) / 2) * k, y: area.midY + (z - (bottom + top) / 2) * k) }
        func rect(_ a: Double, _ b: Double, _ low: Double, _ high: Double) -> CGRect {
            let p = at(a, low)
            return CGRect(x: p.x, y: p.y, width: (b - a) * k, height: max(0, high - low) * k)
        }

        // Paredes cortadas, para fora das faces internas. Os vãos vêm depois de todas, e furam também a metade do vizinho.
        c.setFillColor(CGColor(gray: 0.75, alpha: 1))
        c.setStrokeColor(black)
        c.setLineWidth(0.6)
        for p in parts {
            let z = p.level.value, top = z + p.room.ceilingHeight.value
            for (wall, shared) in [(rect(p.span.from - p.before.own, p.span.from, z, top), p.before.own < p.before.through), (rect(p.span.to, p.span.to + p.after.own, z, top), p.after.own < p.after.through)] {
                c.fill(wall)
                if !shared { c.stroke(wall) }
            }
        }
        for p in parts {
            for (a, b, opening) in [(p.span.from - p.before.through, p.span.from, p.span.fromOpening), (p.span.to, p.span.to + p.after.through, p.span.toOpening)] {
                guard let o = opening else { continue }
                let hole = rect(a, b, p.level.value + o.sill.value, p.level.value + min(p.room.ceilingHeight.value, o.sill.value + o.height.value))
                c.setFillColor(CGColor(gray: 1, alpha: 1))
                c.fill(hole)
                c.stroke(hole)
            }
        }
        for (level, room, span, _, _) in parts {
            let z = level.value, h = room.ceilingHeight.value
            // Ao fundo: vãos das paredes de frente para quem olha, dentro do trecho cortado.
            for (tag, o) in tagged(room.openings) {
                guard let w = room.outline.first(where: { $0.id == o.wallID }) else { continue }
                let d = w.direction, p = w.start + d * o.center - cut.point, half = o.width.value / 2 * abs(simd_dot(d, cut.along)), s = simd_dot(p, cut.along)
                guard simd_dot(p, cut.view) > 0, simd_dot(SIMD2(-d.y, d.x), cut.view) < -0.3, s - half >= span.from - 0.05, s + half <= span.to + 0.05 else { continue }
                let r = rect(s - half, s + half, z + o.sill.value, z + min(h, o.sill.value + o.height.value))
                c.setStrokeColor(gray)
                c.setLineWidth(0.5)
                c.stroke(r)
                text(tag, CGPoint(x: r.midX, y: r.midY - 3), 7, color: gray, align: 0.5, c)
            }
            c.setStrokeColor(black)
            c.setLineWidth(2)
            c.strokeLineSegments(between: [at(span.from, z), at(span.to, z), at(span.from, z + h), at(span.to, z + h)])
            for (s, opening) in [(span.from, span.fromOpening), (span.to, span.toOpening)] {
                guard let o = opening else { c.strokeLineSegments(between: [at(s, z), at(s, z + h)]); continue }
                let head = min(h, o.sill.value + o.height.value)
                c.strokeLineSegments(between: [at(s, z), at(s, z + o.sill.value), at(s, z + head), at(s, z + h)])
                c.setLineWidth(0.5)
                c.strokeLineSegments(between: [at(s, z + o.sill.value), at(s, z + head)])
                c.setLineWidth(2)
            }
            var labels: [(Beam, CGPoint)] = []
            for beam in room.drawnBeams {
                guard let e = beam.extent(from: cut.point, along: cut.along, within: 1e-6), min(e.to, span.to) > max(e.from, span.from) else { continue }
                let r = rect(max(e.from, span.from), min(e.to, span.to), z + h - min(h, beam.drop.value), z + h), pending = beam.status == .pending
                c.setFillColor(CGColor(gray: 0.75, alpha: 1))
                if !pending { c.fill(r) }
                c.setStrokeColor(pending ? deducedColor : black)
                c.setLineWidth(1)
                c.stroke(r)
                // Junto à parede o texto entra no cômodo, em vez de cair sobre ela.
                let half = textWidth(beam.label, 6.5) / 2 + 3, x = min(max(r.midX, at(span.from, z).x + half), max(at(span.to, z).x - half, at(span.from, z).x + half))
                labels.append((beam, CGPoint(x: x, y: r.minY - 9)))
            }
            if let m = room.mouldingHeight, m > 0, m < h {
                c.setStrokeColor(gray)
                c.setLineWidth(0.5)
                c.strokeLineSegments(between: [at(span.from, z + h - m), at(span.to, z + h - m)])
            }
            let middle = (span.from + span.to) / 2, wide = (span.to - span.from) * k
            text(room.name, at(middle, z + h * 0.62), 9, bold: true, align: 0.5, width: max(10, wide - 4), c)
            let x = span.from + min(0.35, (span.to - span.from) * 0.2)
            tie(at(x, z), at(x, z + h), metres(room.ceilingHeight), color(room.ceilingHeight.origin), c)
            tie(at(span.from, z).offset(0, 6 * mm), at(span.to, z).offset(0, 6 * mm), metres(Measure(span.to - span.from, .deduced)), deducedColor, c)
            for (beam, p) in labels { plate(beam.label, p, 6.5, beam.status == .pending ? deducedColor : color(beam.origin), c) }
        }
        // Nível de cada andar cortado.
        for storey in storeys where storey.rooms.contains(where: { !$0.spans(cut).isEmpty }) {
            let p = at(left, storey.level.value).offset(-14 * mm, 0)
            c.setStrokeColor(gray)
            c.setLineWidth(0.4)
            c.strokeLineSegments(between: [p, p.offset(11 * mm, 0)])
            text((storey.level.value >= 0 ? "+" : "") + metres(storey.level), p.offset(0, 2), 7, color: color(storey.level.origin), c)
        }
        if preview { previewStamp(sheet, c) }

        let x = block.minX + 4 * mm, width = block.width - 8 * mm
        var y = block.maxY - 7 * mm
        func row(_ s: String, _ size: CGFloat = 8, bold: Bool = false, gap: CGFloat = 4) {
            text(s, CGPoint(x: x, y: y - size), size, bold: bold, width: width, c)
            y -= size + gap
        }
        row("CORTE", 13, bold: true, gap: 8)
        row(project.name, 10, bold: true)
        for line in identity(project, style, date) { row(line) }
        row("Abrange: \(subject)")
        row("Escala 1:\(scale) em \(style.paper.rawValue). Cotas em metros.", gap: 10)
        row("Posição do corte", bold: true)
        key(all, cut, CGRect(x: x, y: y - 48 * mm, width: width, height: 46 * mm), c)
        paragraph("""
        * deduzido, conferir em campo.

        As cotas são das faces internas. Em cinza, as paredes cortadas. \(thicknessNote(bodies.flatMap { $0 })) Viga só aparece depois de confirmada na revisão. Laje, forro acima do gesso e fundação não foram medidos.

        Não use este desenho para decidir onde furar, cortar ou demolir. A responsabilidade técnica é do profissional que assina.
        """, CGRect(x: x, y: block.minY + 3 * mm, width: width, height: 45 * mm), c)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    /// Planta pequena com a linha do corte e uma seta para onde se olha.
    private static func key(_ rooms: [Room], _ cut: SectionCut, _ box: CGRect, _ c: CGContext) {
        let ends = rooms.flatMap(\.walls).flatMap { [$0.start, $0.end] }
        guard let first = ends.first else { return }
        let low = ends.reduce(first, simd_min), high = ends.reduce(first, simd_max), size = high - low
        let k = min((box.width - 20) / max(size.x, 0.1), (box.height - 20) / max(size.y, 0.1))
        func at(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: box.midX + (p.x - (low.x + high.x) / 2) * k, y: box.midY + (p.y - (low.y + high.y) / 2) * k) }
        c.saveGState()
        c.clip(to: box)
        c.setStrokeColor(gray)
        c.setLineWidth(0.8)
        for w in rooms.flatMap(\.walls) { c.strokeLineSegments(between: [at(w.start), at(w.end)]) }
        c.setStrokeColor(deducedColor)
        c.setLineWidth(1)
        let reach = simd_length(size) + 1, middle = cut.point + cut.along * simd_dot((low + high) / 2 - cut.point, cut.along)
        c.setLineDash(phase: 0, lengths: [6, 2, 1, 2])
        c.strokeLineSegments(between: [at(middle - cut.along * reach), at(middle + cut.along * reach)])
        c.setLineDash(phase: 0, lengths: [])
        let p = at(middle), q = p.offset(cut.view.x * 12, cut.view.y * 12), side = CGPoint(x: cut.along.x * 3, y: cut.along.y * 3)
        c.strokeLineSegments(between: [p, q, q, q.offset(side.x - cut.view.x * 4, side.y - cut.view.y * 4), q, q.offset(-side.x - cut.view.x * 4, -side.y - cut.view.y * 4)])
        c.restoreGState()
    }
}

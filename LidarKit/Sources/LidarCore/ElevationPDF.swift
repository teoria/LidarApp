import CoreGraphics
import Foundation
import simd

extension FloorPlanPDF {
    /// Uma folha A4 por parede do contorno, vista de dentro do cômodo, com a foto em escala quando houver.
    public static func renderElevations(project: Project, room: Room, date: Date = Date(), preview: Bool = false,
                                        photo: (UUID) -> CGImage? = { _ in nil }) throws -> Data {
        let points = room.electricalPoints.filter { $0.status != .rejected }
        if !preview {
            guard room.reviewedAt != nil else { throw FloorPlanError.notReviewed }
            guard room.pointsAreConfirmed else { throw FloorPlanError.pendingPoints }
            guard room.beamsAreConfirmed else { throw FloorPlanError.pendingBeams }
        }
        let walls = room.outline.filter { $0.length.value > 0.05 }, height = room.ceilingHeight
        guard let longest = walls.map(\.length.value).max(), height.value > 0 else { throw FloorPlanError.nothingToDraw }
        let style = project.sheet ?? SheetStyle()
        let (data, c) = try document("Elevações: \(room.name)", style.page)
        // Mesma escala em todas as folhas, para comparar uma parede com a outra.
        let tags = tagged(room.openings)

        for wall in walls {
            c.beginPDFPage(nil)
            let (sheet, block, area) = Self.frame(style, margin: 24, c)
            let scale = style.fitting(SIMD2(longest, height.value), in: area.size), k = 1000 / Double(scale) * mm
            let length = wall.length.value, index = room.walls.firstIndex { $0.id == wall.id }!
            let frame = CGRect(x: area.midX - length * k / 2, y: area.midY - height.value * k / 2, width: length * k, height: height.value * k)
            // De dentro, o fim da parede fica à esquerda.
            func at(_ along: Double, _ y: Double) -> CGPoint { CGPoint(x: frame.minX + (length - along) * k, y: frame.minY + y * k) }

            let picture = photo(wall.id)
            if let picture {
                // A escala vem da própria foto: corrigir o pé-direito à mão não a estica.
                let size = CGSize(width: Double(picture.width) / WallPhotographer.pixelsPerMetre * k, height: Double(picture.height) / WallPhotographer.pixelsPerMetre * k)
                c.saveGState()
                c.clip(to: frame)
                c.draw(picture, in: CGRect(origin: frame.origin, size: size))
                c.restoreGState()
            }

            var edges = [0, length]
            for (tag, o) in tags where o.wallID == wall.id {
                let a = min(length, max(0, o.center - o.width.value / 2)), b = min(length, max(0, o.center + o.width.value / 2))
                guard b > a else { continue }
                edges += [a, b]
                let top = min(height.value, o.sill.value + o.height.value), left = at(b, o.sill.value)
                let hole = CGRect(x: left.x, y: left.y, width: (b - a) * k, height: max(0, top - o.sill.value) * k)
                c.setStrokeColor(color(o.width.origin))
                c.setLineWidth(1.4)
                c.stroke(hole)
                var note = "\(metres(o.width)) x \(metres(o.height))"
                if o.kind == .window { note += " / \(metres(o.sill))" }
                plate(tag, CGPoint(x: hole.midX, y: hole.midY + 2), 9, black, c)
                plate(note, CGPoint(x: hole.midX, y: hole.midY - 10), 7, color(o.width.origin), c)
            }
            c.setStrokeColor(color(wall.lengthOrigin))
            c.setLineWidth(2)
            c.stroke(frame)

            if let m = room.mouldingHeight, m > 0, m < height.value {
                c.setStrokeColor(gray)
                c.setLineWidth(0.8)
                c.strokeLineSegments(between: [at(0, height.value - m), at(length, height.value - m)])
                plate("moldura \(metres(m))", CGPoint(x: frame.minX + 14 * mm, y: frame.maxY - m * k - 9), 7, gray, c)
            }

            // Vigas que chegam a esta parede, ou que correm encostadas nela.
            for beam in room.drawnBeams {
                guard let e = beam.extent(from: wall.start, along: wall.direction, within: 0.1), min(e.to, length) - max(e.from, 0) > 0.02 else { continue }
                let from = max(e.from, 0), to = min(e.to, length), corner = at(to, max(0, height.value - beam.drop.value)), pending = beam.status == .pending
                let r = CGRect(x: corner.x, y: corner.y, width: (to - from) * k, height: frame.maxY - corner.y)
                c.setFillColor(CGColor(gray: 0.85, alpha: 0.85))
                if !pending { c.fill(r) }
                c.setStrokeColor(pending ? deducedColor : black)
                c.setLineWidth(1)
                c.stroke(r)
                let half = textWidth(beam.label, 7) / 2 + 4
                plate(beam.label, CGPoint(x: min(max(r.midX, frame.minX + half), max(frame.maxX - half, frame.minX + half)), y: r.minY - 10), 7, pending ? deducedColor : color(beam.origin), c)
            }

            if let gap = wall.gap {
                let span = room.span(of: wall), short = gap.answer == .short
                c.setStrokeColor(deducedColor)
                c.setLineWidth(short ? 1.4 : 0.8)
                for (missing, y) in [(gap.below, gap.below), (gap.above, height.value - gap.above)] where missing > 0 {
                    c.strokeLineSegments(between: [at(0, y), at(length, y)])
                    plate(short ? "parede com \(metres(span.height))" : "completada \(metres(missing))*", CGPoint(x: frame.maxX - 18 * mm, y: at(0, y).y + 3), 7, deducedColor, c)
                }
            }

            // Cadeia de vãos embaixo, total mais embaixo, pé-direito à esquerda.
            var stops: [Double] = []
            for s in edges.map({ length - $0 }).sorted() where stops.isEmpty || s - stops.last! > 0.01 { stops.append(s) }
            let y1 = frame.minY - 6 * mm, y2 = frame.minY - 13 * mm
            if stops.count > 2 {
                for (a, b) in zip(stops, stops.dropFirst()) {
                    // Só o trecho de fora a fora é medido; a posição do vão vem do RoomPlan.
                    tie(CGPoint(x: frame.minX + a * k, y: y1), CGPoint(x: frame.minX + b * k, y: y1), metres(Measure(b - a, .deduced)), deducedColor, c)
                }
            }
            tie(CGPoint(x: frame.minX, y: y2), CGPoint(x: frame.maxX, y: y2), metres(wall.length), color(wall.lengthOrigin), c)
            tie(CGPoint(x: frame.minX - 8 * mm, y: frame.minY), CGPoint(x: frame.minX - 8 * mm, y: frame.maxY), metres(height), color(height.origin), c)

            let own = points.filter { $0.wallID == wall.id }.sorted { $0.along > $1.along }  // da esquerda para a direita
            for (i, point) in own.enumerated() {
                let p = at(point.along, point.height.value), ink = point.status == .confirmed ? black : deducedColor
                c.setFillColor(CGColor(gray: 1, alpha: 0.9))
                c.fillEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                c.setStrokeColor(ink)
                c.setLineWidth(1)
                c.strokeEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                text("\(i + 1)", CGPoint(x: p.x, y: p.y - 2.8), 8, bold: true, color: ink, align: 0.5, c)
            }

            let x = block.minX + 4 * mm, width = block.width - 8 * mm
            var y = block.maxY - 7 * mm
            func row(_ s: String, _ size: CGFloat = 8, bold: Bool = false, color: CGColor = black, gap: CGFloat = 4) {
                text(s, CGPoint(x: x, y: y - size), size, bold: bold, color: color, width: width, c)
                y -= size + gap
            }
            row("ELEVAÇÃO \(wallTag(index))", 13, bold: true, gap: 8)
            row(project.name, 10, bold: true)
            for line in identity(project, style, date) { row(line) }
            row("Cômodo: \(room.name)")
            row("Escala 1:\(scale) em \(style.paper.rawValue). Cotas em metros.")
            row("Vista de dentro do cômodo.", gap: 10)
            if !own.isEmpty {
                row("Pontos elétricos", bold: true)
                // ponytail: 18 linhas cabem no carimbo; segunda coluna se uma parede real passar disso.
                for (i, point) in own.prefix(18).enumerated() {
                    row("\(i + 1)  \(point.kind.name)", color: point.status == .confirmed ? black : deducedColor, gap: 1)
                    row("     h \(metres(point.height)), a \(metres(length - point.along)) da esquerda", 7, color: gray, gap: 4)
                }
                if own.count > 18 { row("e mais \(own.count - 18), ver no app") }
            }
            paragraph("""
            * deduzido, conferir em campo.\(picture == nil ? "" : " Cinza liso na foto: trecho não fotografado ou escondido por móvel.")

            A foto é uma montagem de vários quadros. O que avança da parede aparece deslocado; meça pelas cotas, e não pela foto.

            Mostra só o que é visível. Não representa fiação, tubulação nem estrutura embutida. Não use este desenho para decidir onde furar, cortar ou demolir. A responsabilidade técnica é do profissional que assina.
            """, CGRect(x: x, y: block.minY + 3 * mm, width: width, height: 45 * mm), c)
            if preview { previewStamp(sheet, c) }
            c.endPDFPage()
        }
        c.closePDF()
        return data as Data
    }

    /// Texto centrado sobre fundo claro, legível em cima da foto.
    static func plate(_ s: String, _ p: CGPoint, _ size: CGFloat, bold: Bool = false, _ ink: CGColor, _ c: CGContext) {
        let width = textWidth(s, size) + 4
        c.setFillColor(CGColor(gray: 1, alpha: 0.85))
        c.fill(CGRect(x: p.x - width / 2, y: p.y - 2, width: width, height: size + 2))
        text(s, p, size, bold: bold, color: ink, align: 0.5, c)
    }

    /// Cota horizontal ou vertical com o valor no meio. Trecho estreito leva o texto para baixo da linha.
    static func tie(_ a: CGPoint, _ b: CGPoint, _ value: String, _ ink: CGColor, _ c: CGContext) {
        c.setStrokeColor(gray)
        c.setLineWidth(0.4)
        c.strokeLineSegments(between: [a, b])
        c.setLineWidth(1)
        for e in [a, b] { c.strokeLineSegments(between: [CGPoint(x: e.x - 2.5, y: e.y - 2.5), CGPoint(x: e.x + 2.5, y: e.y + 2.5)]) }
        let vertical = abs(b.y - a.y) > abs(b.x - a.x), narrow = !vertical && b.x - a.x < textWidth(value, 8) + 4
        c.saveGState()
        c.translateBy(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if vertical { c.rotate(by: .pi / 2) }
        text(value, CGPoint(x: 0, y: narrow ? -9 : 2.5), 8, color: ink, align: 0.5, c)
        c.restoreGState()
    }
}

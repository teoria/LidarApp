import CoreGraphics
import Foundation

/// Relatório de vistoria em A4 retrato: o que foi medido, o que falta conferir e as fotos.
public enum ReportPDF {
    /// `photo` recebe o cômodo e a parede. `mark` recebe o cômodo e o caminho da foto do ponto na gravação.
    public static func render(project: Project, date: Date = Date(), photo: (Room, UUID) -> CGImage? = { _, _ in nil },
                              mark: (Room, String) -> CGImage? = { _, _ in nil }) throws -> Data {
        let rooms = project.rooms
        guard !rooms.isEmpty else { throw FloorPlanError.nothingToDraw }
        guard rooms.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
        let mm = FloorPlanPDF.mm, page = CGSize(width: 210 * mm, height: 297 * mm), left = 18 * mm, width = page.width - 36 * mm
        let (data, c) = try FloorPlanPDF.document("Relatório de vistoria: \(project.name)", page)
        let black = FloorPlanPDF.black, gray = FloorPlanPDF.gray, orange = FloorPlanPDF.deducedColor
        var y: CGFloat = 0, number = 0
        func open() {
            c.beginPDFPage(nil)
            number += 1
            y = page.height - 18 * mm
            FloorPlanPDF.text("\(project.name)  ·  Relatório de vistoria  ·  \(FloorPlanPDF.day(date))", CGPoint(x: left, y: 10 * mm), 7, color: gray, width: width - 40, c)
            FloorPlanPDF.text("\(number)", CGPoint(x: left + width, y: 10 * mm), 7, color: gray, align: 1, c)
        }
        func need(_ height: CGFloat) { if y - height < 18 * mm { c.endPDFPage(); open() } }
        func line(_ s: String, _ size: CGFloat = 9, bold: Bool = false, color: CGColor? = nil, gap: CGFloat = 4) {
            // Quebra por palavra: aviso e observação podem ser longos.
            var rest = s.split(separator: " ", omittingEmptySubsequences: true).map(String.init)[...]
            repeat {
                var row = rest.popFirst() ?? ""
                while let next = rest.first, FloorPlanPDF.textWidth(row + " " + next, size) < width * (bold ? 0.92 : 1) { row += " " + next; rest.removeFirst() }
                need(size + gap)
                FloorPlanPDF.text(row, CGPoint(x: left, y: y - size), size, bold: bold, color: color ?? black, width: width, c)
                y -= size + gap
            } while !rest.isEmpty
        }
        func heading(_ s: String, _ size: CGFloat = 11) { need(size + 40); y -= 8; line(s, size, bold: true, gap: 6) }
        func table(_ head: [String], _ rows: [[String]], _ shares: [CGFloat]) {
            func cells(_ values: [String], bold: Bool) {
                need(14)
                var x = left
                for (v, share) in zip(values, shares) {
                    FloorPlanPDF.text(v, CGPoint(x: x, y: y - 9), 8, bold: bold, color: v.hasSuffix("*") ? orange : black, width: width * share - 4, c)
                    x += width * share
                }
                y -= 13
                c.setStrokeColor(CGColor(gray: 0.8, alpha: 1))
                c.setLineWidth(0.4)
                c.strokeLineSegments(between: [CGPoint(x: left, y: y), CGPoint(x: left + width, y: y)])
            }
            cells(head, bold: true)
            for r in rows { cells(r, bold: false) }
            y -= 6
        }
        /// Duas fotos por linha, sem deformar.
        func pictures(_ items: [(CGImage, String)]) {
            let gap = 5 * mm, w = (width - gap) / 2
            for start in stride(from: 0, to: items.count, by: 2) {
                let pair = items[start..<min(start + 2, items.count)]
                func height(_ i: CGImage) -> CGFloat { min(75 * mm, w * CGFloat(i.height) / CGFloat(max(1, i.width))) }
                let tall = pair.map { height($0.0) }.max()!
                need(tall + 18)
                for (i, item) in pair.enumerated() {
                    let h = height(item.0), real = min(w, h * CGFloat(item.0.width) / CGFloat(max(1, item.0.height)))
                    let x = left + CGFloat(i) * (w + gap)
                    c.draw(item.0, in: CGRect(x: x, y: y - h, width: real, height: h))
                    FloorPlanPDF.text(item.1, CGPoint(x: x, y: y - tall - 10), 7.5, color: gray, width: w, c)
                }
                y -= tall + 18
            }
        }

        open()
        line("Relatório de vistoria", 18, bold: true, gap: 10)
        line(project.name, 13, bold: true, gap: 8)
        for s in FloorPlanPDF.identity(project, project.sheet ?? SheetStyle(), date) { line(s) }
        heading("Resumo")
        let levels = project.levels
        table(["Andar", "Cômodo", "Área (m²)", "Pé-direito (m)", "Revisado em"], project.floors.flatMap { floor in floor.rooms.map { r in
            [floor.name, r.name, r.area.map { metres($0) } ?? "aberto", metres(r.ceilingHeight), r.reviewedAt.map(FloorPlanPDF.day) ?? ""]
        } }, [0.2, 0.3, 0.16, 0.17, 0.17])
        let total = rooms.compactMap(\.area).reduce(0) { $0 + $1.value }
        line("Área útil dos cômodos fechados: \(metres(total)) m²", bold: true)
        if project.floors.count > 1 { for (f, l) in zip(project.floors, levels).dropFirst() { line("Piso de \(f.name): \(metres(l)) m em relação a \(project.floors[0].name)") } }
        for w in project.levelWarnings { line(w, color: orange) }
        for f in project.floors { for (a, b, area) in f.overlaps { line("\(f.name): \(a) e \(b) se sobrepõem em \(metres(area)) m². Confira a posição dos cômodos.", color: orange) } }
        line("* deduzido, conferir em campo. Erro esperado de 1 a 2 cm nas medidas do LiDAR.", 8, color: gray)

        for floor in project.floors { for room in floor.rooms {
            y -= 6
            heading("\(room.name)  (\(floor.name))", 13)
            if let q = Quantities(room) {
                line("Piso \(metres(q.floorArea)) m², paredes sem os vãos \(metres(q.netWallArea)) m², rodapé \(metres(q.baseboard)) m.")
            } else { line("Cômodo aberto: sem área nem quantitativos.", color: orange) }
            if room.hasPlasterCeiling == true { line("Teto com gesso. " + (room.slabHeight.map { "Altura até a laje: \(metres($0)) m." } ?? "Altura até a laje não informada.")) }
            if let m = room.mouldingHeight { line("Moldura do teto com \(metres(m)) m de altura.") }
            if let t = TapeReport(room.walls) { line("Conferido com trena em \(t.count) parede(s): erro médio de \(metres(t.meanError * 100)) cm, maior de \(metres(t.maxError * 100)) cm.") }
            else { line("Sem conferência com trena.", color: gray) }
            if !room.warnings.isEmpty { heading("Pendências", 10); for w in room.warnings { line("• " + w, color: orange) } }
            if let notes = room.notes, !notes.isEmpty { heading("Observações", 10); for p in notes.split(whereSeparator: \.isNewline) { line(String(p)) } }
            heading("Paredes", 10)
            let bodies = wallBodies([project.measuringWalls(of: room)])[0]
            table(["Parede", "Comprimento (m)", "Trena (m)", "Espessura (m)", "Vista"], room.walls.enumerated().map { i, w in
                [wallTag(i), metres(w.length), w.tapeLength.map { metres($0) } ?? "", metres(bodies[i].thickness), w.coverage.map { "\(Int(($0 * 100).rounded()))%" } ?? ""]
            }, [0.16, 0.24, 0.2, 0.22, 0.18])
            line(thicknessNote([bodies]), 8, color: gray)
            let checks = room.wallChecks
            if !checks.isEmpty { heading("Conferência das paredes", 10); for check in checks { line(check.text, color: check.alert ? orange : black) } }
            if !room.openings.isEmpty {
                heading("Portas, janelas e vãos", 10)
                table(["Vão", "Parede", "Largura (m)", "Altura (m)", "Peitoril (m)", "Abertura"], FloorPlanPDF.tagged(room.openings).map { tag, o in
                    [tag, room.walls.firstIndex { $0.id == o.wallID }.map(wallTag) ?? "", metres(o.width), metres(o.height), o.kind == .window ? metres(o.sill) : "", room.swingName(o) ?? ""]
                }, [0.09, 0.11, 0.15, 0.14, 0.15, 0.36])
            }
            let beams = room.drawnBeams
            if !beams.isEmpty {
                heading("Vigas", 10)
                table(["Nº", "Largura (m)", "Altura (m)", "Posição", "Situação"], beams.enumerated().map { i, b in
                    ["\(i + 1)", metres(b.width), metres(b.drop), room.place(of: b), b.status.rawValue]
                }, [0.06, 0.14, 0.14, 0.5, 0.16])
            }
            let points = room.electricalPoints.filter { $0.status != .rejected }
            if !points.isEmpty {
                heading("Pontos elétricos visíveis", 10)
                table(["Nº", "Tipo", "Local", "Altura (m)", "Situação"], points.enumerated().map { i, p in
                    ["\(i + 1)", p.kind.name, room.walls.firstIndex { $0.id == p.wallID }.map { "Parede \(wallTag($0))" } ?? "Teto", metres(p.height), p.status.rawValue]
                }, [0.08, 0.37, 0.2, 0.15, 0.2])
            }
            let walls = room.walls.enumerated().compactMap { i, w in photo(room, w.id).map { ($0, "Parede \(wallTag(i))") } }
            let marks = points.enumerated().compactMap { i, p in p.photo.flatMap { mark(room, $0) }.map { ($0, "Ponto \(i + 1): \(p.kind.name)") } }
            if !(walls + marks).isEmpty { heading("Fotos", 10); pictures(walls + marks) }
        } }
        heading("Limites deste levantamento", 10)
        line("Registra só o que estava visível. Não avalia estrutura, fiação, tubulação nem o que há acima do forro, e não substitui laudo. A responsabilidade técnica é do profissional que assina.", 8, color: gray)
        need(50)
        y -= 34
        c.setStrokeColor(black)
        c.setLineWidth(0.6)
        c.strokeLineSegments(between: [CGPoint(x: left, y: y), CGPoint(x: left + 80 * mm, y: y)])
        let style = project.sheet ?? SheetStyle()
        line([style.author, style.registry].filter { !$0.isEmpty }.joined(separator: ", ") + (style.author.isEmpty ? "Responsável" : ""), 8)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }
}

extension Room {
    /// O que o app conferiu em cada parede: paralelismo com a oposta e repetição entre passagens do sensor. `alert` pede conferência em campo.
    public var wallChecks: [(text: String, alert: Bool)] {
        func number(_ v: Double) -> String { String(format: "%.1f", locale: Locale(identifier: "pt_BR"), v) }
        var out: [(text: String, alert: Bool)] = [], told = Set<Set<UUID>>()
        for (i, w) in walls.enumerated() {
            guard let o = w.opposite, let j = walls.firstIndex(where: { $0.id == o.wallID }), told.insert([w.id, o.wallID]).inserted else { continue }  // o par conta uma vez
            let angle = abs(o.angle), drift = abs(o.drift), pair = "Parede \(wallTag(i)): "
            if o.adjusted { out.append((pair + "paralela à \(wallTag(j))" + (angle >= 0.05 ? " (o app corrigiu \(number(angle))°)." : "."), false)) }
            else if angle < 0.05 || drift < 0.005 { out.append((pair + "paralela à \(wallTag(j)).", false)) }
            else { out.append((pair + "\(number(angle))° fora do paralelo com a \(wallTag(j)), \(Int((drift * 100).rounded())) cm na ponta. Confira a diagonal com a trena.", true)) }
        }
        for (i, w) in walls.enumerated() {
            guard let v = w.visits, v.count > 1 else { continue }
            let far = v.spread > 0.02  // o erro esperado do sensor
            out.append(("Parede \(wallTag(i)): vista \(v.count) vezes, diferença de até \(number(v.spread * 100)) cm." + (far ? " Confira com a trena." : ""), far))
        }
        return out
    }
}

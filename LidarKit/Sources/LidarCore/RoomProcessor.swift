import Foundation
import simd

/// Transforma as superfícies do RoomPlan e a profundidade da sessão num cômodo com cotas.
public struct RoomProcessor: Sendable {
    public var parameters: ProcessingParameters
    public init(parameters: ProcessingParameters = .init()) { self.parameters = parameters }

    public func process(_ scan: SurfaceScan, frames source: some FrameSource, name: String,
                        sessionID: UUID? = nil) async throws -> Room {
        try await measure(scan, frames: source, name: name, sessionID: sessionID).0
    }

    /// O cômodo e a correção de posição usada nele, para levar junto o que foi marcado ou fotografado.
    func measure(_ scan: SurfaceScan, frames source: some FrameSource, name: String, sessionID: UUID? = nil) async throws -> (Room, DriftCorrection?) {
        let surfaces = scan.surfaces.filter { $0.width > 0.05 && $0.height > 0.05 }
        let walls = surfaces.filter { $0.kind == .wall }
        guard !walls.isEmpty else { throw StoreError.missingSurfaces }
        var openings = surfaces.filter { $0.kind != .wall }.compactMap { o in
            hostWall(of: o, in: walls).map { (surface: o, wall: $0) }
        }
        let floorY = median(walls.map { Double($0.center.y - $0.height / 2) })
        let ceilingY = median(walls.map { Double($0.center.y + $0.height / 2) })

        var fitters = walls.enumerated().map { i, wall in
            WallFitter(wall, openings: openings.filter { $0.wall == i }.map(\.surface),
                       floorY: floorY, ceilingY: ceilingY, parameters)
        }
        var floorPeak = Peak(from: floorY - 0.15, to: floorY + 0.15), ceilingPeak = Peak(from: ceilingY - 0.5, to: ceilingY + 0.6)  // a parede do RoomPlan às vezes para na moldura
        let centers = walls.map { plan($0.center) }, reach = walls.map { Double($0.width / 2) }
        let low = zip(centers, reach).reduce(SIMD2(repeating: .infinity)) { simd_min($0, $1.0 - $1.1) }
        let high = zip(centers, reach).reduce(SIMD2(repeating: -.infinity)) { simd_max($0, $1.0 + $1.1) }

        var finder = BeamFinder(low, high, floorY: floorY, ceilingY: ceilingY)
        var floorSeen = PlaneCoverage(low, high, parameters), ceilingSeen = floorSeen

        let drift = parameters.correctsDrift ? try await self.drift(source, fitters, floorY: floorY, ceilingY: ceilingY) : nil
        for try await frame in source.frames() {
            try Task.checkCancellation()
            let frame = drift?.apply(to: frame) ?? frame
            let camera = SIMD3(plan(SIMD3(frame.pose[3][0], frame.pose[3][1], frame.pose[3][2])), Double(frame.pose[3][1]))
            for i in fitters.indices { fitters[i].begin(frame.timestamp) }
            frame.forEachPoint(parameters) { point in
                let p = plan(point), y = Double(point.y)
                var nearest = Double.infinity
                for i in fitters.indices { nearest = min(nearest, fitters[i].add(p, y, camera)) }
                if abs(y - floorY) < 0.15 { floorSeen.add(p) }
                if y > ceilingY - 0.5 { ceilingSeen.add(p) }  // inclui forro rebaixado
                finder.add(p, y)
                // Longe das paredes, para rodapé e sanca não entrarem no pé-direito.
                if nearest > 0.3, p.x > low.x, p.y > low.y, p.x < high.x, p.y < high.y {
                    floorPeak.add(y)
                    ceilingPeak.add(y)
                }
            }
        }

        let fits = fitters.map { $0.fit() }
        var lines = fits.map(\.line)
        let hasDepth = fitters.contains { $0.coverage().0 != nil }
        let twin = duplicates(lines)
        for i in openings.indices { while let kept = twin[openings[i].wall] { openings[i].wall = kept } }
        let squaring = Squaring(), checks = squaring.apply(&lines, spread: fits.map(\.spread), skipping: Set(twin.keys))
        squaring.flush(&lines, gap: parameters.cornerGap, skipping: Set(twin.keys))
        var jogs: [Int: (Int, Int)] = [:]
        var partner = joinCorners(&lines, jogs: &jogs, skipping: Set(twin.keys))
        let closing = closeGaps(&lines, &partner, jogs: Set(jogs.keys)).merging(jogs) { a, _ in a }
        let loop = largestLoop(lines, partner)
        attachLooseEnds(&lines, partner, skipping: Set(twin.keys).union((loop ?? []).map(\.wall)))
        var warnings: [String] = []

        func wall(_ i: Int, reversed: Bool, inOutline: Bool) -> Wall {
            let ends = [2 * i, 2 * i + 1]
            let measured = lines[i].fitted && ends.allSatisfy { e in
                partner[e].map { lines[$0 / 2].fitted } ?? false
            }
            let a = lines[i].start, b = lines[i].end
            let id = closing[i].map { mixed(walls[$0.0].id, walls[$0.1].id) } ?? walls[i].id
            var wall = Wall(id: id, start: reversed ? b : a, end: reversed ? a : b,
                            lengthOrigin: measured ? .measured : .deduced, inOutline: inOutline)
            if i < walls.count {
                let below = Double(walls[i].center.y - walls[i].height / 2) - floorY, above = ceilingY - Double(walls[i].center.y + walls[i].height / 2)
                if max(below, above) > 0.05 { wall.gap = WallGap(below: below > 0.05 ? below : 0, above: above > 0.05 ? above : 0) }
            }
            // Parede sem nenhum ponto num scan que tem profundidade é 0% vista, e não "sem dado".
            if hasDepth, i < walls.count {
                let c = fitters[i].coverage()
                (wall.coverage, wall.electricalCoverage) = (c.0 ?? 0, c.1 ?? 0)
                if fits[i].visits > 0 { wall.visits = WallVisits(count: fits[i].visits, spread: fits[i].spread) }
                wall.opposite = checks[i].map { OppositeCheck(wallID: walls[$0.other].id, angle: $0.angle, drift: $0.drift, adjusted: $0.adjusted) }
            }
            return wall
        }
        var result = (loop ?? []).map { wall($0.wall, reversed: $0.reversed, inOutline: true) }
        let inLoop = Set((loop ?? []).map(\.wall))
        result += walls.indices.filter { !inLoop.contains($0) && twin[$0] == nil }.map { wall($0, reversed: false, inOutline: false) }

        let floor = floorPeak.value, ceiling = ceilingPeak.value
        let height = if let floor, let ceiling { Measure(ceiling - floor, .measured) }
                     else { Measure(ceilingY - floorY, .deduced) }
        var roomOpenings: [Opening] = [], unknownPassages = 0
        for (i, w) in walls.enumerated() where twin[i] == nil {
            guard let host = result.first(where: { $0.id == w.id }) else { continue }
            let own = openings.filter { $0.wall == i }.map(\.surface)
            let (found, extra) = refined(own, on: w, host, fits[i], fitters[i], floor: floor ?? floorY, height: height.value)
            roomOpenings += found
            unknownPassages += extra
        }
        // Na ordem em que o RoomPlan entregou: a numeração não muda quando a parede muda.
        let order = Dictionary(surfaces.enumerated().map { ($0.element.id, $0.offset) }) { a, _ in a }
        roomOpenings = roomOpenings.enumerated().sorted { (order[$0.element.id] ?? .max, $0.offset) < (order[$1.element.id] ?? .max, $1.offset) }.map(\.element)
        if unknownPassages > 0 { warnings.append(Opening.passageWarning(unknownPassages)) }

        if loop == nil { warnings.append("O cômodo não fechou. Falta escanear parte das paredes.") }
        let loose = result.count - inLoop.count
        for w in result where w.inOutline && !walls.contains(where: { $0.id == w.id }) {
            guard w.length.value > parameters.cornerGap else { continue }  // ressalto entre dois trechos, e não parede que falta
            warnings.append("Falta a parede \(wallTag(result.firstIndex { $0.id == w.id }!)), de \(String(format: "%.2f", w.length.value).replacingOccurrences(of: ".", with: ",")) m. Ela foi deduzida para fechar o cômodo; confira no local.")
        }
        if loop != nil, loose > 0 { warnings.append("\(loose) parede(s) fora do contorno principal.") }
        let unfitted = walls.indices.filter { twin[$0] == nil && !lines[$0].fitted }.count
        if unfitted > 0 { warnings.append("\(unfitted) parede(s) sem confirmação pela profundidade do LiDAR.") }
        if walls.contains(where: \.isCurved) { warnings.append("Há parede curva, desenhada como reta.") }
        for (i, w) in result.enumerated() {
            // Cada par aparece uma vez só.
            if let o = w.opposite, !o.adjusted, o.drift > 0.03, let j = result.firstIndex(where: { $0.id == o.wallID }), j > i || result[j].opposite?.wallID != w.id {
                warnings.append("As paredes \(wallTag(i)) e \(wallTag(j)) não estão paralelas: \(Int((o.drift * 100).rounded())) cm de diferença na ponta. Confira as diagonais com a trena.")
            }
        }
        let moved = result.enumerated().filter { ($0.element.visits?.spread ?? 0) > 0.04 }
        if let worst = moved.map({ $0.element.visits!.spread }).max() {
            warnings.append("O iPhone perdeu um pouco a posição: parede \(moved.map { wallTag($0.offset) }.joined(separator: ", ")) com até \(Int((worst * 100).rounded())) cm de diferença entre uma passagem e outra. Confira com a trena.")
        }
        let partial = result.indices.filter { result[$0].coverage.map { $0 < 0.7 } ?? false }
        if !partial.isEmpty { warnings.append("Pouco vista: parede \(partial.map(wallTag).joined(separator: ", ")).") }

        var room = Room(name: name, sessionID: sessionID, walls: result, openings: roomOpenings,
                        ceilingHeight: height, isClosed: loop != nil)
        room.floorLevel = floor ?? floorY
        if room.isClosed {
            let polygon = room.outline.map(\.start)
            room.floorCoverage = floorSeen.fraction(inside: polygon)
            room.ceilingCoverage = ceilingSeen.fraction(inside: polygon)
            // O piso não gera aviso: debaixo de móvel é oclusão esperada.
            if let c = room.ceilingCoverage, c < 0.7 { warnings.append("Só \(Int(c * 100))% do teto foi visto.") }
            if let ceiling, let longest = room.outline.max(by: { $0.length.value < $1.length.value }) {
                let (beams, lowered) = finder.beams(ceiling: ceiling, polygon: polygon, axis: longest.direction)
                if !beams.isEmpty { room.beams = beams }
                if lowered > 0.5 { warnings.append("Parte do teto é mais baixa, cerca de \(metres(lowered)) m². O pé-direito é o da parte maior.") }
            }
        }
        room.warnings = warnings
        return (room, drift)
    }

    /// Primeira leitura, com menos pontos: onde cada parede apareceu a cada dois segundos, e a deriva que explica as diferenças.
    private func drift(_ source: some FrameSource, _ fitters: [WallFitter], floorY: Double, ceilingY: Double) async throws -> DriftCorrection? {
        var sparse = parameters
        sparse.pixelStride *= 2
        let slot = 2.0
        var first: Double?
        var walls: [SIMD2<Int>: [Int32]] = [:], levels: [Int: (Peak, Peak)] = [:]
        for try await frame in source.frames() {
            try Task.checkCancellation()
            let start = first ?? frame.timestamp
            first = start
            let k = max(0, Int((frame.timestamp - start) / slot))
            var level = levels[k] ?? (Peak(from: floorY - 0.15, to: floorY + 0.15), Peak(from: ceilingY - 0.5, to: ceilingY + 0.6))
            var found = [[Int32]?](repeating: nil, count: fitters.count)
            frame.forEachPoint(sparse) { point in
                let p = plan(point), y = Double(point.y)
                var near = false
                for i in fitters.indices {
                    guard let (t, face) = fitters[i].offset(p, y) else { continue }
                    near = near || abs(t) < 0.3
                    guard face, abs(t) < parameters.wallBand else { continue }
                    if found[i] == nil { found[i] = walls[SIMD2(k, i)] ?? [Int32](repeating: 0, count: Int((2 * parameters.wallBand / binSize).rounded())) }
                    found[i]![min(found[i]!.count - 1, Int((t + parameters.wallBand) / binSize))] += 1
                }
                if !near { level.0.add(y); level.1.add(y) }
            }
            levels[k] = level
            for i in fitters.indices { if let h = found[i] { walls[SIMD2(k, i)] = h } }
        }
        guard let first, levels.count > 3 else { return nil }
        // Só intervalos com dados: entre duas gravações juntadas pode haver horas.
        // ponytail: sistema denso, até 300 intervalos (10 minutos de gravação). Mais que isso, junta vizinhos.
        let order = levels.keys.sorted(), join = (order.count + 299) / 300
        let slotOf = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset / join) })
        let heads = stride(from: 0, to: order.count, by: join).map { order[$0..<min($0 + join, order.count)] }
        let times = heads.map { first + (Double($0.first! + $0.last!) / 2 + 0.5) * slot }
        let gaps = heads.indices.map { $0 == 0 ? 1 : min(30, Double(heads[$0].first! - heads[$0 - 1].first!)) }
        func sightings(_ peaks: [(Int, Int, Double)]) -> [DriftSolver.Sighting] { peaks.map { .init(slot: slotOf[$0.0]!, mark: $0.1, offset: $0.2) } }
        let seen = walls.sorted { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }.compactMap { key, h in
            histogramPeak(h[...], minimum: 60).map { (key.x, key.y, $0 * binSize - parameters.wallBand) }
        }
        let flat = DriftSolver().solve(sightings(seen), normals: fitters.map(\.normal), gaps: gaps)
        // Piso e teto: o mesmo problema, em pé.
        let floors = order.compactMap { k in levels[k]!.0.value.map { (k, 0, $0) } }, ceilings = order.compactMap { k in levels[k]!.1.value.map { (k, 1, $0) } }
        let middle = [median(floors.map(\.2)), median(ceilings.map(\.2))]
        let up = DriftSolver().solve(sightings((floors + ceilings).map { ($0.0, $0.1, $0.2 - middle[$0.1]) }.filter { abs($0.2) < 0.12 }), normals: [SIMD2(1, 0), SIMD2(1, 0)], gaps: gaps)
        let out = DriftCorrection(times: times, errors: zip(flat, up).map { SIMD3($0, $1.x) })
        return out.largest < 0.25 ? out : nil  // mais que isso não é deriva: é mapa quebrado
    }

    /// Parede do RoomPlan dona do vão. Sem o vínculo, usa a mais próxima.
    private func hostWall(of opening: SurfaceScan.Surface, in walls: [SurfaceScan.Surface]) -> Int? {
        if let i = walls.firstIndex(where: { $0.id == opening.parentID }) { return i }
        let p = plan(opening.center)
        let distances = walls.map { w -> Double in
            let d = simd_normalize(plan(w.xAxis)), v = p - plan(w.center), half = Double(w.width / 2)
            return simd_length(v - d * min(max(simd_dot(v, d), -half), half))
        }
        guard let best = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[best] < 0.3 else { return nil }
        return best
    }

    /// Paredes e pontas soltas de um scan em andamento, para o minimapa.
    public func sketch(_ scan: SurfaceScan) -> (walls: [(SIMD2<Double>, SIMD2<Double>)], openEnds: [SIMD2<Double>]) {
        var lines = scan.surfaces.filter { $0.kind == .wall }.map { w in
            let c = plan(w.center), d = simd_normalize(plan(w.xAxis)) * Double(w.width / 2)
            return WallLine(start: c - d, end: c + d, fitted: false)
        }
        var jogs: [Int: (Int, Int)] = [:]
        let count = 2 * lines.count, partner = joinCorners(&lines, jogs: &jogs).prefix(count), ends = lines.flatMap { [$0.start, $0.end] }
        return (lines.map { ($0.start, $0.end) }, ends.indices.prefix(count).filter { partner[$0] == nil }.map { ends[$0] })
    }

    /// Portas e janelas de uma parede. As bordas saem da profundidade quando há contraste; senão, ficam as do RoomPlan, como dedução.
    /// O segundo valor conta as passagens que só a profundidade viu.
    private func refined(_ surfaces: [SurfaceScan.Surface], on wall: SurfaceScan.Surface, _ host: Wall, _ fit: WallFitter.Fit, _ fitter: WallFitter,
                         floor: Double, height: Double) -> ([Opening], Int) {
        let center = plan(wall.center), d = simd_normalize(plan(wall.xAxis)), half = Double(wall.width / 2)
        let face = fit.line.fitted ? fitter.grid.face { fit.offset + fit.slope * $0 } : nil
        // `s` cresce com o eixo do RoomPlan, a partir do começo dele. A parede do cômodo pode andar no sentido contrário.
        func placed(_ id: UUID, _ kind: Opening.Kind, _ a: Double, _ b: Double, _ bottom: Double, _ top: Double, _ sides: Bool, _ levels: Bool) -> Opening? {
            let ends = [a, b].map { simd_dot(center + d * ($0 - half) - host.start, host.direction) }, length = host.length.value
            // Borda a menos de 4 cm do canto encosta nele, e nada passa da parede.
            func snapped(_ v: Double) -> Double { v < 0.04 ? 0 : v > length - 0.04 ? length : v }
            let from = snapped(ends.min()!), to = snapped(ends.max()!)
            guard to - from > 0.05 else { return nil }
            let sill = kind == .window ? max(0, bottom) : 0
            return Opening(id: id, wallID: host.id, kind: kind, center: (from + to) / 2, width: Measure(to - from, sides ? .measured : .deduced),
                           height: Measure(top - sill, levels ? .measured : .deduced), sill: Measure(sill, levels && kind == .window ? .measured : .deduced))
        }
        var spans: [(along: ClosedRange<Double>, up: ClosedRange<Double>)] = []
        var out: [Opening] = []
        for o in surfaces {
            let kind: Opening.Kind = switch o.kind { case .door: .door; case .window: .window; default: .opening }
            let s = simd_dot(plan(o.center) - center, d) + half, w = Double(o.width / 2)
            var (a, b) = (s - w, s + w), bottom = Double(o.center.y - o.height / 2) - floor, top = Double(o.center.y + o.height / 2) - floor
            if kind != .window { bottom = 0 }
            var sides = false, levels = false
            if let face {
                // As alturas da grade partem do piso do RoomPlan.
                let shift = floor - fitter.bottomY, from = max(bottom, 0.25) + 0.1 + shift, to = top - 0.1 + shift
                // O caixilho fica rente à parede: a profundidade só abre no miolo, e a janela vai até onde o RoomPlan viu.
                // ponytail: 5 cm fixos; caixilho mais fino que isso ainda sai pelo miolo.
                func outer(_ edge: Double?, _ inward: Double) -> Double? { kind == .window && inward > 0.05 ? nil : edge }
                let l = face.edge(near: a, rising: false, vertical: true, from, to), r = face.edge(near: b, rising: true, vertical: true, from, to)
                let left = outer(l, (l ?? a) - a), right = outer(r, b - (r ?? b))
                sides = left != nil && right != nil
                (a, b) = (left ?? a, right ?? b)
                let upper = face.edge(near: top + shift, rising: true, vertical: false, a + 0.1, b - 0.1).map { $0 - shift }.flatMap { outer($0, top - $0) }
                let lower = kind == .window ? face.edge(near: bottom + shift, rising: false, vertical: false, a + 0.1, b - 0.1).map { $0 - shift }.flatMap { outer($0, $0 - bottom) } : bottom
                levels = upper != nil && lower != nil
                (bottom, top) = (lower ?? bottom, upper ?? top)
            }
            guard b > a, top > bottom else { continue }
            // O mesmo vão entregue duas vezes: fica o primeiro. A janela em cima da porta é outra.
            func same(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>) -> Bool {
                min(x.upperBound, y.upperBound) - max(x.lowerBound, y.lowerBound) > 0.5 * min(x.upperBound - x.lowerBound, y.upperBound - y.lowerBound)
            }
            if spans.contains(where: { same($0.along, a...b) && same($0.up, bottom...top) }) { continue }
            guard let opening = placed(o.id, kind, a, b, bottom, top, sides, levels) else { continue }
            spans.append((a...b, bottom...top))
            out.append(opening)
        }
        var extra = 0
        for (a, b) in face?.passages(height: height) ?? [] where !spans.contains(where: { $0.along.overlaps(a - 0.1...b + 0.1) }) {
            guard let opening = placed(Opening.passageID(host.id, extra + 1), .opening, a, b, 0, min(2.1, height), false, false) else { continue }
            out.append(opening)
            extra += 1
        }
        return (out, extra)
    }

    // MARK: Cantos

    /// A mesma parede entregue duas vezes: trechos paralelos, um sobre o outro e a menos de 7 cm, mais finos que qualquer parede.
    /// Devolve a repetida e a que fica.
    private func duplicates(_ lines: [WallLine]) -> [Int: Int] {
        let order = lines.indices.sorted { simd_distance(lines[$0].start, lines[$0].end) > simd_distance(lines[$1].start, lines[$1].end) }
        var twin: [Int: Int] = [:]
        for (n, short) in order.enumerated() {
            twin[short] = order[..<n].first { long in
                guard twin[long] == nil else { return false }
                let l = lines[long], length = simd_distance(l.start, l.end), d = (l.end - l.start) / length
                let ends = [lines[short].start - l.start, lines[short].end - l.start].map { (s: simd_dot($0, d), t: abs(d.x * $0.y - d.y * $0.x)) }
                let inside = min(length, max(ends[0].s, ends[1].s)) - max(0, min(ends[0].s, ends[1].s))
                return ends.allSatisfy { $0.t < 0.07 } && inside > 0.8 * simd_distance(lines[short].start, lines[short].end)
            }
        }
        return twin
    }

    /// Uma sequência de paredes que só não fecha por uma abertura curta, como a ponta de um corredor, ganha a parede que falta.
    /// Devolve, por reta criada, as duas paredes que ela liga.
    private func closeGaps(_ lines: inout [WallLine], _ partner: inout [Int?], jogs: Set<Int>) -> [Int: (Int, Int)] {
        var made: [Int: (Int, Int)] = [:]
        func point(_ e: Int) -> SIMD2<Double> { e % 2 == 0 ? lines[e / 2].start : lines[e / 2].end }
        for a in partner.indices where partner[a] == nil {
            // O ressalto entre dois trechos não conta: ele e as duas pontas são uma parede só.
            var b = a ^ 1, count = 1
            while let next = partner[b] { b = next ^ 1; count += jogs.contains(next / 2) ? 0 : 1 }
            guard count >= 3, b > a else { continue }
            var p = point(a), q = point(b)
            let da = simd_normalize(p - point(a ^ 1)), db = simd_normalize(q - point(b ^ 1)), along = simd_dot(q - p, da)
            // Dois lados de um corredor: o mais curto vai até onde o outro foi visto, e a ponta sai em esquadro.
            if simd_dot(da, db) > 0.985, abs(along) < parameters.maxClosing {
                if along > 0 { p += da * along } else { q -= db * along }
            }
            guard simd_distance(p, q) > 0.05, simd_distance(p, q) <= parameters.maxClosing else { continue }
            if a % 2 == 0 { lines[a / 2].start = p } else { lines[a / 2].end = p }
            if b % 2 == 0 { lines[b / 2].start = q } else { lines[b / 2].end = q }
            made[lines.count] = (a / 2, b / 2)
            partner[a] = 2 * lines.count
            partner[b] = 2 * lines.count + 1
            partner += [a, b]
            lines.append(WallLine(start: p, end: q, fitted: false))
        }
        return made
    }

    /// Identificador da parede deduzida: o mesmo sempre que ela ligar as mesmas duas.
    private func mixed(_ a: UUID, _ b: UUID) -> UUID {
        var out = a.uuid
        withUnsafeMutableBytes(of: &out) { o in withUnsafeBytes(of: b.uuid) { for i in 0..<16 { o[i] ^= $0[i] } } }
        return UUID(uuid: out)
    }

    /// Une as pontas próximas e leva cada par à interseção das retas. A ponta 2i é o início da parede i, e 2i+1 o fim.
    /// Dois trechos paralelos desencontrados, como num pilar, ganham o ressalto entre eles, anotado em `jogs`.
    private func joinCorners(_ lines: inout [WallLine], jogs: inout [Int: (Int, Int)], skipping: Set<Int> = []) -> [Int?] {
        let ends = lines.flatMap { [$0.start, $0.end] }
        var pairs: [(a: Int, b: Int, distance: Double)] = []
        for a in ends.indices where !skipping.contains(a / 2) {
            for b in ends.indices where b > a && b / 2 != a / 2 && !skipping.contains(b / 2) {
                let d = simd_distance(ends[a], ends[b])
                if d <= parameters.cornerGap { pairs.append((a, b, d)) }
            }
        }
        var partner = [Int?](repeating: nil, count: ends.count)
        let original = lines
        for pair in pairs.sorted(by: { ($0.distance, $0.a, $0.b) < ($1.distance, $1.a, $1.b) })
        where partner[pair.a] == nil && partner[pair.b] == nil {
            partner[pair.a] = pair.b
            partner[pair.b] = pair.a
            if let (p, q) = jog(original[pair.a / 2], original[pair.b / 2], near: (ends[pair.a] + ends[pair.b]) / 2) {
                for (end, at) in [(pair.a, p), (pair.b, q)] {
                    if end % 2 == 0 { lines[end / 2].start = at } else { lines[end / 2].end = at }
                    partner[end] = partner.count
                    partner.append(end)
                }
                jogs[lines.count] = (pair.a / 2, pair.b / 2)
                lines.append(WallLine(start: p, end: q, fitted: false))
                continue
            }
            let corner = corner(original[pair.a / 2], original[pair.b / 2], near: (ends[pair.a] + ends[pair.b]) / 2)
            for end in [pair.a, pair.b] {
                if end % 2 == 0 { lines[end / 2].start = corner } else { lines[end / 2].end = corner }
            }
        }
        return partner
    }

    /// As pontas de um ressalto em esquadro, quando as duas retas são quase paralelas e distam 3 cm ou mais.
    private func jog(_ a: WallLine, _ b: WallLine, near middle: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>)? {
        let da = simd_normalize(a.end - a.start), db = simd_normalize(b.end - b.start)
        guard abs(da.x * db.y - da.y * db.x) < 0.05 else { return nil }
        let p = a.start + da * simd_dot(middle - a.start, da), q = b.start + db * simd_dot(middle - b.start, db)
        return simd_distance(p, q) >= 0.03 ? (p, q) : nil
    }

    /// Ponta solta que para a poucos centímetros de outra parede, como numa divisória: encosta nela.
    private func attachLooseEnds(_ lines: inout [WallLine], _ partner: [Int?], skipping: Set<Int>) {
        let still = lines
        for e in partner.indices where partner[e] == nil && !skipping.contains(e / 2) {
            let own = still[e / 2], p = e % 2 == 0 ? own.start : own.end, d = simd_normalize(own.end - own.start)
            let hits = still.indices.compactMap { j -> SIMD2<Double>? in
                let v = still[j].end - still[j].start, length = simd_length(v), cross = d.x * v.y - d.y * v.x, w = still[j].start - p
                guard j != e / 2, length > 0.05, abs(cross) > 0.5 * length else { return nil }
                let t = (w.x * v.y - w.y * v.x) / cross, s = (w.x * d.y - w.y * d.x) / cross
                return abs(t) <= parameters.cornerGap && (0...1).contains(s) ? p + d * t : nil
            }
            guard let hit = hits.min(by: { simd_distance($0, p) < simd_distance($1, p) }) else { continue }
            if e % 2 == 0 { lines[e / 2].start = hit } else { lines[e / 2].end = hit }
        }
    }

    private func corner(_ a: WallLine, _ b: WallLine, near middle: SIMD2<Double>) -> SIMD2<Double> {
        let da = simd_normalize(a.end - a.start), db = simd_normalize(b.end - b.start)
        let cross = da.x * db.y - da.y * db.x
        guard abs(cross) > 0.17 else { return middle }  // menos de 10 graus: a interseção é instável
        let v = b.start - a.start
        let p = a.start + da * ((v.x * db.y - v.y * db.x) / cross)
        return simd_distance(p, middle) < 0.5 ? p : middle
    }

    /// Contorno fechado de maior área, em ordem anti-horária.
    private func largestLoop(_ lines: [WallLine], _ partner: [Int?]) -> [(wall: Int, reversed: Bool)]? {
        var visited = Set<Int>(), best: [(wall: Int, reversed: Bool)]?, bestArea = 0.0
        for first in lines.indices where !visited.contains(first) {
            var loop: [(wall: Int, reversed: Bool)] = [], entry = 2 * first
            while visited.insert(entry / 2).inserted {
                loop.append((entry / 2, entry % 2 == 1))
                guard let next = partner[entry ^ 1] else { loop = []; break }
                entry = next
            }
            guard loop.count >= 3, entry == 2 * first else { continue }
            let area = signedArea(loop.map { $0.reversed ? lines[$0.wall].end : lines[$0.wall].start })
            if abs(area) > bestArea {
                bestArea = abs(area)
                best = area > 0 ? loop : loop.reversed().map { ($0.wall, !$0.reversed) }
            }
        }
        return best
    }
}

struct WallLine {
    var start: SIMD2<Double>
    var end: SIMD2<Double>
    var fitted: Bool
}

private let binSize = 0.002

/// Acumula os pontos perto de uma parede num histograma e ajusta a reta da face.
/// O tamanho não cresce com o scan, e a ordem dos quadros não muda o resultado.
struct WallFitter {
    private let center: SIMD2<Double>, direction: SIMD2<Double>
    let normal: SIMD2<Double>
    private let height: Double
    private let half: Double, yRange: ClosedRange<Double>
    private let holes: [(s: ClosedRange<Double>, y: ClosedRange<Double>)]
    private let parameters: ProcessingParameters
    private let columns: Int, bins: Int
    private let columnSize = 0.05
    /// Um histograma por passagem do sensor: a parede vista de novo não se mistura com a primeira vez, que pode ter saído deslocada.
    private var visits: [[Int32]] = []
    private var now = 0.0, last = -Double.infinity
    private(set) var grid: WallGrid
    let bottomY: Double
    private let cellColumns: Int, cellRows: Int
    private var seen: [Int32], frontal: [Int32]

    init(_ wall: SurfaceScan.Surface, openings: [SurfaceScan.Surface], floorY: Double, ceilingY: Double,
         _ p: ProcessingParameters) {
        let center = plan(wall.center), direction = simd_normalize(plan(wall.xAxis))
        self.center = center
        self.direction = direction
        normal = SIMD2(-direction.y, direction.x)
        half = Double(wall.width / 2)
        let bottom = floorY + p.baseboardBand
        yRange = bottom...max(bottom, ceilingY - p.ceilingBand)
        holes = openings.map { o in
            let s = simd_dot(plan(o.center) - center, direction), y = Double(o.center.y)
            let w = Double(o.width / 2) + p.edgeMargin, h = Double(o.height / 2) + p.edgeMargin
            return (s - w...s + w, y - h...y + h)
        }
        parameters = p
        columns = max(1, Int((2 * half / columnSize).rounded(.up)))
        bins = Int((2 * p.wallBand / binSize).rounded())
        grid = WallGrid(half: half, bottom: floorY, height: ceilingY - floorY, band: p.wallBand)
        bottomY = floorY
        cellColumns = max(1, Int((2 * half / p.coverageCell).rounded()))
        cellRows = max(1, Int(((ceilingY - floorY) / p.coverageCell).rounded()))
        seen = Array(repeating: 0, count: cellColumns * cellRows)
        frontal = seen
        height = ceilingY - floorY
    }

    /// Distância à face, e se o ponto cai na parte que serve para medir. Nulo longe do comprimento da parede.
    func offset(_ p: SIMD2<Double>, _ y: Double) -> (Double, Bool)? {
        let v = p - center, t = simd_dot(v, normal), s = simd_dot(v, direction)
        guard abs(s) < half + 0.3 else { return nil }
        return (t, abs(s) < half - parameters.edgeMargin && yRange.contains(y) && !holes.contains { $0.s.contains(s) && $0.y.contains(y) })
    }

    /// Avisa a hora do próximo quadro.
    mutating func begin(_ time: Double) { now = time }

    /// Devolve a distância do ponto à reta da parede.
    mutating func add(_ p: SIMD2<Double>, _ y: Double, _ camera: SIMD3<Double>) -> Double {
        let v = p - center, t = simd_dot(v, normal), distance = abs(t)
        guard distance < parameters.wallBand else {
            // Bateu depois da parede: o raio passou por um vão.
            let from = simd_dot(SIMD2(camera.x, camera.y) - center, normal)
            if from * t < 0, abs(from) > 0.2, distance < 6 {
                let k = from / (from - t), at = SIMD2(camera.x, camera.y) + (p - SIMD2(camera.x, camera.y)) * k
                grid.pass(simd_dot(at - center, direction), camera.z + (y - camera.z) * k)
            }
            return distance
        }
        let s = simd_dot(v, direction)
        grid.hit(s, y, t)
        if abs(s) < half, y >= bottomY, y < bottomY + height {
            let cell = cellIndex(s, y), ray = SIMD3(p, y) - camera, range = simd_length(ray)
            seen[cell] += 1
            if parameters.electricalDistance.contains(range),
               abs(simd_dot(SIMD2(ray.x, ray.y), normal)) / range >= parameters.electricalMinCosine { frontal[cell] += 1 }
        }
        guard yRange.contains(y), abs(s) < half - parameters.edgeMargin,
              !holes.contains(where: { $0.s.contains(s) && $0.y.contains(y) }) else { return distance }
        let column = min(columns - 1, Int((s + half) / columnSize))
        // Depois de alguns segundos fora de vista, é outra passagem.
        if visits.isEmpty || (now - last > parameters.visitGap && visits.count < 16) { visits.append(Array(repeating: 0, count: columns * bins)) }
        last = now
        visits[visits.count - 1][column * bins + min(bins - 1, Int((t + parameters.wallBand) / binSize))] += 1
        return distance
    }

    private func cellIndex(_ s: Double, _ y: Double) -> Int {
        let c = min(cellColumns - 1, Int((s + half) / (2 * half) * Double(cellColumns)))
        return min(cellRows - 1, Int((y - bottomY) / height * Double(cellRows))) * cellColumns + c
    }

    /// Fração das células vistas e das vistas de frente e de perto. As que caem num vão não contam.
    func coverage() -> (Double?, Double?) {
        guard seen.contains(where: { $0 > 0 }) else { return (nil, nil) }
        var total = 0, any = 0, near = 0
        for r in 0..<cellRows {
            for c in 0..<cellColumns {
                let s = (Double(c) + 0.5) / Double(cellColumns) * 2 * half - half
                let y = bottomY + (Double(r) + 0.5) / Double(cellRows) * height
                if holes.contains(where: { $0.s.contains(s) && $0.y.contains(y) }) { continue }
                total += 1
                if seen[r * cellColumns + c] >= parameters.minCellPoints { any += 1 }
                if frontal[r * cellColumns + c] >= parameters.minCellPoints { near += 1 }
            }
        }
        return total == 0 ? (nil, nil) : (Double(any) / Double(total), Double(near) / Double(total))
    }

    struct Fit {
        var line: WallLine
        /// Distância da face ao plano do RoomPlan no meio da parede, e quanto ela muda por metro.
        var offset = 0.0, slope = 0.0
        /// Passagens que viram a parede bem, e a maior diferença de posição entre elas.
        var visits = 0, spread = 0.0
    }

    func fit() -> Fit {
        var fit = Fit(line: WallLine(start: center - direction * half, end: center + direction * half, fitted: false))
        func columnPeaks(_ counts: [Int32]) -> [Int: Double] {
            var out: [Int: Double] = [:]
            for c in 0..<columns {
                if let peak = histogramPeak(counts[c * bins..<(c + 1) * bins], minimum: parameters.minColumnPoints) { out[c] = peak * binSize - parameters.wallBand }
            }
            return out
        }
        var passes = visits.map(columnPeaks).filter { $0.count >= 4 }
        // Coluna que nenhuma passagem viu o bastante sozinha, mas que as passagens juntas viram.
        let seen = Set(passes.flatMap(\.keys))
        if visits.count > 1 {
            var sum = visits[0]
            for v in visits.dropFirst() { for i in sum.indices { sum[i] += v[i] } }
            let rest = columnPeaks(sum).filter { !seen.contains($0.key) }
            if !rest.isEmpty { passes.append(rest) }
        } else if passes.isEmpty, let only = visits.first.map(columnPeaks) { passes = [only] }
        guard Double(Set(passes.flatMap(\.keys)).count) >= Double(columns) * parameters.minColumnCoverage, passes.contains(where: { !$0.isEmpty }) else { return fit }
        func position(_ c: Int) -> Double { (Double(c) + 0.5) * columnSize - half }

        // Theil-Sen: aguenta até 29% de colunas tomadas por quadro, cortina ou móvel. Os pares saem da mesma passagem:
        // entre duas, a diferença seria a deriva do aparelho, e não a inclinação da parede.
        var slopes: [Double] = []
        for pass in passes {
            let k = pass.keys.sorted()
            for i in k.indices { for j in k.indices where Double(k[j] - k[i]) * columnSize > 0.25 { slopes.append((pass[k[j]]! - pass[k[i]]!) / (Double(k[j] - k[i]) * columnSize)) } }
        }
        let columnsSeen = passes.flatMap(\.keys)
        let slope = Double(columnsSeen.max()! - columnsSeen.min()!) * columnSize > 0.5 ? median(slopes) : 0
        guard abs(slope) < 0.1 else { return fit }  // mais de 6 graus de diferença: não é a mesma parede
        // Cada passagem vale igual em cada coluna, por mais tempo que o usuário tenha ficado parado numa delas.
        let offset = median(passes.flatMap { $0.map { $0.value - slope * position($0.key) } })
        for i in 0..<min(seen.isEmpty ? 0 : visits.count, passes.count) {
            for j in 0..<i {
                let common = passes[i].compactMap { c, t in passes[j][c].map { t - $0 } }
                if common.count >= min(8, columns / 3 + 1) { fit.spread = max(fit.spread, abs(median(common))) }
            }
        }
        fit.visits = visits.map(columnPeaks).filter { $0.count >= 4 }.count
        fit.offset = offset
        fit.slope = slope
        fit.line.start += normal * (offset - slope * half)
        fit.line.end += normal * (offset + slope * half)
        fit.line.fitted = true
        return fit
    }
}

/// Células do piso ou do teto vistas pela profundidade.
struct PlaneCoverage {
    private let low: SIMD2<Double>, cell: Double, columns: Int, rows: Int, minimum: Int32
    private var counts: [Int32]
    init(_ low: SIMD2<Double>, _ high: SIMD2<Double>, _ p: ProcessingParameters) {
        self.low = low
        cell = p.coverageCell
        minimum = p.minCellPoints
        columns = max(1, Int(((high.x - low.x) / cell).rounded(.up)))
        rows = max(1, Int(((high.y - low.y) / cell).rounded(.up)))
        counts = Array(repeating: 0, count: columns * rows)
    }
    mutating func add(_ p: SIMD2<Double>) {
        let q = ((p - low) / cell).rounded(.down)
        guard q.x >= 0, q.y >= 0, q.x < Double(columns), q.y < Double(rows) else { return }
        counts[Int(q.y) * columns + Int(q.x)] += 1
    }
    func fraction(inside polygon: [SIMD2<Double>]) -> Double? {
        guard counts.contains(where: { $0 > 0 }) else { return nil }
        var total = 0, seen = 0
        for r in 0..<rows {
            for c in 0..<columns where contains(polygon, low + SIMD2(Double(c) + 0.5, Double(r) + 0.5) * cell) {
                total += 1
                if counts[r * columns + c] >= minimum { seen += 1 }
            }
        }
        return total == 0 ? nil : Double(seen) / Double(total)
    }
}

func contains(_ polygon: [SIMD2<Double>], _ p: SIMD2<Double>) -> Bool {
    var inside = false
    for e in polygon.indices {
        let a = polygon[e], b = polygon[(e + 1) % polygon.count]
        if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
    }
    return inside
}

/// Altura mais frequente numa faixa (piso ou teto).
struct Peak {
    private let base: Double
    private var counts: [Int32]
    init(from low: Double, to high: Double) {
        base = low
        counts = Array(repeating: 0, count: Int(((high - low) / binSize).rounded()))
    }
    mutating func add(_ y: Double) {
        let i = Int(((y - base) / binSize).rounded(.down))
        if counts.indices.contains(i) { counts[i] += 1 }
    }
    var value: Double? { histogramPeak(counts[...], minimum: 500).map { base + $0 * binSize } }
}

/// Posição do pico, em unidades de compartimento: centro de massa da janela de 17 (3,4 cm) com mais pontos.
private func histogramPeak(_ counts: ArraySlice<Int32>, minimum: Int) -> Double? {
    let c = Array(counts), window = 17
    guard c.count >= window else { return nil }
    var sum = c[0..<window].reduce(0) { $0 + Int($1) }
    var best = sum, start = 0
    for i in 1...(c.count - window) {
        sum += Int(c[i + window - 1]) - Int(c[i - 1])
        if sum > best { (best, start) = (sum, i) }
    }
    guard best >= minimum else { return nil }
    let moment = (start..<start + window).reduce(0.0) { $0 + (Double($1) + 0.5) * Double(c[$1]) }
    return moment / Double(best)
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 0 }
    let v = values.sorted(), m = v.count / 2
    return v.count % 2 == 1 ? v[m] : (v[m - 1] + v[m]) / 2
}

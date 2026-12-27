import Foundation
import simd

/// Transforma as superfícies do RoomPlan e a profundidade da sessão num cômodo com cotas.
public struct RoomProcessor: Sendable {
    public var parameters: ProcessingParameters
    public init(parameters: ProcessingParameters = .init()) { self.parameters = parameters }

    public func process(_ scan: SurfaceScan, frames source: some FrameSource, name: String,
                        sessionID: UUID? = nil) async throws -> Room {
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

        var floorSeen = PlaneCoverage(low, high, parameters), ceilingSeen = floorSeen

        for try await frame in source.frames() {
            try Task.checkCancellation()
            let camera = SIMD3(plan(SIMD3(frame.pose[3][0], frame.pose[3][1], frame.pose[3][2])), Double(frame.pose[3][1]))
            frame.forEachPoint(parameters) { point in
                let p = plan(point), y = Double(point.y)
                var nearest = Double.infinity
                for i in fitters.indices { nearest = min(nearest, fitters[i].add(p, y, camera)) }
                if abs(y - floorY) < 0.15 { floorSeen.add(p) }
                if y > ceilingY - 0.5 { ceilingSeen.add(p) }  // inclui forro rebaixado
                // Longe das paredes, para rodapé e sanca não entrarem no pé-direito.
                if nearest > 0.3, p.x > low.x, p.y > low.y, p.x < high.x, p.y < high.y {
                    floorPeak.add(y)
                    ceilingPeak.add(y)
                }
            }
        }

        var lines = fitters.map { $0.fit() }
        let hasDepth = fitters.contains { $0.coverage().0 != nil }
        let twin = duplicates(lines)
        for i in openings.indices { while let kept = twin[openings[i].wall] { openings[i].wall = kept } }
        var partner = joinCorners(&lines, skipping: Set(twin.keys))
        let closing = closeGaps(&lines, &partner)
        let loop = largestLoop(lines, partner)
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
            }
            return wall
        }
        var result = (loop ?? []).map { wall($0.wall, reversed: $0.reversed, inOutline: true) }
        let inLoop = Set((loop ?? []).map(\.wall))
        result += walls.indices.filter { !inLoop.contains($0) && twin[$0] == nil }.map { wall($0, reversed: false, inOutline: false) }

        let floor = floorPeak.value, ceiling = ceilingPeak.value
        let height = if let floor, let ceiling { Measure(ceiling - floor, .measured) }
                     else { Measure(ceilingY - floorY, .deduced) }
        let roomOpenings = openings.compactMap { o -> Opening? in
            guard let host = result.first(where: { $0.id == walls[o.wall].id }) else { return nil }
            let kind: Opening.Kind = switch o.surface.kind {
                case .door: .door
                case .window: .window
                default: .opening
            }
            let sill = Double(o.surface.center.y - o.surface.height / 2) - (floor ?? floorY)
            return Opening(id: o.surface.id, wallID: host.id, kind: kind,
                           center: simd_dot(plan(o.surface.center) - host.start, host.direction),
                           width: Measure(Double(o.surface.width), .deduced),
                           height: Measure(Double(o.surface.height), .deduced),
                           sill: Measure(kind == .window ? max(0, sill) : 0, .deduced))
        }

        if loop == nil { warnings.append("O cômodo não fechou. Falta escanear parte das paredes.") }
        let loose = result.count - inLoop.count
        for w in result where w.inOutline && !walls.contains(where: { $0.id == w.id }) {
            warnings.append("Falta a parede \(wallTag(result.firstIndex { $0.id == w.id }!)), de \(String(format: "%.2f", w.length.value).replacingOccurrences(of: ".", with: ",")) m. Ela foi deduzida para fechar o cômodo; confira no local.")
        }
        if loop != nil, loose > 0 { warnings.append("\(loose) parede(s) fora do contorno principal.") }
        let unfitted = walls.indices.filter { twin[$0] == nil && !lines[$0].fitted }.count
        if unfitted > 0 { warnings.append("\(unfitted) parede(s) sem confirmação pela profundidade do LiDAR.") }
        if walls.contains(where: \.isCurved) { warnings.append("Há parede curva, desenhada como reta.") }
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
        }
        room.warnings = warnings
        return room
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
        let partner = joinCorners(&lines), ends = lines.flatMap { [$0.start, $0.end] }
        return (lines.map { ($0.start, $0.end) }, ends.indices.filter { partner[$0] == nil }.map { ends[$0] })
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
    private func closeGaps(_ lines: inout [WallLine], _ partner: inout [Int?]) -> [Int: (Int, Int)] {
        var made: [Int: (Int, Int)] = [:]
        func point(_ e: Int) -> SIMD2<Double> { e % 2 == 0 ? lines[e / 2].start : lines[e / 2].end }
        for a in partner.indices where partner[a] == nil {
            var b = a ^ 1, count = 1
            while let next = partner[b] { b = next ^ 1; count += 1 }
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
    private func joinCorners(_ lines: inout [WallLine], skipping: Set<Int> = []) -> [Int?] {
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
            let corner = corner(original[pair.a / 2], original[pair.b / 2], near: (ends[pair.a] + ends[pair.b]) / 2)
            for end in [pair.a, pair.b] {
                if end % 2 == 0 { lines[end / 2].start = corner } else { lines[end / 2].end = corner }
            }
        }
        return partner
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
    private let center: SIMD2<Double>, direction: SIMD2<Double>, normal: SIMD2<Double>
    private let height: Double
    private let half: Double, yRange: ClosedRange<Double>
    private let holes: [(s: ClosedRange<Double>, y: ClosedRange<Double>)]
    private let parameters: ProcessingParameters
    private let columns: Int, bins: Int
    private let columnSize = 0.05
    private var counts: [Int32]
    private let bottomY: Double, cellColumns: Int, cellRows: Int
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
        counts = Array(repeating: 0, count: columns * bins)
        bottomY = floorY
        cellColumns = max(1, Int((2 * half / p.coverageCell).rounded()))
        cellRows = max(1, Int(((ceilingY - floorY) / p.coverageCell).rounded()))
        seen = Array(repeating: 0, count: cellColumns * cellRows)
        frontal = seen
        height = ceilingY - floorY
    }

    /// Devolve a distância do ponto à reta da parede.
    mutating func add(_ p: SIMD2<Double>, _ y: Double, _ camera: SIMD3<Double>) -> Double {
        let v = p - center, t = simd_dot(v, normal), distance = abs(t)
        guard distance < parameters.wallBand else { return distance }
        let s = simd_dot(v, direction)
        if abs(s) < half, y >= bottomY, y < bottomY + height {
            let cell = cellIndex(s, y), ray = SIMD3(p, y) - camera, range = simd_length(ray)
            seen[cell] += 1
            if parameters.electricalDistance.contains(range),
               abs(simd_dot(SIMD2(ray.x, ray.y), normal)) / range >= parameters.electricalMinCosine { frontal[cell] += 1 }
        }
        guard yRange.contains(y), abs(s) < half - parameters.edgeMargin,
              !holes.contains(where: { $0.s.contains(s) && $0.y.contains(y) }) else { return distance }
        let column = min(columns - 1, Int((s + half) / columnSize))
        counts[column * bins + min(bins - 1, Int((t + parameters.wallBand) / binSize))] += 1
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

    func fit() -> WallLine {
        var line = WallLine(start: center - direction * half, end: center + direction * half, fitted: false)
        var samples: [(s: Double, t: Double)] = []
        for c in 0..<columns {
            if let peak = histogramPeak(counts[c * bins..<(c + 1) * bins], minimum: parameters.minColumnPoints) {
                samples.append(((Double(c) + 0.5) * columnSize - half, peak * binSize - parameters.wallBand))
            }
        }
        guard Double(samples.count) >= Double(columns) * parameters.minColumnCoverage else { return line }
        // Theil-Sen: aguenta até 29% de colunas tomadas por quadro, cortina ou móvel.
        var slope = 0.0
        if let first = samples.first, let last = samples.last, last.s - first.s > 0.5 {
            var slopes: [Double] = []
            for i in samples.indices {
                for j in samples.indices where samples[j].s - samples[i].s > 0.25 {
                    slopes.append((samples[j].t - samples[i].t) / (samples[j].s - samples[i].s))
                }
            }
            slope = median(slopes)
        }
        guard abs(slope) < 0.1 else { return line }  // mais de 6 graus de diferença: não é a mesma parede
        let offset = median(samples.map { $0.t - slope * $0.s })
        line.start += normal * (offset - slope * half)
        line.end += normal * (offset + slope * half)
        line.fitted = true
        return line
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

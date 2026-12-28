import Foundation
import simd

// Continuação de um cômodo: uma segunda gravação, feita no mesmo sistema de coordenadas, completa a primeira.

extension GravityTransform {
    /// O mesmo movimento no mundo do ARKit, com Y para cima.
    var world: simd_float4x4 {
        let c = Float(cos(yaw)), s = Float(sin(yaw))
        return simd_float4x4(columns: (SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0),
                                       SIMD4(Float(translation.x), Float(translation.z), -Float(translation.y), 1)))
    }
}

extension SurfaceScan {
    public func transformed(by t: GravityTransform) -> SurfaceScan { transformed(by: t.world) }
    func transformed(by m: simd_float4x4) -> SurfaceScan {
        SurfaceScan(surfaces: surfaces.map { s in
            var s = s
            let c = m * SIMD4(s.center, 1), x = m * SIMD4(s.xAxis, 0)
            s.center = SIMD3(c.x, c.y, c.z)
            s.xAxis = SIMD3(x.x, x.y, x.z)
            return s
        })
    }

    /// Soma outro scan nas mesmas coordenadas. O que já existia mantém o identificador, que liga às edições do usuário.
    /// Os trechos da mesma parede viram um só, do começo do primeiro ao fim do último.
    // ponytail: a união só cresce; uma parede que o primeiro scan esticou demais não encolhe. Se acontecer, comparar com a cobertura.
    public func merged(with other: SurfaceScan) -> SurfaceScan {
        var walls = surfaces.filter { $0.kind == .wall }, openings = surfaces.filter { $0.kind != .wall }
        var host: [UUID: UUID] = [:]  // parede absorvida -> parede que ficou
        for new in other.surfaces where new.kind == .wall {
            var grown = new
            for old in walls where old.isSameWall(as: grown) {
                walls.removeAll { $0.id == old.id }
                host[grown.id] = old.id
                grown = old.union(grown)
            }
            walls.append(grown)
        }
        func final(_ id: UUID?) -> UUID? {
            var id = id, seen = Set<UUID>()  // identificador repetido nos dois scans não pode virar laço
            while let current = id, let next = host[current], seen.insert(current).inserted { id = next }
            return id
        }
        for new in other.surfaces where new.kind != .wall {
            let known = openings.contains { old in
                simd_distance(plan(old.center), plan(new.center)) < Double(max(old.width, new.width)) / 2
                    && abs(simd_dot(simd_normalize(plan(old.xAxis)), simd_normalize(plan(new.xAxis)))) > 0.9
            }
            if !known { openings.append(new) }
        }
        for i in openings.indices { openings[i].parentID = final(openings[i].parentID) }
        return SurfaceScan(surfaces: walls + openings)
    }
}

extension SurfaceScan {
    /// Altura do piso segundo o RoomPlan.
    var floor: Double? {
        let bottoms = surfaces.filter { $0.kind == .wall }.map { Double($0.center.y - $0.height / 2) }
        return bottoms.isEmpty ? nil : median(bottoms)
    }

    /// Encaixes possíveis deste scan em outro, dos que mais casam paredes e vãos para os que menos casam.
    /// Um canto (duas paredes em ângulo) de cada lado basta para propor um encaixe.
    func placements(in other: SurfaceScan) -> [GravityTransform] {
        typealias Line = (c: SIMD2<Double>, d: SIMD2<Double>, half: Double)
        func lines(_ s: SurfaceScan) -> [Line] {
            s.surfaces.filter { $0.kind == .wall && !$0.isCurved && $0.width > 0.6 }.sorted { $0.width > $1.width }.prefix(14)
                .map { (plan($0.center), simd_normalize(plan($0.xAxis)), Double($0.width) / 2) }
        }
        func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
        func corner(_ a: Line, _ b: Line) -> SIMD2<Double> { a.c + a.d * (cross(b.c - a.c, b.d) / cross(a.d, b.d)) }
        let new = lines(self), old = lines(other)
        let holes = surfaces.filter { $0.kind != .wall }.map { plan($0.center) }, known = other.surfaces.filter { $0.kind != .wall }.map { plan($0.center) }
        guard let low = floor, let base = other.floor else { return [] }

        func score(_ t: GravityTransform) -> Double {
            var sum = 0.0
            for w in new {
                let c = t(w.c), d = t(w.c + w.d) - c
                sum += old.map { o in
                    guard abs(cross(d, o.d)) < 0.05, abs(cross(o.d, c - o.c)) < 0.12 else { return 0 }
                    let s = simd_dot(c - o.c, o.d)
                    return max(0, min(o.half, s + w.half) - max(-o.half, s - w.half))
                }.max() ?? 0
            }
            return sum + Double(holes.filter { h in known.contains { simd_distance($0, t(h)) < 0.25 } }.count)
        }
        var found: [(t: GravityTransform, score: Double)] = []
        for i in new.indices { for j in new.indices where j > i && abs(cross(new[i].d, new[j].d)) > 0.5 {
            let p = corner(new[i], new[j])
            for k in old.indices { for l in old.indices where l != k && abs(cross(old[k].d, old[l].d)) > 0.5 {
                let q = corner(old[k], old[l])
                for side in [1.0, -1] {
                    let a = new[i].d, b = old[k].d * side, yaw = atan2(cross(a, b), simd_dot(a, b)), turn = GravityTransform(yaw: yaw)
                    let r = turn(new[j].d)
                    guard abs(cross(r, old[l].d)) < 0.05 else { continue }
                    let shift = q - turn(p)
                    found.append((GravityTransform(yaw: yaw, translation: SIMD3(shift, base - low)), 0))
                }
            } }
        } }
        for i in found.indices { found[i].score = score(found[i].t) }
        var best: [GravityTransform] = []
        for f in found.sorted(by: { $0.score > $1.score }) where best.count < 6 {
            if !best.contains(where: { simd_distance($0.translation, f.t.translation) < 0.3 && abs(remainder($0.yaw - f.t.yaw, 2 * .pi)) < 0.1 }) { best.append(f.t) }
        }
        return best
    }
}

extension SurfaceScan.Surface {
    private var direction: SIMD2<Double> { simd_normalize(plan(xAxis)) }

    /// Mesma direção, mesmo plano, e trechos que se tocam. 12 cm separa as duas faces de uma parede comum.
    fileprivate func isSameWall(as o: Self) -> Bool {
        let d = direction, v = plan(o.center) - plan(center)
        guard !isCurved, !o.isCurved, abs(simd_dot(d, o.direction)) > 0.985, abs(d.x * v.y - d.y * v.x) < 0.12 else { return false }
        return abs(simd_dot(v, d)) - Double(width + o.width) / 2 < 0.3
    }

    /// Na reta e com o identificador desta.
    fileprivate func union(_ o: Self) -> Self {
        let d = direction, s = simd_dot(plan(o.center) - plan(center), d)
        let low = min(-Double(width) / 2, s - Double(o.width) / 2), high = max(Double(width) / 2, s + Double(o.width) / 2)
        let bottom = min(center.y - height / 2, o.center.y - o.height / 2), top = max(center.y + height / 2, o.center.y + o.height / 2)
        let c = plan(center) + d * ((low + high) / 2)
        var out = self
        out.center = SIMD3(Float(c.x), (bottom + top) / 2, -Float(c.y))
        out.width = Float(high - low)
        out.height = top - bottom
        return out
    }
}

extension Room {
    /// Passa para este cômodo, refeito a partir da gravação completa, o que o usuário editou em `old`.
    func keepingEdits(of old: Room) -> Room {
        var room = self
        room.id = old.id
        room.name = old.name
        room.hasPlasterCeiling = old.hasPlasterCeiling
        room.plasterDrop = old.plasterDrop
        room.mouldingHeight = old.mouldingHeight
        room.replacedPlacement = old.replacedPlacement
        room.placement = old.placement  // a gravação juntada usa as coordenadas da primeira
        room.notes = old.notes
        room.stairs = old.stairs
        if old.ceilingHeight.origin == .manual { room.ceilingHeight = old.ceilingHeight }
        for i in room.walls.indices { room.walls[i].tapeLength = old.walls.first { $0.id == walls[i].id }?.tapeLength }
        for i in room.walls.indices { room.walls[i].gap?.answer = old.walls.first { $0.id == walls[i].id }?.gap?.answer }
        for i in room.walls.indices { room.walls[i].thickness = old.walls.first { $0.id == walls[i].id }?.thickness }
        room.beams = keptBeams(old.beams ?? [])
        room.keepPassages(of: old)
        for i in room.openings.indices {
            guard let before = old.openings.first(where: { $0.id == room.openings[i].id }) else { continue }
            room.openings[i].kind = before.kind
            room.openings[i].swing = before.swing
            // A dobradiça é contada do início da parede, que pode ter trocado de lado.
            if let a = old.walls.first(where: { $0.id == before.wallID }), let b = walls.first(where: { $0.id == room.openings[i].wallID }), simd_dot(a.direction, b.direction) < 0 {
                room.openings[i].swing?.hingeAtStart.toggle()
            }
            for part in [\Opening.width, \.height, \.sill] where before[keyPath: part].origin == .manual { room.openings[i][keyPath: part] = before[keyPath: part] }
        }
        // A parede pode ter crescido ou invertido o sentido: o ponto volta pela posição, e não pela distância ao canto.
        let kept = old.electricalPoints.map { point -> ElectricalPoint in
            guard let p = point.position(in: old), point.wallID != nil else { return point }
            let nearest = walls.min { $0.distance(to: p) < $1.distance(to: p) }
            guard let wall = walls.first(where: { $0.id == point.wallID }) ?? nearest else { return point }
            var point = point
            point.wallID = wall.id
            point.along = min(max(simd_dot(p - wall.start, wall.direction), 0), wall.length.value)
            return point
        }
        let added = electricalPoints.filter { new in
            guard let p = new.position(in: self) else { return true }
            return !kept.contains { k in
                k.kind == new.kind && abs(k.height.value - new.height.value) < 0.1 && k.position(in: room).map { simd_distance($0, p) < 0.1 } == true
            }
        }
        room.electricalPoints = kept + added
        return room
    }
}

extension Room {
    /// A resposta do usuário vale para a viga mais próxima, uma para uma. A que ele confirmou ou digitou fica, mesmo que o sensor não a veja desta vez.
    private func keptBeams(_ old: [Beam]) -> [Beam]? {
        var new = beams ?? []
        func middle(_ b: Beam) -> SIMD2<Double> { (b.start + b.end) / 2 }
        let answered = old.filter { $0.status != .pending }
        let pairs = new.indices.flatMap { i in answered.indices.map { (i, $0, simd_distance(middle(new[i]), middle(answered[$0]))) } }
            .filter { $0.2 < 0.5 && abs(simd_dot(new[$0.0].direction, answered[$0.1].direction)) > 0.9 }.sorted { $0.2 < $1.2 }
        var done = Set<Int>(), used = Set<Int>()
        for (i, k, _) in pairs where !done.contains(i) && !used.contains(k) {
            done.insert(i)
            used.insert(k)
            new[i].status = answered[k].status
            if answered[k].width.origin == .manual { new[i].width = answered[k].width }
            if answered[k].drop.origin == .manual { new[i].drop = answered[k].drop }
        }
        new += answered.indices.filter { !used.contains($0) && answered[$0].status == .confirmed }.map { answered[$0] }
        return new.isEmpty ? nil : new
    }

    /// O número da passagem que só o LiDAR viu muda de uma medição para outra: quem as liga é a posição.
    /// A que o usuário apagou não volta, e a que ele editou não some.
    fileprivate mutating func keepPassages(of old: Room) {
        dismissedOpenings = old.dismissedOpenings
        var rest = old.openings.filter(\.isPassage), used = Set(rest.map(\.id)), out: [Opening] = []
        for var o in openings where o.isPassage {
            guard let p = position(of: o), !(dismissedOpenings ?? []).contains(where: { simd_distance($0, p) < 0.4 }) else { continue }
            let near = rest.indices.filter { rest[$0].wallID == o.wallID }.compactMap { i in old.position(of: rest[i]).map { (i, simd_distance($0, p)) } }.min { $0.1 < $1.1 }
            if let near, near.1 < 0.4 { o.id = rest.remove(at: near.0).id }
            else { o.id = (1...).lazy.map { Opening.passageID(o.wallID, $0) }.first { !used.contains($0) }! }
            used.insert(o.id)
            out.append(o)
        }
        for var o in rest where o.kind != .opening || [o.width, o.height, o.sill].contains(where: { $0.origin == .manual }) {
            guard let p = old.position(of: o), let w = walls.first(where: { $0.id == o.wallID }) else { continue }
            o.center = simd_dot(p - w.start, w.direction)
            if o.center > 0, o.center < w.length.value { out.append(o) }
        }
        openings = openings.filter { !$0.isPassage } + out
        warnings.removeAll { $0.hasSuffix(Opening.passageWarningEnd) }
        if !out.isEmpty { warnings.insert(Opening.passageWarning(out.count), at: 0) }
    }

    private func position(of o: Opening) -> SIMD2<Double>? { walls.first { $0.id == o.wallID }.map { $0.start + $0.direction * o.center } }

    /// Apaga vãos e lembra onde estavam, para não voltarem na próxima medição.
    public mutating func removeOpenings(at offsets: IndexSet) {
        dismissedOpenings = (dismissedOpenings ?? []) + offsets.compactMap { position(of: openings[$0]) }
        for i in offsets.sorted(by: >) { openings.remove(at: i) }
    }
}

extension Opening {
    /// Vão que o RoomPlan não entregou. O identificador é o da parede com um número no fim.
    static func passageID(_ wall: UUID, _ n: Int) -> UUID {
        var id = wall.uuid
        id.14 ^= 1
        id.15 ^= UInt8(truncatingIfNeeded: n)
        return UUID(uuid: id)
    }
    var isPassage: Bool { withUnsafeBytes(of: id.uuid) { a in withUnsafeBytes(of: wallID.uuid) { b in a.prefix(14).elementsEqual(b.prefix(14)) && a[14] == b[14] ^ 1 } } }
    fileprivate static let passageWarningEnd = "vão(s) que só o LiDAR viu. Confira se é porta, janela ou passagem."
    static func passageWarning(_ n: Int) -> String { "\(n) \(passageWarningEnd)" }
}

extension Wall {
    fileprivate func distance(to p: SIMD2<Double>) -> Double {
        simd_distance(p, start + direction * min(max(simd_dot(p - start, direction), 0), length.value))
    }
}

extension RecordedSession {
    /// Há mapa para o aparelho se localizar e quadros para medir de novo.
    public var canContinue: Bool {
        FileManager.default.fileExists(atPath: url.appending(path: "worldmap").path) && ((try? frameCount()) ?? 0) > 0
    }

    /// Origem e primeiro quadro válido. As gravações feitas antes de o app anotar a origem mostram o salto nos próprios quadros.
    func start() throws -> (origin: GravityTransform, frame: Int) {
        if let origin = manifest.origin { return (origin, 0) }
        var tracker = OriginTracker(toZero: true)
        for (i, line) in try poseLines().prefix(50).enumerated() where line.pose.count == 16 {
            let p = line.pose
            tracker.add(simd_float4x4(columns: (SIMD4(p[0..<4]), SIMD4(p[4..<8]), SIMD4(p[8..<12]), SIMD4(p[12..<16]))), at: line.timestamp)
            if tracker.jumps > 0 { return (tracker.shift, i) }
        }
        return (GravityTransform(), 0)
    }

    /// Trechos de superfície vistos pela profundidade, de até 150 quadros.
    func surfels(from first: Int = 0) async throws -> [Surfel] {
        let step = max(1, try frameCount() / 150)
        var chunks: [MeshChunk] = [], i = 0
        for try await frame in frames() {
            defer { i += 1 }
            if i >= first, i % step == 0, let chunk = frame.surface() { chunks.append(chunk) }
        }
        return Surfel.sample(chunks, cell: 0.10)
    }

    /// Ajusta a posição dada pelo aparelho. Se ela falhar, procura o encaixe só pelas paredes e vãos.
    private func fit(_ addition: RecordedSession, _ new: [Surfel], onto old: [Surfel], from origin: GravityTransform) throws -> (GravityTransform, String?) {
        var aligner = ScanAligner()
        // Em scans reais: com metade em comum o ajuste erra até 1 cm; abaixo de 35%, de 3 a 8 cm, pior que a localização do ARKit.
        aligner.minOverlap = 0.4
        do throws(ScanAligner.Failure) { return (try aligner.align(new, to: old, from: origin).transform, nil) } catch {
            let a = try addition.surfaces(), b = try surfaces()
            let found = a.placements(in: b).compactMap { try? aligner.align(new, to: old, from: $0) }.max { $0.overlap < $1.overlap }
            if let found { return (found.transform, nil) }
            // Mesmo cômodo, mesmo piso. Fora disto a posição está errada, e juntar estragaria o que já estava pronto.
            if let low = a.floor, let base = b.floor, abs(low + origin.translation.z - base) > 0.12 { throw StoreError.doesNotFit }
            return (origin, "Emenda entre as gravações não conferida; pode haver alguns centímetros de desvio. \(error.localizedDescription)")
        }
    }

    /// Mede de novo a partir da mesma gravação, com o que o usuário editou. Vão e ponto que ele apagou não voltam.
    public func remeasured(_ old: Room) async throws -> Room {
        var room = try await process(name: old.name)
        room.electricalPoints = []
        room.openings.removeAll { o in !o.isPassage && !old.openings.contains { $0.id == o.id } }
        room.warnings += old.warnings.filter { $0.hasPrefix("Emenda") || ($0.hasPrefix("Interrupção") && manifest.map != nil) }
        return room.keepingEdits(of: old).keepingTapeFit(of: old)
    }

    /// Junta a este cômodo a gravação que o completa. As duas originais ficam intactas: quem chama apaga depois de salvar.
    public func completed(by addition: RecordedSession, room old: Room) async throws -> (session: RecordedSession, room: Room) {
        // O ARKit já se localizou no mapa antigo. O ajuste tira os centímetros que sobram.
        let start = try addition.start(), new = try await addition.surfels(from: start.frame), old3D = try await surfels()
        let (correction, warning) = try fit(addition, new, onto: old3D, from: start.origin)
        let merged = try write(addition, from: start.frame, moved: correction, keeping: Set(old.openings.map(\.id)))
        var (room, drift) = try await RoomProcessor().measure(merged.surfaces(), frames: merged, name: old.name, sessionID: merged.manifest.id)
        try merged.save(drift)
        let known = Set(try marks().map(\.id)), located = ElectricalLocator().locate(try merged.marks().filter { !known.contains($0.id) }.map { drift?.apply(to: $0) ?? $0 }, in: room)
        room.electricalPoints = located.points
        if located.unplaced > 0 { room.warnings.append("\(located.unplaced) ponto(s) elétrico(s) longe de parede e teto, não incluído(s).") }
        if let warning { room.warnings.append(warning) }
        if let warning = try addition.interruption() ?? interruption() { room.warnings.append(warning) }
        return (merged, room.keepingEdits(of: old))
    }

    /// Monta a gravação completa numa pasta provisória e só no fim lhe dá o nome: uma queda não deixa sessão pela metade.
    private func write(_ addition: RecordedSession, from start: Int, moved correction: GravityTransform, keeping openings: Set<UUID>) throws -> RecordedSession {
        let fm = FileManager.default, m = correction.world
        var manifest = manifest
        manifest.id = UUID()
        manifest.map = correction  // o mapa que fica é o da gravação nova
        manifest.policy = addition.manifest.policy
        let folder = url.deletingLastPathComponent(), target = folder.appending(path: "\(manifest.id.uuidString).lidarsession", directoryHint: .isDirectory)
        let draft = folder.appending(path: "\(manifest.id.uuidString).parcial", directoryHint: .isDirectory)
        do {
            try fm.copyItem(at: url, to: draft)  // no APFS é um clone, não ocupa espaço
            func path(_ name: String) -> URL { draft.appending(path: name) }
            try? fm.removeItem(at: path("walls"))  // as fotos são refeitas
            try JSON.encoder.encode(manifest).write(to: path("manifest.json"))

            var lines = try poseLines(), marks = try marks()
            let first = (lines.map(\.index).max() ?? -1) + 1
            // A hora conta desde que o iPhone ligou. Se ele reiniciou entre as gravações, a segunda viria antes da primeira.
            let added = try addition.poseLines().dropFirst(start), end = lines.map(\.timestamp).max() ?? 0
            let later = added.first.map { $0.timestamp <= end ? end + 60 - $0.timestamp : 0 } ?? 0
            for var line in added {
                guard line.pose.count == 16 else { throw StoreError.corruptFrame(line.index) }
                let source = line.index
                line.index += first
                line.timestamp += later
                let pose = m * simd_float4x4(columns: (SIMD4(line.pose[0..<4]), SIMD4(line.pose[4..<8]), SIMD4(line.pose[8..<12]), SIMD4(line.pose[12..<16])))
                line.pose = (0..<4).flatMap { c in (0..<4).map { pose[c][$0] } }
                for (ext, present) in [("depth", line.depthSize != nil), ("conf", line.depthSize != nil), ("jpg", line.hasImage)] where present {
                    let to = frameURL(draft, line.index, ext)
                    try? fm.removeItem(at: to)  // quadro que uma queda deixou sem linha
                    try fm.copyItem(at: frameURL(addition.url, source, ext), to: to)
                }
                lines.append(line)
            }
            for var mark in try addition.marks() {
                let p = m * SIMD4(mark.position, 1)
                mark.position = SIMD3(p.x, p.y, p.z)
                mark.timestamp = mark.timestamp.map { $0 + later }
                if let photo = mark.photo { try? fm.copyItem(at: addition.url.appending(path: photo), to: path(photo)) }
                marks.append(mark)
            }
            func jsonl(_ items: [some Encodable]) throws -> Data { try items.reduce(into: Data()) { $0 += try JSON.encoder.encode($1) + Data("\n".utf8) } }
            try jsonl(lines).write(to: path("poses.jsonl"))
            try jsonl(marks).write(to: path("marks.jsonl"))
            for var chunk in try addition.mesh() {
                chunk.transform = m * chunk.transform
                try chunk.encoded().write(to: path("mesh/\(chunk.id.uuidString).mesh"))
            }

            var before = try surfaces()
            before.surfaces.removeAll { $0.kind != .wall && !openings.contains($0.id) }  // vão que o usuário apagou não volta
            try JSON.encoder.encode(before.merged(with: addition.surfaces().transformed(by: m))).write(to: path("surfaces.json"))
            for (name, new) in [("worldmap", "worldmap"), ("roomplan.json", "roomplan-\(addition.manifest.id.uuidString).json"),
                                ("events.jsonl", "events-\(addition.manifest.id.uuidString).jsonl")] {
                let from = addition.url.appending(path: name)
                guard fm.fileExists(atPath: from.path) else { continue }
                try? fm.removeItem(at: path(new))
                try fm.copyItem(at: from, to: path(new))
            }
            try fm.moveItem(at: draft, to: target)
        } catch {
            try? fm.removeItem(at: draft)
            throw error
        }
        return try RecordedSession(url: target)
    }
}

extension Frame {
    /// Superfície vista neste quadro, em triângulos no mundo. Não liga pontos com salto de profundidade.
    func surface(step: Int = 8) -> MeshChunk? {
        guard let depth, tracking == .normal else { return nil }
        let sx = Float(depth.width) / Float(imageSize.x), sy = Float(depth.height) / Float(imageSize.y)
        let columns = depth.width / step, rows = depth.height / step
        var vertices: [Float] = [], range: [Float] = [], indices: [UInt32] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let u = c * step, v = r * step, i = v * depth.width + u, d = depth.values[i]
                let good = depth.confidence[i] >= 2 && d > 0.3 && d < 4
                range.append(good ? d : .nan)
                vertices += good ? [(Float(u) + 0.5 - intrinsics[2][0] * sx) / (intrinsics[0][0] * sx) * d,
                                    -(Float(v) + 0.5 - intrinsics[2][1] * sy) / (intrinsics[1][1] * sy) * d, -d] : [0, 0, 0]
            }
        }
        for r in 0..<max(0, rows - 1) {
            for c in 0..<max(0, columns - 1) {
                let a = r * columns + c, b = a + 1, e = a + columns, f = e + 1
                for t in [[a, e, b], [b, e, f]] {
                    let d = t.map { range[$0] }
                    // Comparação com NaN é falsa, e descarta o triângulo.
                    if d.max()! - d.min()! < 0.15 * d.min()!, d.allSatisfy(\.isFinite) { indices += t.map(UInt32.init) }
                }
            }
        }
        return indices.isEmpty ? nil : MeshChunk(id: UUID(), transform: pose, vertices: vertices, indices: indices, classes: [])
    }
}

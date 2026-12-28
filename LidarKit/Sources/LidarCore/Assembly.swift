import CoreGraphics
import Foundation
import simd

// Planta única: cada cômodo tem uma posição nas coordenadas do projeto.

extension Room {
    /// O cômodo nas coordenadas do projeto.
    public var placed: Room? { placement.map { transformed(by: $0) } }

    var pointsAreConfirmed: Bool { electricalPoints.allSatisfy { $0.status != .pending } }

    /// Posição que encosta um vão deste cômodo no vão de outro já posicionado: o mesmo vão visto dos dois lados da parede.
    public func placement(joining own: Opening.ID, to other: Room, at theirs: Opening.ID, thickness: Double) -> GravityTransform? {
        guard let target = other.placed, let a = gap(own), let b = target.gap(theirs) else { return nil }
        // Um cômodo olha para dentro de si, então as normais internas ficam opostas.
        let yaw = atan2(-b.normal.y, -b.normal.x) - atan2(a.normal.y, a.normal.x)
        let turn = GravityTransform(yaw: atan2(sin(yaw), cos(yaw))), shift = b.center - b.normal * thickness - turn(a.center)
        return GravityTransform(yaw: turn.yaw, translation: SIMD3(shift, target.floorLevel - floorLevel))
    }

    private func gap(_ id: Opening.ID) -> (center: SIMD2<Double>, normal: SIMD2<Double>)? {
        guard let o = openings.first(where: { $0.id == id }), let w = walls.first(where: { $0.id == o.wallID }) else { return nil }
        return (w.start + w.direction * o.center, inward(w))
    }

    /// Normal da parede para dentro do cômodo.
    func inward(_ w: Wall) -> SIMD2<Double> {
        let n = SIMD2(-w.direction.y, w.direction.x)
        // Fora do contorno a parede não tem lado definido: vale o lado onde está o resto do cômodo.
        guard !w.inOutline || !isClosed else { return n }
        let middle = walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(walls.count)
        return simd_dot(middle - w.start, n) < 0 ? -n : n
    }

    /// Área em comum com outro cômodo, os dois já em coordenadas do projeto. Numa planta certa é zero.
    public func overlap(with other: Room) -> Double {
        commonArea(outline.map(\.start), other.outline.map(\.start))
    }
}

/// Área em comum de dois polígonos, por amostragem numa grade de 60 por 60.
func commonArea(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> Double {
    guard let p = a.first, let q = b.first else { return 0 }
    let low = simd_max(a.reduce(p, simd_min), b.reduce(q, simd_min)), high = simd_min(a.reduce(p, simd_max), b.reduce(q, simd_max))
    guard high.x > low.x, high.y > low.y else { return 0 }
    let n = 60
    var hits = 0
    for i in 0..<n { for j in 0..<n {
        let s = low + (high - low) * SIMD2(Double(i) + 0.5, Double(j) + 0.5) / Double(n)
        if contains(a, s), contains(b, s) { hits += 1 }
    } }
    return (high.x - low.x) * (high.y - low.y) * Double(hits) / Double(n * n)
}

extension Floor {
    /// Cômodos posicionados, nas coordenadas do projeto.
    public var placedRooms: [Room] { rooms.compactMap(\.placed) }

    /// Pares de cômodos que se sobrepõem em mais de 0,1 m².
    public var overlaps: [(String, String, Double)] {
        let r = placedRooms
        return r.indices.flatMap { i in r.indices.dropFirst(i + 1).compactMap { j in
            let area = r[i].overlap(with: r[j])
            return area > 0.1 ? (r[i].name, r[j].name, area) : nil
        } }
    }
}

extension Project {
    public var rooms: [Room] { floors.flatMap(\.rooms) }
    public func room(_ id: Room.ID) -> Room? { rooms.first { $0.id == id } }

    /// Troca o cômodo onde ele estiver. Um cômodo novo entra no andar pedido, ou no primeiro.
    public mutating func upsert(_ room: Room, floor: Floor.ID? = nil) {
        for f in floors.indices { if let i = floors[f].rooms.firstIndex(where: { $0.id == room.id }) { floors[f].rooms[i] = room; return } }
        floors[floors.firstIndex { $0.id == floor } ?? 0].rooms.append(room)
    }

    /// Põe `new`, escaneado nas coordenadas de `near`, na planta. Se os dois são de andares diferentes, mede a altura entre eles.
    /// `origin` leva as coordenadas da gravação nova para as de `near`.
    public mutating func link(_ new: Room.ID, near: Room.ID, origin: GravityTransform = .init()) {
        guard new != near, var old = room(near), var added = room(new) else { return }
        if old.placement == nil, old.replacedPlacement == nil {
            old.placement = freeSpot(for: old)
            upsert(old)
        }
        added.placement = (old.placement ?? old.replacedPlacement)?.after(origin)
        upsert(added)
        guard let a = floors.firstIndex(where: { $0.rooms.contains { $0.id == near } }), let b = floors.firstIndex(where: { $0.rooms.contains { $0.id == new } }), a != b else { return }
        let rise = added.floorLevel + origin.translation.z - old.floorLevel
        // A altura digitada pelo usuário vale mais que a medida.
        if b != 0, floors[b].level?.origin != .manual { floors[b].level = Measure(levels[a].value + rise, .measured) }
        else if b == 0, floors[a].level?.origin != .manual { floors[a].level = Measure(-rise, .measured) }
    }

    /// Encaixa um cômodo no vizinho pelo vão comum e guarda a espessura nas duas paredes: aqui ela vem do usuário, e não do vazio que sobrou.
    @discardableResult
    public mutating func join(_ id: Room.ID, _ own: Opening.ID, to other: Room.ID, _ theirs: Opening.ID, thickness: Measure) -> Bool {
        guard var a = room(id), var b = room(other), let t = a.placement(joining: own, to: b, at: theirs, thickness: thickness.value) else { return false }
        a.placement = t
        func mark(_ room: inout Room, _ opening: Opening.ID) {
            guard let wall = room.openings.first(where: { $0.id == opening })?.wallID, let i = room.walls.firstIndex(where: { $0.id == wall }) else { return }
            if room.walls[i].thickness?.origin != .manual || thickness.origin == .manual { room.walls[i].thickness = thickness }
        }
        mark(&a, own)
        mark(&b, theirs)
        upsert(a)
        upsert(b)
        return true
    }

    /// Lugar vago à direita do que já está na planta. Sem nada posicionado, é a própria posição da gravação.
    public func freeSpot(for room: Room) -> GravityTransform {
        let taken = floors.flatMap(\.placedRooms).flatMap(\.walls).flatMap { [$0.start, $0.end] }, own = room.walls.flatMap { [$0.start, $0.end] }
        guard let t = taken.first, let o = own.first else { return GravityTransform() }
        let right = taken.reduce(t, simd_max), bottom = taken.reduce(t, simd_min), low = own.reduce(o, simd_min)
        return GravityTransform(translation: SIMD3(right.x + 1 - low.x, bottom.y - low.y, 0))
    }

    /// Altura do piso de cada andar. O que não foi medido nem digitado sai deduzido: o andar de baixo, o teto dele e 15 cm.
    public var levels: [Measure] {
        var out: [Measure] = []
        for (i, floor) in floors.enumerated() {
            if i == 0 { out.append(Measure(0, .measured)) }
            else if let level = floor.level { out.append(level) }
            else { out.append(Measure(out[i - 1].value + (floors[i - 1].rooms.map(\.ceilingHeight.value).max() ?? 2.7) + 0.15, .deduced)) }
        }
        return out
    }

    /// Avisos sobre a altura entre andares seguidos.
    public var levelWarnings: [String] {
        let levels = levels
        return floors.indices.dropFirst().compactMap { i in
            guard levels[i].origin != .deduced, let height = floors[i - 1].rooms.map(\.ceilingHeight.value).max() else { return nil }
            return FloorStack(floorToFloor: levels[i].value - levels[i - 1].value, ceiling: height).warning.map { "\(floors[i].name): \($0)" }
        }
    }
}

extension Room {
    /// O ponto cai dentro do contorno.
    public func encloses(_ p: SIMD2<Double>) -> Bool { isClosed && contains(outline.map(\.start), p) }
}

// MARK: Espessura das paredes

/// Parede com corpo: a face medida é a interna, e o resto cresce para fora do cômodo.
struct WallBody {
    /// Da parede inteira: digitada, medida entre dois cômodos ou deduzida.
    var thickness: Measure
    /// Normal para fora do cômodo.
    var outward: SIMD2<Double>
    /// Trechos ao longo da parede. `through` vai até a outra face; `depth` é o que este cômodo desenha, metade quando há outro atrás.
    var pieces: [(from: Double, to: Double, depth: Double, through: Double)]
    /// Contorno em planta, com os cantos externos em esquadria.
    var footprint: [SIMD2<Double>] = []

    func piece(at s: Double) -> (from: Double, to: Double, depth: Double, through: Double) { pieces.first { s <= $0.to } ?? pieces[pieces.count - 1] }
    /// Até a outra face, no trecho inteiro de um vão.
    func through(_ a: Double, _ b: Double) -> Double { pieces.filter { $0.from < b && $0.to > a }.map(\.through).max() ?? pieces[0].through }
}

/// Espessura e contorno de cada parede, na ordem de `rooms` e das paredes de cada um. Os cômodos têm de estar nas mesmas coordenadas.
/// Duas faces frente a frente, com 5 a 40 cm de vazio, são a mesma parede vista dos dois lados: o vazio é a espessura medida.
func wallBodies(_ rooms: [Room]) -> [[WallBody]] {
    /// O valor assumido no encaixe só vale enquanto o cômodo está onde o encaixe o pôs. Arrastado, manda o vazio.
    func known(_ w: Wall, _ gap: Double) -> Measure? { w.thickness.flatMap { $0.origin != .deduced || abs($0.value - gap) < 0.005 ? $0 : nil } }
    let faces = rooms.flatMap { r in r.walls.filter { $0.length.value > 0.01 }.map { (wall: $0, inward: r.inward($0)) } }
    var bodies = rooms.map { room in room.walls.map { w -> WallBody in
        let length = w.length.value
        guard length > 0.01 else { return WallBody(thickness: w.thickness ?? Measure(Wall.standardThickness, .deduced), outward: .zero, pieces: [(0, length, 0, 0)]) }
        let d = w.direction, out = -room.inward(w)
        let behind = faces.compactMap { o -> (from: Double, to: Double, overlap: Double, thickness: Measure, gap: Double)? in
            guard simd_dot(o.inward, out) > cos(3 * .pi / 180) else { return nil }
            let a = simd_dot(o.wall.start - w.start, d), b = simd_dot(o.wall.end - w.start, d), from = max(0, min(a, b)), to = min(length, max(a, b))
            guard to - from > 0.1 else { return nil }
            let p = w.start + d * (from + to) / 2, gap = simd_dot(o.wall.start + o.wall.direction * simd_dot(p - o.wall.start, o.wall.direction) - p, out)
            guard gap > 0.05 - 1e-6, gap < 0.4 + 1e-6 else { return nil }
            // As paredes laterais do vizinho também encostam nesta: o trecho dividido passa um pouco dele.
            return (max(0, from - Wall.standardThickness), min(length, to + Wall.standardThickness), to - from, known(w, gap) ?? known(o.wall, gap) ?? Measure(gap, .measured), gap)
        }.sorted { $0.gap < $1.gap }
        let alone = w.thickness ?? Measure(Wall.standardThickness, .deduced)
        var pieces: [(from: Double, to: Double, depth: Double, through: Double)] = [], covered = 0.0
        let stops = ([0, length] + behind.flatMap { [$0.from, $0.to] }).sorted()
        for (a, b) in zip(stops, stops.dropFirst()) where b - a > 1e-6 {
            let other = behind.first { $0.from < (a + b) / 2 && $0.to > (a + b) / 2 }
            if other != nil { covered += b - a }
            let through = other.map { min($0.thickness.value, $0.gap) } ?? alone.value, depth = other == nil ? through : through / 2
            if let last = pieces.last, last.depth == depth, last.through == through { pieces[pieces.count - 1].to = b } else { pieces.append((a, b, depth, through)) }
        }
        // Um vizinho atrás de só um pedaço não diz a espessura da parede inteira.
        return WallBody(thickness: (covered > 0.8 * length ? behind.max { $0.overlap < $1.overlap }?.thickness : nil) ?? alone, outward: out, pieces: pieces)
    } }
    for (r, room) in rooms.enumerated() {
        for (i, w) in room.walls.enumerated() where w.length.value > 0.01 {
            let own = bodies[r][i], d = w.direction, length = w.length.value
            /// Encontro das faces externas no canto. Sem vizinha, ou quase em linha com ela, a ponta sai reta.
            func corner(_ p: SIMD2<Double>, _ depth: Double) -> SIMD2<Double> {
                let square = p + own.outward * depth
                guard let j = room.walls.indices.first(where: { j in
                    let o = room.walls[j]
                    return j != i && o.inOutline == w.inOutline && o.length.value > 0.01 && min(simd_distance(o.start, p), simd_distance(o.end, p)) < 1e-3
                }) else { return square }
                let o = bodies[r][j], theirs = simd_distance(room.walls[j].start, p) < 1e-3 ? o.pieces[0].depth : o.pieces[o.pieces.count - 1].depth
                let a = own.outward, b = o.outward, det = a.x * b.y - a.y * b.x
                guard abs(det) > 0.2 else { return square }
                let x = SIMD2(depth * b.y - theirs * a.y, theirs * a.x - depth * b.x) / det
                return simd_length(x) < 3 * max(depth, theirs) ? p + x : square
            }
            let last = own.pieces[own.pieces.count - 1].depth
            let a = corner(w.start, own.pieces[0].depth), b = corner(w.end, last)
            let from = simd_dot(a - w.start, d), to = simd_dot(b - w.start, d)
            if to - from < 1e-6 {
                // Ponta de um pilar estreito: as duas esquadrias se cruzam antes da face externa.
                bodies[r][i].footprint = [w.start, w.end, w.start + (a - w.start) * (length / (from + length - to))]
                continue
            }
            var outline = [w.start, w.end, b]
            for (p, q) in zip(own.pieces, own.pieces.dropFirst()).reversed() where p.to > from && p.to < to {
                let foot = w.start + d * p.to
                outline += [foot + own.outward * q.depth, foot + own.outward * p.depth]
            }
            bodies[r][i].footprint = outline + [a]
        }
    }
    return bodies
}

/// Todas as paredes numa forma só, com os vãos recortados. Em milímetros, nas coordenadas de `rooms`.
func wallMass(_ rooms: [Room], _ bodies: [[WallBody]]) -> CGPath {
    func shape(_ p: [SIMD2<Double>]) -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: p.map { CGPoint(x: $0.x * 1000, y: $0.y * 1000) })
        path.closeSubpath()
        return path
    }
    var mass: CGPath = CGMutablePath()
    for body in bodies.joined() where body.footprint.count > 2 { mass = mass.union(shape(body.footprint)) }
    // A união do sistema às vezes deixa um risco na esquadria, onde as duas paredes só se tocam. Um losango de 0,2 mm o cobre.
    for body in bodies.joined() where body.footprint.count > 3 {
        let f = body.footprint
        for (p, q) in [(f[0], f[f.count - 1]), (f[1], f[2])] where simd_distance(p, q) > 1e-6 {
            let side = SIMD2(p.y - q.y, q.x - p.x) / simd_distance(p, q) * 0.0001, middle = (p + q) / 2
            mass = mass.union(shape([p, middle + side, q, middle - side]))
        }
    }
    for (room, own) in zip(rooms, bodies) {
        for (w, body) in zip(room.walls, own) where !body.footprint.isEmpty {
            for (_, a, b) in room.holes(in: w) {
                let near = body.outward * -0.001, far = body.outward * (body.through(a, b) + 0.001), p = w.start + w.direction * a, q = w.start + w.direction * b
                mass = mass.subtracting(shape([p + near, q + near, q + far, p + far]))
            }
        }
    }
    return mass
}

extension Room {
    /// Vãos de uma parede, do início para o fim, cortados nas pontas dela.
    func holes(in wall: Wall) -> [(opening: Opening, from: Double, to: Double)] {
        let length = wall.length.value
        return openings.filter { $0.wallID == wall.id }.map { o in
            (o, max(0, min(length, o.center - o.width.value / 2)), max(0, min(length, o.center + o.width.value / 2)))
        }.filter { $0.2 > $0.1 }.sorted { $0.1 < $1.1 }
    }
}

extension Project {
    /// O cômodo com a espessura que se mede entre ele e os vizinhos do andar, para a folha de um cômodo só.
    func measuringWalls(of room: Room) -> Room {
        guard let own = room.placed, let floor = floors.first(where: { $0.rooms.contains { $0.id == room.id } }) else { return room }
        var out = room
        for (i, body) in wallBodies([own] + floor.rooms.filter { $0.id != room.id }.compactMap(\.placed))[0].enumerated() where body.thickness.origin != .deduced {
            out.walls[i].thickness = body.thickness
        }
        return out
    }
}

/// Frase das pranchas sobre a espessura.
func thicknessNote(_ bodies: [[WallBody]]) -> String {
    bodies.joined().contains { $0.thickness.origin == .deduced } ? "Espessura de 15 cm assumida onde não foi medida." : "Espessura das paredes medida ou digitada."
}

// MARK: Abertura das portas

extension Room {
    /// Folha aberta a 90 graus: dobradiça, ponta da folha e batente do outro lado. Vazio quando o sentido não foi informado.
    /// `through`: da face interna até a outra. A porta que abre para fora tem a dobradiça lá.
    func leaf(_ o: Opening, through: Double) -> (hinge: SIMD2<Double>, tip: SIMD2<Double>, jamb: SIMD2<Double>)? {
        guard o.kind == .door, let swing = o.swing, let w = walls.first(where: { $0.id == o.wallID }), let hole = holes(in: w).first(where: { $0.opening.id == o.id }) else { return nil }
        let into = inward(w), face = w.start - into * (swing.inward ? 0 : through)
        let (a, b) = swing.hingeAtStart ? (hole.from, hole.to) : (hole.to, hole.from)
        let hinge = face + w.direction * a
        return (hinge, hinge + into * (swing.inward ? 1 : -1) * (hole.to - hole.from), face + w.direction * b)
    }

    /// As quatro aberturas possíveis, como quem está dentro do cômodo de frente para a porta as vê.
    public func swings(of o: Opening) -> [(swing: DoorSwing, name: String)] {
        // De dentro, o início da parede do contorno fica à direita.
        let w = walls.first { $0.id == o.wallID }, startAtRight = w.map { simd_dot(inward($0), SIMD2(-$0.direction.y, $0.direction.x)) > 0 } ?? true
        return [true, false].flatMap { into in [false, true].map { right in
            (DoorSwing(hingeAtStart: right == startAtRight, inward: into), "\(into ? "Para dentro" : "Para fora"), dobradiça à \(right ? "direita" : "esquerda")")
        } }
    }
    func swingName(_ o: Opening) -> String? { o.kind == .door ? swings(of: o).first { $0.swing == o.swing }?.name ?? "Não informada" : nil }
}

/// Frase da planta sobre a abertura das portas. Sem porta, não há o que dizer.
func swingNote(_ rooms: [Room]) -> String {
    let doors = rooms.flatMap(\.openings).filter { $0.kind == .door }, known = doors.filter { $0.swing != nil }.count
    if doors.isEmpty { return "" }
    return known == 0 ? "O sentido de abertura das portas não é informado." : known == doors.count ? "O sentido de abertura das portas foi informado na revisão." : "O sentido de abertura aparece só nas portas em que foi informado."
}

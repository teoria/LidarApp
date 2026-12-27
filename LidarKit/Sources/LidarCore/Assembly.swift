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
        let d = w.direction
        var n = SIMD2(-d.y, d.x)
        // Fora do contorno a parede não tem lado definido: vale o lado onde está o resto do cômodo.
        if !w.inOutline || !isClosed {
            let middle = walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(walls.count)
            if simd_dot(middle - w.start, n) < 0 { n = -n }
        }
        return (w.start + d * o.center, n)
    }

    /// Área em comum com outro cômodo, os dois já em coordenadas do projeto. Numa planta certa é zero.
    public func overlap(with other: Room) -> Double {
        let a = outline.map(\.start), b = other.outline.map(\.start)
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
        if old.placement == nil {
            old.placement = freeSpot(for: old)
            upsert(old)
        }
        added.placement = old.placement?.after(origin)
        upsert(added)
        guard let a = floors.firstIndex(where: { $0.rooms.contains { $0.id == near } }), let b = floors.firstIndex(where: { $0.rooms.contains { $0.id == new } }), a != b else { return }
        let rise = added.floorLevel + origin.translation.z - old.floorLevel
        // A altura digitada pelo usuário vale mais que a medida.
        if b != 0, floors[b].level?.origin != .manual { floors[b].level = Measure(levels[a].value + rise, .measured) }
        else if b == 0, floors[a].level?.origin != .manual { floors[a].level = Measure(-rise, .measured) }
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

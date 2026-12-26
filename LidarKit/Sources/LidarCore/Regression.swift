import Foundation
import simd

/// Gabarito de um ambiente: trena por parede e pontos elétricos conferidos no local.
public struct Reference: Codable, Sendable {
    public struct Point: Codable, Sendable {
        public var kind: ElectricalPoint.Kind
        /// x e y na planta e altura do piso, em metros.
        public var position: SIMD3<Double>
        public init(kind: ElectricalPoint.Kind, position: SIMD3<Double>) {
            self.kind = kind
            self.position = position
        }
    }
    public var walls: [String: Double]
    public var points: [Point]

    public init(_ room: Room) {
        walls = room.walls.reduce(into: [:]) { $0[$1.id.uuidString] = $1.tapeLength }
        points = room.electricalPoints.filter { $0.status == .confirmed }.compactMap { Point($0, room) }
    }

    public func applyTape(to room: inout Room) {
        for i in room.walls.indices { room.walls[i].tapeLength = walls[room.walls[i].id.uuidString] }
    }
}

extension Reference.Point {
    init?(_ p: ElectricalPoint, _ room: Room) {
        guard let q = p.position(in: room) else { return nil }
        self.init(kind: p.kind, position: SIMD3(q, p.height.value))
    }
}

/// Acerto = mesma classe a até 10 cm, e cada ponto do gabarito vale uma vez.
public struct DetectionScore: Codable, Sendable, Equatable {
    public var hits: Int
    public var found: Int
    public var expected: Int
    public var precision: Double { found == 0 ? (expected == 0 ? 1 : 0) : Double(hits) / Double(found) }
    public var recall: Double { expected == 0 ? 1 : Double(hits) / Double(expected) }

    public init(found: [Reference.Point], expected: [Reference.Point], tolerance: Double = 0.10) {
        var pairs: [(f: Int, e: Int, d: Double)] = []
        for f in found.indices {
            for e in expected.indices where found[f].kind == expected[e].kind {
                let d = simd_distance(found[f].position, expected[e].position)
                if d <= tolerance { pairs.append((f, e, d)) }
            }
        }
        var usedF = Set<Int>(), usedE = Set<Int>()
        for p in pairs.sorted(by: { ($0.d, $0.f, $0.e) < ($1.d, $1.f, $1.e) }) where !usedF.contains(p.f) && !usedE.contains(p.e) {
            usedF.insert(p.f)
            usedE.insert(p.e)
        }
        hits = usedF.count
        self.found = found.count
        self.expected = expected.count
    }
}

/// Métricas de um ambiente numa versão do app.
public struct EnvironmentMetrics: Codable, Sendable {
    public var closed: Bool
    public var tape: TapeReport?
    public var points: DetectionScore?
    public var seconds: Double

    public init(room: Room, reference: Reference?, seconds: Double) {
        var room = room
        reference?.applyTape(to: &room)
        closed = room.isClosed
        tape = TapeReport(room.walls)
        if let expected = reference?.points, !expected.isEmpty {
            let found = room.electricalPoints.filter { $0.status != .rejected }.compactMap { Reference.Point($0, room) }
            points = DetectionScore(found: found, expected: expected)
        }
        self.seconds = seconds
    }
}

/// Portões do handoff de testes. Devolve um texto por reprovação; vazio quer dizer aprovado.
public func regressions(from base: [String: EnvironmentMetrics], to current: [String: EnvironmentMetrics]) -> [String] {
    var out: [String] = []
    func cm(_ v: Double) -> String { String(format: "%.1f cm", v * 100) }
    for (name, now) in current.sorted(by: { $0.key < $1.key }) {
        let before = base[name]
        if let t = now.tape {
            if t.meanError > 0.02 { out.append("\(name): erro médio de \(cm(t.meanError)), limite de 2 cm") }
            if t.maxError > 0.05 { out.append("\(name): erro máximo de \(cm(t.maxError)), limite de 5 cm") }
            if let b = before?.tape, t.meanError > b.meanError + 0.002 {
                out.append("\(name): erro médio piorou de \(cm(b.meanError)) para \(cm(t.meanError))")
            }
        }
        if let old = before?.tape, old.count > (now.tape?.count ?? 0) { out.append("\(name): menos paredes medidas que na linha de base") }
        if let p = now.points {
            if p.precision < 0.9 { out.append("\(name): precisão de \(Int(p.precision * 100))%, limite de 90%") }
            if p.recall < 0.9 { out.append("\(name): recall de \(Int(p.recall * 100))%, limite de 90%") }
        }
        guard let before else { continue }
        if before.closed, !now.closed { out.append("\(name): o cômodo deixou de fechar") }
        // Meio segundo de folga: abaixo disso a variação é da máquina.
        if now.seconds > before.seconds * 1.1 + 0.5 {
            out.append(String(format: "%@: processamento foi de %.1f s para %.1f s", name, before.seconds, now.seconds))
        }
    }
    for name in base.keys.sorted() where current[name] == nil { out.append("\(name): ambiente sumiu da rodada") }
    return out
}

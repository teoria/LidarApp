import Foundation
import simd

// Dois scans do mesmo lugar: fica o melhor. Somar os dois daria paredes duplicadas e área em dobro.

/// O quanto se pode confiar num scan.
public struct ScanQuality: Comparable, Sendable {
    public var isClosed: Bool
    /// Fração das paredes que foi vista, pesada pelo comprimento. Vazia quando o app não mediu isso.
    public var seen: Double?
    public var deducedWalls: Int
    /// Maior desacordo entre as passagens do sensor por uma mesma parede, em metros.
    public var spread: Double

    public init(_ room: Room) {
        isClosed = room.isClosed
        let walls = room.isClosed ? room.outline : room.walls, known = walls.filter { $0.coverage != nil }, length = known.reduce(0) { $0 + $1.length.value }
        seen = length > 0 ? known.reduce(0) { $0 + $1.coverage! * $1.length.value } / length : nil
        deducedWalls = walls.count { $0.lengthOrigin == .deduced }
        spread = walls.compactMap { $0.visits?.spread }.max() ?? 0
    }

    /// ponytail: pesos escolhidos à mão, uma parede deduzida ou 2 cm de desacordo valem 10% de parede não vista. Calibrar com scans repetidos de verdade.
    private var score: Double { (isClosed ? 10 : 0) + (seen ?? 0.5) - 0.1 * Double(deducedWalls) - 5 * spread }
    public static func < (a: Self, b: Self) -> Bool { a.score < b.score }

    public var text: String {
        [isClosed ? "fechou" : "não fechou", seen.map { "\(Int(($0 * 100).rounded()))% das paredes vistas" },
         deducedWalls > 0 ? "\(deducedWalls) parede\(deducedWalls > 1 ? "s deduzidas" : " deduzida")" : nil,
         spread > 0.02 ? "passagens com até \(Int((spread * 100).rounded())) cm de diferença" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

extension Room {
    /// Área que o cômodo ocupa. Aberto, vale o menor polígono convexo em volta das paredes.
    private var ground: [SIMD2<Double>] {
        if isClosed { return outline.map(\.start) }
        let points = walls.flatMap { [$0.start, $0.end] }.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        func half(_ p: [SIMD2<Double>]) -> [SIMD2<Double>] {
            var out: [SIMD2<Double>] = []
            for q in p {
                while out.count > 1, case let (a, b) = (out[out.count - 1] - out[out.count - 2], q - out[out.count - 1]), a.x * b.y - a.y * b.x <= 0 { out.removeLast() }
                out.append(q)
            }
            return Array(out.dropLast())
        }
        return half(points) + half(points.reversed())
    }

    /// Parte do maior dos dois que os dois cobrem, de 0 a 1. Um corredor dentro do scan da sala não é repetição.
    func shared(with other: Room) -> Double {
        let a = ground, b = other.ground, largest = max(abs(signedArea(a)), abs(signedArea(b)))
        return largest > 0.1 ? commonArea(a, b) / largest : 0
    }
}

extension Floor {
    /// Pares de scans do mesmo lugar, com o melhor na frente. No empate, o primeiro que foi feito.
    public var repeats: [(better: Room, worse: Room)] {
        let r = placedRooms
        return r.indices.flatMap { i in r.indices.dropFirst(i + 1).compactMap { j in
            guard r[i].shared(with: r[j]) > 0.6 else { return nil }
            return ScanQuality(r[i]) < ScanQuality(r[j]) ? (r[j], r[i]) : (r[i], r[j])
        } }
    }
    /// Scans guardados, fora da planta e das entregas.
    public var replaced: [Room] { rooms.filter { $0.replacedPlacement != nil } }
}

extension Project {
    /// O projeto sem os scans que foram trocados por outro melhor. É o que vai para os documentos e para o site.
    public var current: Project {
        var p = self
        for i in p.floors.indices { p.floors[i].rooms.removeAll { $0.replacedPlacement != nil } }
        return p
    }

    /// Tira um scan repetido da planta e das entregas, sem apagar nada.
    public mutating func setAside(_ id: Room.ID) {
        guard var r = room(id), let t = r.placement else { return }
        (r.replacedPlacement, r.placement) = (t, nil)
        upsert(r)
    }

    /// Volta com o scan guardado, no lugar em que ele estava.
    public mutating func bringBack(_ id: Room.ID) {
        guard var r = room(id), let t = r.replacedPlacement else { return }
        (r.placement, r.replacedPlacement) = (t, nil)
        upsert(r)
    }
}

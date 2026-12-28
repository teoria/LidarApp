import Foundation
import simd

public enum TapeFitError: LocalizedError, Equatable {
    case openRoom, noTape, inconsistent
    public var errorDescription: String? {
        switch self {
        case .openRoom: "O cômodo ainda não fechou. Complete o contorno antes de ajustar pela trena."
        case .noTape: "Digite a medida de trena de ao menos uma parede do contorno."
        case .inconsistent: "As medidas de trena não fecham o cômodo entre si. Confira os valores digitados."
        }
    }
}

extension Room {
    /// Põe as paredes medidas com trena no comprimento digitado e reparte a diferença entre as outras.
    /// Os ângulos não mudam: só os comprimentos, o mínimo que mantém o contorno fechado.
    public func adjustedToTape() throws(TapeFitError) -> Room {
        guard isClosed else { throw .openRoom }
        let loop = walls.indices.filter { walls[$0].inOutline }
        guard loop.contains(where: { walls[$0].tapeLength != nil }) else { throw .noTape }
        let old = loop.map { walls[$0].length.value }, d = loop.map { walls[$0].direction }
        let target = loop.indices.map { walls[loop[$0]].tapeLength ?? old[$0] }
        // Mínimos quadrados com o contorno fechado: a parede com trena quase não cede.
        let give = loop.map { walls[$0].tapeLength == nil ? 1.0 : 1e-4 }
        let open = loop.indices.reduce(SIMD2<Double>()) { $0 + d[$1] * target[$1] }
        let a = loop.indices.reduce(simd_double2x2()) { $0 + simd_double2x2(columns: (d[$1] * d[$1].x, d[$1] * d[$1].y)) * give[$1] }
        guard abs(a.determinant) > 1e-10 else { throw .inconsistent }
        let pull = a.inverse * open
        let new = loop.indices.map { target[$0] - give[$0] * simd_dot(d[$0], pull) }
        // Meio metro numa parede vizinha é erro de digitação, e não ajuste.
        guard loop.indices.allSatisfy({ new[$0] > 0.02 && abs(new[$0] - (walls[loop[$0]].tapeLength ?? old[$0])) < (walls[loop[$0]].tapeLength == nil ? 0.5 : 0.01) }) else { throw .inconsistent }

        var room = self, corner = walls[loop[0]].start, drift = SIMD2<Double>()
        for (k, i) in loop.enumerated() {
            drift += walls[i].start - corner
            room.walls[i].start = corner
            corner += d[k] * new[k]
            room.walls[i].end = corner
        }
        drift /= Double(loop.count)  // o cômodo fica centrado onde estava
        for (k, i) in loop.enumerated() {
            room.walls[i].start += drift
            room.walls[i].end = k + 1 < loop.count ? room.walls[i].end + drift : room.walls[loop[0]].start
            let grown = new[k] - old[k]
            if walls[i].tapeLength != nil { room.walls[i].lengthOrigin = .manual }
            else if abs(grown) > 0.01 { room.walls[i].lengthOrigin = .deduced }
            // Vão e ponto elétrico guardam a distância ao canto mais próximo.
            for o in room.openings.indices where openings[o].wallID == walls[i].id && openings[o].center > old[k] / 2 { room.openings[o].center += grown }
            for e in room.electricalPoints.indices where electricalPoints[e].wallID == walls[i].id && electricalPoints[e].along > old[k] / 2 { room.electricalPoints[e].along += grown }
        }
        room.beams = beams?.map { moved($0, to: room, loop) }
        // A escada anda junto com a parede mais próxima dela, sem mudar de medida.
        room.stairs = stairs?.map { s in
            var s = s
            if let i = loop.min(by: { distance(s.start, walls[$0].start, walls[$0].end) < distance(s.start, walls[$1].start, walls[$1].end) }) {
                let n = SIMD2(-d[loop.firstIndex(of: i)!].y, d[loop.firstIndex(of: i)!].x)
                s.start += n * simd_dot(room.walls[i].start - walls[i].start, n)
            }
            return s
        }
        return room
    }

    /// A viga acompanha a parede paralela mais próxima, e a ponta que encostava numa parede continua encostada.
    private func moved(_ beam: Beam, to room: Room, _ loop: [Int]) -> Beam {
        let d = beam.direction, middle = (beam.start + beam.end) / 2
        guard simd_distance(beam.start, beam.end) > 0.01 else { return beam }
        func away(_ p: SIMD2<Double>, _ w: Wall) -> Double { abs(simd_dot(p - w.start, SIMD2(-w.direction.y, w.direction.x))) }
        func reach(_ p: SIMD2<Double>, _ w: Wall) -> Double { simd_distance(p, w.start + w.direction * min(max(simd_dot(p - w.start, w.direction), 0), w.length.value)) }
        var out = beam
        if let i = loop.filter({ abs(simd_dot(walls[$0].direction, d)) > 0.98 }).min(by: { away(middle, walls[$0]) < away(middle, walls[$1]) }) {
            let n = SIMD2(-d.y, d.x), shift = n * simd_dot(room.walls[i].start - walls[i].start, n)
            out.start += shift
            out.end += shift
        }
        for end in [\Beam.start, \.end] {
            guard let i = loop.min(by: { reach(beam[keyPath: end], walls[$0]) < reach(beam[keyPath: end], walls[$1]) }), reach(beam[keyPath: end], walls[i]) < 0.05 else { continue }
            let w = room.walls[i], n = SIMD2(-w.direction.y, w.direction.x), slope = simd_dot(d, n)
            if abs(slope) > 0.3 { out[keyPath: end] += d * (simd_dot(w.start - out[keyPath: end], n) / slope) }
        }
        return out
    }
}

extension Room {
    /// Refaz o ajuste que o cômodo anterior já tinha. Só valem as paredes ajustadas antes e com a trena ainda digitada.
    func keepingTapeFit(of old: Room) -> Room {
        let fixed = Set(old.walls.filter { $0.lengthOrigin == .manual && $0.tapeLength != nil }.map(\.id))
        guard !fixed.isEmpty else { return self }
        var room = self
        for i in room.walls.indices where !fixed.contains(room.walls[i].id) { room.walls[i].tapeLength = nil }
        guard var fit = try? room.adjustedToTape() else {
            room = self
            room.warnings.append("O ajuste pela trena não pôde ser refeito. Confira os números da trena e toque em Ajustar a planta pela trena.")
            return room
        }
        for i in fit.walls.indices { fit.walls[i].tapeLength = walls[i].tapeLength }
        return fit
    }
}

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
        return room
    }
}

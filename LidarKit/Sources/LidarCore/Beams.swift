import Foundation
import simd

// Vigas nos desenhos. Quem acha é o processamento; aqui só entra o que foi confirmado, ou tudo na prévia.

extension Beam {
    var direction: SIMD2<Double> { simd_normalize(end - start) }

    /// Contorno em planta, anti-horário.
    var footprint: [SIMD2<Double>] {
        let side = SIMD2(-direction.y, direction.x) * width.value / 2
        return [start - side, end - side, end + side, start + side]
    }

    /// Largura x altura, do teto para baixo.
    var label: String { "Viga \(metres(width)) x \(metres(drop))" }
    var origin: Origin { width.origin == .deduced || drop.origin == .deduced ? .deduced : .manual }

    /// Trecho da viga ao longo da reta que passa por `p`, contado a partir de `p`. Vale o que está a até `reach` da reta.
    func extent(from p: SIMD2<Double>, along d: SIMD2<Double>, within reach: Double) -> (from: Double, to: Double)? {
        let n = SIMD2(-d.y, d.x)
        var shape = footprint.map { SIMD2(simd_dot($0 - p, d), simd_dot($0 - p, n)) }
        for sign in [1.0, -1.0] {
            shape = shape.indices.flatMap { i -> [SIMD2<Double>] in
                let a = shape[i], b = shape[(i + 1) % shape.count], inA = a.y * sign <= reach, inB = b.y * sign <= reach
                let cross = inA != inB ? [a + (b - a) * ((reach * sign - a.y) / (b.y - a.y))] : []
                return (inA ? [a] : []) + cross
            }
        }
        guard let from = shape.map(\.x).min(), let to = shape.map(\.x).max(), to - from > 0.01 else { return nil }
        return (from, to)
    }
}

extension Room {
    var beamsAreConfirmed: Bool { (beams ?? []).allSatisfy { $0.status != .pending } }

    /// Vigas que vão para o desenho. A pendente só passa nas prévias: a emissão é barrada antes.
    var drawnBeams: [Beam] {
        (beams ?? []).filter { $0.status != .rejected && simd_distance($0.start, $0.end) > 0.01 && $0.width.value > 0 && $0.drop.value > 0 }
    }

    /// Lugar do nome: longe das paredes, das vigas e das portas que abrem para dentro. Com `points`, também dos pontos do teto.
    public func labelSpot(points: Bool = false, arriving: [Stair] = []) -> SIMD2<Double> {
        guard isClosed else { return walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(max(1, walls.count)) }
        let leaves = openings.filter { $0.swing?.inward == true }.compactMap { leaf($0, through: 0) }
        let marks = points ? electricalPoints.filter { $0.wallID == nil && $0.status != .rejected }.map { ($0.ceilingPosition, $0.ceilingPosition) } : []
        return interiorPoint(outline.map(\.start), avoiding: drawnBeams.map { ($0.start, $0.end) } + ((stairs ?? []) + arriving).flatMap(\.steps).flatMap { s in s.indices.map { (s[$0], s[($0 + 1) % s.count]) } } + leaves.flatMap { [($0.hinge, $0.tip), ($0.tip, $0.jamb)] } + marks)
    }

    /// Viga acrescentada à mão, paralela a uma parede e de um lado a outro do cômodo. A distância vai da parede até a face mais próxima da viga.
    public func beam(along wall: Wall.ID, distance: Double, width: Double, drop: Double) -> Beam? {
        guard isClosed, let w = outline.first(where: { $0.id == wall }), distance >= 0, width > 0, drop > 0, drop < ceilingHeight.value else { return nil }
        let p = w.start + inward(w) * (distance + width / 2), cut = SectionCut(point: p, angle: atan2(w.direction.y, w.direction.x))
        guard let span = spans(cut).max(by: { $0.to - $0.from < $1.to - $1.from }) else { return nil }
        return Beam(id: UUID(), start: p + cut.along * span.from, end: p + cut.along * span.to, width: Measure(width, .manual), drop: Measure(drop, .manual), status: .confirmed)
    }

    /// Onde a viga está, para o usuário achar no teto.
    public func place(of beam: Beam) -> String {
        let length = simd_distance(beam.start, beam.end), middle = (beam.start + beam.end) / 2
        guard length > 0.01 else { return "" }
        let near = walls.enumerated().compactMap { i, w -> (index: Int, distance: Double)? in
            guard w.length.value > 0.01, abs(simd_dot(w.direction, beam.direction)) > 0.98 else { return nil }
            let s = simd_dot(middle - w.start, w.direction), distance = simd_dot(middle - w.start, inward(w)) - beam.width.value / 2
            return s > 0 && s < w.length.value && distance > -0.1 ? (i, distance) : nil
        }.min { $0.distance < $1.distance }
        let position = near.map { $0.distance < 0.03 ? "encostada na parede \(wallTag($0.index)), " : "a \(metres($0.distance)) m da parede \(wallTag($0.index)), " } ?? ""
        return position + "\(metres(length)) m de comprimento"
    }
}

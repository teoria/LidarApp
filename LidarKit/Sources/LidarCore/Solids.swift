import Foundation
import simd

/// Prisma de pé: contorno em planta, base e altura, em metros. É o que a tela em 3D desenha.
public struct Solid: Sendable {
    public enum Kind: Sendable, CaseIterable { case floor, wall, door, window, beam, pendingBeam, stair, point }
    public var kind: Kind
    public var outline: [SIMD2<Double>]
    public var base: Double
    public var height: Double
}

/// Cômodos de um andar em 3D, todos nas mesmas coordenadas. Com `cut`, tudo acima dessa altura sai, para ver por dentro.
public func solids(_ rooms: [Room], cut: Double = .infinity) -> [Solid] {
    var out: [Solid] = []
    func add(_ kind: Solid.Kind, _ outline: [SIMD2<Double>], _ from: Double, _ to: Double) {
        let top = min(to, cut)
        if outline.count > 2, abs(signedArea(outline)) > 1e-6, top - from > 1e-3 { out.append(Solid(kind: kind, outline: outline, base: from, height: top - from)) }
    }
    let bodies = wallBodies(rooms), slab = 0.05
    /// Vãos em planta: a parede dividida por dois cômodos é furada dos dois lados, mesmo que só um tenha visto a porta.
    var holes: [Hole] = []
    for (room, own) in zip(rooms, bodies) {
        for (w, body) in zip(room.walls, own) where !body.footprint.isEmpty {
            for (o, a, b) in room.holes(in: w) {
                let low = max(0, o.sill.value), high = o.sill.value + o.height.value
                holes.append(Hole(wall: w.id, p: w.start + w.direction * a, q: w.start + w.direction * b, outward: body.outward, through: body.through(a, b), low: low, high: high))
            }
        }
    }
    for (room, own) in zip(rooms, bodies) {
        let ceiling = room.ceilingHeight.value
        add(.floor, room.outline.map(\.start), -slab, 0)
        for (w, body) in zip(room.walls, own) where !body.footprint.isEmpty {
            let d = w.direction, span = room.span(of: w), top = span.bottom + span.height.value
            func x(_ p: SIMD2<Double>) -> Double { simd_dot(p - w.start, d) }
            let cuts = holes.compactMap { h -> (from: Double, to: Double, low: Double, high: Double)? in
                if h.wall != w.id {
                    let gap = simd_dot(h.p - w.start, body.outward)
                    guard simd_dot(h.outward, body.outward) < -0.99, gap > 0.05 - 1e-6, gap < h.through + 0.01 else { return nil }
                }
                let a = x(h.p), b = x(h.q)
                return (min(a, b), max(a, b), h.low, h.high)
            }
            var stops: [Double] = body.footprint.map(x) + body.pieces.map(\.to)
            for c in cuts { stops += [c.from, c.to] }
            stops.sort()
            for (a, b) in zip(stops, stops.dropFirst()) where b - a > 1e-4 {
                let slice = between(a, b, body.footprint, x), middle = (a + b) / 2
                var z = span.bottom
                for c in cuts.filter({ $0.from < middle && $0.to > middle }).sorted(by: { $0.low < $1.low }) {
                    add(.wall, slice, z, min(c.low, top))
                    z = max(z, c.high)
                }
                add(.wall, slice, z, top)
            }
            for (o, a, b) in room.holes(in: w) {
                let depth = body.piece(at: (a + b) / 2).depth, p = w.start + d * a, q = w.start + d * b, low = max(0, o.sill.value), high = min(top, o.sill.value + o.height.value)
                func strip(_ near: Double, _ far: Double) -> [SIMD2<Double>] {
                    let n = body.outward * near, f = body.outward * far
                    return [p + n, q + n, q + f, p + f]
                }
                if low < 0.05 { add(.floor, strip(0, body.through(a, b)), -slab, 0) }
                if o.kind == .door { add(.door, strip(depth * 0.35, depth * 0.65), low, high) }
                if o.kind == .window { add(.window, strip(depth * 0.4, depth * 0.6), low, high) }
            }
        }
        for b in room.drawnBeams where b.drop.value < ceiling { add(b.status == .pending ? .pendingBeam : .beam, b.footprint, ceiling - b.drop.value, ceiling) }
        for s in room.stairs ?? [] {
            for (k, step) in s.steps.enumerated() { add(.stair, step, Double(max(0, k - 1)) * s.rise.value, Double(k + 1) * s.rise.value) }
        }
        for p in room.electricalPoints where p.status == .confirmed {
            guard let at = p.position(in: room) else { continue }
            let w = room.walls.first { $0.id == p.wallID }, d = (w?.direction ?? SIMD2(1, 0)) * 0.05, n = w.map { room.inward($0) * 0.03 } ?? SIMD2(0, 0.05)
            add(.point, [at - d, at + d, at + d + n, at - d + n], p.height.value - 0.06, p.height.value + 0.06)
        }
    }
    return out
}

private struct Hole { let wall: UUID, p: SIMD2<Double>, q: SIMD2<Double>, outward: SIMD2<Double>, through: Double, low: Double, high: Double }

/// Parte do contorno entre duas posições ao longo da parede.
private func between(_ a: Double, _ b: Double, _ outline: [SIMD2<Double>], _ x: (SIMD2<Double>) -> Double) -> [SIMD2<Double>] {
    [(a, 1.0), (b, -1.0)].reduce(outline) { shape, edge in
        shape.indices.flatMap { i -> [SIMD2<Double>] in
            let p = shape[i], q = shape[(i + 1) % shape.count], u = (x(p) - edge.0) * edge.1, v = (x(q) - edge.0) * edge.1
            return (u >= 0 ? [p] : []) + (u * v < 0 ? [p + (q - p) * (u / (u - v))] : [])
        }
    }
}

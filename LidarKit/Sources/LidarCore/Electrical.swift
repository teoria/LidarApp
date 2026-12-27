import Foundation
import simd

/// Ponto elétrico visível. Nada aqui descreve fiação, circuito real ou carga: esses campos são texto do usuário.
public struct ElectricalPoint: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case outlet = "tomada"
        case lightSwitch = "interruptor"
        case switchOutlet = "interruptorComTomada"
        case ceilingLight = "luzTeto"
        case sconce = "arandela"
        case spot = "spot"
        case ceilingFan = "ventilador"
        case panel = "quadro"
        case airConditioner = "arCondicionado"
        case blankPlate = "placaCega"
        case sensor = "sensor"
        case raceway = "canaleta"

        public var name: String {
            switch self {
            case .outlet: "Tomada"
            case .lightSwitch: "Interruptor"
            case .switchOutlet: "Interruptor com tomada"
            case .ceilingLight: "Ponto de luz no teto"
            case .sconce: "Arandela"
            case .spot: "Spot embutido"
            case .ceilingFan: "Ventilador de teto"
            case .panel: "Quadro de distribuição"
            case .airConditioner: "Ponto de ar-condicionado"
            case .blankPlate: "Placa cega"
            case .sensor: "Sensor de presença"
            case .raceway: "Canaleta de rodapé"
            }
        }
        public var isOnCeiling: Bool { [.ceilingLight, .spot, .ceilingFan].contains(self) }
    }

    public enum Status: String, Codable, Sendable { case pending = "pendente", confirmed = "confirmado", rejected = "descartado" }

    public var id = UUID()
    public var kind: Kind
    /// Vazio quando o ponto está no teto.
    public var wallID: UUID?
    /// Distância do início da parede, quando há parede.
    public var along = 0.0
    /// Posição na planta, quando está no teto.
    public var ceilingPosition = SIMD2<Double>.zero
    /// Altura a partir do piso.
    public var height: Measure
    public var status: Status
    /// Quantas marcações formaram este ponto.
    public var observations = 1
    /// Foto da marcação, relativa à pasta da sessão.
    public var photo: String?
    public var circuit = ""
    public var voltage = ""

    public init(kind: Kind, wallID: UUID?, along: Double = 0, ceilingPosition: SIMD2<Double> = .zero, height: Measure, status: Status) {
        self.kind = kind
        self.wallID = wallID
        self.along = along
        self.ceilingPosition = ceilingPosition
        self.height = height
        self.status = status
    }

    public func position(in room: Room) -> SIMD2<Double>? {
        guard let wallID else { return ceilingPosition }
        return room.walls.first { $0.id == wallID }.map { $0.start + $0.direction * along }
    }
}

/// Uma observação bruta: o usuário mirou e tocou, ou o detector achou num quadro.
public struct ElectricalMark: Codable, Sendable {
    public enum Source: String, Codable, Sendable { case user = "usuario", detector }
    public var id = UUID()
    public var kind: ElectricalPoint.Kind
    /// Posição no mundo do ARKit.
    public var position: SIMD3<Float>
    public var source: Source
    public var photo: String?
    /// Hora do quadro, para corrigir a posição junto com as paredes.
    public var timestamp: Double?
    public init(kind: ElectricalPoint.Kind, position: SIMD3<Float>, source: Source, photo: String? = nil) {
        self.kind = kind
        self.position = position
        self.source = source
        self.photo = photo
    }
}

extension Frame {
    /// Posição no mundo de um pixel da imagem, pela mediana da profundidade em volta. Nulo sem dado confiável.
    public func worldPoint(at pixel: SIMD2<Double>, _ p: ProcessingParameters = .init()) -> SIMD3<Float>? {
        guard let depth, tracking == .normal else { return nil }
        let u = Int(pixel.x / Double(imageSize.x) * Double(depth.width)), v = Int(pixel.y / Double(imageSize.y) * Double(depth.height))
        var near: [Double] = []
        for y in max(0, v - 3)...max(0, min(depth.height - 1, v + 3)) {
            for x in max(0, u - 3)...max(0, min(depth.width - 1, u + 3)) where x < depth.width && y < depth.height {
                let i = y * depth.width + x, d = depth.values[i] * p.depthScale
                if depth.confidence[i] >= p.minConfidence, p.depthRange.contains(d) { near.append(Double(d)) }
            }
        }
        guard near.count >= 10 else { return nil }
        let d = Float(median(near))
        let camera = SIMD4((Float(pixel.x) - intrinsics[2][0]) / intrinsics[0][0] * d,
                           -(Float(pixel.y) - intrinsics[2][1]) / intrinsics[1][1] * d, -d, 1)
        let w = pose * camera
        return SIMD3(w.x, w.y, w.z)
    }
}

/// Agrupa marcações repetidas e prende cada ponto à parede ou ao teto.
public struct ElectricalLocator: Sendable {
    /// Placas do mesmo ponto vistas em quadros diferentes.
    public var detectorRadius: Float = 0.12
    /// Dois toques do usuário só são o mesmo ponto se quase coincidem: tomadas vizinhas são comuns.
    public var userRadius: Float = 0.04
    public var minDetections = 3
    public var maxWallDistance = 0.20
    public init() {}

    public func locate(_ marks: [ElectricalMark], in room: Room) -> (points: [ElectricalPoint], unplaced: Int) {
        var groups: [[ElectricalMark]] = []
        // Os toques do usuário vêm antes e servem de centro para as detecções.
        for mark in marks.filter({ $0.source == .user }) + marks.filter({ $0.source == .detector }) {
            let radius = mark.source == .user ? userRadius : detectorRadius
            let distances = groups.map { simd_distance(center($0), mark.position) }
            if let i = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[i] <= radius { groups[i].append(mark) }
            else { groups.append([mark]) }
        }
        var points: [ElectricalPoint] = [], unplaced = 0
        for group in groups {
            let byUser = group.contains { $0.source == .user }
            guard byUser || group.count >= minDetections else { continue }
            guard var point = place(center(group), kind(group), room) else { unplaced += 1; continue }
            point.status = byUser ? .confirmed : .pending
            point.observations = group.count
            point.photo = group.lazy.compactMap(\.photo).first
            points.append(point)
        }
        return (points, unplaced)
    }

    /// Posição só dos toques do usuário, quando há.
    private func center(_ group: [ElectricalMark]) -> SIMD3<Float> {
        let user = group.filter { $0.source == .user }, used = user.isEmpty ? group : user
        return used.reduce(SIMD3<Float>()) { $0 + $1.position } / Float(used.count)
    }

    private func kind(_ group: [ElectricalMark]) -> ElectricalPoint.Kind {
        if let last = group.last(where: { $0.source == .user }) { return last.kind }
        let votes = Dictionary(grouping: group, by: \.kind).mapValues(\.count)
        return votes.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }!.key
    }

    private func place(_ world: SIMD3<Float>, _ kind: ElectricalPoint.Kind, _ room: Room) -> ElectricalPoint? {
        let p = plan(world), height = Measure(Double(world.y) - room.floorLevel, .measured)
        if kind.isOnCeiling {
            guard height.value > room.ceilingHeight.value - 0.8 else { return nil }
            return ElectricalPoint(kind: kind, wallID: nil, ceilingPosition: p, height: height, status: .pending)
        }
        let candidates = room.walls.map { w -> (wall: Wall, along: Double, distance: Double) in
            let s = min(max(simd_dot(p - w.start, w.direction), 0), w.length.value)
            return (w, s, simd_distance(p, w.start + w.direction * s))
        }
        guard let best = candidates.min(by: { $0.distance < $1.distance }), best.distance <= maxWallDistance else { return nil }
        return ElectricalPoint(kind: kind, wallID: best.wall.id, along: best.along, height: height, status: .pending)
    }
}

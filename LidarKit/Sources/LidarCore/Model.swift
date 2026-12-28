import Foundation
import simd

public enum Origin: String, Codable, Sendable {
    case measured = "medido"
    case deduced = "deduzido"
    case manual = "manual"
}

/// Medida em metros com a origem do dado.
public struct Measure: Codable, Sendable, Equatable {
    public var value: Double
    public var origin: Origin
    public init(_ value: Double, _ origin: Origin) {
        self.value = value
        self.origin = origin
    }
}

public struct Project: Codable, Sendable, Identifiable {
    public static let currentFormat = 1
    public var formatVersion = Project.currentFormat
    public var id = UUID()
    public var name: String
    public var address = ""
    public var createdAt = Date()
    public var floors = [Floor(name: "Térreo")]
    /// Papel, escala e responsável das pranchas.
    public var sheet: SheetStyle?
    public init(name: String) { self.name = name }
}

public struct Floor: Codable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var rooms: [Room] = []
    /// Altura do piso em relação ao primeiro andar da lista. Medida pela escada ou digitada.
    public var level: Measure?
    public init(name: String) { self.name = name }
}

public struct Room: Codable, Sendable, Identifiable {
    public var id = UUID()
    public var name: String
    public var sessionID: UUID?
    public var walls: [Wall]
    public var openings: [Opening]
    /// Do piso até a superfície que se vê: a laje ou, com forro, o gesso.
    public var ceilingHeight: Measure
    /// Marcado pelo usuário. O LiDAR não atravessa o gesso, então a laje não é medida.
    public var hasPlasterCeiling: Bool?
    /// Distância do gesso até a laje, digitada.
    public var plasterDrop: Double?
    /// Altura da moldura (roda-teto) na parede, do teto para baixo. Não muda o pé-direito, que vai até o teto plano.
    public var mouldingHeight: Double?
    /// As paredes formam um polígono fechado. Sem isso não há área.
    public var isClosed: Bool
    public var warnings: [String] = []
    public var electricalPoints: [ElectricalPoint] = []
    /// Altura do piso no mundo do ARKit. Liga o cômodo à gravação.
    public var floorLevel = 0.0
    /// Fração vista do teto e do piso, de 0 a 1. Vazio sem profundidade.
    public var ceilingCoverage: Double?
    public var floorCoverage: Double?
    public var reviewedAt: Date?
    /// Leva o cômodo das coordenadas da gravação para as do projeto. Vazio: ainda não posicionado na planta do andar.
    public var placement: GravityTransform?
    /// Preenchido quando outro scan do mesmo lugar ficou no lugar deste: é a posição que ele tinha. Assim ele sai das entregas sem ser apagado.
    public var replacedPlacement: GravityTransform?
    /// Observações do levantamento, para o relatório.
    public var notes: String?
    /// Vigas e rebaixos achados no teto. Entram na entrega só depois de confirmados.
    public var beams: [Beam]?
    /// Escadas que partem deste cômodo para o andar de cima.
    public var stairs: [Stair]?
    /// Onde estavam os vãos que o usuário apagou, nas coordenadas do cômodo.
    public var dismissedOpenings: [SIMD2<Double>]?

    public init(name: String, sessionID: UUID? = nil, walls: [Wall], openings: [Opening],
                ceilingHeight: Measure, isClosed: Bool, warnings: [String] = []) {
        self.name = name
        self.sessionID = sessionID
        self.walls = walls
        self.openings = openings
        self.ceilingHeight = ceilingHeight
        self.isClosed = isClosed
        self.warnings = warnings
    }

    /// Do piso até a laje, quando o rebaixo do gesso foi informado.
    public var slabHeight: Measure? {
        guard hasPlasterCeiling == true, let plasterDrop else { return nil }
        return Measure(ceilingHeight.value + plasterDrop, .manual)
    }

    /// Paredes que formam o contorno, em ordem anti-horária.
    public var outline: [Wall] { isClosed ? walls.filter(\.inOutline) : [] }

    public var area: Measure? {
        guard isClosed else { return nil }
        return Measure(abs(signedArea(outline.map(\.start))), origin(of: outline))
    }

    public var perimeter: Measure? {
        guard isClosed else { return nil }
        return Measure(outline.reduce(0) { $0 + $1.length.value }, origin(of: outline))
    }

    private func origin(of walls: [Wall]) -> Origin {
        walls.contains { $0.lengthOrigin == .deduced } ? .deduced : .measured
    }
}

public struct Wall: Codable, Sendable, Identifiable {
    public var id: UUID
    /// Face interna, no plano da planta.
    public var start: SIMD2<Double>
    public var end: SIMD2<Double>
    /// Origem do comprimento. O valor sai sempre dos cantos.
    public var lengthOrigin: Origin
    public var inOutline: Bool
    /// Fração vista da parede, fora dos vãos, de 0 a 1. Vazio sem profundidade.
    public var coverage: Double?
    /// Fração vista de frente e de perto, o que a procura de pontos elétricos exige.
    public var electricalCoverage: Double?
    /// Medida de trena digitada pelo usuário. Serve de gabarito, e só move a parede em `adjustedToTape`.
    public var tapeLength: Double?
    /// Quanto faltou à parede no scan, embaixo e em cima, em relação às outras. Vazio quando ela saiu inteira.
    public var gap: WallGap?
    /// Comparação com a parede oposta. Vazio quando não há oposta.
    public var opposite: OppositeCheck?
    /// Passagens do sensor por esta parede e quanto elas discordam. Vazio sem profundidade.
    public var visits: WallVisits?
    /// Digitada, ou medida entre dois cômodos. Vazia: vale `Wall.standardThickness`, como dedução.
    public var thickness: Measure?
    public static let standardThickness = 0.15

    public init(id: UUID, start: SIMD2<Double>, end: SIMD2<Double>, lengthOrigin: Origin, inOutline: Bool) {
        self.id = id
        self.start = start
        self.end = end
        self.lengthOrigin = lengthOrigin
        self.inOutline = inOutline
    }

    /// Sem isto, ausência de ponto na parede não quer dizer nada.
    public var isElectricallyVerified: Bool { (electricalCoverage ?? 0) >= 0.8 }

    public var length: Measure { Measure(simd_distance(start, end), lengthOrigin) }
    public var direction: SIMD2<Double> { simd_normalize(end - start) }
}

/// Ângulo entre a parede e a que está de frente para ela.
public struct OppositeCheck: Codable, Sendable, Equatable {
    public var wallID: UUID
    /// Em graus, antes do ajuste. Zero é paralela.
    public var angle: Double
    /// Quanto o ângulo afasta a ponta da parede, em metros, antes do ajuste.
    public var drift: Double
    /// O app pôs a parede paralela, porque a diferença cabia no erro do sensor.
    public var adjusted: Bool
}

public struct WallVisits: Codable, Sendable, Equatable {
    public var count: Int
    /// Maior distância entre a posição da parede em duas passagens, em metros.
    public var spread: Double
}

/// Viga ou rebaixo: faixa do teto mais baixa que o resto. `start` e `end` são o eixo dela na planta.
public struct Beam: Codable, Sendable, Identifiable {
    public var id: UUID
    public var start: SIMD2<Double>
    public var end: SIMD2<Double>
    public var width: Measure
    /// Do teto até a face de baixo.
    public var drop: Measure
    public var status: ElectricalPoint.Status
    public init(id: UUID, start: SIMD2<Double>, end: SIMD2<Double>, width: Measure, drop: Measure, status: ElectricalPoint.Status) {
        self.id = id
        self.start = start
        self.end = end
        self.width = width
        self.drop = drop
        self.status = status
    }
}

/// Parede que saiu mais baixa que as outras. O app sugere completar; quem decide é o usuário, que sabe se é meia-parede.
public struct WallGap: Codable, Sendable, Equatable {
    public enum Answer: String, Codable, Sendable { case complete = "completar", short = "baixa" }
    /// Do piso até onde a parede começou, e de onde ela acabou até o teto, em metros.
    public var below: Double
    public var above: Double
    /// Vazio até o usuário responder. Até lá a parede vale inteira, como dedução.
    public var answer: Answer?
}

extension Room {
    /// Faixa de altura da parede: inteira, a não ser que o usuário tenha dito que ela é baixa mesmo.
    public func span(of wall: Wall) -> (bottom: Double, height: Measure) {
        guard let gap = wall.gap else { return (0, ceilingHeight) }
        guard gap.answer == .short else { return (0, Measure(ceilingHeight.value, .deduced)) }
        return (gap.below, Measure(max(0.05, ceilingHeight.value - gap.below - gap.above), .deduced))
    }
}

public struct Opening: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case door = "porta"
        case window = "janela"
        case opening = "vao"
    }
    public var id: UUID
    public var wallID: UUID
    public var kind: Kind
    /// Distância do início da parede até o centro do vão.
    public var center: Double
    public var width: Measure
    public var height: Measure
    public var sill: Measure
    /// Para onde a porta abre. O LiDAR não vê isso: só o usuário informa.
    public var swing: DoorSwing?

    public init(id: UUID, wallID: UUID, kind: Kind, center: Double, width: Measure, height: Measure, sill: Measure) {
        self.id = id
        self.wallID = wallID
        self.kind = kind
        self.center = center
        self.width = width
        self.height = height
        self.sill = sill
    }
}

public struct DoorSwing: Codable, Sendable, Equatable {
    /// A dobradiça fica do lado do início da parede (`Wall.start`).
    public var hingeAtStart: Bool
    /// Abre para dentro deste cômodo.
    public var inward: Bool
    public init(hingeAtStart: Bool, inward: Bool) {
        self.hingeAtStart = hingeAtStart
        self.inward = inward
    }
}

/// A, B, ..., Z, A1, B1: a letra da parede nas telas e nos avisos.
public func wallTag(_ i: Int) -> String {
    String(UnicodeScalar(UInt8(65 + i % 26))) + (i < 26 ? "" : "\(i / 26)")
}

/// Área com sinal: positiva quando os pontos estão em ordem anti-horária.
public func signedArea(_ p: [SIMD2<Double>]) -> Double {
    var sum = 0.0
    for i in p.indices {
        let a = p[i], b = p[(i + 1) % p.count]
        sum += a.x * b.y - b.x * a.y
    }
    return sum / 2
}

/// Comparação das medidas do app com a trena. Parede já ajustada pela trena não conta: o erro dela seria sempre zero.
public struct TapeReport: Codable, Sendable, Equatable {
    public var count: Int
    public var meanError: Double
    public var maxError: Double

    public init?(_ walls: [Wall]) {
        let errors = walls.filter { $0.lengthOrigin != .manual }.compactMap { w in w.tapeLength.map { abs($0 - w.length.value) } }
        guard !errors.isEmpty else { return nil }
        count = errors.count
        meanError = errors.reduce(0, +) / Double(errors.count)
        maxError = errors.max()!
    }
}

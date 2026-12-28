import Foundation

/// Quadro de áreas e quantitativos de um cômodo fechado.
public struct Quantities: Codable, Sendable {
    public var floorArea: Measure
    public var ceilingArea: Measure
    /// Paredes do contorno, sem descontar vãos.
    public var grossWallArea: Measure
    /// Descontados portas, janelas e vãos.
    public var netWallArea: Measure
    /// Perímetro menos a largura do que chega ao piso.
    public var baseboard: Measure
    public var doors: Int
    public var windows: Int
    public var openings: Int
    public var points: [ElectricalPoint.Kind: Int]

    /// Nulo num cômodo aberto: sem contorno, qualquer soma seria inventada.
    public init?(_ room: Room) {
        guard let area = room.area, let perimeter = room.perimeter else { return nil }
        let walls = Set(room.outline.map(\.id)), height = room.ceilingHeight
        // Um vão não desconta mais que a própria parede.
        let holes = room.openings.filter { walls.contains($0.wallID) }.map { o -> (width: Double, height: Double, floor: Bool, origins: [Origin]) in
            let length = room.walls.first { $0.id == o.wallID }!.length.value
            let left = max(0, o.center - o.width.value / 2), right = min(length, o.center + o.width.value / 2)
            let bottom = max(0, o.sill.value), top = min(height.value, o.sill.value + o.height.value)
            return (max(0, right - left), max(0, top - bottom), o.sill.value < 0.05, [o.width.origin, o.height.origin])
        }
        func worst(_ o: [Origin]) -> Origin { o.contains(.deduced) ? .deduced : o.contains(.manual) ? .manual : .measured }

        floorArea = area
        // Teto assumido plano: é dedução mesmo com o contorno medido.
        ceilingArea = Measure(area.value, .deduced)
        let spans = room.outline.map { ($0.length.value, room.span(of: $0).height) }
        let gross = spans.reduce(0) { $0 + $1.0 * $1.1.value }, wallOrigin = worst([perimeter.origin, height.origin] + spans.map(\.1.origin))
        grossWallArea = Measure(gross, wallOrigin)
        netWallArea = Measure(max(0, gross - holes.reduce(0) { $0 + $1.width * $1.height }), worst([wallOrigin] + holes.flatMap(\.origins)))
        let atFloor = holes.filter(\.floor)
        baseboard = Measure(max(0, perimeter.value - atFloor.reduce(0) { $0 + $1.width }), worst([perimeter.origin] + atFloor.map { $0.origins[0] }))
        doors = room.openings.filter { $0.kind == .door }.count
        windows = room.openings.filter { $0.kind == .window }.count
        openings = room.openings.filter { $0.kind == .opening }.count
        points = Dictionary(grouping: room.electricalPoints.filter { $0.status == .confirmed }, by: \.kind).mapValues(\.count)
    }

    /// CSV com ponto e vírgula e decimal com vírgula, como o Excel em português espera.
    public static func csv(_ rooms: [Room]) -> String {
        var lines = ["Cômodo;Item;Quantidade;Unidade;Origem"]
        for room in rooms {
            let name = field(room.name)
            guard let q = Quantities(room) else {
                lines.append("\(name);Cômodo aberto, sem quantitativos;;;")
                continue
            }
            for (item, m, unit) in [("Piso", q.floorArea, "m²"), (room.hasPlasterCeiling == true ? "Forro de gesso" : "Forro", q.ceilingArea, "m²"), ("Parede bruta", q.grossWallArea, "m²"),
                                    ("Parede líquida", q.netWallArea, "m²"), ("Rodapé", q.baseboard, "m")] {
                lines.append("\(name);\(item);\(metres(m.value));\(unit);\(m.origin.rawValue)")
            }
            // Corre no alto da parede, então portas e janelas não descontam.
            if let m = room.mouldingHeight, m > 0, let p = room.perimeter { lines.append("\(name);Moldura do teto;\(metres(p.value));m;\(p.origin.rawValue)") }
            for (item, n) in [("Portas", q.doors), ("Janelas", q.windows), ("Vãos", q.openings)] { lines.append("\(name);\(item);\(n);un;") }
            let beams = room.drawnBeams.filter { $0.status == .confirmed }.count
            if beams > 0 { lines.append("\(name);Vigas;\(beams);un;") }
            for s in room.stairs ?? [] { lines.append("\(name);Degraus da escada (\(metres(s.rise)) x \(metres(s.tread)));\(s.risers);un;\(Origin.manual.rawValue)") }
            for kind in ElectricalPoint.Kind.allCases { if let n = q.points[kind] { lines.append("\(name);\(kind.name);\(n);un;") } }
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"  // a marca faz o Excel ler os acentos
    }

    /// O nome vem do usuário: aspas protegem o separador, e o apóstrofo impede que vire fórmula.
    private static func field(_ s: String) -> String {
        let safe = s.first.map { "=+-@\t\r".contains($0) } == true ? "'" + s : s
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

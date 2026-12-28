import Foundation
import simd

/// Modelo em IFC4 (STEP), em metros: andares, ambientes, paredes com vãos, portas, janelas, vigas e pontos elétricos visíveis.
public enum IFC {
    public static func render(project: Project, date: Date = Date()) throws -> Data {
        guard project.rooms.contains(where: { !$0.walls.isEmpty }) else { throw FloorPlanError.nothingToDraw }
        guard project.rooms.allSatisfy({ $0.reviewedAt != nil }) else { throw FloorPlanError.notReviewed }
        guard project.rooms.allSatisfy(\.pointsAreConfirmed) else { throw FloorPlanError.pendingPoints }
        guard project.rooms.allSatisfy(\.beamsAreConfirmed) else { throw FloorPlanError.pendingBeams }
        // Um cômodo solto cairia em cima de outro. Com um só no projeto não há como errar.
        guard project.rooms.count == 1 || project.rooms.allSatisfy({ $0.placement != nil }) else { throw FloorPlanError.notPlaced }

        var body = "", count = 0, used = Set<UUID>()
        func add(_ s: String) -> String { count += 1; body += "#\(count)=\(s);\n"; return "#\(count)" }
        func guid(_ id: UUID? = nil) -> String {
            let own = id.flatMap { used.insert($0).inserted ? $0 : nil } ?? UUID()
            return "'\(compress(own))'"
        }
        func n(_ v: Double) -> String {
            let s = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), v)
            return s == "-0.00000" ? "0.00000" : s
        }
        func point(_ x: Double, _ y: Double, _ z: Double) -> String { add("IFCCARTESIANPOINT((\(n(x)),\(n(y)),\(n(z))))") }
        func list(_ ids: [String]) -> String { "(" + ids.joined(separator: ",") + ")" }

        let up = add("IFCDIRECTION((0.,0.,1.))"), east = add("IFCDIRECTION((1.,0.,0.))"), origin = point(0, 0, 0)
        let axes = add("IFCAXIS2PLACEMENT3D(\(origin),\(up),\(east))")
        func placement(_ parent: String, _ x: Double, _ y: Double, _ z: Double, _ d: SIMD2<Double> = SIMD2(1, 0)) -> String {
            let axis = add("IFCAXIS2PLACEMENT3D(\(point(x, y, z)),\(up),\(add("IFCDIRECTION((\(n(d.x)),\(n(d.y)),0.))")))")
            return add("IFCLOCALPLACEMENT(\(parent),\(axis))")
        }
        let model = add("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-05,\(axes),$)")
        let context = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,\(model),$,.MODEL_VIEW.,$)")
        let units = add("IFCUNITASSIGNMENT(" + list([("LENGTHUNIT", "METRE"), ("AREAUNIT", "SQUARE_METRE"), ("VOLUMEUNIT", "CUBIC_METRE"), ("PLANEANGLEUNIT", "RADIAN")]
            .map { add("IFCSIUNIT(*,.\($0.0).,$,.\($0.1).)") }) + ")")
        /// Prisma: contorno na base e altura.
        func solid(_ outline: [SIMD2<Double>], from z: Double, height: Double) -> String {
            let points = outline.map { add("IFCCARTESIANPOINT((\(n($0.x)),\(n($0.y))))") }
            let profile = add("IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,\(add("IFCPOLYLINE(\(list(points + [points[0]])))")))")
            let base = add("IFCAXIS2PLACEMENT3D(\(point(0, 0, z)),\(up),\(east))")
            return add("IFCEXTRUDEDAREASOLID(\(profile),\(base),\(up),\(n(height)))")
        }
        func shape(_ solids: [String]) -> String { add("IFCPRODUCTDEFINITIONSHAPE($,$,(\(add("IFCSHAPEREPRESENTATION(\(context),'Body','SweptSolid',\(list(solids)))"))))") }
        func prism(_ outline: [SIMD2<Double>], from z: Double, height: Double) -> String { shape([solid(outline, from: z, height: height)]) }
        func box(_ a: Double, _ b: Double, _ y0: Double, _ y1: Double, _ z: Double, _ h: Double) -> String {
            prism([SIMD2(a, y0), SIMD2(b, y0), SIMD2(b, y1), SIMD2(a, y1)], from: z, height: h)
        }
        func describe(_ object: String, _ values: [(String, String)]) {
            let properties = values.map { add("IFCPROPERTYSINGLEVALUE(\(text($0.0)),$,IFCLABEL(\(text($0.1))),$)") }
            _ = add("IFCRELDEFINESBYPROPERTIES(\(guid()),$,$,$,(\(object)),\(add("IFCPROPERTYSET(\(guid()),$,'Levantamento LiDAR',$,\(list(properties)))")))")
        }

        let root = add("IFCPROJECT(\(guid(project.id)),$,\(text(project.name)),$,$,$,$,(\(model)),\(units))")
        let sitePlace = placement("$", 0, 0, 0)
        let site = add("IFCSITE(\(guid()),$,'Terreno',$,$,\(sitePlace),$,$,.ELEMENT.,$,$,$,$,$)")
        let buildingPlace = placement(sitePlace, 0, 0, 0)
        let building = add("IFCBUILDING(\(guid()),$,\(text(project.name)),\(project.address.isEmpty ? "$" : text(project.address)),$,\(buildingPlace),$,$,.ELEMENT.,$,$,$)")
        _ = add("IFCRELAGGREGATES(\(guid()),$,$,$,\(root),(\(site)))")
        _ = add("IFCRELAGGREGATES(\(guid()),$,$,$,\(site),(\(building)))")

        var storeys: [String] = []
        for (floor, level) in zip(project.floors, project.levels) {
            let place = placement(buildingPlace, 0, 0, level.value)
            let storey = add("IFCBUILDINGSTOREY(\(guid(floor.id)),$,\(text(floor.name)),$,$,\(place),$,$,.ELEMENT.,\(n(level.value)))")
            storeys.append(storey)
            describe(storey, [("Origem da altura", level.origin.rawValue)])
            var elements: [String] = [], spaces: [String] = []
            let rooms = floor.rooms.map { $0.placed ?? $0 }
            for (room, bodies) in zip(rooms, wallBodies(rooms)) {
                let h = room.ceilingHeight.value
                if let area = room.area {
                    let space = add("IFCSPACE(\(guid(room.id)),$,\(text(room.name)),$,$,\(placement(place, 0, 0, 0)),\(prism(room.outline.map(\.start), from: 0, height: h)),\(text(room.name)),.ELEMENT.,.INTERNAL.,$)")
                    spaces.append(space)
                    describe(space, [("Área (m²)", metres(area)), ("Pé-direito (m)", metres(room.ceilingHeight)),
                                     ("Teto", room.hasPlasterCeiling == true ? "gesso" : "não informado")])
                }
                let tags = FloorPlanPDF.tagged(room.openings)
                for (i, w) in room.walls.enumerated() where w.length.value > 0.01 {
                    let length = w.length.value, span = room.span(of: w), wallPlace = placement(place, w.start.x, w.start.y, 0, w.direction)
                    // Eixo x ao longo da parede; no contorno, o cômodo fica do lado do y positivo.
                    let body = bodies[i], d = w.direction, left = SIMD2(-d.y, d.x), side = simd_dot(body.outward, left)
                    let local = body.footprint.map { SIMD2(simd_dot($0 - w.start, d), simd_dot($0 - w.start, left)) }
                    let wall = add("IFCWALL(\(guid(w.id)),$,\(text("\(room.name) \(wallTag(i))")),$,$,\(wallPlace),\(prism(signedArea(local) < 0 ? local.reversed() : local, from: span.bottom, height: span.height.value)),$,.NOTDEFINED.)")
                    elements.append(wall)
                    describe(wall, [("Origem do comprimento", w.lengthOrigin.rawValue), ("Espessura (m)", metres(body.thickness)), ("Origem da espessura", body.thickness.origin.rawValue), ("Origem da altura", span.height.origin.rawValue)])
                    for (tag, o) in tags where o.wallID == w.id {
                        let a = max(0, o.center - o.width.value / 2), b = min(length, o.center + o.width.value / 2), t = body.piece(at: (a + b) / 2).depth, far = body.through(a, b) + 0.05
                        let low = max(0, o.sill.value), high = min(h, o.sill.value + o.height.value)
                        guard b - a > 0.05, high - low > 0.05 else { continue }
                        let hole = add("IFCOPENINGELEMENT(\(guid()),$,\(text(tag)),$,$,\(placement(wallPlace, 0, 0, 0)),\(box(a, b, min(far * side, -0.05 * side), max(far * side, -0.05 * side), low, high - low)),$,.OPENING.)")
                        _ = add("IFCRELVOIDSELEMENT(\(guid()),$,$,$,\(wall),\(hole))")
                        guard o.kind != .opening else { continue }
                        let shape = box(a, b, min(t * 0.75 * side, t * 0.25 * side), max(t * 0.75 * side, t * 0.25 * side), low, high - low), own = placement(wallPlace, 0, 0, 0)
                        let size = "\(n(high - low)),\(n(b - a))"
                        let part = o.kind == .door
                            ? add("IFCDOOR(\(guid(o.id)),$,\(text(tag)),$,$,\(own),\(shape),$,\(size),.DOOR.,.NOTDEFINED.,$)")
                            : add("IFCWINDOW(\(guid(o.id)),$,\(text(tag)),$,$,\(own),\(shape),$,\(size),.WINDOW.,.NOTDEFINED.,$)")
                        _ = add("IFCRELFILLSELEMENT(\(guid()),$,$,$,\(hole),\(part))")
                        elements.append(part)
                        describe(part, [("Origem da largura", o.width.origin.rawValue), ("Origem da altura", o.height.origin.rawValue)] + (room.swingName(o).map { [("Abertura", $0)] } ?? []))
                    }
                }
                for (i, b) in room.drawnBeams.enumerated() where b.drop.value < h {
                    let beam = add("IFCBEAM(\(guid(b.id)),$,\(text("\(room.name) viga \(i + 1)")),$,$,\(placement(place, 0, 0, 0)),\(prism(b.footprint, from: h - b.drop.value, height: b.drop.value)),$,.BEAM.)")
                    elements.append(beam)
                    describe(beam, [("Largura (m)", metres(b.width)), ("Altura abaixo do teto (m)", metres(b.drop)), ("Alcance", "Volume visível no teto; não avalia a estrutura")])
                }
                for (i, s) in (room.stairs ?? []).enumerated() {
                    // Cada degrau desce até o de baixo. O que há sob a escada não foi medido.
                    let blocks = s.steps.enumerated().map { k, outline in solid(outline, from: Double(max(0, k - 1)) * s.rise.value, height: Double(min(k + 1, 2)) * s.rise.value) }
                    let type = switch s.shape { case .straight: "STRAIGHT_RUN_STAIR"; case .quarter: "QUARTER_TURN_STAIR"; case .half: "HALF_TURN_STAIR" }
                    let stair = add("IFCSTAIR(\(guid(s.id)),$,\(text("\(room.name) escada \(i + 1)")),$,$,\(placement(place, 0, 0, 0)),\(shape(blocks)),$,.\(type).)")
                    elements.append(stair)
                    describe(stair, [("Espelhos", "\(s.risers)"), ("Altura do espelho (m)", metres(s.rise)), ("Piso (m)", metres(s.tread)), ("Largura (m)", metres(s.width)), ("Alcance", "Medidas digitadas; não avalia a estrutura")])
                }
                for p in room.electricalPoints where p.status == .confirmed {
                    guard let at = p.position(in: room) else { continue }
                    let direction = room.walls.first { $0.id == p.wallID }?.direction ?? SIMD2(1, 0)
                    let head = "\(guid(p.id)),$,\(text(p.kind.name)),$,$,\(placement(place, at.x, at.y, p.height.value, direction)),\(box(-0.04, 0.04, 0, 0.02, -0.06, 0.12)),$"
                    let object = switch p.kind {
                    case .outlet: add("IFCOUTLET(\(head),.POWEROUTLET.)")
                    case .lightSwitch, .switchOutlet: add("IFCSWITCHINGDEVICE(\(head),.TOGGLESWITCH.)")
                    case .ceilingLight, .sconce, .spot: add("IFCLIGHTFIXTURE(\(head),.NOTDEFINED.)")
                    default: add("IFCBUILDINGELEMENTPROXY(\(head),.NOTDEFINED.)")
                    }
                    elements.append(object)
                    describe(object, [("Tipo", p.kind.name), ("Altura (m)", metres(p.height)), ("Alcance", "Só o que é visível; não descreve circuito nem fiação")])
                }
            }
            if !spaces.isEmpty { _ = add("IFCRELAGGREGATES(\(guid()),$,$,$,\(storey),\(list(spaces)))") }
            if !elements.isEmpty { _ = add("IFCRELCONTAINEDINSPATIALSTRUCTURE(\(guid()),$,$,$,\(list(elements)),\(storey))") }
        }
        _ = add("IFCRELAGGREGATES(\(guid()),$,$,$,\(building),\(list(storeys)))")

        let stamp = date.formatted(.iso8601.timeZone(separator: .omitted).dateSeparator(.dash).timeSeparator(.colon)).replacingOccurrences(of: "Z", with: "")
        let head = """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('ViewDefinition [ReferenceView_V1.2]'),'2;1');
        FILE_NAME(\(text(project.name + ".ifc")),'\(stamp)',(''),(''),'LidarApp','LidarApp','');
        FILE_SCHEMA(('IFC4'));
        ENDSEC;
        DATA;

        """
        return Data((head + body + "ENDSEC;\nEND-ISO-10303-21;\n").utf8)
    }

    /// Texto STEP: só ASCII, com o resto em UTF-16 hexadecimal.
    static func text(_ s: String) -> String {
        var out = "'"
        for scalar in s.unicodeScalars {
            switch scalar {
            case "'": out += "''"
            case "\\": out += "\\\\"
            case " "..."~": out.unicodeScalars.append(scalar)
            default:
                guard scalar.value >= 32 else { out += " "; continue }
                out += "\\X2\\" + String(scalar).utf16.map { String(format: "%04X", $0) }.joined() + "\\X0\\"
            }
        }
        return out + "'"
    }

    /// GUID do IFC: 128 bits em 22 caracteres de base 64 própria.
    static func compress(_ id: UUID) -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$")
        let bytes = withUnsafeBytes(of: id.uuid) { Array($0) }
        // O primeiro byte ocupa 2 caracteres; os 15 restantes, 4 a cada 3 bytes.
        var out = [alphabet[Int(bytes[0] >> 6)], alphabet[Int(bytes[0] & 63)]]
        for i in stride(from: 1, to: 16, by: 3) {
            let v = Int(bytes[i]) << 16 | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2])
            for shift in [18, 12, 6, 0] { out.append(alphabet[v >> shift & 63]) }
        }
        return String(out)
    }
}

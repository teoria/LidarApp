import LidarCore
import SceneKit
import simd
import SwiftUI

/// A planta em 3D: gira com um dedo, aproxima com dois. Mostra um andar, a casa toda ou um cômodo só.
struct ModelView: View {
    let project: Project
    /// Cômodo aberto na revisão, com as edições ainda não salvas.
    var room: Room?
    @State private var chosen: String?
    @State private var low = false
    @State private var fromAbove = false
    @State private var recenter = 0

    struct Scope: Identifiable { let id: String, name: String, storeys: [(rooms: [Room], level: Double)] }

    /// Cômodo ainda fora da planta aparece sozinho: junto dos outros, cairia em cima deles.
    private var scopes: (floors: [Scope], rooms: [Scope]) {
        let storeys = zip(project.floors, project.levels).map { floor, level in (floor: floor, rooms: floor.placedRooms, level: level.value) }.filter { !$0.rooms.isEmpty }
        var floors = storeys.map { Scope(id: $0.floor.id.uuidString, name: project.floors.count > 1 ? $0.floor.name : "Andar inteiro", storeys: [($0.rooms, 0)]) }
        if storeys.count > 1 { floors.append(Scope(id: "casa", name: "Todos os andares", storeys: storeys.map { ($0.rooms, $0.level) })) }
        let rooms = project.current.rooms.map { $0.id == room?.id ? room! : $0 } + (room.map { r in project.current.rooms.contains { $0.id == r.id } ? [] : [r] } ?? [])
        return (floors, rooms.map { Scope(id: $0.id.uuidString, name: $0.name, storeys: [([$0], 0)]) })
    }

    var body: some View {
        let scopes = scopes, all = scopes.floors + scopes.rooms
        let scope = all.first { $0.id == chosen ?? room?.id.uuidString } ?? all.first
        Group {
            if let scope, scope.storeys.contains(where: { $0.rooms.contains { !$0.walls.isEmpty } }) {
                GeometryReader { proxy in
                    ModelScene(storeys: scope.storeys, key: "\(scope.id) \(low)", low: low, fromAbove: fromAbove, recenter: recenter, wide: proxy.size.width > proxy.size.height)
                }
                    .ignoresSafeArea(edges: .bottom)
                    .accessibilityElement().accessibilityLabel("Modelo em 3D de \(scope.name)")
                    .accessibilityHint("Arraste para girar e use dois dedos para aproximar")
            } else {
                ContentUnavailableView("Nada para mostrar", systemImage: "cube.transparent", description: Text("Escaneie um cômodo para ver a planta em 3D."))
            }
        }
        .navigationTitle("Planta em 3D")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let scope, all.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Mostrar", selection: Binding(get: { scope.id }, set: { chosen = $0 })) {
                            if !scopes.floors.isEmpty { Section("Andares") { ForEach(scopes.floors) { Text($0.name).tag($0.id) } } }
                            Section("Cômodos") { ForEach(scopes.rooms) { Text($0.name).tag($0.id) } }
                        }
                        .pickerStyle(.inline)
                    } label: { Label("Mostrar: \(scope.name)", systemImage: "square.3.layers.3d") }
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button { low.toggle() } label: { BarLabel(low ? "Paredes inteiras" : "Paredes baixas", low ? "arrow.up.to.line" : "arrow.down.to.line") }
                Button { fromAbove.toggle(); recenter += 1 } label: { BarLabel(fromAbove ? "De lado" : "De cima", fromAbove ? "cube" : "square") }
                Button { recenter += 1 } label: { Image(systemName: "arrow.counterclockwise") }.accessibilityLabel("Voltar à posição inicial")
            }
        }
    }
}

/// Cena do SceneKit, com a câmera do próprio sistema.
private struct ModelScene: UIViewRepresentable {
    let storeys: [(rooms: [Room], level: Double)]
    /// Muda quando a cena precisa ser montada de novo.
    let key: String
    let low: Bool, fromAbove: Bool, recenter: Int, wide: Bool

    final class Coordinator { var key = "", scope = "", recenter = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .secondarySystemBackground
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.minimumVerticalAngle = 5
        view.defaultCameraController.maximumVerticalAngle = 89
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let state = context.coordinator, scope = String(key.prefix { $0 != " " })
        if state.key != key {
            // Baixar as paredes mantém a câmera onde a pessoa a deixou.
            let camera = view.pointOfView, scene = build()
            view.scene = scene
            if state.scope == scope, let camera { scene.rootNode.addChildNode(camera); view.pointOfView = camera } else { aim(view, animated: false) }
        } else if state.recenter != recenter { aim(view, animated: true) }
        view.pointOfView?.camera?.projectionDirection = wide ? .vertical : .horizontal
        (state.key, state.scope, state.recenter) = (key, scope, recenter)
    }

    /// Canto mais baixo e mais alto, no eixo da cena: x para o lado, y para cima, z para a frente.
    private var bounds: (low: SIMD3<Double>, high: SIMD3<Double>) {
        let p = storeys.flatMap { s in s.rooms.flatMap { r in r.walls.flatMap { [SIMD3($0.start.x, s.level, -$0.start.y), SIMD3($0.end.x, s.level + r.ceilingHeight.value, -$0.end.y)] } } }
        return (p.dropFirst().reduce(p[0], simd_min), p.dropFirst().reduce(p[0], simd_max))
    }

    private func aim(_ view: SCNView, animated: Bool) {
        let box = bounds, middle = (box.low + box.high) / 2, radius = simd_length(box.high - box.low) / 2 + 0.3
        let eye = SCNNode(), camera = SCNCamera()
        camera.zNear = 0.05
        camera.zFar = radius * 40
        camera.fieldOfView = 45
        camera.projectionDirection = wide ? .vertical : .horizontal
        eye.camera = camera
        let tilt = (fromAbove ? 88.9 : 52) * Double.pi / 180, turn = (fromAbove ? 0 : 25) * Double.pi / 180, distance = radius / sin(22.5 * .pi / 180)
        eye.simdPosition = SIMD3<Float>(middle + SIMD3(cos(tilt) * sin(turn), sin(tilt), cos(tilt) * cos(turn)) * distance)
        eye.simdLook(at: SIMD3<Float>(middle), up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        view.scene?.rootNode.addChildNode(eye)
        let old = view.pointOfView
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated ? 0.4 : 0
        view.pointOfView = eye
        SCNTransaction.commit()
        old?.removeFromParentNode()
        view.defaultCameraController.target = SCNVector3(middle)
    }

    private func build() -> SCNScene {
        let scene = SCNScene(), model = SCNNode()
        // A planta tem o y para cima no papel; na cena, para cima é a altura.
        model.eulerAngles.x = -.pi / 2
        scene.rootNode.addChildNode(model)
        for storey in storeys {
            for s in solids(storey.rooms, cut: low ? 1.2 : .infinity) {
                let path = UIBezierPath()
                for (i, p) in s.outline.enumerated() { i == 0 ? path.move(to: CGPoint(x: p.x, y: p.y)) : path.addLine(to: CGPoint(x: p.x, y: p.y)) }
                path.close()
                let shape = SCNShape(path: path, extrusionDepth: s.height), node = SCNNode(geometry: shape)
                shape.materials = [Self.materials[s.kind]!]
                node.position.z = Float(storey.level + s.base + s.height / 2)
                node.castsShadow = s.kind != .window
                model.addChildNode(node)
            }
            for room in storey.rooms { model.addChildNode(name(of: room, storey.level)) }
        }
        let sun = SCNNode(), sky = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 650
        sun.eulerAngles = SCNVector3(-1.0, 0.6, 0)
        sky.light = SCNLight()
        sky.light?.type = .ambient
        sky.light?.intensity = 550
        scene.rootNode.addChildNode(sun)
        scene.rootNode.addChildNode(sky)
        return scene
    }

    /// Nome e área no chão do cômodo.
    private func name(of room: Room, _ level: Double) -> SCNNode {
        let text = SCNText(string: room.name + (room.area.map { "\n\(metres($0)) m²" } ?? ""), extrusionDepth: 0), node = SCNNode(geometry: text)
        text.font = .systemFont(ofSize: 20, weight: .semibold)
        text.alignmentMode = CATextLayerAlignmentMode.center.rawValue
        text.flatness = 0.2
        // Só centraliza dentro de um quadro.
        text.isWrapped = true
        text.containerFrame = CGRect(x: 0, y: 0, width: 600, height: 80)
        let ink = SCNMaterial()
        ink.diffuse.contents = UIColor(named: "AccentColor")?.resolvedColor(with: .init(userInterfaceStyle: .light))
        ink.lightingModel = .constant
        text.materials = [ink]
        let (a, b) = text.boundingBox, width = Double(b.x - a.x), spot = room.labelSpot()
        let sides = room.walls.map(\.start), wide = (sides.map(\.x).max() ?? 0) - (sides.map(\.x).min() ?? 0)
        let k = Float(min(0.012, 0.6 * wide / max(width, 1)))
        node.pivot = SCNMatrix4MakeTranslation((a.x + b.x) / 2, (a.y + b.y) / 2, 0)
        node.scale = SCNVector3(k, k, k)
        node.position = SCNVector3(Float(spot.x), Float(spot.y), Float(level + 0.01))
        node.castsShadow = false
        return node
    }

    private static let materials: [Solid.Kind: SCNMaterial] = Dictionary(uniqueKeysWithValues: Solid.Kind.allCases.map { kind in
        let m = SCNMaterial()
        m.lightingModel = .lambert
        m.isDoubleSided = true
        m.diffuse.contents = switch kind {
        case .floor: UIColor(red: 0.86, green: 0.82, blue: 0.75, alpha: 1)
        case .wall: UIColor(white: 0.95, alpha: 1)
        case .door: UIColor(red: 0.62, green: 0.43, blue: 0.27, alpha: 1)
        case .window: UIColor(red: 0.45, green: 0.72, blue: 0.85, alpha: 1)
        case .beam: UIColor(white: 0.72, alpha: 1)
        case .pendingBeam: UIColor.systemOrange
        case .stair: UIColor(red: 0.74, green: 0.68, blue: 0.6, alpha: 1)
        case .point: UIColor.systemYellow
        }
        if kind == .window { m.transparency = 0.45 }
        return (kind, m)
    })
}

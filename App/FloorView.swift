import LidarCore
import simd
import SwiftUI

/// Monta a planta única: arrasta, gira e encaixa cada cômodo pela porta.
struct FloorView: View {
    let projectID: UUID
    let floorID: Floor.ID
    @Environment(Library.self) private var library
    @State private var selected: Room.ID?
    /// Arraste em andamento, em metros. Só é gravado quando o dedo solta.
    @State private var drag = SIMD2<Double>.zero
    @State private var joining = false

    private var project: Project? { library.project(projectID) }
    private var floor: Floor? { project?.floors.first { $0.id == floorID } }

    var body: some View {
        if let project, let floor {
            VStack(spacing: 0) {
                canvas(project, floor)
                controls(floor)
            }
            .navigationTitle("Planta: \(floor.name)")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $joining) {
                if let room = floor.rooms.first(where: { $0.id == selected }) {
                    JoinView(room: room, others: floor.rooms.filter { $0.id != room.id && $0.placement != nil }) { own, other, theirs, thickness in
                        library.update(projectID) { $0.join(room.id, own, to: other, theirs, thickness: thickness) }
                    }
                }
            }
        }
    }

    private func canvas(_ project: Project, _ floor: Floor) -> some View {
        GeometryReader { proxy in
            let below = project.floors.firstIndex { $0.id == floorID }.flatMap { $0 > 0 ? project.floors[$0 - 1].placedRooms : nil } ?? []
            let fit = Fit(floor.placedRooms + below, proxy.size)
            Canvas { context, _ in
                func path(_ room: Room, _ shift: SIMD2<Double> = .zero) -> Path {
                    Path { p in for w in room.walls { p.move(to: fit.at(w.start + shift)); p.addLine(to: fit.at(w.end + shift)) } }
                }
                for room in below { context.stroke(path(room), with: .color(.secondary.opacity(0.4)), style: .init(lineWidth: 1, dash: [4, 3])) }
                for room in floor.placedRooms {
                    let mine = room.id == selected, shift = mine ? drag : .zero
                    if mine {
                        let corners = room.outline.map { fit.at($0.start + shift) }
                        if !corners.isEmpty { context.fill(Path { $0.addLines(corners); $0.closeSubpath() }, with: .color(.accentColor.opacity(0.15))) }
                    }
                    context.stroke(path(room, shift), with: .color(mine ? .accentColor : .primary), lineWidth: 2.5)
                    for o in room.openings {
                        guard let w = room.walls.first(where: { $0.id == o.wallID }) else { continue }
                        let a = w.start + w.direction * (o.center - o.width.value / 2) + shift, b = w.start + w.direction * (o.center + o.width.value / 2) + shift
                        context.stroke(Path { $0.move(to: fit.at(a)); $0.addLine(to: fit.at(b)) }, with: .color(o.kind == .window ? .blue : .orange), lineWidth: 5)
                    }
                    let middle = room.walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(max(1, room.walls.count))
                    context.draw(Text(room.name).font(.caption.bold()), at: fit.at(middle + shift))
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { g in
                    if hypot(g.translation.width, g.translation.height) < 8, drag == .zero { return }
                    drag = SIMD2(g.translation.width / fit.k, -g.translation.height / fit.k)
                }
                .onEnded { g in
                    if drag == .zero { select(at: fit.back(g.location), floor) }
                    else if let id = selected { change(id) { $0.translation += SIMD3(drag, 0) } }
                    drag = .zero
                })
            .accessibilityLabel("Planta com \(floor.placedRooms.count) cômodo(s)")
        }
        .background(Color(.secondarySystemBackground))
    }

    private func controls(_ floor: Floor) -> some View {
        Form {
            let loose = floor.rooms.filter { $0.placement == nil && $0.replacedPlacement == nil }, repeats = floor.repeats, replaced = floor.replaced
            ForEach(repeats, id: \.worse.id) { pair in
                Section {
                    ForEach([pair.better, pair.worse]) { room in
                        let other = room.id == pair.better.id ? pair.worse : pair.better
                        Button { library.update(projectID) { $0.setAside(other.id) }; selected = nil } label: {
                            VStack(alignment: .leading) {
                                Text("Ficar com \(room.name)" + (room.id == pair.better.id ? " (sugerido)" : ""))
                                Text(ScanQuality(room).text).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: { Text("Dois scans do mesmo lugar") } footer: { Text("O outro sai da planta e dos documentos, mas fica guardado com tudo o que você editou nele.") }
            }
            if !loose.isEmpty {
                Section("A posicionar") {
                    ForEach(loose) { room in
                        Button("Pôr \(room.name) na planta", systemImage: "plus.square") {
                            library.update(projectID) { p in
                                guard var r = p.room(room.id) else { return }
                                r.placement = p.freeSpot(for: r)
                                p.upsert(r)
                            }
                            selected = room.id
                        }
                    }
                }
            }
            if let room = floor.rooms.first(where: { $0.id == selected }), room.placement != nil {
                Section {
                    Button("Encaixar pela porta", systemImage: "door.left.hand.open") { joining = true }
                        .disabled(room.openings.isEmpty || !floor.rooms.contains { $0.id != room.id && $0.placement != nil && !$0.openings.isEmpty })
                    HStack {
                        Text("Girar")
                        Spacer()
                        ForEach([90.0, 1, -1, -90], id: \.self) { degrees in
                            Button("\(degrees > 0 ? "+" : "")\(Int(degrees))°") { turn(room, degrees) }.buttonStyle(.bordered)
                        }
                    }
                    HStack {
                        Text("Mover 1 cm")
                        Spacer()
                        ForEach([("arrow.left", SIMD2(-0.01, 0), "esquerda"), ("arrow.right", SIMD2(0.01, 0), "direita"), ("arrow.up", SIMD2(0, 0.01), "cima"), ("arrow.down", SIMD2(0, -0.01), "baixo")], id: \.0) { icon, step, name in
                            Button { change(room.id) { $0.translation += SIMD3(step, 0) } } label: { Image(systemName: icon) }
                                .buttonStyle(.bordered).accessibilityLabel("Mover para \(name)")
                        }
                    }
                    Button("Tirar da planta", role: .destructive) { place(room.id, nil); selected = nil }
                } header: { Text(room.name) }
            } else if loose.isEmpty {
                Section { Text("Toque em um cômodo para arrastar, girar ou encaixar pela porta.").foregroundStyle(.secondary) }
            }
            if !replaced.isEmpty {
                Section {
                    ForEach(replaced) { room in Button("Usar \(room.name) de novo", systemImage: "arrow.uturn.backward") { library.update(projectID) { $0.bringBack(room.id) } } }
                } header: { Text("Scans guardados") } footer: { Text("Fora da planta e dos documentos.") }
            }
            if repeats.isEmpty { ForEach(floor.overlaps, id: \.2) { a, b, area in
                Label("\(a) e \(b) se sobrepõem em \(metres(area)) m².", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } }
        }
        .frame(maxHeight: 330)
    }

    private func select(at p: SIMD2<Double>, _ floor: Floor) {
        // O contorno mais próximo do toque serve também para cômodo aberto.
        func distance(_ r: Room) -> Double {
            if r.encloses(p) { return 0 }
            return r.walls.map { w in simd_distance(p, w.start + w.direction * min(max(simd_dot(p - w.start, w.direction), 0), w.length.value)) }.min() ?? .infinity
        }
        let best = floor.placedRooms.min { distance($0) < distance($1) }
        selected = best.flatMap { distance($0) < 0.5 ? $0.id : nil }
    }

    private func place(_ id: Room.ID, _ t: GravityTransform?) {
        library.update(projectID) { p in
            guard var r = p.room(id) else { return }
            r.placement = t
            p.upsert(r)
        }
    }
    private func change(_ id: Room.ID, _ edit: (inout GravityTransform) -> Void) {
        guard var t = project?.room(id)?.placement else { return }
        edit(&t)
        place(id, t)
    }
    /// Gira em torno do meio do cômodo, e não da origem da gravação.
    private func turn(_ room: Room, _ degrees: Double) {
        guard let t = room.placement else { return }
        let middle = room.walls.reduce(SIMD2<Double>()) { $0 + ($1.start + $1.end) / 2 } / Double(max(1, room.walls.count)), fixed = t(middle)
        var new = GravityTransform(yaw: t.yaw + degrees * .pi / 180, translation: SIMD3(0, 0, t.translation.z))
        new.translation += SIMD3(fixed - new(middle), 0)
        place(room.id, new)
    }
}

/// Metros para pontos da tela, com tudo à vista.
private struct Fit {
    let k: Double, middle: SIMD2<Double>, size: CGSize
    init(_ rooms: [Room], _ size: CGSize) {
        let p = rooms.flatMap(\.walls).flatMap { [$0.start, $0.end] }, first = p.first ?? .zero
        let low = p.reduce(first, simd_min), high = p.reduce(first, simd_max)
        middle = (low + high) / 2
        self.size = size
        k = max(1, min((size.width - 60) / max(high.x - low.x, 1), (size.height - 60) / max(high.y - low.y, 1)))
    }
    func at(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: size.width / 2 + (p.x - middle.x) * k, y: size.height / 2 - (p.y - middle.y) * k) }
    func back(_ p: CGPoint) -> SIMD2<Double> { SIMD2((p.x - size.width / 2) / k, -(p.y - size.height / 2) / k) + middle }
}

/// Escolhe o mesmo vão visto dos dois cômodos.
private struct JoinView: View {
    let room: Room
    let others: [Room]
    let done: (_ own: Opening.ID, _ other: Room.ID, _ theirs: Opening.ID, _ thickness: Measure) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var own: Opening.ID?
    @State private var theirs: Choice?
    @State private var thickness = Wall.standardThickness
    private struct Choice: Hashable { let room: Room.ID, opening: Opening.ID }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Vão de \(room.name)", selection: $own) {
                        Text("Escolha").tag(Opening.ID?.none)
                        ForEach(FloorPlanPDF.tagged(room.openings), id: \.1.id) { tag, o in Text(name(tag, o)).tag(Optional(o.id)) }
                    }
                    Picker("Mesmo vão em", selection: $theirs) {
                        Text("Escolha").tag(Choice?.none)
                        ForEach(others) { other in
                            ForEach(FloorPlanPDF.tagged(other.openings), id: \.1.id) { tag, o in
                                Text("\(other.name): \(name(tag, o))").tag(Optional(Choice(room: other.id, opening: o.id)))
                            }
                        }
                    }
                } footer: { Text("As letras são as mesmas da planta de cada cômodo.") }
                Section {
                    LabeledContent("Espessura da parede (m)") {
                        TextField("0,15", value: $thickness, format: .number.precision(.fractionLength(2))).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                } footer: { Text("Meça na lateral da porta. Sem medida, 0,15 é o comum.") }
            }
            .navigationTitle("Encaixar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Encaixar") {
                        endEditing()
                        Task {
                            try? await Task.sleep(for: .seconds(0.1))
                            // O padrão que ninguém mudou continua sendo uma dedução.
                            if let own, let theirs { done(own, theirs.room, theirs.opening, Measure(min(max(thickness, 0.03), 1), thickness == Wall.standardThickness ? .deduced : .manual)) }
                            dismiss()
                        }
                    }.disabled(own == nil || theirs == nil)
                }
            }
        }
    }

    private func name(_ tag: String, _ o: Opening) -> String { "\(tag), \(metres(o.width)) x \(metres(o.height))" }
}

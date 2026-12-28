import LidarCore
import simd
import SwiftUI

// O que se repete nas telas: cores de estado, ícones, etiquetas e a miniatura da planta.

extension ShapeStyle where Self == Color {
    /// Pede atenção. O laranja do sistema quase some no fundo branco.
    static var attention: Color { Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 1, green: 0.66, blue: 0.25, alpha: 1) : UIColor(red: 0.7, green: 0.33, blue: 0.02, alpha: 1) }) }
    static var good: Color { Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.36, green: 0.82, blue: 0.55, alpha: 1) : UIColor(red: 0.08, green: 0.48, blue: 0.27, alpha: 1) }) }
}

/// Ícone branco sobre um quadrado de cor cheia. A cor diz o assunto: desenho, arquivo de CAD ou BIM, planilha, atenção.
struct IconTile: View {
    let icon: String
    var color = Color.accentColor
    @ScaledMetric(relativeTo: .body) private var side = 34.0

    var body: some View {
        Image(systemName: icon).font(.system(size: side * 0.48, weight: .semibold)).foregroundStyle(.white)
            .frame(width: side, height: side).background(color.gradient, in: .rect(cornerRadius: side * 0.26))
            .environment(\.colorScheme, .light)  // o tom escuro da cor segura o branco também no modo escuro
            .accessibilityHidden(true)
    }
}

/// Linha com ícone, título, explicação e, se houver, o que falta fazer.
struct TileRow: View {
    let icon: String
    var color = Color.accentColor
    let title: String
    var detail = ""
    var alert: String?
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        HStack(spacing: 14) {
            if !size.isAccessibilitySize { IconTile(icon: icon, color: color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Color.secondary) }
                if let alert { Text(alert).font(.subheadline.weight(.medium)).foregroundStyle(.attention) }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

/// Estado do cômodo ou do projeto, sempre com texto além da cor.
struct StatusTag: View {
    let text: String
    let icon: String
    var color = Color.attention

    var body: some View {
        HStack(spacing: 5) { Image(systemName: icon).accessibilityHidden(true); Text(text) }.font(.caption.weight(.semibold)).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 4).background(color.opacity(0.13), in: .capsule)
    }
}

/// Botão da barra de baixo. Um Label ali perde o texto e vira só ícone.
struct BarLabel: View {
    let title: String, icon: String
    init(_ title: String, _ icon: String) { self.title = title; self.icon = icon }
    var body: some View { HStack(spacing: 8) { Image(systemName: icon).accessibilityHidden(true); Text(title) }.fontWeight(.semibold).padding(.horizontal, 6) }
}

extension Room {
    @MainActor var tag: StatusTag {
        if replacedPlacement != nil { return StatusTag(text: "Guardado, fora dos documentos", icon: "archivebox", color: .secondary) }
        return reviewedAt == nil ? StatusTag(text: "Falta revisar", icon: "pencil.line") : StatusTag(text: "Revisado", icon: "checkmark", color: .good)
    }
}

extension View {
    /// Trava a tela durante um trabalho demorado e diz qual é.
    func busy(_ text: String?) -> some View {
        disabled(text != nil).overlay {
            if let text {
                VStack(spacing: 14) { ProgressView().controlSize(.large); Text(text).font(.headline).multilineTextAlignment(.center) }
                    .padding(24).background(.regularMaterial, in: .rect(cornerRadius: 20))
            }
        }
    }
}

/// Metros para pontos da tela, com tudo à vista.
struct Fit {
    let k: Double, middle: SIMD2<Double>, size: CGSize
    init(_ rooms: [Room], _ size: CGSize, margin: Double = 60) {
        let p = rooms.flatMap(\.walls).flatMap { [$0.start, $0.end] }, first = p.first ?? .zero
        let low = p.reduce(first, simd_min), high = p.reduce(first, simd_max)
        middle = (low + high) / 2
        self.size = size
        k = max(1, min((size.width - margin) / max(high.x - low.x, 1), (size.height - margin) / max(high.y - low.y, 1)))
    }
    func at(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: size.width / 2 + (p.x - middle.x) * k, y: size.height / 2 - (p.y - middle.y) * k) }
    func back(_ p: CGPoint) -> SIMD2<Double> { SIMD2((p.x - size.width / 2) / k, -(p.y - size.height / 2) / k) + middle }
}

extension GraphicsContext {
    /// Cômodo como na planta: piso claro, parede cheia, porta aberta e janela em traço fino.
    func draw(_ room: Room, _ fit: Fit, shift: SIMD2<Double> = .zero, color: Color, width: Double) {
        let corners = room.outline.map { fit.at($0.start + shift) }
        if !corners.isEmpty { fill(Path { $0.addLines(corners); $0.closeSubpath() }, with: .color(.accentColor.opacity(0.14))) }
        drawLayer { layer in
            layer.stroke(Path { p in for w in room.walls { p.move(to: fit.at(w.start + shift)); p.addLine(to: fit.at(w.end + shift)) } },
                         with: .color(color), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))
            for o in room.openings {
                guard let w = room.walls.first(where: { $0.id == o.wallID }) else { continue }
                let line = Path {
                    $0.move(to: fit.at(w.start + w.direction * (o.center - o.width.value / 2) + shift))
                    $0.addLine(to: fit.at(w.start + w.direction * (o.center + o.width.value / 2) + shift))
                }
                layer.blendMode = .clear
                layer.stroke(line, with: .color(.black), lineWidth: width + 1)
                layer.blendMode = .normal
                if o.kind == .window { layer.stroke(line, with: .color(color), lineWidth: max(1, width / 3)) }
            }
        }
    }
}

/// A própria planta, no lugar de um ícone igual para todos: dá para achar o cômodo pelo formato.
struct PlanThumb: View {
    let rooms: [Room]
    var width = 2.0
    var margin = 14.0

    var body: some View {
        Canvas { context, size in
            let fit = Fit(rooms, size, margin: margin)
            for room in rooms { context.draw(room, fit, color: .accentColor, width: width) }
        }
        .overlay { if rooms.isEmpty { Image(systemName: "viewfinder").font(.title2).foregroundStyle(.tint) } }
        .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 12)).accessibilityHidden(true)
    }
}

extension Project {
    /// O que melhor representa o projeto: o primeiro andar já montado ou, sem ele, o primeiro cômodo.
    var portrait: [Room] { floors.first { !$0.placedRooms.isEmpty }?.placedRooms ?? Array(current.rooms.prefix(1)) }

    var summary: String {
        let rooms = current.rooms, area = rooms.compactMap(\.area?.value).reduce(0, +)
        if rooms.isEmpty { return "Nenhum cômodo ainda" }
        return counted(rooms.count, "cômodo", "cômodos") + (area > 0 ? ", \(metres(area)) m²" : "")
    }
}

func counted(_ n: Int, _ one: String, _ many: String) -> String { "\(n) \(n == 1 ? one : many)" }

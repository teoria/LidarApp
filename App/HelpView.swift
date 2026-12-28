import AVKit
import SwiftUI

/// Ajuda dentro do app. Sem tema, mostra a lista com busca; com tema, abre direto nele: `HelpView(topic: .refazer)`.
/// Precisa estar dentro de um NavigationStack. O texto completo está em docs/guia-de-uso.md.
struct HelpView: View {
    var topic: HelpTopic?

    var body: some View {
        if let topic { HelpTopicView(topic: topic) } else { HelpList() }
    }
}

private struct HelpList: View {
    @State private var search = ""
    private let video = Bundle.main.url(forResource: "tutorial", withExtension: "mp4")

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespaces)
        let found = HelpTopic.allCases.map { topic in (topic, items: topic.items.filter { $0.matches(query) }) }
            .filter { !$0.items.isEmpty || $0.0.title.localizedStandardContains(query) }
        List {
            if query.isEmpty {
                if let video {
                    NavigationLink { TutorialVideo(url: video) } label: { IconRow(icon: "play.fill") { Text("Tutorial em vídeo").font(.headline); Text("Do cômodo à planta, passo a passo").font(.subheadline).foregroundStyle(.secondary) } }
                }
                ForEach(HelpTopic.allCases) { topic in
                    NavigationLink { HelpTopicView(topic: topic) } label: {
                        IconRow(icon: topic.icon) {
                            Text(topic.title).font(.headline)
                            Text(topic.summary).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                Section {} footer: { Text("Versão \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")") }
            } else {
                ForEach(found, id: \.0) { topic, items in
                    Section(topic.title) {
                        if items.isEmpty { NavigationLink("Abrir o tema") { HelpTopicView(topic: topic) } }
                        ForEach(items) { item in NavigationLink(item.title) { HelpTopicView(topic: topic, focus: item.id) } }
                    }
                }
            }
        }
        .overlay { if !query.isEmpty, found.isEmpty { ContentUnavailableView.search(text: query) } }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar na ajuda")
        .navigationTitle("Ajuda")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct HelpTopicView: View {
    let topic: HelpTopic
    /// Item achado pela busca: a tela rola até ele e o deixa aberto.
    var focus: String?
    @State private var opened: Set<String> = []

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(topic.sections) { section in
                    Section {
                        if let figure = section.figure { HelpFigureView(figure: figure) }
                        ForEach(section.items) { item in
                            if section.folds {
                                DisclosureGroup(isExpanded: Binding(get: { opened.contains(item.id) }, set: { if $0 { opened.insert(item.id) } else { opened.remove(item.id) } })) {
                                    VStack(alignment: .leading, spacing: 10) { content(item) }.padding(.vertical, 4)
                                } label: { Text(item.title).font(.headline) }
                            } else {
                                IconRow(icon: item.icon) { Text(item.title).font(.headline); content(item) }
                            }
                        }
                    } header: { Text(section.title) }
                }
            }
            .task {
                guard let focus, !opened.contains(focus) else { return }
                opened.insert(focus)
                try? await Task.sleep(for: .seconds(0.1))  // a lista precisa existir antes de rolar
                proxy.scrollTo(focus, anchor: .top)
            }
        }
        .navigationTitle(topic.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func content(_ item: HelpItem) -> some View {
        if !item.text.isEmpty { Text(item.text) }
        ForEach(Array(item.steps.enumerated()), id: \.offset) { i, step in
            HStack(alignment: .firstTextBaseline) {
                Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                Text(step)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Ícone ao lado do texto. Com letra muito grande ele sai, para sobrar largura.
private struct IconRow<Content: View>: View {
    let icon: String
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let text = VStack(alignment: .leading, spacing: 4) { content }
        if icon.isEmpty || size.isAccessibilitySize { text } else { HStack(alignment: .top, spacing: 14) { IconTile(icon: icon); text }.padding(.vertical, 3) }
    }
}

/// Só aparece quando há um `tutorial.mp4` na pasta App.
private struct TutorialVideo: View {
    let url: URL
    @State private var player: AVPlayer?

    var body: some View {
        VideoPlayer(player: player)
            .navigationTitle("Tutorial em vídeo")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // Com o iPhone no silencioso, a narração ainda toca.
                try? AVAudioSession.sharedInstance().setCategory(.playback)
                if player == nil { player = AVPlayer(url: url) }
            }
            .onDisappear { player?.pause() }
    }
}

// MARK: Ilustrações

enum HelpFigure {
    case walk, tilt, corner, corridor

    /// Diz tudo o que o desenho mostra, e é o que o VoiceOver lê.
    var caption: String {
        switch self {
        case .walk: "Visto de cima: comece na bandeira, dê a volta a mais ou menos 1 metro das paredes, com o iPhone virado para elas, e termine onde começou."
        case .tilt: "Visto de lado: incline o iPhone devagar para o teto e para o piso, sempre com um trecho de parede na imagem."
        case .corner: "Visto de cima: comece na bandeira, repasse as duas paredes já prontas (em verde), com o canto entre elas, e siga para o que faltou (linha tracejada)."
        case .corridor: "Visto de cima: saia da sala, entre no corredor até o fim, vire devagar e volte para a sala, tudo no mesmo scan."
        }
    }
}

private struct HelpFigureView: View {
    let figure: HelpFigure
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { time in
                Canvas { context, size in
                    let seconds = still ? nil : time.date.timeIntervalSinceReferenceDate
                    if figure == .tilt { drawTilt(&context, size, seconds) } else { drawPlan(PlanDrawing(figure), &context, size, seconds) }
                }
            }
            .aspectRatio(figure == .corridor ? 1.65 : 1.25, contentMode: .fit)
            .frame(maxWidth: 420).frame(maxWidth: .infinity)
            .accessibilityHidden(true)
            Text(figure.caption).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }

    /// Com `seconds` vazio (Reduzir Movimento), mostra várias posições de uma vez, paradas.
    private func drawPlan(_ plan: PlanDrawing, _ context: inout GraphicsContext, _ size: CGSize, _ seconds: Double?) {
        let k = min((size.width - 16) / plan.size.width, (size.height - 16) / plan.size.height)
        let left = (size.width - plan.size.width * k) / 2, top = (size.height - plan.size.height * k) / 2
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: left + p.x * k, y: top + p.y * k) }
        func line(_ p: [CGPoint]) -> Path { Path { $0.addLines(p.map(at)) } }

        if !plan.done.isEmpty { context.stroke(line(plan.done), with: .color(.green.opacity(0.45)), style: .init(lineWidth: 14, lineCap: .round, lineJoin: .round)) }
        context.stroke(line(plan.walls), with: .color(.primary), style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round))
        context.stroke(line(plan.missing), with: .color(.secondary), style: .init(lineWidth: 3, dash: [7, 6]))
        context.stroke(line(plan.path), with: .color(.accentColor), style: .init(lineWidth: 2, lineCap: .round, dash: [2, 6]))

        let places = seconds.map { [($0 / 14).truncatingRemainder(dividingBy: 1)] } ?? [0.08, 0.3, 0.46, 0.66, 0.88]
        for t in places {
            let (p, heading) = plan.walker(t), c = at(p), look = heading + .pi / 3  // de lado, meio virado para a parede
            var inside = context  // a parede tapa a vista
            inside.clip(to: line(plan.walls + plan.missing))
            inside.fill(Path { $0.move(to: c); $0.addArc(center: c, radius: plan.reach * k, startAngle: .radians(look - 0.5), endAngle: .radians(look + 0.5), clockwise: false) },
                        with: .color(.accentColor.opacity(0.25)))
            context.fill(Path(ellipseIn: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16)), with: .color(.accentColor))
        }
        context.draw(Text(Image(systemName: "flag.fill")).font(.system(size: 20)).foregroundStyle(.orange), at: at(plan.path[0]), anchor: .bottomLeading)
    }

    private func drawTilt(_ context: inout GraphicsContext, _ size: CGSize, _ seconds: Double?) {
        let k = min((size.width - 16) / 3.7, (size.height - 16) / 2.8), left = (size.width - 3.6 * k) / 2, top = (size.height - 2.7 * k) / 2
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: left + x * k, y: top + y * k) }
        let phone = at(1.25, 1.3), room = CGRect(origin: at(0, 0), size: CGSize(width: 3.6 * k, height: 2.7 * k))

        let turn = seconds.map { 0.62 * sin($0 * 0.9) }
        for angle in turn.map({ [$0] }) ?? [-0.62, 0, 0.62] {
            var inside = context
            inside.clip(to: Path(room))
            inside.fill(Path { $0.move(to: phone); $0.addArc(center: phone, radius: 4 * k, startAngle: .radians(angle - 0.3), endAngle: .radians(angle + 0.3), clockwise: false) },
                        with: .color(.accentColor.opacity(0.25)))
        }
        let dx = -sin(turn ?? 0) * 0.17 * k, dy = cos(turn ?? 0) * 0.17 * k
        context.stroke(Path { $0.move(to: CGPoint(x: phone.x - dx, y: phone.y - dy)); $0.addLine(to: CGPoint(x: phone.x + dx, y: phone.y + dy)) },
                       with: .color(.accentColor), style: .init(lineWidth: 6, lineCap: .round))
        // Teto, parede e piso.
        context.stroke(Path { $0.addLines([at(0, 0), at(3.6, 0), at(3.6, 2.7), at(0, 2.7)]) }, with: .color(.primary), style: .init(lineWidth: 4, lineCap: .round, lineJoin: .round))
        // Quem escaneia.
        let head = at(0.75, 1.05)
        context.fill(Path(ellipseIn: CGRect(x: head.x - 0.14 * k, y: head.y - 0.14 * k, width: 0.28 * k, height: 0.28 * k)), with: .color(.secondary))
        context.stroke(Path {
            $0.addLines([at(0.75, 1.25), at(0.75, 1.95), at(0.6, 2.65)])
            $0.move(to: at(0.75, 1.95)); $0.addLine(to: at(0.92, 2.65))
            $0.move(to: at(0.75, 1.4)); $0.addLine(to: at(1.17, 1.38))
        }, with: .color(.secondary), style: .init(lineWidth: 6, lineCap: .round, lineJoin: .round))
    }
}

/// Planta em metros e o caminho de quem escaneia, com a parede sempre à direita.
private struct PlanDrawing {
    var size = CGSize(width: 5, height: 4)
    /// Alcance desenhado da câmera. No corredor é menor, para não aparecer do outro lado da parede.
    var reach = 1.5
    var walls: [CGPoint], missing: [CGPoint] = [], done: [CGPoint] = []
    var path: [CGPoint]

    init(_ figure: HelpFigure) {
        func p(_ v: [(Double, Double)]) -> [CGPoint] { v.map { CGPoint(x: $0.0, y: $0.1) } }
        switch figure {
        case .corner:
            walls = p([(0, 0), (0, 4), (5, 4)])
            done = walls
            missing = p([(5, 4), (5, 0), (0, 0)])
            path = p([(1, 1), (1, 3), (4, 3), (4, 1), (1.8, 1)])
        case .corridor:
            size = CGSize(width: 7, height: 4)
            reach = 1
            walls = p([(0, 0), (3.6, 0), (3.6, 1.4), (7, 1.4), (7, 2.6), (3.6, 2.6), (3.6, 4), (0, 4), (0, 0)])
            path = p([(1, 3), (2.6, 3), (3, 2.15), (6.2, 2.15), (6.2, 1.85), (3, 1.85), (2.6, 1), (1, 1), (1, 3)])
        case .walk, .tilt:
            walls = p([(0, 0), (5, 0), (5, 4), (0, 4), (0, 0)])
            path = p([(1, 3), (4, 3), (4, 1), (1, 1), (1, 3)])
        }
    }

    /// Posição e direção em `t`, de 0 a 1. A direção é tirada de um trecho curto, para a virada sair suave.
    func walker(_ t: Double) -> (CGPoint, Double) {
        let total = zip(path, path.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        func point(_ s: Double) -> CGPoint {
            var left = min(max(s, 0), total)
            for (a, b) in zip(path, path.dropFirst()) {
                let d = hypot(b.x - a.x, b.y - a.y)
                if left <= d { return CGPoint(x: a.x + (b.x - a.x) * left / d, y: a.y + (b.y - a.y) * left / d) }
                left -= d
            }
            return path[path.count - 1]
        }
        let a = point(t * total - 0.35), b = point(t * total + 0.35)
        return (point(t * total), atan2(b.y - a.y, b.x - a.x))
    }
}

// MARK: Conteúdo

struct HelpItem: Identifiable {
    var title: String
    var icon = ""
    var text = ""
    var steps: [String] = []
    var id: String { title }

    /// Todas as palavras, em qualquer ordem, sem ligar para acento nem maiúscula.
    func matches(_ query: String) -> Bool {
        let all = ([title, text] + steps).joined(separator: " ")
        return query.split(separator: " ").allSatisfy { all.localizedStandardContains($0) }
    }
}

struct HelpSection: Identifiable {
    var title: String
    var figure: HelpFigure?
    /// Itens fechados, que abrem ao toque.
    var folds = false
    var items: [HelpItem]
    var id: String { title }
}

enum HelpTopic: String, CaseIterable, Identifiable {
    case comecar, escanear, praticas, refazer, comodos, eletrica, simbolos, documentos

    var id: String { rawValue }
    var items: [HelpItem] { sections.flatMap(\.items) }

    var title: String {
        switch self {
        case .comecar: "Primeiros passos"
        case .escanear: "Como escanear bem"
        case .praticas: "Boas práticas"
        case .refazer: "Refazer uma parte"
        case .comodos: "Corredor, cômodos e andares"
        case .eletrica: "Pontos elétricos"
        case .simbolos: "O que os sinais significam"
        case .documentos: "Documentos e entrega"
        }
    }

    var summary: String {
        switch self {
        case .comecar: "Do projeto novo ao PDF"
        case .escanear: "O caminho, o ângulo e o ritmo"
        case .praticas: "O que ajuda e o que atrapalha a medida"
        case .refazer: "O que aconteceu e o que fazer"
        case .comodos: "Juntar tudo numa planta só"
        case .eletrica: "Marcar, revisar e o que o app não mostra"
        case .simbolos: "Asterisco, laranja, medido e deduzido"
        case .documentos: "PDF, DXF, planilha, relatório e IFC"
        }
    }

    var icon: String {
        switch self {
        case .comecar: "flag.checkered"
        case .escanear: "figure.walk"
        case .praticas: "hand.thumbsup"
        case .refazer: "arrow.counterclockwise"
        case .comodos: "square.grid.2x2"
        case .eletrica: "powerplug"
        case .simbolos: "asterisk"
        case .documentos: "doc.on.doc"
        }
    }

    var sections: [HelpSection] {
        switch self {
        case .comecar: [
            HelpSection(title: "Do projeto ao PDF", items: [
                HelpItem(title: "Crie o projeto", icon: "1.circle", text: "Na tela Projetos, toque em Novo projeto e dê um nome."),
                HelpItem(title: "Prepare o scan", icon: "2.circle", text: "Toque em Escanear cômodo, escolha o nome e toque em Começar."),
                HelpItem(title: "Dê a volta no cômodo", icon: "3.circle", text: "Ande devagar, com o iPhone virado para as paredes, e termine onde começou. Depois toque em Finalizar."),
                HelpItem(title: "Revise", icon: "4.circle", text: "Leia as Pendências e abra cada parte de Conferir: paredes, portas, teto e pontos elétricos. Texto em laranja mostra o que falta responder."),
                HelpItem(title: "Emita a planta", icon: "5.circle", text: "Toque em Concluir revisão e depois em Exportar PDF. Os outros desenhos ficam em Documentos."),
            ]),
            HelpSection(title: "Bom saber", items: [
                HelpItem(title: "As linhas brancas são só um esboço", icon: "scribble", text: "Elas aparecem ao vivo para guiar você. A medida final é calculada com a profundidade do LiDAR depois de Finalizar."),
                HelpItem(title: "Que precisão esperar", icon: "ruler", text: "De 1 a 2 cm num scan bem feito. Medida para móvel sob medida, vidro ou pedra deve ser confirmada com a trena."),
                HelpItem(title: "Tudo fica no aparelho", icon: "lock", text: "Nada é enviado sem você compartilhar ou tocar em Enviar, na tela Site. A gravação e as fotos nunca sobem para o site."),
            ]),
        ]
        case .escanear: [
            HelpSection(title: "Antes", items: [
                HelpItem(title: "Prepare o lugar", icon: "lightbulb", text: "Acenda todas as luzes, abra as cortinas e afaste o que cobre as paredes. Deixe as portas abertas: fechada, a porta fica rente à parede e o LiDAR não vê a borda."),
                HelpItem(title: "Prepare o iPhone", icon: "battery.75percent", text: "Bateria acima de 20%, lente limpa e espaço livre. O app avisa quando falta bateria ou espaço."),
            ]),
            HelpSection(title: "O caminho", figure: .walk, items: [
                HelpItem(title: "Ande devagar, de lado", icon: "tortoise", text: "Passe por todas as paredes, uma depois da outra, sem pular nenhuma."),
                HelpItem(title: "Mostre os cantos", icon: "square.bottomhalf.filled", text: "Pare um instante em cada canto, com as duas paredes na imagem. É o canto que define o comprimento."),
                HelpItem(title: "Fique a até 5 metros", icon: "arrow.left.and.right", text: "Além disso o LiDAR não mede. Em cômodo grande, chegue perto de cada parede."),
            ]),
            HelpSection(title: "O ângulo", figure: .tilt, items: [
                HelpItem(title: "Teto", icon: "arrow.up", text: "Aponte para cima junto com um trecho de parede. Só com o teto na imagem, o iPhone pode perder a posição."),
                HelpItem(title: "Piso", icon: "arrow.down", text: "Mostre o encontro da parede com o chão."),
                HelpItem(title: "Portas e janelas", icon: "door.left.hand.open", text: "Mire de frente e mostre a moldura inteira, de cima a baixo."),
            ]),
            HelpSection(title: "Na tela", items: [
                HelpItem(title: "Visto", icon: "paintbrush", text: "Pinta de verde o que o LiDAR já viu. O que ficou sem cor ainda falta."),
                HelpItem(title: "Mapa pequeno", icon: "map", text: "Mostra as paredes já achadas. Os pontos laranja são pontas onde o cômodo ainda não fechou."),
                HelpItem(title: "Avisos", icon: "text.bubble", text: "Se aparecer Rastreamento perdido, volte devagar para uma parte que você já escaneou."),
                HelpItem(title: "Finalizar", icon: "checkmark", text: "Volte ao ponto de partida, mostre de novo a primeira parede e só então toque em Finalizar."),
            ]),
        ]
        case .praticas: [
            HelpSection(title: "Faça", items: [
                HelpItem(title: "Termine onde começou", icon: "arrow.triangle.capsulepath", text: "O iPhone perde um pouco a posição enquanto anda. Rever o começo ajuda a corrigir."),
                HelpItem(title: "Confira com a trena", icon: "ruler", text: "Meça de canto a canto, acima do rodapé, e digite o valor em Paredes e trena, na revisão. O app mostra a diferença de cada parede."),
                HelpItem(title: "Meça acima do rodapé", icon: "arrow.up.to.line", text: "O rodapé muda a medida em até 1 cm. O app mede a parede acima dele, então faça igual com a trena."),
                HelpItem(title: "Revise ainda no local", icon: "mappin.and.ellipse", text: "É mais fácil completar o que faltou antes de sair, com a mesma luz."),
            ]),
            HelpSection(title: "Evite", items: [
                HelpItem(title: "Sair do app ou bloquear a tela", icon: "iphone.slash", text: "A pausa faz o iPhone perder a posição, e as paredes podem sair do lugar. Ative o Não Perturbe para não receber ligação."),
                HelpItem(title: "Andar rápido ou virar de repente", icon: "hare", text: "É a causa das maiores diferenças: até uns 10 cm entre um trecho e outro."),
                HelpItem(title: "Cobrir a câmera", icon: "hand.raised", text: "Segure o iPhone pelas bordas, sem o dedo na frente das lentes."),
                HelpItem(title: "Gente e bicho passando", icon: "figure.2", text: "O que se mexe na frente da parede atrapalha a medida."),
            ]),
            HelpSection(title: "Use a trena nestes casos", items: [
                HelpItem(title: "O LiDAR falha em algumas superfícies", icon: "exclamationmark.triangle", text: "Vidro, espelho, tijolo de vidro e superfícies muito escuras ou muito brilhantes. Meça com a trena e corrija na revisão."),
                HelpItem(title: "Parede atrás de móvel", icon: "cabinet", text: "O app não vê atrás de armário. A parede pode sair certa pelos cantos, mas confira."),
                HelpItem(title: "Parede curva", icon: "point.topleft.down.to.point.bottomright.curvepath", text: "O app desenha como reta e avisa."),
            ]),
        ]
        case .refazer: [
            HelpSection(title: "Escolha o caminho", items: [
                HelpItem(title: "Faltou uma parte", icon: "camera.viewfinder", text: "Use Continuar gravação, na revisão do cômodo. Ela completa o que faltou."),
                HelpItem(title: "Um número está errado", icon: "ruler", text: "Corrija na revisão, com a trena. Não precisa escanear."),
                HelpItem(title: "Está tudo torto", icon: "arrow.counterclockwise", text: "Escaneie de novo, do zero. Continuar não conserta parede que já saiu no lugar errado."),
            ]),
            HelpSection(title: "O que aconteceu", folds: true, items: [
                HelpItem(title: "O cômodo não fechou", text: "A planta sai sem área e com o aviso nas Pendências.", steps: [
                    "Veja na planta onde falta parede.", "Toque em Continuar gravação e escaneie esse trecho.",
                    "Se o app criou a parede que faltava, ela tem asterisco. Confira com a trena."]),
                HelpItem(title: "Uma parede foi pouco vista", text: "Na revisão, Quanto foi visto mostra a porcentagem de cada uma.", steps: [
                    "Se havia um móvel na frente, é normal. Confira a parede com a trena e siga.",
                    "Se faltou passar por ela, toque em Continuar gravação."]),
                HelpItem(title: "Uma parede saiu fora do lugar", steps: [
                    "Meça com a trena, de canto a canto, e digite em Paredes e trena.",
                    "Diferença de poucos centímetros: toque em Ajustar a planta pela trena.",
                    "Diferença grande, ou parede torta: refaça o cômodo do zero.",
                    "Se é vidro ou espelho, escanear de novo não resolve. Use a trena."]),
                HelpItem(title: "Uma parede saiu mais baixa que as outras", text: "Ela aparece em Sugestões de ajuste.", steps: [
                    "Se a parede é inteira, toque em Completar. A altura completada é deduzida.",
                    "Se é meia-parede ou teto rebaixado, toque em É baixa mesmo.", "Errou? Toque em Desfazer."]),
                HelpItem(title: "Paredes opostas sem paralelismo", text: "O app compara cada parede com a que está de frente e confere as que você viu mais de uma vez. Diferença pequena, que cabe no erro do sensor, ele acerta. A maior ele mostra na revisão.", steps: [
                    "Meça a distância entre as duas paredes nas duas pontas.",
                    "Se a trena também der diferente, a parede é torta mesmo. Deixe como está.",
                    "Se a trena der igual, o iPhone perdeu a posição. Refaça o cômodo, mais devagar."]),
                HelpItem(title: "Porta ou janela errada", text: "Na revisão, abra Portas e janelas.", steps: [
                    "Troque o tipo: Porta, Janela ou Vão.", "Digite a largura, a altura e o peitoril medidos com a trena.",
                    "Para apagar a que não existe, arraste a linha para a esquerda.",
                    "Se faltou uma, toque em Continuar gravação e mire nela de frente.",
                    "O LiDAR não vê para que lado a porta abre. Quem informa é você."]),
                HelpItem(title: "Pé-direito errado", steps: [
                    "Na revisão, abra Teto e vigas e digite a altura certa em Pé-direito. Ele vai até o teto plano.",
                    "Tem moldura? Informe em Moldura do teto. Ela não entra no pé-direito.",
                    "Tem gesso? Ligue Teto com gesso. O LiDAR não vê a laje, então digite a distância até ela, se souber.",
                    "Se pouco do teto foi visto, continue a gravação apontando para cima junto com a parede."]),
                HelpItem(title: "Viga que falta ou que não existe", text: "O app procura faixas mais baixas no teto e pergunta se estão certas. Elas ficam em Teto e vigas, na revisão.", steps: [
                    "Confirme a que existe e descarte a que não existe. Só a confirmada entra na entrega.",
                    "Se a viga não apareceu, toque em Acrescentar viga e digite as medidas. Ou continue a gravação e mostre a parte de baixo e os lados dela, junto com a parede."]),
                HelpItem(title: "A medida não bate com a trena", steps: [
                    "Meça de canto a canto, acima do rodapé.", "Digite em Paredes e trena, na revisão. Isso só confere, não muda a planta.",
                    "Toque em Ajustar a planta pela trena. As vizinhas acompanham e os ângulos ficam.",
                    "Para desfazer, apague os números da trena e toque em Medir de novo. Continuar gravação também desfaz: ajuste outra vez no fim."]),
                HelpItem(title: "O scan foi interrompido", text: "Ligação, bateria, ou você tocou em Sair.", steps: [
                    "Abra o projeto e procure Scans interrompidos.", "Toque em Recuperar scan.",
                    "Confira as paredes com a trena. O cômodo recuperado pode não oferecer Continuar gravação; se faltar uma parte, escaneie de novo."]),
                HelpItem(title: "A continuação não encaixou", text: "O cômodo que já estava pronto não é alterado.", steps: [
                    "Grave de novo, começando por um canto já escaneado, com as duas paredes e o piso.",
                    "Se o aviso falar em emenda não conferida, meça com a trena as paredes da emenda."]),
            ]),
            HelpSection(title: "Continuar gravação", figure: .corner, items: [
                HelpItem(title: "Passo a passo", steps: [
                    "Acenda as mesmas luzes do primeiro scan e vá para perto de onde ele começou.",
                    "Na revisão do cômodo, toque em Continuar gravação.",
                    "Aponte para uma parte já escaneada e ande devagar, até o iPhone reconhecer o lugar.",
                    "Repasse duas paredes prontas, com o canto entre elas e o piso.",
                    "Siga para o que faltou, sem cortar caminho.", "Toque em Finalizar. O que você já editou é mantido."]),
            ]),
            HelpSection(title: "Medir de novo", items: [
                HelpItem(title: "Não escaneia", icon: "arrow.clockwise", text: "Refaz a conta com a gravação que já está no aparelho. Use depois de atualizar o app. O ajuste pela trena é mantido; para desfazê-lo, apague antes os números da trena. Não traz parede que a câmera não viu."),
            ]),
            HelpSection(title: "Quando refazer do zero", items: [
                HelpItem(title: "Refaça o cômodo se", icon: "arrow.counterclockwise", text: "Várias paredes erram mais de 5 cm na trena.\nA planta saiu torta, ou com a mesma parede em dois lugares.\nO app avisou de uma interrupção no meio da gravação.\nA obra mudou as paredes."),
                HelpItem(title: "Como trocar", icon: "trash", text: "Escaneie o cômodo outra vez, compare os dois e só então exclua o antigo, arrastando a linha dele para a esquerda. A exclusão não tem volta."),
            ]),
        ]
        case .comodos: [
            HelpSection(title: "Sala com corredor", figure: .corridor, items: [
                HelpItem(title: "Um scan só", icon: "1.circle", text: "Sem porta entre os dois, escaneie a sala e o corredor juntos."),
                HelpItem(title: "Passe devagar", icon: "tortoise", text: "Não vire de repente na passagem. Mantenha um pedaço da sala na imagem enquanto entra."),
                HelpItem(title: "Vá até o fim", icon: "arrow.right.to.line", text: "Mostre a parede do fundo do corredor, vire devagar e volte para a sala."),
            ]),
            HelpSection(title: "Vários cômodos", items: [
                HelpItem(title: "Partir de", icon: "arrow.right.square", text: "O cômodo novo já entra no lugar certo da planta.", steps: [
                    "Entre num cômodo pronto e toque em Escanear cômodo.", "Em Partir de, escolha esse cômodo e toque em Começar.",
                    "Aponte para as paredes dele até o app reconhecer o lugar.", "Ande até o outro cômodo sem cobrir a câmera e toque em Começar aqui."]),
                HelpItem(title: "Planta do andar", icon: "square.grid.2x2", text: "Cômodo escaneado sem Partir de aparece em A posicionar. Toque em Pôr na planta e depois em Encaixar pela porta, escolhendo a mesma porta vista dos dois lados. Também dá para arrastar, girar e mover 1 cm."),
                HelpItem(title: "Dois scans do mesmo cômodo", icon: "square.on.square", text: "Ponha os dois na planta do andar, um em cima do outro. O app sugere o melhor e pergunta com qual ficar. O outro não é apagado: fica em Scans guardados."),
                HelpItem(title: "Espessura da parede", icon: "rectangle.split.2x1", text: "O LiDAR só vê a face de dentro. Sem outra informação, o app usa 15 cm. Meça na lateral da porta e corrija se for diferente."),
            ]),
            HelpSection(title: "Andares e escada", items: [
                HelpItem(title: "Ver em 3D", icon: "cube", text: "No projeto ou na revisão, toque em Ver em 3D. Arraste para girar e use dois dedos para aproximar. No botão de cima, escolha o andar ou o cômodo. Paredes baixas mostra o lado de dentro."),
                HelpItem(title: "Outro andar", icon: "square.stack.3d.up", text: "Toque em Acrescentar andar e escolha o andar ao preparar o scan."),
                HelpItem(title: "Pela escada", icon: "stairs", text: "Use Partir de com um cômodo do andar de baixo, suba com a câmera livre e toque em Começar aqui. Assim a altura entre os andares é medida. Sem isso, ela é deduzida e leva asterisco."),
                HelpItem(title: "Desenhar a escada", icon: "ruler", text: "O scan não mede degraus. Meça com a trena e digite na revisão.", steps: [
                    "Na revisão do cômodo de onde ela sobe, abra Escada e toque em Acrescentar escada.", "Escolha o formato: reta, em L ou em U.",
                    "Conte os espelhos, inclusive o último, que já chega no andar de cima. Digite a altura do espelho, o piso e a largura.",
                    "Diga ao lado de qual parede ela fica e para que lado começa a subir. Escada curva não é desenhada: anote em Observações."]),
            ]),
        ]
        case .eletrica: [
            HelpSection(title: "Marcar", items: [
                HelpItem(title: "Durante o scan", icon: "plus.viewfinder", text: "Chegue perto, ponha a cruz do centro da tela no ponto, toque em Marcar ponto e escolha o tipo."),
                HelpItem(title: "Depois", icon: "plus.circle", text: "Na revisão, abra Pontos elétricos e toque em Acrescentar ponto. Ponto de teto só dá para marcar no scan."),
                HelpItem(title: "Confirme todos", icon: "checkmark.circle", text: "Confirme ou descarte cada ponto. Com ponto a confirmar, a planta elétrica não é emitida."),
                HelpItem(title: "Paredes não verificadas", icon: "eye.slash", text: "São as que não foram vistas de frente, a 1 ou 2 metros. Pode haver ponto que não está na lista."),
            ]),
            HelpSection(title: "O que o app não mostra", items: [
                HelpItem(title: "Fiação e canos", icon: "bolt.slash", text: "O LiDAR não vê dentro da parede. A planta não indica onde é seguro furar."),
                HelpItem(title: "Circuito e tensão", icon: "questionmark.circle", text: "O app não mede. Só aparece o que você digitar."),
                HelpItem(title: "Estrutura", icon: "building.columns", text: "O app não sabe se uma parede, um pilar ou uma viga sustenta a casa. Antes de derrubar qualquer coisa, consulte um engenheiro ou arquiteto."),
            ]),
        ]
        case .simbolos: [
            HelpSection(title: "Sinais", items: [
                HelpItem(title: "Asterisco (*)", icon: "asterisk", text: "O valor foi deduzido. Confira no local antes de usar."),
                HelpItem(title: "Laranja", icon: "exclamationmark.triangle", text: "Pede sua atenção: uma pendência, um ponto a confirmar ou, no mapa do scan, uma ponta ainda aberta. O aviso sempre vem escrito também."),
                HelpItem(title: "Diferença verde ou laranja", icon: "ruler", text: "Verde: até 2 cm de diferença para a trena. Laranja: mais que isso."),
            ]),
            HelpSection(title: "De onde veio a medida", items: [
                HelpItem(title: "Medido", icon: "dot.radiowaves.left.and.right", text: "Saiu da profundidade do LiDAR."),
                HelpItem(title: "Deduzido", icon: "asterisk", text: "O app estimou, porque o LiDAR não viu o bastante. É o caso da parede completada, da espessura e das portas e janelas cuja borda ele não viu bem."),
                HelpItem(title: "Manual", icon: "hand.point.up.left", text: "Foi você quem digitou. O app mantém esse valor ao continuar ou medir de novo. Só o ajuste das paredes pela trena precisa ser repetido depois de Continuar gravação."),
            ]),
        ]
        case .documentos: [
            HelpSection(title: "Antes de emitir", items: [
                HelpItem(title: "Conclua a revisão", icon: "checklist", text: "Cada cômodo precisa passar por Concluir revisão."),
                HelpItem(title: "Posicione os cômodos", icon: "square.grid.2x2", text: "A planta única só mostra os que já estão na Planta do andar."),
                HelpItem(title: "Preencha a prancha", icon: "signature", text: "Em Prancha e responsável, escolha papel e escala e diga quem assina."),
            ]),
            HelpSection(title: "O que dá para entregar", items: [
                HelpItem(title: "Plantas em PDF", icon: "square.split.bottomrightquarter", text: "Planta baixa, Pontos elétricos e Planta de forro."),
                HelpItem(title: "Corte e elevações", icon: "rectangle.split.1x2", text: "O corte você posiciona na tela. As elevações, com foto da parede, saem nos documentos de cada cômodo fechado. Em DXF saem só as linhas, sem a foto."),
                HelpItem(title: "DXF para CAD", icon: "pencil.and.ruler", text: "Desenho em metros, para AutoCAD e parecidos."),
                HelpItem(title: "Planilha de quantitativos", icon: "tablecells", text: "Áreas de piso, forro e parede, e metros de rodapé."),
                HelpItem(title: "Relatório de vistoria", icon: "doc.text.image", text: "Junta as medidas, o que falta conferir, as fotos e as suas Observações."),
                HelpItem(title: "Modelo IFC para BIM", icon: "cube", text: "O projeto em 3D para programas de arquitetura."),
                HelpItem(title: "Link para o cliente", icon: "globe", text: "Em Site e link do cliente, envie o projeto e crie no site um link com validade. O cliente vê as plantas no navegador, sem o endereço nem as observações."),
            ]),
            HelpSection(title: "Ao entregar", items: [
                HelpItem(title: "Avise sobre o asterisco", icon: "asterisk", text: "Diga ao cliente que medida com * precisa ser conferida no local antes da compra ou da obra."),
            ]),
        ]
        }
    }
}

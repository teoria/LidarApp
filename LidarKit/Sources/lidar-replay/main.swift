import Foundation
import LidarCore

// Replay offline: processa sessões gravadas no Mac e escreve as métricas em JSON.
let usage = """
uso: lidar-replay <pasta.lidarsession> [--pdf planta.pdf] [--eletrica pontos.pdf] [--dxf planta.dxf] [--elevacoes paredes.pdf] [--escala-sensor 1.0]
                  [--continuar <outra.lidarsession>]
     lidar-replay --suite <pasta com sessões> --saida metricas.json [--base linha-de-base.json]
     lidar-replay --sintetico <pasta de destino>
A suíte sai com código 1 quando alguma métrica reprova.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func value(_ flag: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: flag) else { return nil }
    guard i + 1 < CommandLine.arguments.count else { fail(usage) }
    return CommandLine.arguments[i + 1]
}

func run(_ url: URL, _ parameters: ProcessingParameters) async throws -> (Room, EnvironmentMetrics) {
    let session = try RecordedSession(url: url), start = ContinuousClock.now
    var room = try await session.process(name: "Replay", parameters: parameters)
    if let more = value("--continuar") {
        let done = try await session.completed(by: RecordedSession(url: URL(filePath: more)), room: room)
        try FileManager.default.removeItem(at: done.session.url)  // aqui só interessa o resultado
        room = done.room
    }
    let seconds = (ContinuousClock.now - start) / .seconds(1), reference = try session.reference()
    let metrics = EnvironmentMetrics(room: room, reference: reference, seconds: seconds)
    reference?.applyTape(to: &room)
    return (room, metrics)
}

struct Output: Encodable { var metricas: EnvironmentMetrics; var comodo: Room }

do {
    let encoder = JSON.encoder
    encoder.outputFormatting.insert(.prettyPrinted)
    var parameters = ProcessingParameters()
    if let s = value("--escala-sensor") {
        guard let f = Float(s), f > 0 else { fail(usage) }
        parameters.depthScale = f
    }
    if CommandLine.arguments.contains("--sem-deriva") { parameters.correctsDrift = false }
    if let target = value("--sintetico") {
        var room = SyntheticRoom()
        room.noise = 0.01
        room.surfaceError = 0.03
        room.imageScale = 5
        room.cabinet = CommandLine.arguments.contains("--armario")
        let recorder = try SessionRecorder(in: URL(filePath: target), manifest: .init(device: "sintético", systemVersion: "-", appVersion: "-"))
        try await recorder.write(room.scan)
        for try await frame in room.frames() { try await recorder.record(frame) }
        try await recorder.close()
        print(recorder.url.path)
    } else if let folder = value("--suite") {
        guard let output = value("--saida") else { fail(usage) }
        // Lê a linha de base antes de gravar a saída, que pode ser o mesmo arquivo.
        let base = try value("--base").map { try JSON.decoder.decode([String: EnvironmentMetrics].self, from: Data(contentsOf: URL(filePath: $0))) }
        let sessions = try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lidarsession" }
        guard !sessions.isEmpty else { fail("nenhuma sessão em \(folder)") }
        var metrics: [String: EnvironmentMetrics] = [:], failures: [String] = []
        for url in sessions.sorted(by: { $0.path < $1.path }) {
            let name = url.deletingPathExtension().lastPathComponent
            do { metrics[name] = try await run(url, parameters).1 }
            catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        try encoder.encode(metrics).write(to: URL(filePath: output), options: .atomic)
        failures += regressions(from: base ?? [:], to: metrics)
        if !failures.isEmpty { fail("REPROVADO\n" + failures.joined(separator: "\n")) }
        print("aprovado: \(metrics.count) ambiente(s)" + (base == nil ? ", sem linha de base" : ""))
    } else {
        guard CommandLine.arguments.count > 1 else { fail(usage) }
        var (room, metrics) = try await run(URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory), parameters)
        print(String(decoding: try encoder.encode(Output(metricas: metrics, comodo: room)), as: UTF8.self))
        // As folhas saem como prévia: a revisão é feita no app.
        for (flag, sheet) in [("--pdf", FloorPlanPDF.Sheet.dimensions), ("--eletrica", .electrical)] {
            guard let file = value(flag) else { continue }
            room.name = "Replay"
            try FloorPlanPDF.render(project: Project(name: "Replay"), room: room, sheet: sheet, preview: true).write(to: URL(filePath: file))
        }
        if let file = value("--elevacoes") {
            let session = try RecordedSession(url: URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)), start = ContinuousClock.now
            try await session.writeWallPhotos(of: room)
            FileHandle.standardError.write(Data("fotos das paredes em \((ContinuousClock.now - start) / .seconds(1)) s\n".utf8))
            try FloorPlanPDF.renderElevations(project: Project(name: "Replay"), room: room, preview: true, photo: session.wallPhoto).write(to: URL(filePath: file))
        }
        if let file = value("--dxf") {
            room.reviewedAt = Date()  // só para conferir o arquivo no Mac
            for i in room.electricalPoints.indices { room.electricalPoints[i].status = .confirmed }
            try DXF.render(project: Project(name: "Replay"), room: room).write(to: URL(filePath: file))
        }
    }
} catch {
    fail("erro: \(error.localizedDescription)")
}

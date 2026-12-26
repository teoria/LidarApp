import Foundation
import LidarCore

// Replay offline: processa uma sessão gravada no Mac e escreve as métricas em JSON.
let usage = """
uso: lidar-replay <pasta.lidarsession> [--pdf planta.pdf] [--escala-sensor 1.0]
     lidar-replay --sintetico <pasta de destino>
"""

struct Metrics: Encodable {
    var sessao: UUID
    var quadros: Int
    var ancorasDeMalha: Int
    var segundos: Double
    var comodo: Room
    var trena: TapeReport?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func value(_ flag: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: flag) else { return nil }
    guard i + 1 < CommandLine.arguments.count else { fail(usage) }
    return CommandLine.arguments[i + 1]
}

do {
    if let target = value("--sintetico") {
        var room = SyntheticRoom()
        room.noise = 0.01
        room.surfaceError = 0.03
        let recorder = try SessionRecorder(in: URL(filePath: target), manifest: .init(device: "sintético", systemVersion: "-", appVersion: "-"))
        try await recorder.write(room.scan)
        for try await frame in room.frames() { try await recorder.record(frame) }
        try await recorder.close()
        print(recorder.url.path)
    } else {
        guard CommandLine.arguments.count > 1 else { fail(usage) }
        let session = try RecordedSession(url: URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory))
        var parameters = ProcessingParameters()
        if let s = value("--escala-sensor") {
            guard let f = Float(s), f > 0 else { fail(usage) }
            parameters.depthScale = f
        }
        let start = ContinuousClock.now
        var room = try await RoomProcessor(parameters: parameters)
            .process(session.surfaces(), frames: session, name: "Replay", sessionID: session.manifest.id)
        let elapsed = ContinuousClock.now - start
        try session.applyReference(to: &room)
        if let pdf = value("--pdf") {
            var reviewed = room
            reviewed.reviewedAt = Date()  // só para inspeção no Mac
            try FloorPlanPDF.render(project: Project(name: "Replay"), room: reviewed).write(to: URL(filePath: pdf))
        }
        let encoder = JSON.encoder
        encoder.outputFormatting.insert(.prettyPrinted)
        let metrics = Metrics(sessao: session.manifest.id, quadros: try session.frameCount(), ancorasDeMalha: try session.mesh().count,
                              segundos: elapsed / .seconds(1), comodo: room, trena: TapeReport(room.walls))
        print(String(decoding: try encoder.encode(metrics), as: UTF8.self))
    }
} catch {
    fail("erro: \(error.localizedDescription)")
}

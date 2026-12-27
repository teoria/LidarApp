import CoreImage
import Foundation
import simd

public struct RecordingPolicy: Codable, Sendable, Equatable {
    public enum Retention: String, Codable, Sendable { case keep = "manter", deleteAfterProcessing = "apagarAposProcessar" }
    public var framesPerSecond = 5.0
    /// Grava o RGB a cada tantos quadros. Zero desliga.
    public var rgbEvery = 2
    public var retention = Retention.keep
    public init() {}
}

public struct SessionManifest: Codable, Sendable {
    public static let currentFormat = 1
    public var formatVersion = SessionManifest.currentFormat
    public var id = UUID()
    public var device: String
    public var systemVersion: String
    public var appVersion: String
    public var createdAt = Date()
    public var policy: RecordingPolicy
    /// Cômodo que esta gravação completa. Vazio num scan novo.
    public var continues: Room.ID?
    /// Cômodo em cujo mapa o aparelho se localizou antes deste scan: os dois usam as mesmas coordenadas.
    public var near: Room.ID?
    /// Andar em que o cômodo entra. Vazio nas gravações antigas, que são do primeiro.
    public var floor: Floor.ID?
    /// Leva as coordenadas desta gravação para as do cômodo de onde ela partiu.
    public var origin: GravityTransform?
    /// Leva as coordenadas do mapa salvo para as desta gravação. Só difere depois de juntar duas.
    public var map: GravityTransform?
    public init(device: String, systemVersion: String, appVersion: String, policy: RecordingPolicy = .init()) {
        self.device = device
        self.systemVersion = systemVersion
        self.appVersion = appVersion
        self.policy = policy
    }
}

public enum StoreError: LocalizedError, Equatable {
    case newerFormat(found: Int, supported: Int)
    case corruptFrame(Int)
    case missingSurfaces
    case doesNotFit
    public var errorDescription: String? {
        switch self {
        case .newerFormat(let found, let supported):
            "Arquivo no formato \(found), mais novo que o \(supported) aceito por esta versão. Atualize o app."
        case .corruptFrame(let i): "O quadro \(i) da gravação está danificado."
        case .doesNotFit: "Não achei onde esta gravação encaixa no cômodo, e o que estava pronto ficou como estava. Grave de novo começando por um canto já escaneado, com duas paredes e o piso."
        case .missingSurfaces: "A gravação terminou antes de o app reconhecer alguma parede."
        }
    }
}

struct PoseLine: Codable {
    var index: Int
    var timestamp: Double
    var pose: [Float]
    var intrinsics: [Float]
    var imageSize: [Int]
    var tracking: Tracking
    var depthSize: [Int]?
    var hasImage: Bool
}

struct EventLine: Codable {
    var date: Date
    var name: String
    var detail: String
}

struct VersionOnly: Decodable { var formatVersion: Int }

func readVersioned<T: Decodable>(_ type: T.Type, at url: URL, supported: Int) throws -> T {
    let data = try Data(contentsOf: url)
    let found = try JSON.decoder.decode(VersionOnly.self, from: data).formatVersion
    guard found <= supported else { throw StoreError.newerFormat(found: found, supported: supported) }
    return try JSON.decoder.decode(type, from: data)
}

public enum JSON {
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

/// Grava a sessão quadro a quadro. Os arquivos do quadro vêm antes da linha em `poses.jsonl`,
/// então uma queda do app perde no máximo o quadro em andamento.
public actor SessionRecorder {
    public nonisolated let url: URL
    public nonisolated let manifest: SessionManifest
    public private(set) var frameCount = 0
    private let poses: FileHandle
    private let events: FileHandle
    private let marks: FileHandle
    private let context = CIContext()

    /// Cria a pasta `<id>.lidarsession` dentro de `directory`.
    public init(in directory: URL, manifest: SessionManifest) throws {
        self.manifest = manifest
        let url = directory.appending(path: "\(manifest.id.uuidString).lidarsession", directoryHint: .isDirectory)
        self.url = url
        let fm = FileManager.default
        for sub in ["frames", "mesh", "marks"] {
            try fm.createDirectory(at: url.appending(path: sub), withIntermediateDirectories: true)
        }
        try JSON.encoder.encode(manifest).write(to: url.appending(path: "manifest.json"), options: .atomic)
        func open(_ name: String) throws -> FileHandle {
            let file = url.appending(path: name)
            try Data().write(to: file)
            return try FileHandle(forWritingTo: file)
        }
        poses = try open("poses.jsonl")
        events = try open("events.jsonl")
        marks = try open("marks.jsonl")
    }

    /// Registra onde fica a origem desta gravação.
    public func setOrigin(_ origin: GravityTransform) throws {
        var manifest = manifest
        manifest.origin = origin
        try JSON.encoder.encode(manifest).write(to: url.appending(path: "manifest.json"), options: .atomic)
    }

    public func record(_ frame: Frame) throws {
        let index = frameCount
        if let depth = frame.depth {
            try depth.values.withUnsafeBytes { try compress(Data($0)) }.write(to: frameURL(url, index, "depth"))
            try compress(Data(depth.confidence)).write(to: frameURL(url, index, "conf"))
        }
        var hasImage = false
        if manifest.policy.rgbEvery > 0, index % manifest.policy.rgbEvery == 0, case .pixels(let buffer)? = frame.image {
            try writeJPEG(buffer, to: frameURL(url, index, "jpg"))
            hasImage = true
        }
        try append(PoseLine(index: index, timestamp: frame.timestamp,
                            pose: (0..<4).flatMap { c in (0..<4).map { frame.pose[c][$0] } },
                            intrinsics: (0..<3).flatMap { c in (0..<3).map { frame.intrinsics[c][$0] } },
                            imageSize: [frame.imageSize.x, frame.imageSize.y], tracking: frame.tracking,
                            depthSize: frame.depth.map { [$0.width, $0.height] }, hasImage: hasImage), to: poses)
        frameCount += 1
    }

    /// Guarda um ponto elétrico marcado pelo usuário no centro da imagem, com a foto. Falso se não há profundidade ali.
    public func mark(_ kind: ElectricalPoint.Kind, in frame: Frame) throws -> Bool {
        let center = SIMD2(Double(frame.imageSize.x) / 2, Double(frame.imageSize.y) / 2)
        guard let position = frame.worldPoint(at: center) else { return false }
        var mark = ElectricalMark(kind: kind, position: position, source: .user)
        mark.timestamp = frame.timestamp
        if case .pixels(let buffer)? = frame.image {
            let name = "marks/\(mark.id.uuidString).jpg"
            try writeJPEG(buffer, to: url.appending(path: name))
            mark.photo = name
        }
        try append(mark, to: marks)
        return true
    }

    private func writeJPEG(_ buffer: CVPixelBuffer, to file: URL) throws {
        try context.writeJPEGRepresentation(of: CIImage(cvPixelBuffer: buffer), to: file, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    public func event(_ name: String, _ detail: String = "") {
        try? append(EventLine(date: Date(), name: name, detail: detail), to: events)
    }

    /// Regrava um arquivo inteiro de forma atômica: `surfaces.json`, `roomplan.json`, `worldmap`.
    public func write(_ data: Data, to name: String) throws {
        try data.write(to: url.appending(path: name), options: .atomic)
    }

    public func write(_ surfaces: SurfaceScan) throws { try write(JSON.encoder.encode(surfaces), to: "surfaces.json") }

    public func write(_ mesh: MeshChunk) throws { try write(mesh.encoded(), to: "mesh/\(mesh.id.uuidString).mesh") }

    /// O ARKit funde âncoras. A malha gravada não pode manter as que sumiram.
    public func removeMesh(_ id: UUID) {
        try? FileManager.default.removeItem(at: url.appending(path: "mesh/\(id.uuidString).mesh"))
    }

    public func close() throws {
        try poses.synchronize()
        try poses.close()
        try events.close()
        try marks.close()
    }

    private func append(_ line: some Encodable, to handle: FileHandle) throws {
        try handle.write(contentsOf: JSON.encoder.encode(line) + Data("\n".utf8))
    }
}

func frameURL(_ session: URL, _ index: Int, _ ext: String) -> URL {
    session.appending(path: "frames/\(String(format: "%06d", index)).\(ext)")
}

private func compress(_ data: Data) throws -> Data { try (data as NSData).compressed(using: .lzfse) as Data }
private func decompress(_ url: URL) throws -> Data {
    try (Data(contentsOf: url) as NSData).decompressed(using: .lzfse) as Data
}

/// Sessão gravada em disco, lida um quadro por vez.
public struct RecordedSession: FrameSource {
    public let url: URL
    public let manifest: SessionManifest

    public init(url: URL) throws {
        self.url = url
        manifest = try readVersioned(SessionManifest.self, at: url.appending(path: "manifest.json"),
                                     supported: SessionManifest.currentFormat)
    }

    public func surfaces() throws -> SurfaceScan {
        guard let data = try? Data(contentsOf: url.appending(path: "surfaces.json")) else { throw StoreError.missingSurfaces }
        return try JSON.decoder.decode(SurfaceScan.self, from: data)
    }

    public func mesh() throws -> [MeshChunk] {
        let folder = url.appending(path: "mesh")
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "mesh" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try MeshChunk(id: UUID(uuidString: $0.deletingPathExtension().lastPathComponent) ?? UUID(),
                                 data: Data(contentsOf: $0)) }
    }

    public func frameCount() throws -> Int { try poseLines().count }

    /// Do scan gravado ao cômodo, com os pontos elétricos marcados. É o caminho único do app e do replay.
    public func process(name: String, parameters: ProcessingParameters = .init()) async throws -> Room {
        var (room, drift) = try await RoomProcessor(parameters: parameters).measure(surfaces(), frames: self, name: name, sessionID: manifest.id)
        try save(drift)
        let located = ElectricalLocator().locate(try marks().map { drift?.apply(to: $0) ?? $0 }, in: room)
        room.electricalPoints = located.points
        if let warning = try interruption() { room.warnings.append(warning) }
        if located.unplaced > 0 { room.warnings.append("\(located.unplaced) ponto(s) elétrico(s) longe de parede e teto, não incluído(s).") }
        return room
    }

    /// Correção de posição da última medição. As fotos das paredes, feitas depois, usam a mesma.
    private var driftURL: URL { url.appending(path: "drift.json") }
    func save(_ drift: DriftCorrection?) throws {
        if let drift { try JSONEncoder().encode(drift).write(to: driftURL, options: .atomic) }
        else if FileManager.default.fileExists(atPath: driftURL.path) { try FileManager.default.removeItem(at: driftURL) }
    }
    func drift() -> DriftCorrection? { (try? Data(contentsOf: driftURL)).flatMap { try? JSONDecoder().decode(DriftCorrection.self, from: $0) } }

    /// Pausa no meio da gravação, como atender uma ligação. O aparelho volta alguns centímetros fora do lugar.
    func interruption() throws -> String? {
        guard manifest.map == nil else { return nil }  // na gravação juntada a pausa é a emenda
        let times = try poseLines().map(\.timestamp), longest = zip(times.dropFirst(), times).map { $0 - $1 }.max() ?? 0
        guard longest > 5 else { return nil }
        return "Interrupção de \(Int(longest)) s no meio da gravação. As paredes podem ter ficado alguns centímetros fora do lugar; escaneie de novo sem sair do app."
    }

    public func marks() throws -> [ElectricalMark] { try jsonLines("marks.jsonl") }

    public func writeReference(_ room: Room) throws {
        try JSON.encoder.encode(Reference(room)).write(to: url.appending(path: "gabarito.json"), options: .atomic)
    }

    public func reference() throws -> Reference? {
        let file = url.appending(path: "gabarito.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSON.decoder.decode(Reference.self, from: Data(contentsOf: file))
    }

    /// Apaga os quadros brutos e mantém o que descreve o cômodo.
    public func deleteRaw() throws {
        for name in ["frames", "mesh"] { try FileManager.default.removeItem(at: url.appending(path: name)) }
        try Data().write(to: url.appending(path: "poses.jsonl"))
    }

    func poseLines() throws -> [PoseLine] { try jsonLines("poses.jsonl") }

    private func jsonLines<T: Decodable>(_ name: String) throws -> [T] {
        let file = url.appending(path: name)
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let lines = try Data(contentsOf: file).split(separator: UInt8(ascii: "\n"))
        return try lines.enumerated().compactMap { i, line in
            do { return try JSON.decoder.decode(T.self, from: line) }
            catch where i == lines.count - 1 { return nil }  // última linha cortada por uma queda
        }
    }

    public func frames() -> AsyncThrowingStream<Frame, Error> {
        let result = Result { try poseLines() }
        nonisolated(unsafe) var next = 0  // o stream chama o fechamento em série
        return AsyncThrowingStream {
            let lines = try result.get()
            guard next < lines.count else { return nil }
            defer { next += 1 }
            return try frame(lines[next])
        }
    }

    private func frame(_ line: PoseLine) throws -> Frame {
        guard line.pose.count == 16, line.intrinsics.count == 9, line.imageSize.count == 2,
              line.imageSize.allSatisfy({ $0 > 0 }) else { throw StoreError.corruptFrame(line.index) }
        var depth: Frame.Depth?
        if let size = line.depthSize {
            guard size.count == 2, let values = try? decompress(frameURL(url, line.index, "depth")),
                  let confidence = try? decompress(frameURL(url, line.index, "conf")),
                  size.allSatisfy({ (1...8192).contains($0) }),
                  values.count == size[0] * size[1] * 4, confidence.count == size[0] * size[1]
            else { throw StoreError.corruptFrame(line.index) }
            depth = Frame.Depth(width: size[0], height: size[1], values: values.array(of: Float.self),
                                confidence: [UInt8](confidence))
        }
        let p = line.pose, k = line.intrinsics
        return Frame(
            timestamp: line.timestamp,
            pose: simd_float4x4(columns: (SIMD4(p[0], p[1], p[2], p[3]), SIMD4(p[4], p[5], p[6], p[7]),
                                          SIMD4(p[8], p[9], p[10], p[11]), SIMD4(p[12], p[13], p[14], p[15]))),
            intrinsics: simd_float3x3(columns: (SIMD3(k[0], k[1], k[2]), SIMD3(k[3], k[4], k[5]), SIMD3(k[6], k[7], k[8]))),
            imageSize: SIMD2(line.imageSize[0], line.imageSize[1]), tracking: line.tracking, depth: depth,
            image: line.hasImage ? .file(frameURL(url, line.index, "jpg")) : nil)
    }
}

extension Data {
    func array<T: BitwiseCopyable>(of: T.Type) -> [T] {
        [T](unsafeUninitializedCapacity: count / MemoryLayout<T>.stride) { buffer, n in
            n = copyBytes(to: UnsafeMutableRawBufferPointer(buffer)) / MemoryLayout<T>.stride
        }
    }
}

/// Uma âncora de malha do ARKit.
public struct MeshChunk: Sendable, Equatable {
    public var id: UUID
    public var transform: simd_float4x4
    /// x, y, z por vértice, em coordenadas da âncora.
    public var vertices: [Float]
    /// Três índices por triângulo.
    public var indices: [UInt32]
    /// `ARMeshClassification` por triângulo. Pode vir vazio.
    public var classes: [UInt8]

    public init(id: UUID, transform: simd_float4x4, vertices: [Float], indices: [UInt32], classes: [UInt8]) {
        self.id = id
        self.transform = transform
        self.vertices = vertices
        self.indices = indices
        self.classes = classes
    }

    func encoded() -> Data {
        var data = Data()
        func put<T>(_ a: [T]) { a.withUnsafeBytes { data.append(contentsOf: $0) } }
        put([UInt32(vertices.count), UInt32(indices.count), UInt32(classes.count)])
        put((0..<4).flatMap { c in (0..<4).map { transform[c][$0] } })
        put(vertices)
        put(indices)
        put(classes)
        return data
    }

    init(id: UUID, data: Data) throws {
        let header = 12 + 64
        guard data.count >= header else { throw CocoaError(.fileReadCorruptFile) }
        let data = Data(data)
        let n = data[0..<12].array(of: UInt32.self).map(Int.init)
        let v = header + n[0] * 4, i = v + n[1] * 4
        guard data.count == i + n[2] else { throw CocoaError(.fileReadCorruptFile) }
        let t = data[12..<header].array(of: Float.self)
        self.init(id: id,
                  transform: simd_float4x4(columns: (SIMD4(t[0], t[1], t[2], t[3]), SIMD4(t[4], t[5], t[6], t[7]),
                                                     SIMD4(t[8], t[9], t[10], t[11]), SIMD4(t[12], t[13], t[14], t[15]))),
                  vertices: data[header..<v].array(of: Float.self),
                  indices: data[v..<i].array(of: UInt32.self), classes: [UInt8](data[i...]))
    }
}

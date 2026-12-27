import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import simd

/// Foto da parede vista de frente, em escala, montada com os melhores quadros da gravação.
/// Quem olha está dentro do cômodo: a coluna 0 é o fim da parede e a linha 0 é o teto.
public struct WallPhoto: Sendable {
    public let wallID: UUID
    public let width: Int
    public let height: Int
    /// RGBA, linha a linha. Transparente onde nenhum quadro viu a parede.
    public internal(set) var pixels: [UInt8]
    /// Fração da parede coberta por foto.
    public internal(set) var seen = 0.0

    public func image() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * width,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension RecordedSession {
    public func wallPhotoURL(_ wall: UUID) -> URL { url.appending(path: "walls/\(wall.uuidString).jpg") }

    /// Grava a foto de cada parede em `walls/`. Não é dado bruto: fica depois de `deleteRaw`.
    public func writeWallPhotos(of room: Room) async throws {
        var photographer = WallPhotographer()
        photographer.drift = drift()
        let photos = try await photographer.photograph(room, frames: self).filter { $0.seen > 0 }
        guard !photos.isEmpty else { return }
        try FileManager.default.createDirectory(at: url.appending(path: "walls"), withIntermediateDirectories: true)
        for photo in photos {
            // Cinza claro onde não há foto. O JPEG não guarda transparência.
            guard let image = photo.image(),
                  let c = CGContext(data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.fileWriteUnknown) }
            let all = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
            c.setFillColor(CGColor(gray: 0.88, alpha: 1))
            c.fill(all)
            c.draw(image, in: all)
            let data = NSMutableData()
            guard let flat = c.makeImage(), let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(out, flat, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
            try (data as Data).write(to: wallPhotoURL(photo.wallID), options: .atomic)
        }
    }

    public func wallPhoto(_ wall: UUID) -> CGImage? {
        CGImageSourceCreateWithURL(wallPhotoURL(wall) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }
}

/// Projeta os quadros sobre as paredes. Cada célula fica com o quadro que a viu melhor.
/// ponytail: sem mistura entre quadros nem correção de exposição, então aparecem emendas; misturar as bordas se incomodar em scan real.
public struct WallPhotographer: Sendable {
    public static let pixelsPerMetre = 200.0
    public var cell = 0.10
    /// Algo mais perto que isto na frente da parede conta como obstáculo, e não como parte dela.
    public var obstacle = 0.15
    public var maxDistance = 5.0
    public var minCosine = 0.35
    public var parameters: ProcessingParameters
    var drift: DriftCorrection?
    public init(parameters: ProcessingParameters = .init()) { self.parameters = parameters }

    /// Só paredes do contorno: nas soltas não se sabe qual lado é o de dentro.
    public func photograph(_ room: Room, frames source: some FrameSource) async throws -> [WallPhoto] {
        let height = room.ceilingHeight.value
        guard height > 0.5, height < 20 else { return [] }
        var canvases = room.outline.filter { (0.2..<50).contains($0.length.value) }.map { Canvas($0, room, height, self) }
        guard !canvases.isEmpty else { return [] }
        let context = CIContext()
        var last: Frame?
        for try await frame in source.frames() {
            try Task.checkCancellation()
            let frame = drift?.apply(to: frame) ?? frame
            defer { last = frame }
            guard frame.tracking == .normal, let image = frame.image else { continue }
            let sharpness = Self.sharpness(frame, after: last)
            // Primeiro decide onde o quadro ganha; decodificar a imagem é a parte cara.
            let wins = canvases.map { $0.wins(frame, sharpness, self) }
            guard wins.contains(where: { !$0.isEmpty }) else { continue }
            autoreleasepool {
                guard let bitmap = Bitmap(image, context) else { return }
                for i in canvases.indices { canvases[i].paint(wins[i], frame, bitmap, self) }
            }
        }
        return canvases.map(\.photo)
    }

    /// Penaliza quadro tirado em movimento, que sai borrado. 1 é parado.
    private static func sharpness(_ f: Frame, after last: Frame?) -> Double {
        guard let last, f.timestamp > last.timestamp else { return 0.5 }
        let dt = f.timestamp - last.timestamp
        func forward(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m[2].x, m[2].y, m[2].z) }
        func place(_ m: simd_float4x4) -> SIMD3<Float> { SIMD3(m[3].x, m[3].y, m[3].z) }
        let turn = Double(acos(min(1, max(-1, simd_dot(forward(f.pose), forward(last.pose)))))) / dt
        let speed = Double(simd_distance(place(f.pose), place(last.pose))) / dt
        return 1 / (1 + turn + speed)
    }
}

private struct Bitmap {
    let width: Int, height: Int
    let bytes: [UInt8]

    init?(_ image: Frame.Image, _ context: CIContext) {
        let cg: CGImage? = switch image {
        case .pixels(let buffer): context.createCGImage(CIImage(cvPixelBuffer: buffer), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)))
        case .file(let url): CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        }
        guard let cg else { return nil }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: 4 * w * h)
        let drawn = data.withUnsafeMutableBytes { raw in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        (width, height, bytes) = (w, h, data)
    }
}

private struct Canvas {
    var photo: WallPhoto
    private let wall: Wall
    private let floor: Double
    private let size: SIMD2<Double>  // metros
    private let columns: Int, rows: Int
    private var best: [Double]

    init(_ wall: Wall, _ room: Room, _ height: Double, _ p: WallPhotographer) {
        self.wall = wall
        floor = room.floorLevel
        size = SIMD2(wall.length.value, height)
        photo = WallPhoto(wallID: wall.id, width: Int((size.x * WallPhotographer.pixelsPerMetre).rounded(.up)), height: Int((size.y * WallPhotographer.pixelsPerMetre).rounded(.up)),
                          pixels: [])
        photo.pixels = [UInt8](repeating: 0, count: 4 * photo.width * photo.height)
        columns = Int((size.x / p.cell).rounded(.up))
        rows = Int((size.y / p.cell).rounded(.up))
        best = [Double](repeating: 0, count: columns * rows)
    }

    /// `x` a partir do canto esquerdo de quem olha, `y` a partir do teto.
    private func world(_ x: Double, _ y: Double) -> SIMD3<Double> {
        let p = wall.end - wall.direction * x
        return SIMD3(p.x, floor + size.y - y, -p.y)
    }

    /// Mundo para pixel da imagem, mais a distância ao longo do eixo da câmera.
    private struct Camera {
        let inverse: simd_double4x4, f: SIMD2<Double>, c: SIMD2<Double>, size: SIMD2<Double>, position: SIMD3<Double>
        init(_ frame: Frame) {
            let m = frame.pose
            func column(_ i: Int) -> SIMD4<Double> { SIMD4(Double(m[i].x), Double(m[i].y), Double(m[i].z), Double(m[i].w)) }
            let pose = simd_double4x4(columns: (column(0), column(1), column(2), column(3)))
            inverse = pose.inverse
            position = SIMD3(pose[3].x, pose[3].y, pose[3].z)
            let k = frame.intrinsics
            f = SIMD2(Double(k[0][0]), Double(k[1][1]))
            c = SIMD2(Double(k[2][0]), Double(k[2][1]))
            size = SIMD2(Double(frame.imageSize.x), Double(frame.imageSize.y))
        }
        func project(_ w: SIMD3<Double>) -> (pixel: SIMD2<Double>, depth: Double)? {
            let q = inverse * SIMD4(w, 1), d = -q.z
            guard d > 0.1 else { return nil }
            let p = SIMD2(f.x * q.x / d + c.x, c.y - f.y * q.y / d)
            return p.x >= 0 && p.y >= 0 && p.x < size.x && p.y < size.y ? (p, d) : nil
        }
    }

    func wins(_ frame: Frame, _ sharpness: Double, _ p: WallPhotographer) -> [(cell: Int, score: Double)] {
        let camera = Camera(frame), d = wall.direction
        let inward = SIMD3(-d.y, 0, -d.x)  // normal (-dy, dx) da planta, no mundo
        let away = simd_dot(camera.position - world(0, 0), inward)
        guard away > 0.2, away < p.maxDistance else { return [] }
        var out: [(Int, Double)] = []
        for r in 0..<rows {
            for c in 0..<columns {
                let x0 = Double(c) * p.cell, y0 = Double(r) * p.cell
                let x1 = min(x0 + p.cell, size.x), y1 = min(y0 + p.cell, size.y)
                let middle = world((x0 + x1) / 2, (y0 + y1) / 2), distance = simd_distance(camera.position, middle)
                let cosine = away / distance
                guard distance < p.maxDistance, cosine > p.minCosine else { continue }
                // Detalhe além do que a saída guarda não conta.
                let detail = min(1, camera.f.x * cosine / distance / WallPhotographer.pixelsPerMetre), score = detail * cosine * sharpness
                guard score > best[r * columns + c] else { continue }
                // A célula inteira precisa caber no quadro e estar desimpedida.
                let samples = [(x0, y0), (x1, y0), (x0, y1), (x1, y1), ((x0 + x1) / 2, (y0 + y1) / 2)]
                guard samples.allSatisfy({ s in camera.project(world(s.0, s.1)).map { !blocked(frame, $0.pixel, $0.depth, p) } ?? false }) else { continue }
                out.append((r * columns + c, score))
            }
        }
        return out
    }

    private func blocked(_ frame: Frame, _ pixel: SIMD2<Double>, _ expected: Double, _ p: WallPhotographer) -> Bool {
        guard let depth = frame.depth else { return false }
        let u = min(depth.width - 1, Int(pixel.x * Double(depth.width) / Double(frame.imageSize.x)))
        let v = min(depth.height - 1, Int(pixel.y * Double(depth.height) / Double(frame.imageSize.y)))
        let i = v * depth.width + u
        guard depth.confidence[i] >= p.parameters.minConfidence, depth.values[i].isFinite else { return false }
        return Double(depth.values[i] * p.parameters.depthScale) < expected - p.obstacle
    }

    mutating func paint(_ wins: [(cell: Int, score: Double)], _ frame: Frame, _ image: Bitmap, _ p: WallPhotographer) {
        guard !wins.isEmpty else { return }
        let camera = Camera(frame), k = WallPhotographer.pixelsPerMetre, w = photo.width, h = photo.height
        let scale = SIMD2(Double(image.width) / camera.size.x, Double(image.height) / camera.size.y)
        var pixels: [UInt8] = []
        swap(&pixels, &photo.pixels)  // evita copiar a imagem inteira a cada quadro
        pixels.withUnsafeMutableBufferPointer { out in
            image.bytes.withUnsafeBufferPointer { source in
                for (cell, score) in wins {
                    best[cell] = score
                    let c = cell % columns, r = cell / columns
                    for y in Int((Double(r) * p.cell * k).rounded())..<min(h, Int((Double(r + 1) * p.cell * k).rounded())) {
                        for x in Int((Double(c) * p.cell * k).rounded())..<min(w, Int((Double(c + 1) * p.cell * k).rounded())) {
                            guard let q = camera.project(world((Double(x) + 0.5) / k, (Double(y) + 0.5) / k)) else { continue }
                            // Bilinear entre centros de pixel.
                            let s = q.pixel * scale - 0.5
                            let u = min(max(s.x, 0), Double(image.width - 1)), v = min(max(s.y, 0), Double(image.height - 1))
                            let u0 = Int(u), v0 = Int(v), u1 = min(u0 + 1, image.width - 1), v1 = min(v0 + 1, image.height - 1)
                            let a = u - Double(u0), b = v - Double(v0), o = 4 * (y * w + x)
                            for channel in 0..<3 {
                                func at(_ i: Int, _ j: Int) -> Double { Double(source[4 * (j * image.width + i) + channel]) }
                                let value = (at(u0, v0) * (1 - a) + at(u1, v0) * a) * (1 - b) + (at(u0, v1) * (1 - a) + at(u1, v1) * a) * b
                                out[o + channel] = UInt8(value.rounded())
                            }
                            out[o + 3] = 255
                        }
                    }
                }
            }
        }
        swap(&pixels, &photo.pixels)
        photo.seen = Double(best.count { $0 > 0 }) / Double(best.count)
    }
}

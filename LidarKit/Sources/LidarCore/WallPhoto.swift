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
/// Onde quadros vizinhos se encontram, as cores são igualadas e a passagem é gradual.
/// ponytail: um ganho por quadro e canal; reflexo e sombra que mudam dentro do quadro ainda aparecem.
public struct WallPhotographer: Sendable {
    public static let pixelsPerMetre = 200.0
    public var cell = 0.10
    /// Algo mais perto que isto na frente da parede conta como obstáculo, e não como parte dela.
    public var obstacle = 0.15
    public var maxDistance = 5.0
    public var minCosine = 0.35
    /// Metade da faixa em que dois quadros se misturam, em metros. Tem de ser menor que meia célula.
    public var feather = 0.03
    public var parameters: ProcessingParameters
    var drift: DriftCorrection?
    public init(parameters: ProcessingParameters = .init()) { self.parameters = parameters }

    /// Só paredes do contorno: nas soltas não se sabe qual lado é o de dentro.
    public func photograph(_ room: Room, frames source: some FrameSource) async throws -> [WallPhoto] {
        let height = room.ceilingHeight.value
        guard height > 0.5, height < 20 else { return [] }
        var canvases = room.outline.filter { (0.2..<50).contains($0.length.value) }.map { Canvas($0, room, height, self) }
        guard !canvases.isEmpty else { return [] }
        // Primeiro decide que quadro fica com cada célula, sem abrir imagem: decodificar é a parte cara.
        var last: Frame?, count = 0
        for try await frame in source.frames() {
            try Task.checkCancellation()
            let frame = drift?.apply(to: frame) ?? frame, sharpness = Self.sharpness(frame, after: last)
            for i in canvases.indices { canvases[i].claim(frame, count, sharpness, self) }
            (last, count) = (frame, count + 1)
        }
        let owners = Set(canvases.flatMap(\.owner)).subtracting([-1])
        guard !owners.isEmpty else { return canvases.map { $0.finished([:], self) } }
        let context = CIContext()
        var links: [Link] = [], index = 0
        for try await frame in source.frames() {
            try Task.checkCancellation()
            defer { index += 1 }
            guard owners.contains(index), let image = frame.image else { continue }
            let frame = drift?.apply(to: frame) ?? frame, number = index
            autoreleasepool {
                guard let bitmap = Bitmap(image, context) else { return }
                for i in canvases.indices { links += canvases[i].paint(frame, number, bitmap, self) }
            }
        }
        let gains = Self.gains(links)
        return canvases.map { $0.finished(gains, self) }
    }

    /// Dois quadros que viram a mesma célula: `ratio` é o logaritmo da cor de `a` sobre a de `b`.
    fileprivate struct Link { let a: Int, b: Int, ratio: SIMD3<Double> }

    /// Logaritmo de quanto cada quadro saiu mais claro que a média, por mínimos quadrados sobre as células em comum.
    private static func gains(_ links: [Link]) -> [Int: SIMD3<Double>] {
        let frames = Set(links.flatMap { [$0.a, $0.b] }).sorted(), n = frames.count
        guard n > 1 else { return [:] }
        let place = Dictionary(uniqueKeysWithValues: frames.enumerated().map { ($1, $0) })
        var m = [Double](repeating: 0, count: n * n), v = [SIMD3<Double>](repeating: .zero, count: n)
        for i in 0..<n { m[i * n + i] = 0.01 }  // sem isto só as diferenças teriam solução
        for l in links {
            let a = place[l.a]!, b = place[l.b]!
            m[a * n + a] += 1; m[b * n + b] += 1; m[a * n + b] -= 1; m[b * n + a] -= 1
            v[a] += l.ratio; v[b] -= l.ratio
        }
        // Matriz simétrica com diagonal dominante: a eliminação não precisa de troca de linhas.
        for i in 0..<n {
            for j in i + 1..<max(n, i + 1) where m[j * n + i] != 0 {
                let k = m[j * n + i] / m[i * n + i]
                for c in i..<n { m[j * n + c] -= k * m[i * n + c] }
                v[j] -= k * v[i]
            }
        }
        for i in (0..<n).reversed() {
            for c in i + 1..<max(n, i + 1) { v[i] -= m[i * n + c] * v[c] }
            v[i] /= m[i * n + i]
        }
        // Mais que o dobro não é exposição: é outra coisa na frente da parede.
        return Dictionary(uniqueKeysWithValues: frames.indices.map { (frames[$0], simd_clamp(v[$0], SIMD3(repeating: -0.7), SIMD3(repeating: 0.7))) })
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
    private let across: [Share], down: [Share]
    private var best: [Double]
    /// Número do quadro que ficou com cada célula, ou -1.
    private(set) var owner: [Int]
    /// Cor média de cada quadro que pintou a célula.
    private var painted: [[(frame: Int, colour: SIMD3<Double>)]]
    /// Soma das cores com peso, três por pixel.
    private var sums: [Float] = []

    init(_ wall: Wall, _ room: Room, _ height: Double, _ p: WallPhotographer) {
        self.wall = wall
        floor = room.floorLevel
        size = SIMD2(wall.length.value, height)
        photo = WallPhoto(wallID: wall.id, width: Int((size.x * WallPhotographer.pixelsPerMetre).rounded(.up)), height: Int((size.y * WallPhotographer.pixelsPerMetre).rounded(.up)),
                          pixels: [])
        columns = Int((size.x / p.cell).rounded(.up))
        rows = Int((size.y / p.cell).rounded(.up))
        across = Self.split(photo.width, columns, p)
        down = Self.split(photo.height, rows, p)
        best = [Double](repeating: 0, count: columns * rows)
        owner = [Int](repeating: -1, count: columns * rows)
        painted = Array(repeating: [], count: columns * rows)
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

    /// Fica com as células que este quadro viu melhor que os anteriores.
    mutating func claim(_ frame: Frame, _ index: Int, _ sharpness: Double, _ p: WallPhotographer) {
        guard frame.tracking == .normal, frame.image != nil else { return }
        let camera = Camera(frame), d = wall.direction
        let inward = SIMD3(-d.y, 0, -d.x)  // normal (-dy, dx) da planta, no mundo
        let away = simd_dot(camera.position - world(0, 0), inward)
        guard away > 0.2, away < p.maxDistance else { return }
        for cell in best.indices {
            let (x, y) = area(cell, p), middle = world((x.lowerBound + x.upperBound) / 2, (y.lowerBound + y.upperBound) / 2), distance = simd_distance(camera.position, middle)
            let cosine = away / distance
            guard distance < p.maxDistance, cosine > p.minCosine else { continue }
            // Detalhe além do que a saída guarda não conta.
            let detail = min(1, camera.f.x * cosine / distance / WallPhotographer.pixelsPerMetre), score = detail * cosine * sharpness
            guard score > best[cell], sees(cell, frame, camera, p) else { continue }
            (best[cell], owner[cell]) = (score, index)
        }
    }

    private func area(_ cell: Int, _ p: WallPhotographer) -> (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        let x = Double(cell % columns) * p.cell, y = Double(cell / columns) * p.cell
        return (x...min(x + p.cell, size.x), y...min(y + p.cell, size.y))
    }

    /// A célula inteira precisa caber no quadro e estar desimpedida.
    private func sees(_ cell: Int, _ frame: Frame, _ camera: Camera, _ p: WallPhotographer) -> Bool {
        let (x, y) = area(cell, p), middle = ((x.lowerBound + x.upperBound) / 2, (y.lowerBound + y.upperBound) / 2)
        return [(x.lowerBound, y.lowerBound), (x.upperBound, y.lowerBound), (x.lowerBound, y.upperBound), (x.upperBound, y.upperBound), middle].allSatisfy { s in
            camera.project(world(s.0, s.1)).map { !blocked(frame, $0.pixel, $0.depth, p) } ?? false
        }
    }

    /// Em cada coluna ou linha de pixels: a célula dona, a vizinha mais próxima e quanto a dona pesa. Longe da borda, pesa 1.
    private typealias Share = (own: Int, next: Int, weight: Double)
    private static func split(_ pixels: Int, _ count: Int, _ p: WallPhotographer) -> [Share] {
        (0..<pixels).map { i in
            let s = (Double(i) + 0.5) / WallPhotographer.pixelsPerMetre / p.cell, own = min(count - 1, Int(s)), into = s - Double(own), reach = p.feather / p.cell
            let (next, gap) = into < 0.5 ? (own - 1, into) : (own + 1, 1 - into)
            return (0..<count).contains(next) && gap < reach ? (own, next, 0.5 + 0.5 * gap / reach) : (own, own, 1)
        }
    }

    /// Média de `value` entre a célula do pixel e as vizinhas mais próximas.
    @inline(__always) private func mix(_ x: Int, _ y: Int, _ value: (Int) -> SIMD3<Double>) -> SIMD3<Double> {
        let a = across[x], d = down[y], top = d.own * columns, side = d.next * columns
        if a.weight == 1, d.weight == 1 { return value(top + a.own) }
        return (value(top + a.own) * a.weight + value(top + a.next) * (1 - a.weight)) * d.weight
            + (value(side + a.own) * a.weight + value(side + a.next) * (1 - a.weight)) * (1 - d.weight)
    }

    private func pixels(of cell: Int, _ p: WallPhotographer) -> (x: Range<Int>, y: Range<Int>) {
        let side = p.cell * WallPhotographer.pixelsPerMetre, c = Double(cell % columns), r = Double(cell / columns)
        func range(_ i: Double, _ limit: Int) -> Range<Int> { let a = min(limit, Int((i * side).rounded())); return a..<max(a, min(limit, Int(((i + 1) * side).rounded()))) }
        return (range(c, photo.width), range(r, photo.height))
    }

    private func blocked(_ frame: Frame, _ pixel: SIMD2<Double>, _ expected: Double, _ p: WallPhotographer) -> Bool {
        guard let depth = frame.depth else { return false }
        let u = min(depth.width - 1, Int(pixel.x * Double(depth.width) / Double(frame.imageSize.x)))
        let v = min(depth.height - 1, Int(pixel.y * Double(depth.height) / Double(frame.imageSize.y)))
        let i = v * depth.width + u
        guard depth.confidence[i] >= p.parameters.minConfidence, depth.values[i].isFinite else { return false }
        return Double(depth.values[i] * p.parameters.depthScale) < expected - p.obstacle
    }

    /// Pinta as células do quadro e a borda das vizinhas que ele também vê. Devolve a comparação com quem já pintou as mesmas células.
    mutating func paint(_ frame: Frame, _ index: Int, _ image: Bitmap, _ p: WallPhotographer) -> [WallPhotographer.Link] {
        var cells = Set<Int>()
        for (cell, o) in owner.enumerated() where o == index {
            let c = cell % columns, r = cell / columns
            for y in max(0, r - 1)...min(rows - 1, r + 1) { for x in max(0, c - 1)...min(columns - 1, c + 1) { cells.insert(y * columns + x) } }
        }
        guard !cells.isEmpty else { return [] }
        if sums.isEmpty { sums = [Float](repeating: 0, count: 3 * photo.width * photo.height) }
        let camera = Camera(frame), k = WallPhotographer.pixelsPerMetre, width = photo.width
        let scale = SIMD2(Double(image.width) / camera.size.x, Double(image.height) / camera.size.y)
        var links: [WallPhotographer.Link] = []
        // Célula sem dono fica vazia: ninguém a viu inteira e desimpedida.
        for cell in cells.sorted() where owner[cell] == index || (owner[cell] >= 0 && sees(cell, frame, camera, p)) {
            let area = pixels(of: cell, p)
            var total = SIMD3<Double>(), count = 0.0
            image.bytes.withUnsafeBufferPointer { source in
                for y in area.y {
                    for x in area.x {
                        guard let q = camera.project(world((Double(x) + 0.5) / k, (Double(y) + 0.5) / k)) else { continue }
                        // Bilinear entre centros de pixel.
                        let s = q.pixel * scale - 0.5
                        let u = min(max(s.x, 0), Double(image.width - 1)), v = min(max(s.y, 0), Double(image.height - 1))
                        let u0 = Int(u), v0 = Int(v), u1 = min(u0 + 1, image.width - 1), v1 = min(v0 + 1, image.height - 1)
                        let a = u - Double(u0), b = v - Double(v0)
                        func at(_ i: Int, _ j: Int) -> SIMD3<Double> { let o = 4 * (j * image.width + i); return SIMD3(Double(source[o]), Double(source[o + 1]), Double(source[o + 2])) }
                        let colour = (at(u0, v0) * (1 - a) + at(u1, v0) * a) * (1 - b) + (at(u0, v1) * (1 - a) + at(u1, v1) * a) * b
                        total += colour
                        count += 1
                        let weight = mix(x, y) { owner[$0] == index ? .one : .zero }.x
                        guard weight > 0 else { continue }
                        for channel in 0..<3 { sums[3 * (y * width + x) + channel] += Float(colour[channel] * weight) }
                    }
                }
            }
            guard count > 0 else { continue }
            let mean = total / count
            // Estourado ou preto, a cor não diz mais a exposição.
            func usable(_ c: SIMD3<Double>) -> Bool { c.min() > 8 && c.max() < 245 }
            if usable(mean) {
                for other in painted[cell] where usable(other.colour) {
                    links.append(.init(a: index, b: other.frame, ratio: SIMD3(log(mean.x / other.colour.x), log(mean.y / other.colour.y), log(mean.z / other.colour.z))))
                }
            }
            painted[cell].append((index, mean))
        }
        return links
    }

    /// Divide cada pixel pela exposição misturada dos quadros que o pintaram.
    func finished(_ gains: [Int: SIMD3<Double>], _ p: WallPhotographer) -> WallPhoto {
        var photo = photo
        photo.pixels = [UInt8](repeating: 0, count: 4 * photo.width * photo.height)
        guard !sums.isEmpty else { return photo }
        for cell in painted.indices where !painted[cell].isEmpty {
            let exposure = Dictionary(uniqueKeysWithValues: painted[cell].map { q in (q.frame, gains[q.frame].map { SIMD3(exp($0.x), exp($0.y), exp($0.z)) } ?? SIMD3(repeating: 1)) })
            let area = pixels(of: cell, p)
            for y in area.y {
                for x in area.x {
                    let light = mix(x, y) { exposure[owner[$0]] ?? .zero }
                    guard light.min() > 0 else { continue }
                    let i = y * photo.width + x
                    for channel in 0..<3 { photo.pixels[4 * i + channel] = UInt8(min(255, max(0, Double(sums[3 * i + channel]) / light[channel])).rounded()) }
                    photo.pixels[4 * i + 3] = 255
                }
            }
        }
        photo.seen = Double(painted.indices.count { c in painted[c].contains { $0.frame == owner[c] } }) / Double(painted.count)
        return photo
    }
}

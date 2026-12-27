import CoreVideo
import Foundation
import simd

public enum Tracking: String, Codable, Sendable {
    case normal, limited, unavailable
}

/// Um quadro da captura, igual para a sessão ao vivo e para a gravada.
public struct Frame: @unchecked Sendable {  // CVPixelBuffer é só lido depois de criado
    public enum Image {
        case pixels(CVPixelBuffer)
        case file(URL)
    }

    public struct Depth: Sendable {
        public var width: Int
        public var height: Int
        /// Metros, linha a linha.
        public var values: [Float]
        /// 0 baixa, 1 média, 2 alta.
        public var confidence: [UInt8]
        public init(width: Int, height: Int, values: [Float], confidence: [UInt8]) {
            precondition(values.count == width * height && confidence.count == width * height)
            self.width = width
            self.height = height
            self.values = values
            self.confidence = confidence
        }
    }

    public var timestamp: Double
    /// Câmera para mundo. A câmera olha para -Z, com +Y para cima.
    public var pose: simd_float4x4
    /// Na resolução de `imageSize`.
    public var intrinsics: simd_float3x3
    public var imageSize: SIMD2<Int>
    public var tracking: Tracking
    public var depth: Depth?
    public var image: Image?

    public init(timestamp: Double, pose: simd_float4x4, intrinsics: simd_float3x3, imageSize: SIMD2<Int>,
                tracking: Tracking, depth: Depth?, image: Image? = nil) {
        self.timestamp = timestamp
        self.pose = pose
        self.intrinsics = intrinsics
        self.imageSize = imageSize
        self.tracking = tracking
        self.depth = depth
        self.image = image
    }

    /// Chama `body` com cada ponto da profundidade, em coordenadas do mundo.
    func forEachPoint(_ p: ProcessingParameters, _ body: (SIMD3<Float>) -> Void) {
        guard let depth, tracking == .normal else { return }
        let sx = Float(depth.width) / Float(imageSize.x), sy = Float(depth.height) / Float(imageSize.y)
        let fx = intrinsics[0][0] * sx, fy = intrinsics[1][1] * sy
        // Centro do pixel: o pixel i cobre [i, i+1), então a amostra fica em i + 0,5.
        let cx = intrinsics[2][0] * sx, cy = intrinsics[2][1] * sy
        for v in stride(from: 0, to: depth.height, by: p.pixelStride) {
            for u in stride(from: 0, to: depth.width, by: p.pixelStride) {
                let i = v * depth.width + u
                guard depth.confidence[i] >= p.minConfidence else { continue }
                let d = depth.values[i] * p.depthScale
                guard d >= p.depthRange.lowerBound, d <= p.depthRange.upperBound else { continue }  // descarta NaN também
                let camera = SIMD4((Float(u) + 0.5 - cx) / fx * d, -(Float(v) + 0.5 - cy) / fy * d, -d, 1)
                let w = pose * camera
                body(SIMD3(w.x, w.y, w.z))
            }
        }
    }
}

/// Origem dos quadros: ao vivo ou gravada. O processamento só conhece este protocolo.
public protocol FrameSource: Sendable {
    func frames() -> AsyncThrowingStream<Frame, Error>
}

/// Números do pipeline. Pontos de partida, a calibrar com scans reais.
public struct ProcessingParameters: Sendable {
    /// Correção do sensor: medida real dividida pela medida do app.
    public var depthScale: Float = 1
    public var depthRange: ClosedRange<Float> = 0.3...5
    public var minConfidence: UInt8 = 1
    public var pixelStride = 2
    /// Distância máxima do plano do RoomPlan para um ponto contar como parede.
    public var wallBand = 0.10
    /// Faixas ignoradas junto ao piso (rodapé) e ao teto (sanca).
    public var baseboardBand = 0.20
    public var ceilingBand = 0.20
    /// Folga em volta de vãos e cantos.
    public var edgeMargin = 0.08
    public var minColumnPoints = 20
    /// Segundos sem ver a parede para a próxima vista contar como outra passagem.
    public var visitGap = 4.0
    /// Usa as paredes vistas mais de uma vez para desfazer a deriva do aparelho.
    public var correctsDrift = true
    public var minColumnCoverage = 0.3
    public var cornerGap = 0.30
    /// Maior abertura que o app fecha sozinho, com uma parede deduzida. Cobre a largura de um corredor.
    public var maxClosing = 1.5
    /// Célula do mapa de cobertura e pontos para contar como vista.
    public var coverageCell = 0.25
    public var minCellPoints: Int32 = 5
    /// Visada que basta para achar uma tomada: de frente, a 1 ou 2 m, com folga.
    public var electricalDistance = 0.5...2.3
    public var electricalMinCosine = 0.7
    public init() {}
}

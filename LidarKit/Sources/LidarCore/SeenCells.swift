import simd

/// Pontos já vistos pela profundidade, um por célula, para pintar por cima da câmera durante o scan.
public struct SeenCells: Sendable {
    public static let size: Float = 0.2
    private var cells: [SIMD3<Int32>: SIMD3<Float>] = [:]
    public init() {}
    public var count: Int { cells.count }
    public var points: [SIMD3<Float>] { Array(cells.values) }

    // ponytail: teto de 8000 células, uns 300 m² de superfície; acima disso a pintura para de crescer.
    public mutating func add(_ frame: Frame, step: Int = 8) {
        guard cells.count < 8000, let chunk = frame.surface(step: step) else { return }
        // Só vértices que formam superfície: descarta ponto solto na borda dos objetos.
        for i in Set(chunk.indices) {
            let k = Int(i) * 3, w = chunk.transform * SIMD4(chunk.vertices[k], chunk.vertices[k + 1], chunk.vertices[k + 2], 1), p = SIMD3(w.x, w.y, w.z)
            let key = SIMD3<Int32>((p / Self.size).rounded(.down))
            if cells[key] == nil { cells[key] = p }
        }
    }
}

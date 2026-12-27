import CoreGraphics
import Foundation

/// O que o usuário escolhe na prancha.
public struct SheetStyle: Codable, Sendable, Equatable {
    public enum Paper: String, Codable, Sendable, CaseIterable { case a4 = "A4", a3 = "A3", a2 = "A2", a1 = "A1" }
    public var paper = Paper.a4
    /// Denominador da escala. Vazio escolhe a maior que cabe.
    public var scale: Int?
    public var client = ""
    public var author = ""
    /// CREA ou CAU.
    public var registry = ""
    public var number = ""
    public var revision = ""
    public init() {}

    public static let scales = [20, 25, 50, 75, 100, 125, 200, 250, 500]

    /// Paisagem, em pontos.
    var page: CGSize {
        let (w, h): (Double, Double) = switch paper { case .a4: (297, 210); case .a3: (420, 297); case .a2: (594, 420); case .a1: (841, 594) }
        return CGSize(width: w * FloorPlanPDF.mm, height: h * FloorPlanPDF.mm)
    }

    /// A escala pedida, se couber. Senão a maior que cabe: desenho cortado é pior que escala diferente, e o carimbo diz qual saiu.
    func fitting(_ size: SIMD2<Double>, in area: CGSize) -> Int {
        func fits(_ s: Int) -> Bool {
            size.x * 1000 / Double(s) * FloorPlanPDF.mm <= area.width && size.y * 1000 / Double(s) * FloorPlanPDF.mm <= area.height
        }
        if let scale, scale > 0, fits(scale) { return scale }
        return Self.scales.first(where: fits) ?? Self.scales.last!
    }
}

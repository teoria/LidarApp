import Foundation
import simd

/// Resultado do RoomPlan em formato próprio, que também abre no Mac.
public struct SurfaceScan: Codable, Sendable {
    public struct Surface: Codable, Sendable {
        public enum Kind: String, Codable, Sendable { case wall, door, window, opening }
        public var id: UUID
        public var kind: Kind
        public var parentID: UUID?
        /// Centro no mundo do ARKit (Y para cima).
        public var center: SIMD3<Float>
        /// Eixo horizontal da superfície no mundo.
        public var xAxis: SIMD3<Float>
        public var width: Float
        public var height: Float
        public var isCurved: Bool

        public init(id: UUID, kind: Kind, parentID: UUID?, center: SIMD3<Float>, xAxis: SIMD3<Float>,
                    width: Float, height: Float, isCurved: Bool) {
            self.id = id
            self.kind = kind
            self.parentID = parentID
            self.center = center
            self.xAxis = xAxis
            self.width = width
            self.height = height
            self.isCurved = isCurved
        }
    }
    public var surfaces: [Surface]
    public init(surfaces: [Surface]) { self.surfaces = surfaces }
}

/// Mundo do ARKit visto de cima: x para a direita e -z para cima. Assim a planta não sai espelhada.
func plan(_ p: SIMD3<Float>) -> SIMD2<Double> { SIMD2(Double(p.x), -Double(p.z)) }

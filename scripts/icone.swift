// Desenha o ícone do app: a planta de um cômodo em L sendo varrida pelo LiDAR, que sai da porta.
// Uso: xcrun swift scripts/icone.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let side = 1024.0
let out = URL(fileURLWithPath: CommandLine.arguments[1])
func rgb(_ hex: Int, _ a: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: a)
}
/// Cantos do cômodo por dentro, em sentido horário a partir de cima à esquerda, com y para baixo. A porta fica na parede de baixo.
let room = [(200.0, 200.0), (580, 200), (580, 440), (824, 440), (824, 824), (200, 824)].map { CGPoint(x: $0.0, y: $0.1) }
let hinge = CGPoint(x: 330, y: 824), leaf = 200.0
let eye = CGPoint(x: hinge.x + leaf / 2, y: 824)

/// Dentro do cômodo e afastado das paredes.
func isFree(_ p: CGPoint) -> Bool {
    let path = CGMutablePath()
    path.addLines(between: room); path.closeSubpath()
    return path.contains(p) && !path.copy(strokingWithWidth: 2 * 72, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p)
}

func draw(_ name: String, background: [CGColor]?, wall: CGColor, dot: (Double) -> CGColor) throws {
    let info = background == nil ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let c = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info.rawValue)!
    c.translateBy(x: 0, y: side); c.scaleBy(x: 1, y: -1)
    if let background {
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: background as CFArray, locations: nil)!, start: .zero, end: CGPoint(x: side * 0.55, y: side), options: [.drawsAfterEndLocation])
    }
    // Frentes de onda do sensor, até perto das paredes: mais fortes e grossas perto dele.
    let glow = CGPoint(x: eye.x, y: eye.y - 70)
    for ring in 0...4 {
        let r = 118.0 * Double(ring), size = ring == 0 ? 36 : 19 - Double(ring) * 1.5
        let shape = CGMutablePath()
        for i in 0...(ring == 0 ? 0 : 700) {
            let a = .pi * (0.12 - 1.24 * Double(i) / 700), p = CGPoint(x: glow.x + cos(a) * r, y: glow.y + sin(a) * r)
            if ring == 0 || isFree(p) { shape.addEllipse(in: CGRect(x: p.x - size, y: p.y - size, width: 2 * size, height: 2 * size)) }
        }
        c.addPath(shape); c.setFillColor(dot(Double(ring) / 5)); c.fillPath()
    }
    c.setStrokeColor(wall); c.setLineJoin(.round); c.setLineCap(.round); c.setLineWidth(60)
    c.move(to: CGPoint(x: hinge.x + leaf, y: 824))
    for p in [room[4], room[3], room[2], room[1], room[0], room[5]] { c.addLine(to: p) }
    c.addLine(to: hinge)
    c.strokePath()
    try NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: out.appending(path: name))
}
try draw("claro.png", background: [rgb(0x12808C), rgb(0x05323D)], wall: rgb(0xFFFFFF)) { rgb(0x7DF2D3, 1 - 0.6 * $0) }
try draw("escuro.png", background: nil, wall: rgb(0xE8F6F6)) { rgb(0x4FD9BC, 1 - 0.6 * $0) }
try draw("tinta.png", background: [rgb(0), rgb(0)], wall: rgb(0xFFFFFF)) { rgb(0xBBBBBB, 1 - 0.6 * $0) }

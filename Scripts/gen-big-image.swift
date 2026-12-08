import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 生成 8000×6000 测试大图（渐变 + 圆形阵列）
let width = 8000
let height = 6000
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: width, height: height, bitsPerComponent: 8,
    bytesPerRow: width * 4, space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!
context.setFillColor(red: 0.07, green: 0.07, blue: 0.11, alpha: 1)
context.fill(CGRect(x: 0, y: 0, width: width, height: height))
for i in 0..<48 {
    let iFloat = CGFloat(i)
    let t: CGFloat = iFloat / 48
    let r = 0.18 + t * 0.6
    let g = 0.28 + t * 0.3
    let b = 0.55 + t * 0.25
    context.setFillColor(red: r, green: g, blue: b, alpha: 0.55)
    let size = CGFloat(1500) - t * 700
    let x = iFloat * 168 - 250
    let y = iFloat * 122 - 160
    context.fillEllipse(in: CGRect(x: x, y: y, width: size, height: size))
}
context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.8)
context.setLineWidth(6)
for x in stride(from: 400, to: width, by: 800) {
    context.move(to: CGPoint(x: CGFloat(x), y: 0))
    context.addLine(to: CGPoint(x: CGFloat(x), y: CGFloat(height)))
    context.strokePath()
}
let image = context.makeImage()!
let output = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "big.png") as CFURL
let destination = CGImageDestinationCreateWithURL(output, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, image, nil)
CGImageDestinationFinalize(destination)
print("generated: \(output)")

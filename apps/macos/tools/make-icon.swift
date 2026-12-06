import AppKit
import Foundation

// One font-independent vector source supplies the app icon and its SVG preview.
// The ❧ emblem has a custom continuous, looping S-shaped stem.
// Provenance and the source font licence accompany the asset.
struct MarkCommand: Decodable {
    let operation: String
    let points: [[Double]]
}
struct Fleuron: Decodable {
    let formatVersion: Int
    let foreground: [Double]
    let background: [Double]
    let paths: [[MarkCommand]]
    let strokeWidths: [Double]?
}
let source = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("resources/Branding/fleuron.json")
let mark = try JSONDecoder().decode(Fleuron.self, from: Data(contentsOf: source))
guard mark.formatVersion == 2,
      [mark.foreground, mark.background].allSatisfy({ color in
          color.count == 3 && color.allSatisfy { $0.isFinite && (0...255).contains($0) }
      }), !mark.paths.isEmpty, mark.paths.allSatisfy({ !$0.isEmpty }) else {
    fatalError("Source du fleuron invalide")
}
let strokeWidths = mark.strokeWidths ?? Array(repeating: 0, count: mark.paths.count)
guard strokeWidths.count == mark.paths.count,
      strokeWidths.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
    fatalError("Épaisseurs du fleuron invalides")
}
for command in mark.paths.joined() {
    let expected: Int
    switch command.operation {
    case "moveTo": expected = 1
    case "curveTo": expected = 3
    case "closePath": expected = 0
    default: fatalError("Commande du fleuron inconnue")
    }
    guard command.points.count == expected, command.points.allSatisfy({ point in
        point.count == 2 && point.allSatisfy { $0.isFinite && (0...1).contains($0) }
    }) else { fatalError("Coordonnées du fleuron invalides") }
}
func color(_ rgb: [Double]) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb[0] / 255), green: CGFloat(rgb[1] / 255),
            blue: CGFloat(rgb[2] / 255), alpha: 1)
}
let destination = CommandLine.arguments.dropFirst().first ?? ".cache/Sillage.iconset"
try FileManager.default.createDirectory(atPath: destination, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        // An explicit bitmap keeps these dimensions correct on Retina screens.
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Icon bitmap allocation failed") }
        bitmap.bitmapData?.initialize(repeating: 0, count: bitmap.bytesPerRow * pixels)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let dimension = CGFloat(pixels)
        color(mark.background).setFill()
        let frame = NSRect(x: dimension * 0.04, y: dimension * 0.04,
                           width: dimension * 0.92, height: dimension * 0.92)
        NSBezierPath(roundedRect: frame, xRadius: dimension * 0.21, yRadius: dimension * 0.21).fill()
        func point(_ values: [Double]) -> NSPoint {
            NSPoint(x: dimension * CGFloat(values[0]), y: dimension * CGFloat(values[1]))
        }
        color(mark.foreground).setFill()
        color(mark.foreground).setStroke()
        for (index, commands) in mark.paths.enumerated() {
            let path = NSBezierPath()
            for command in commands {
                switch command.operation {
                case "moveTo": path.move(to: point(command.points[0]))
                case "curveTo": path.curve(to: point(command.points[2]),
                                           controlPoint1: point(command.points[0]), controlPoint2: point(command.points[1]))
                case "closePath": path.close()
                default: fatalError("Commande du fleuron inconnue")
                }
            }
            if strokeWidths[index] > 0 {
                path.lineWidth = dimension * CGFloat(strokeWidths[index])
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            } else {
                path.fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("Icon rendering failed") }
        let suffix = scale == 2 ? "@2x" : ""
        try png.write(to: URL(fileURLWithPath: "\(destination)/icon_\(size)x\(size)\(suffix).png"))
    }
}

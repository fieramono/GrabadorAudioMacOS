// Genera Icono.iconset. Uso: swift icono.swift <carpeta>
import AppKit
let dir = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] { for esc in [1, 2] {
    let n = base * esc, s = CGFloat(n)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    NSColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1).setFill()
    NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18).fill()
    let alturas: [CGFloat] = [0.14, 0.30, 0.46, 0.24, 0.38, 0.18]
    for (i, h) in alturas.enumerated() {
        (i == 2 ? NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 1) : .white).setFill()
        let w = s * 0.052, x = s * 0.5 + (CGFloat(i) - 2.5) * s * 0.095 - w / 2
        NSBezierPath(roundedRect: NSRect(x: x, y: s * (0.5 - h / 2), width: w, height: s * h), xRadius: w / 2, yRadius: w / 2).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!
        .write(to: URL(fileURLWithPath: "\(dir)/icon_\(base)x\(base)\(esc == 2 ? "@2x" : "").png"))
} }

// Turns a square picture into Resources/AppIcon.icns.
//   swift Scripts/make-icon.swift logo.jpeg
//
// macOS app icons are a rounded square that fills 824 of the 1024 pixels, with a soft
// shadow underneath. The picture is cropped to that shape.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2, let source = NSImage(contentsOfFile: arguments[1]) else {
    print("usage: swift Scripts/make-icon.swift <square image>")
    exit(2)
}

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high

    let scale = CGFloat(pixels) / 1024
    let body = NSRect(x: 100 * scale, y: 100 * scale, width: 824 * scale, height: 824 * scale)
    let shape = NSBezierPath(roundedRect: body, xRadius: 185.4 * scale, yRadius: 185.4 * scale)

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
    shadow.shadowBlurRadius = 20 * scale
    shadow.shadowOffset = NSSize(width: 0, height: -10 * scale)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    shape.addClip()
    source.draw(in: body, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
try? FileManager.default.removeItem(at: iconset)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try render(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try render(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}

// pngquant, when installed, shrinks each size to a fraction with no difference to see.
// iconutil would encode the pictures again, so the file is put together here instead:
// a header, then each size as a four-letter type, its length and its PNG.
let pngquant = ["/opt/homebrew/bin/pngquant", "/usr/local/bin/pngquant"].first { FileManager.default.isExecutableFile(atPath: $0) }
if let pngquant {
    for file in try FileManager.default.contentsOfDirectory(atPath: iconset.path) where file.hasSuffix(".png") {
        let path = iconset.appendingPathComponent(file).path
        let quant = Process()
        quant.executableURL = URL(fileURLWithPath: pngquant)
        quant.arguments = ["--quality", "85-98", "--speed", "1", "--strip", "--force", "--output", path, path]
        try quant.run()
        quant.waitUntilExit()
    }
} else {
    print("pngquant not found: the icon is written uncompressed (brew install pngquant)")
}
let types = [("icp4", "16x16"), ("ic11", "16x16@2x"), ("icp5", "32x32"), ("ic12", "32x32@2x"),
             ("ic07", "128x128"), ("ic13", "128x128@2x"), ("ic08", "256x256"), ("ic14", "256x256@2x"),
             ("ic09", "512x512"), ("ic10", "512x512@2x")]
func bigEndian(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
var body = Data()
for (type, size) in types {
    let png = try Data(contentsOf: iconset.appendingPathComponent("icon_\(size).png"))
    body += Data(type.utf8) + bigEndian(8 + png.count) + png
}
let icns = Data("icns".utf8) + bigEndian(8 + body.count) + body
try icns.write(to: root.appendingPathComponent("Resources/AppIcon.icns"))
print("Wrote Resources/AppIcon.icns (\(icns.count / 1024) KB)")

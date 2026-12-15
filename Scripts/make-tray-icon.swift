// Turns a black-on-white picture into the menu bar icon: Resources/TrayIcon.png and TrayIcon@2x.png.
//   swift Scripts/make-tray-icon.swift tray.png
//
// Menu bar icons are "template" images: only their transparency is used, and macOS
// colours them to suit a light or dark menu bar. Dark pixels of the picture become
// opaque, white becomes transparent, and the drawing is trimmed and centred.
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 2,
      let image = NSImage(contentsOfFile: arguments[1]),
      let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    print("usage: swift Scripts/make-tray-icon.swift <black on white image>")
    exit(2)
}

// Read the picture as 8-bit grey; a transparent background counts as white.
let width = cgImage.width, height = cgImage.height
var grey = [UInt8](repeating: 255, count: width * height)
let greyContext = CGContext(
    data: &grey, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
)!
greyContext.setFillColor(gray: 1, alpha: 1)
greyContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
greyContext.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

// Darkness becomes opacity. Find the box around everything that is not background.
var mask = [UInt8](repeating: 0, count: width * height)
var minX = width, maxX = -1, minY = height, maxY = -1
for y in 0..<height {
    for x in 0..<width {
        let alpha = 255 - grey[y * width + x]
        mask[y * width + x] = alpha
        if alpha > 40 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
guard maxX >= minX, maxY >= minY else {
    print("The picture is blank: expected a dark drawing on a white background.")
    exit(1)
}
let maskImage = CGImage(
    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
    provider: CGDataProvider(data: Data(mask) as CFData)!, decode: nil, shouldInterpolate: true,
    intent: .defaultIntent
)!.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))!

func render(pixels: Int) -> Data {
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    // Leave one point of padding; keep the drawing's proportions.
    let available = CGFloat(pixels) * 16 / 18
    let scale = min(available / CGFloat(maskImage.width), available / CGFloat(maskImage.height))
    let size = CGSize(width: CGFloat(maskImage.width) * scale, height: CGFloat(maskImage.height) * scale)
    let rect = CGRect(x: (CGFloat(pixels) - size.width) / 2, y: (CGFloat(pixels) - size.height) / 2,
                      width: size.width, height: size.height)
    // Use the grey values as a stencil and paint black through it.
    context.clip(to: rect, mask: maskImage)
    context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    context.fill(rect)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

let resources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources")
try render(pixels: 18).write(to: resources.appendingPathComponent("TrayIcon.png"))
try render(pixels: 36).write(to: resources.appendingPathComponent("TrayIcon@2x.png"))
print("Wrote Resources/TrayIcon.png and Resources/TrayIcon@2x.png")

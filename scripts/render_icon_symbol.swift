import AppKit

let arguments = CommandLine.arguments
let outPath = arguments.count > 1 ? arguments[1] : "icon-symbol.png"
let symbolName = arguments.count > 2 ? arguments[2] : "wand.and.stars"
let canvas = 1024

guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else {
    FileHandle.standardError.write(Data("symbol not found: \(symbolName)\n".utf8))
    exit(1)
}
let config = NSImage.SymbolConfiguration(pointSize: 640, weight: .medium)
let configured = symbol.withSymbolConfiguration(config) ?? symbol
configured.isTemplate = true
let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: canvas,
    pixelsHigh: canvas,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
rep.size = NSSize(width: canvas, height: canvas)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
let drawSize = 600.0
let scale = drawSize / max(configured.size.width, configured.size.height)
let width = configured.size.width * scale
let height = configured.size.height * scale
let rect = NSRect(x: (Double(canvas) - width) / 2, y: (Double(canvas) - height) / 2, width: width, height: height)
NSColor.white.set()
configured.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()
guard let png = rep.representation(using: .png, properties: [:]) else { exit(2) }
try png.write(to: URL(fileURLWithPath: outPath))
print("wrote \(outPath)")

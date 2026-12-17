import Foundation
import CoreGraphics

/// An integral rectangle in image pixel space with a top-left origin.
public struct PixelRect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var midX: Int { x + width / 2 }
    public var midY: Int { y + height / 2 }
    public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    public func clamped(width: Int, height: Int) -> PixelRect? {
        let x0 = max(0, x)
        let y0 = max(0, y)
        let x1 = min(width, maxX)
        let y1 = min(height, maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

/// A full-resolution binary repair mask. 0 = keep, 255 = replace.
/// Row 0 is the top row, width/height match the document image.
public struct AlphaMask: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public var pixels: [UInt8]

    public init(width: Int, height: Int) {
        precondition(width > 0 && height > 0)
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: 0, count: width * height)
    }

    public var isEmpty: Bool {
        !pixels.contains { $0 != 0 }
    }

    public var selectedPixelCount: Int {
        var count = 0
        for p in pixels where p != 0 { count += 1 }
        return count
    }

    public mutating func clear() {
        pixels = [UInt8](repeating: 0, count: width * height)
    }

    public func contains(x: Int, y: Int) -> Bool {
        guard x >= 0, y >= 0, x < width, y < height else { return false }
        return pixels[y * width + x] != 0
    }

    /// Sets every pixel in `rect` (clipped to mask bounds) to selected.
    public mutating func paint(rect: PixelRect) {
        guard let r = rect.clamped(width: width, height: height) else { return }
        pixels.withUnsafeMutableBufferPointer { buf in
            for y in r.y..<r.maxY {
                let row = y * width
                for x in r.x..<r.maxX {
                    buf[row + x] = 255
                }
            }
        }
    }

    /// Paints a round brush stroke (diameter in image pixels) between two points.
    public mutating func drawLine(from: CGPoint, to: CGPoint, diameter: CGFloat) {
        let radius = max(0.5, diameter / 2)
        let minX = max(0, Int(floor(min(from.x, to.x) - radius - 1)))
        let maxX = min(width - 1, Int(ceil(max(from.x, to.x) + radius + 1)))
        let minY = max(0, Int(floor(min(from.y, to.y) - radius - 1)))
        let maxY = min(height - 1, Int(ceil(max(from.y, to.y) + radius + 1)))
        guard maxX >= minX, maxY >= minY else { return }

        let ax = Double(from.x), ay = Double(from.y)
        let bx = Double(to.x), by = Double(to.y)
        let dx = bx - ax, dy = by - ay
        let lengthSquared = dx * dx + dy * dy
        let r2 = Double(radius * radius)

        pixels.withUnsafeMutableBufferPointer { buf in
            for y in minY...maxY {
                let py = Double(y) + 0.5
                let row = y * width
                for x in minX...maxX {
                    let px = Double(x) + 0.5
                    var t = 0.0
                    if lengthSquared > 0 {
                        t = ((px - ax) * dx + (py - ay) * dy) / lengthSquared
                        t = min(1.0, max(0.0, t))
                    }
                    let cx = ax + t * dx
                    let cy = ay + t * dy
                    let ddx = px - cx, ddy = py - cy
                    if ddx * ddx + ddy * ddy <= r2 {
                        buf[row + x] = 255
                    }
                }
            }
        }
    }

    /// Tight bounding box of selected pixels, or nil when empty.
    public func boundingBox() -> PixelRect? {
        var minX = width
        var minY = height
        var maxX = -1
        var maxY = -1
        pixels.withUnsafeBufferPointer { buf in
            for y in 0..<height {
                let row = y * width
                for x in 0..<width where buf[row + x] != 0 {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        return PixelRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Nearest-neighbour resample to a square and optionally dilate the result.
    public func resized(toSide side: Int, dilate: Int = 0) -> AlphaMask {
        var out = AlphaMask(width: side, height: side)
        guard width > 0, height > 0 else { return out }
        for dy in 0..<side {
            let sy = min(height - 1, Int((Double(dy) + 0.5) * Double(height) / Double(side)))
            for dx in 0..<side {
                let sx = min(width - 1, Int((Double(dx) + 0.5) * Double(width) / Double(side)))
                if pixels[sy * width + sx] != 0 {
                    out.pixels[dy * side + dx] = 255
                }
            }
        }
        if dilate > 0 {
            out.dilate(radius: dilate)
        }
        return out
    }

    public mutating func dilate(radius: Int) {
        guard radius > 0 else { return }
        let source = pixels
        var result = pixels
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where source[row + x] != 0 {
                let y0 = max(0, y - radius)
                let y1 = min(height - 1, y + radius)
                let x0 = max(0, x - radius)
                let x1 = min(width - 1, x + radius)
                for yy in y0...y1 {
                    let r = yy * width
                    for xx in x0...x1 {
                        result[r + xx] = 255
                    }
                }
            }
        }
        pixels = result
    }

    /// 8-bit grayscale image with 0/255 pixels, suitable as a Core ML mask input.
    public func makeCGImage() -> CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Reads a mask file. Non-black content is treated as selected.
    public init?(cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        var gray = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = gray.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.width = w
        self.height = h
        self.pixels = gray.map { $0 > 127 ? 255 : 0 }
    }
}

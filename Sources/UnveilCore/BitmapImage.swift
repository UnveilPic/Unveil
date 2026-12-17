import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum UnveilError: LocalizedError, Equatable, Sendable {
    case cannotDecodeImage(String)
    case invalidImage
    case cannotCreateContext
    case noSelection
    case maskSizeMismatch
    case exportFailed(String)
    case modelMissing(String)
    case modelLoadFailed(String)
    case modelInputMismatch(String)
    case inferenceFailed(String)
    case cloudNotConfigured
    case cloudFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .cannotDecodeImage(let detail):
            return "无法读取这张图片：\(detail)"
        case .invalidImage:
            return "图片数据无效。"
        case .cannotCreateContext:
            return "无法创建图像处理上下文。"
        case .noSelection:
            return "请先在图片上圈出需要修复的区域。"
        case .maskSizeMismatch:
            return "选区与图片尺寸不一致。"
        case .exportFailed(let detail):
            return "导出失败：\(detail)"
        case .modelMissing(let detail):
            return "本地修复模型缺失：\(detail)"
        case .modelLoadFailed(let detail):
            return "本地修复模型加载失败：\(detail)"
        case .modelInputMismatch(let detail):
            return "修复模型输入不匹配：\(detail)"
        case .inferenceFailed(let detail):
            return "本次修复失败：\(detail)"
        case .cloudNotConfigured:
            return "尚未配置云端修复服务。请先在设置中填写 API Key 并选择模型。"
        case .cloudFailed(let detail):
            return "云端修复失败：\(detail)"
        case .cancelled:
            return "已取消。"
        }
    }
}

/// An immutable-by-convention, upright, premultiplied RGBA8 bitmap.
/// Row 0 is the top row; pixels are stored in R, G, B, A byte order.
/// All editing in Unveil works on this canonical buffer, which keeps
/// pixels outside the repair mask bit-for-bit identical across repairs.
public struct BitmapImage: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let colorSpace: CGColorSpace
    public var pixels: [UInt8]

    public var bytesPerPixel: Int { 4 }
    public var byteCount: Int { pixels.count }

    public static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    public static let bitmapInfoRaw: UInt32 =
        CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    public static let bitmapInfo = CGBitmapInfo(rawValue: bitmapInfoRaw)

    public init(width: Int, height: Int, colorSpace: CGColorSpace, pixels: [UInt8]) {
        precondition(width > 0 && height > 0)
        precondition(pixels.count == width * height * 4, "pixel buffer size mismatch")
        self.width = width
        self.height = height
        self.bytesPerRow = width * 4
        self.colorSpace = colorSpace
        self.pixels = pixels
    }

    public init(cgImage: CGImage, colorSpace preferred: CGColorSpace? = nil) throws {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { throw UnveilError.invalidImage }

        let space: CGColorSpace
        if let preferred {
            space = preferred
        } else if let sourceSpace = cgImage.colorSpace, sourceSpace.model == .rgb {
            space = sourceSpace
        } else {
            space = BitmapImage.sRGB
        }

        var data = [UInt8](repeating: 0, count: w * h * 4)
        let bytesPerRow = w * 4
        let drawn: Bool = data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: space,
                bitmapInfo: BitmapImage.bitmapInfoRaw
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw UnveilError.cannotCreateContext }
        self.init(width: w, height: h, colorSpace: space, pixels: data)
    }

    /// Creates a CGImage that shares the pixel buffer through a data provider copy.
    public func makeCGImage() -> CGImage? {
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: BitmapImage.bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// A copy with each fully-opaque value converted to straight (non-premultiplied) RGB.
    public func unpremultiplied(maxPixel: Int? = nil) -> BitmapImage {
        var out = pixels
        let limit = maxPixel ?? width * height
        let count = min(limit, width * height)
        for i in 0..<count {
            let o = i * 4
            let a = Int(out[o + 3])
            if a == 0 || a == 255 { continue }
            out[o] = UInt8(min(255, (Int(out[o]) * 255 + a / 2) / a))
            out[o + 1] = UInt8(min(255, (Int(out[o + 1]) * 255 + a / 2) / a))
            out[o + 2] = UInt8(min(255, (Int(out[o + 2]) * 255 + a / 2) / a))
        }
        return BitmapImage(width: width, height: height, colorSpace: colorSpace, pixels: out)
    }

    /// Returns a copy where every pixel is opaque with straight RGB values.
    public func opaqueUnpremultiplied() -> BitmapImage {
        var out = pixels
        for i in 0..<(width * height) {
            let o = i * 4
            let a = Int(out[o + 3])
            if a == 0 {
                out[o] = 0; out[o + 1] = 0; out[o + 2] = 0
            } else if a != 255 {
                out[o] = UInt8(min(255, (Int(out[o]) * 255 + a / 2) / a))
                out[o + 1] = UInt8(min(255, (Int(out[o + 1]) * 255 + a / 2) / a))
                out[o + 2] = UInt8(min(255, (Int(out[o + 2]) * 255 + a / 2) / a))
            }
            out[o + 3] = 255
        }
        return BitmapImage(width: width, height: height, colorSpace: colorSpace, pixels: out)
    }
}

public enum ImageFormat: String, CaseIterable, Sendable {
    case png
    case jpeg

    public var fileExtension: String { self == .png ? "png" : "jpg" }
    public var utType: UTType { self == .png ? .png : .jpeg }
    public var displayName: String { self == .png ? "PNG（无损）" : "JPEG" }
}

public enum ImageLoader {
    /// Reads the pixel dimensions of an image file without fully decoding it.
    public static func dimensions(at url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return nil }
        return (width, height)
    }

    public static func load(url: URL) throws -> BitmapImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw UnveilError.cannotDecodeImage("无法打开文件 \(url.lastPathComponent)")
        }
        return try load(source: source)
    }

    public static func load(data: Data) throws -> BitmapImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw UnveilError.cannotDecodeImage("无法解析图片数据")
        }
        return try load(source: source)
    }

    private static func load(source: CGImageSource) throws -> BitmapImage {
        guard CGImageSourceGetCount(source) > 0 else {
            throw UnveilError.cannotDecodeImage("文件中没有图片")
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw UnveilError.cannotDecodeImage("无法读取图片属性")
        }
        let pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let maxDimension = max(pixelWidth, pixelHeight)
        guard maxDimension > 0 else { throw UnveilError.invalidImage }

        // Full-size thumbnail decode applies EXIF orientation for us.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw UnveilError.cannotDecodeImage("不支持的图片格式或文件已损坏")
        }
        return try BitmapImage(cgImage: cgImage)
    }
}

public enum ImageWriter {
    public static func write(
        _ image: BitmapImage,
        to url: URL,
        format: ImageFormat,
        jpegQuality: Double = 0.92
    ) throws {
        let data = try encode(image, format: format, jpegQuality: jpegQuality)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw UnveilError.exportFailed(error.localizedDescription)
        }
    }

    public static func encode(
        _ image: BitmapImage,
        format: ImageFormat,
        jpegQuality: Double = 0.92
    ) throws -> Data {
        guard let cgImage = image.makeCGImage() else {
            throw UnveilError.exportFailed("无法生成输出图像")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            format.utType.identifier as CFString,
            1,
            nil
        ) else {
            throw UnveilError.exportFailed("无法创建输出文件")
        }
        var properties: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = jpegQuality
        }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw UnveilError.exportFailed("写入 \(format.displayName) 失败")
        }
        return data as Data
    }
}

public extension ImageWriter {
    /// Encodes a 0/255 binary mask as an 8-bit grayscale PNG (white = repair area).
    static func encodeMaskPNG(_ mask: AlphaMask) throws -> Data {
        guard let cgImage = mask.makeCGImage() else {
            throw UnveilError.exportFailed("无法生成蒙版图像")
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw UnveilError.exportFailed("无法创建蒙版 PNG")
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw UnveilError.exportFailed("写入蒙版 PNG 失败")
        }
        return data as Data
    }
}

import Foundation
import CoreGraphics

/// An inpainting backend. Engines receive a square crop in sRGB (premultiplied RGBA,
/// mask dims equal image dims) and return an image of the same dimensions in sRGB.
public protocol InpaintingEngine: AnyObject, Sendable {
    var id: String { get }
    var displayName: String { get }
    var requiresNetwork: Bool { get }
    func isAvailable() async -> Bool
    func inpaint(
        image: BitmapImage,
        mask: AlphaMask,
        progress: (@Sendable (Double?) -> Void)?
    ) async throws -> BitmapImage
}

/// Shared crop / composite logic around an inpainting engine.
public enum RepairPipeline {
    /// The largest pixel side of the crop we hand to an engine. Engines may
    /// further downsample; this only bounds memory use for very large masks.
    public static let maxPatchSide = 4096

    public static func makePatch(
        image: BitmapImage,
        mask: AlphaMask
    ) throws -> (image: BitmapImage, mask: AlphaMask, originX: Int, originY: Int, side: Int) {
        guard mask.width == image.width, mask.height == image.height else {
            throw UnveilError.maskSizeMismatch
        }
        guard let bbox = mask.boundingBox() else {
            throw UnveilError.noSelection
        }

        let bboxSide = max(bbox.width, bbox.height)
        let margin = max(64, Int((Double(bboxSide) * 0.25).rounded(.up)))
        var side = bboxSide + margin * 2
        side = min(side, max(bboxSide, maxPatchSide))
        // Round up to an even number so half-pixel centers stay stable.
        if side % 2 != 0 { side += 1 }

        let originX = bbox.x + bbox.width / 2 - side / 2
        let originY = bbox.y + bbox.height / 2 - side / 2

        let frame = PixelRect(x: originX, y: originY, width: side, height: side)
        guard let intersect = frame.clamped(width: image.width, height: image.height),
              let baseCG = image.makeCGImage(),
              let cropCG = baseCG.cropping(to: intersect.cgRect)
        else {
            throw UnveilError.invalidImage
        }

        let offsetX = intersect.x - originX
        let offsetY = intersect.y - originY
        var patchPixels = [UInt8](repeating: 0, count: side * side * 4)

        let drawn: Bool = patchPixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: side * 4,
                space: BitmapImage.sRGB,
                bitmapInfo: BitmapImage.bitmapInfoRaw
            ) else { return false }
            ctx.interpolationQuality = .none
            // CGBitmapContext user space is y-up while our buffers are y-down.
            ctx.draw(
                cropCG,
                in: CGRect(
                    x: offsetX,
                    y: side - offsetY - intersect.height,
                    width: intersect.width,
                    height: intersect.height
                )
            )
            return true
        }
        guard drawn else { throw UnveilError.cannotCreateContext }

        // Extend edges into the padded area (the crop can exceed the image).
        let validMinX = offsetX
        let validMaxX = offsetX + intersect.width
        let validMinY = offsetY
        let validMaxY = offsetY + intersect.height
        let rowBytes = side * 4
        patchPixels.withUnsafeMutableBufferPointer { buf in
            for y in 0..<side {
                let sy = min(max(y, validMinY), validMaxY - 1)
                let srcRow = sy * rowBytes
                let dstRow = y * rowBytes
                for x in 0..<side {
                    if x >= validMinX && x < validMaxX && y >= validMinY && y < validMaxY { continue }
                    let sx = min(max(x, validMinX), validMaxX - 1)
                    let s = srcRow + sx * 4
                    let d = dstRow + x * 4
                    buf[d] = buf[s]
                    buf[d + 1] = buf[s + 1]
                    buf[d + 2] = buf[s + 2]
                    buf[d + 3] = buf[s + 3]
                }
            }
        }

        let patchImage = BitmapImage(width: side, height: side, colorSpace: BitmapImage.sRGB, pixels: patchPixels)

        var patchMask = AlphaMask(width: side, height: side)
        patchMask.pixels.withUnsafeMutableBufferPointer { dst in
            mask.pixels.withUnsafeBufferPointer { src in
                for y in 0..<side {
                    let iy = y + originY
                    guard iy >= 0, iy < mask.height else { continue }
                    let dstRow = y * side
                    let srcRow = iy * mask.width
                    let xStart = max(0, -originX)
                    let xEnd = min(side, mask.width - originX)
                    guard xEnd > xStart else { continue }
                    for x in xStart..<xEnd {
                        if src[srcRow + x + originX] != 0 {
                            dst[dstRow + x] = 255
                        }
                    }
                }
            }
        }

        return (patchImage, patchMask, originX, originY, side)
    }

    /// Runs the engine on a crop around the mask and composites only masked pixels
    /// back into a copy of the base image. All non-masked pixels are preserved exactly.
    public static func repair(
        image: BitmapImage,
        mask: AlphaMask,
        engine: InpaintingEngine,
        progress: (@Sendable (Double?) -> Void)? = nil
    ) async throws -> BitmapImage {
        guard mask.width == image.width, mask.height == image.height else {
            throw UnveilError.maskSizeMismatch
        }
        guard mask.boundingBox() != nil else { throw UnveilError.noSelection }
        try Task.checkCancellation()

        let patch = try makePatch(image: image, mask: mask)
        progress?(0.05)
        let engineOutput = try await engine.inpaint(image: patch.image, mask: patch.mask, progress: progress)
        try Task.checkCancellation()
        guard engineOutput.width == patch.side, engineOutput.height == patch.side else {
            throw UnveilError.inferenceFailed("引擎返回的尺寸与输入不一致")
        }

        let sRGBOutput: BitmapImage
        if engineOutput.colorSpace == BitmapImage.sRGB {
            sRGBOutput = engineOutput
        } else {
            sRGBOutput = try convert(engineOutput, to: BitmapImage.sRGB)
        }

        let colorOutput: BitmapImage
        if image.colorSpace == BitmapImage.sRGB {
            colorOutput = sRGBOutput
        } else {
            colorOutput = try convert(sRGBOutput, to: image.colorSpace)
        }

        // Composite straight RGB values from the engine into the mask interior.
        var outPixels = image.pixels
        let srcPixels = colorOutput.pixels
        let side = patch.side
        let originX = patch.originX
        let originY = patch.originY
        let outW = image.width

        outPixels.withUnsafeMutableBufferPointer { dst in
            srcPixels.withUnsafeBufferPointer { src in
                mask.pixels.withUnsafeBufferPointer { m in
                    for y in 0..<image.height {
                        let row = y * outW
                        let py = y - originY
                        guard py >= 0, py < side else { continue }
                        for x in 0..<outW where m[row + x] != 0 {
                            let px = x - originX
                            guard px >= 0, px < side else { continue }
                            let s = (py * side + px) * 4
                            let d = (row + x) * 4
                            let alpha = Int(dst[d + 3])
                            if alpha == 0 { continue }
                            let srcAlpha = Int(src[s + 3])
                            var r = Int(src[s]), g = Int(src[s + 1]), b = Int(src[s + 2])
                            if srcAlpha != 255 && srcAlpha != 0 {
                                r = min(255, (r * 255 + srcAlpha / 2) / srcAlpha)
                                g = min(255, (g * 255 + srcAlpha / 2) / srcAlpha)
                                b = min(255, (b * 255 + srcAlpha / 2) / srcAlpha)
                            }
                            if alpha == 255 {
                                dst[d] = UInt8(r)
                                dst[d + 1] = UInt8(g)
                                dst[d + 2] = UInt8(b)
                            } else {
                                dst[d] = UInt8((r * alpha + 127) / 255)
                                dst[d + 1] = UInt8((g * alpha + 127) / 255)
                                dst[d + 2] = UInt8((b * alpha + 127) / 255)
                            }
                        }
                    }
                }
            }
        }

        progress?(1.0)
        return BitmapImage(width: image.width, height: image.height, colorSpace: image.colorSpace, pixels: outPixels)
    }

    static func convert(_ image: BitmapImage, to space: CGColorSpace) throws -> BitmapImage {
        if image.colorSpace == space { return image }
        guard let cg = image.makeCGImage() else { throw UnveilError.invalidImage }
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let ok: Bool = data.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: space,
                bitmapInfo: BitmapImage.bitmapInfoRaw
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard ok else { throw UnveilError.cannotCreateContext }
        return BitmapImage(width: image.width, height: image.height, colorSpace: space, pixels: data)
    }
}


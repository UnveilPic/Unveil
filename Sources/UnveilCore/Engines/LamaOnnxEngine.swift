import Foundation
import CoreGraphics
import COrt

enum EngineImageOps {
    /// Resamples a bitmap into an sRGB RGBA8 bitmap of the requested size.
    static func resizedCGImage(
        _ image: BitmapImage,
        width: Int,
        height: Int,
        quality: CGInterpolationQuality = .high
    ) -> CGImage? {
        if image.width == width, image.height == height { return image.makeCGImage() }
        guard let cg = image.makeCGImage() else { return nil }
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: BitmapImage.sRGB,
            bitmapInfo: BitmapImage.bitmapInfoRaw
        ) else { return nil }
        ctx.interpolationQuality = quality
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    static func resize(
        _ image: BitmapImage,
        width: Int,
        height: Int,
        quality: CGInterpolationQuality = .high
    ) throws -> BitmapImage {
        if image.width == width, image.height == height { return image }
        guard let cg = resizedCGImage(image, width: width, height: height, quality: quality) else {
            throw UnveilError.cannotCreateContext
        }
        return try BitmapImage(cgImage: cg, colorSpace: BitmapImage.sRGB)
    }
}

/// Local LaMa inpainting backed by ONNX Runtime and a fixed 512x512 ONNX model
/// (inputs: image [1,3,H,W] RGB 0..1, mask [1,1,H,W] 0/1; output [1,3,H,W] RGB 0..255).
public final class LamaOnnxEngine: InpaintingEngine, @unchecked Sendable {
    public let id = "local-lama"
    public let displayName = "本地修复（LaMa）"
    public let requiresNetwork = false

    private let modelURL: URL
    private let queue = DispatchQueue(label: "com.unveilpic.unveil.lama.onnx", qos: .userInitiated)

    // Accessed only on `queue`.
    private var handle: OpaquePointer?
    private var modelSide = 0

    public init(modelURL: URL) {
        self.modelURL = modelURL
    }

    public func isAvailable() async -> Bool {
        FileManager.default.fileExists(atPath: modelURL.path)
    }

    public func inpaint(
        image: BitmapImage,
        mask: AlphaMask,
        progress: (@Sendable (Double?) -> Void)?
    ) async throws -> BitmapImage {
        guard image.width == mask.width, image.height == mask.height else {
            throw UnveilError.maskSizeMismatch
        }
        try Task.checkCancellation()
        let url = modelURL
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let prepared = try self.prepareIfNeeded()
                    guard prepared else {
                        throw UnveilError.modelMissing(url.path)
                    }
                    let result = try self.run(image: image, mask: mask)
                    progress?(1.0)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Private (serial queue)

    private func prepareIfNeeded() throws -> Bool {
        if handle != nil { return true }
        let fm = FileManager.default
        guard fm.fileExists(atPath: modelURL.path) else { return false }

        var message: UnsafeMutablePointer<CChar>?
        let threads = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
        let created = modelURL.path.withCString { path in
            ort_load_model(path, Int32(threads), &message)
        }
        guard let created else {
            let text = message.map { String(cString: $0) } ?? "未知错误"
            if let message { ort_free_string(message) }
            throw UnveilError.modelLoadFailed(text)
        }
        let side = Int(ort_model_side(created))
        guard side > 0, side % 8 == 0 else {
            ort_session_destroy(created)
            throw UnveilError.modelInputMismatch("模型输入尺寸无效")
        }
        handle = created
        modelSide = side
        return true
    }

    private func run(image: BitmapImage, mask: AlphaMask) throws -> BitmapImage {
        let debug = ProcessInfo.processInfo.environment["UNVEIL_DEBUG"] == "1"
        let runStart = Date()
        guard let handle else {
            throw UnveilError.modelLoadFailed("模型未就绪")
        }
        let n = modelSide
        let patchSide = image.width
        if debug { FileHandle.standardError.write(Data("[engine] model side \(n), patch \(patchSide)\n".utf8)) }

        // Model input: straight RGB, resized to the fixed square input.
        let opaque = image.opaqueUnpremultiplied()
        let resized = try EngineImageOps.resize(opaque, width: n, height: n)
        let scaledMask = mask.resized(toSide: n, dilate: 2)

        let plane = n * n
        var imageFloats = [Float](repeating: 0, count: plane * 3)
        var maskFloats = [Float](repeating: 0, count: plane)
        let pixels = resized.pixels
        for i in 0..<plane {
            let p = i * 4
            if scaledMask.pixels[i] != 0 {
                // Hole pixels are zeroed in the image and flagged in the mask.
                maskFloats[i] = 1.0
            } else {
                imageFloats[i] = Float(pixels[p]) / 255.0
                imageFloats[plane + i] = Float(pixels[p + 1]) / 255.0
                imageFloats[plane * 2 + i] = Float(pixels[p + 2]) / 255.0
            }
        }

        var output = [Float](repeating: 0, count: plane * 3)
        var message: UnsafeMutablePointer<CChar>?
        let status: Int32 = imageFloats.withUnsafeBufferPointer { imageBuf in
            maskFloats.withUnsafeBufferPointer { maskBuf in
                output.withUnsafeMutableBufferPointer { outBuf in
                    ort_run_inpaint(
                        handle,
                        imageBuf.baseAddress,
                        maskBuf.baseAddress,
                        outBuf.baseAddress,
                        &message
                    )
                }
            }
        }
        if status != 0 {
            let text = message.map { String(cString: $0) } ?? "未知错误"
            if let message { ort_free_string(message) }
            throw UnveilError.inferenceFailed(text)
        }

        if debug { FileHandle.standardError.write(Data(String(format: "[engine] ort run %.2f s\n", Date().timeIntervalSince(runStart)).utf8)) }
        var rgba = [UInt8](repeating: 255, count: plane * 4)
        for i in 0..<plane {
            let p = i * 4
            rgba[p] = UInt8(clamping: Int(output[i].rounded()))
            rgba[p + 1] = UInt8(clamping: Int(output[plane + i].rounded()))
            rgba[p + 2] = UInt8(clamping: Int(output[plane * 2 + i].rounded()))
        }
        let modelOutput = BitmapImage(
            width: n,
            height: n,
            colorSpace: BitmapImage.sRGB,
            pixels: rgba
        )
        // Resize back to the crop size that came in.
        return try EngineImageOps.resize(modelOutput, width: patchSide, height: patchSide)
    }

    deinit {
        if let handle {
            ort_session_destroy(handle)
        }
    }
}

public enum ModelLocator {
    /// Finds LaMa.onnx in common development and app locations.
    public static func locateLaMa() -> URL? {
        let env = ProcessInfo.processInfo.environment["UNVEIL_MODEL"]
        if let env, FileManager.default.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        if let bundled = Bundle.main.url(forResource: "LaMa", withExtension: "onnx") {
            return bundled
        }
        if let bundled = Bundle.main.url(forResource: "LaMa", withExtension: "mlpackage") {
            return bundled
        }
        let fm = FileManager.default
        var candidates: [URL] = []
        if let resources = Bundle.main.resourceURL {
            candidates.append(resources.appendingPathComponent("LaMa.onnx"))
            candidates.append(resources.appendingPathComponent("Models/LaMa.onnx"))
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Model/LaMa.onnx"))
        candidates.append(cwd.appendingPathComponent("LaMa.onnx"))
        let executableDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        candidates.append(executableDir.appendingPathComponent("LaMa.onnx"))
        candidates.append(executableDir.appendingPathComponent("../../Model/LaMa.onnx"))
        for candidate in candidates {
            if fm.fileExists(atPath: candidate.path) {
                return candidate.standardizedFileURL
            }
        }
        return nil
    }
}

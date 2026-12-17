import Foundation
import Testing
import CoreGraphics
@testable import UnveilCore

@Suite struct AlphaMaskTests {
    @Test func testEmptyAndBoundingBox() {
        var mask = AlphaMask(width: 100, height: 60)
        #expect(mask.isEmpty)
        #expect(mask.boundingBox() == nil)
        mask.paint(rect: PixelRect(x: 10, y: 20, width: 30, height: 10))
        #expect(!(mask.isEmpty))
        #expect(mask.boundingBox() == PixelRect(x: 10, y: 20, width: 30, height: 10))
        #expect(mask.selectedPixelCount == 300)
        #expect(mask.contains(x: 10, y: 20))
        #expect(mask.contains(x: 39, y: 29))
        #expect(!(mask.contains(x: 40, y: 29)))
    }

    @Test func testPaintClipsToBounds() {
        var mask = AlphaMask(width: 10, height: 10)
        mask.paint(rect: PixelRect(x: -5, y: -5, width: 10, height: 10))
        #expect(mask.selectedPixelCount == 25)
        #expect(mask.boundingBox() == PixelRect(x: 0, y: 0, width: 5, height: 5))
    }

    @Test func testBrushLine() {
        var mask = AlphaMask(width: 80, height: 40)
        mask.drawLine(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 60, y: 20), diameter: 6)
        #expect(mask.contains(x: 10, y: 20))
        #expect(mask.contains(x: 35, y: 20))
        #expect(mask.contains(x: 60, y: 20))
        #expect(mask.contains(x: 35, y: 22))
        #expect(!(mask.contains(x: 35, y: 30)))
        #expect(!(mask.contains(x: 70, y: 20)))
    }

    @Test func testResizeAndDilate() {
        var mask = AlphaMask(width: 100, height: 100)
        mask.paint(rect: PixelRect(x: 40, y: 40, width: 20, height: 20))
        let resized = mask.resized(toSide: 512, dilate: 2)
        #expect(resized.width == 512)
        #expect(resized.height == 512)
        guard let box = resized.boundingBox() else {
            Issue.record("missing bbox")
            return
        }
        #expect(box.width >= 100)
        #expect(box.width <= 140)
    }

    @Test func testMaskBitmapRoundTrip() throws {
        var mask = AlphaMask(width: 32, height: 20)
        mask.paint(rect: PixelRect(x: 5, y: 4, width: 10, height: 8))
        let cg = try #require(mask.makeCGImage())
        let reloaded = try #require(AlphaMask(cgImage: cg))
        #expect(reloaded.width == mask.width)
        #expect(reloaded.height == mask.height)
        #expect(reloaded.pixels == mask.pixels)
    }
}

@Suite struct BitmapImageTests {
    private func solid(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) -> BitmapImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            pixels[i * 4] = r
            pixels[i * 4 + 1] = g
            pixels[i * 4 + 2] = b
            pixels[i * 4 + 3] = a
        }
        return BitmapImage(width: width, height: height, colorSpace: BitmapImage.sRGB, pixels: pixels)
    }

    @Test func testPNGRoundTripKeepsSizeAndPixels() throws {
        let image = solid(width: 37, height: 23, r: 12, g: 200, b: 99)
        let data = try ImageWriter.encode(image, format: .png)
        let loaded = try ImageLoader.load(data: data)
        #expect(loaded.width == 37)
        #expect(loaded.height == 23)
        #expect(loaded.pixels == image.pixels)
    }

    @Test func testJPEGRoundTripKeepsSize() throws {
        let image = solid(width: 40, height: 30, r: 100, g: 120, b: 140)
        let data = try ImageWriter.encode(image, format: .jpeg, jpegQuality: 0.9)
        let loaded = try ImageLoader.load(data: data)
        #expect(loaded.width == 40)
        #expect(loaded.height == 30)
        #expect(data.prefix(2) == Data([0xFF, 0xD8]))
    }

    @Test func testCGImageRoundTripPreservesOpaquePixels() throws {
        let image = solid(width: 16, height: 9, r: 30, g: 60, b: 90)
        let cg = try #require(image.makeCGImage())
        let again = try BitmapImage(cgImage: cg, colorSpace: BitmapImage.sRGB)
        #expect(again.pixels == image.pixels)
    }

    @Test func testWideGamutWorkingSpaceIsPreserved() throws {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        var pixels = [UInt8](repeating: 0, count: 8 * 8 * 4)
        for i in 0..<64 {
            pixels[i * 4] = 200
            pixels[i * 4 + 3] = 255
        }
        let image = BitmapImage(width: 8, height: 8, colorSpace: p3, pixels: pixels)
        let data = try ImageWriter.encode(image, format: .png)
        let loaded = try ImageLoader.load(data: data)
        #expect(loaded.colorSpace.name == p3.name)
        #expect(loaded.pixels == pixels)
    }

    @Test func testDimensionsProbe() throws {
        let image = solid(width: 37, height: 23, r: 10, g: 20, b: 30)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("unveil-test-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try ImageWriter.write(image, to: url, format: .png)
        let dims = try #require(ImageLoader.dimensions(at: url))
        #expect(dims.width == 37)
        #expect(dims.height == 23)
    }

    @Test func testOpaqueUnpremultiply() {
        // alpha 128, premultiplied red 100 -> straight red ~199, alpha forced to 255
        let image = solid(width: 2, height: 2, r: 100, g: 50, b: 25, a: 128)
        let opaque = image.opaqueUnpremultiplied()
        #expect(opaque.pixels[3] == 255)
        #expect(Int(opaque.pixels[0]) == Int((100.0 * 255.0 / 128.0).rounded()))
        #expect(Int(opaque.pixels[1]) == Int((50.0 * 255.0 / 128.0).rounded()))
    }
}

@Suite struct RepairPipelineTests {
    private final class SolidEngine: InpaintingEngine, @unchecked Sendable {
        let id = "test-solid"
        let displayName = "Solid"
        let requiresNetwork = false
        let color: (UInt8, UInt8, UInt8)
        var recordedInput: (width: Int, height: Int, maskCount: Int)?
        var recordedMaskBox: PixelRect?

        init(_ color: (UInt8, UInt8, UInt8)) {
            self.color = color
        }

        func isAvailable() async -> Bool { true }

        func inpaint(image: BitmapImage, mask: AlphaMask, progress: (@Sendable (Double?) -> Void)?) async throws -> BitmapImage {
            recordedInput = (image.width, image.height, mask.selectedPixelCount)
            recordedMaskBox = mask.boundingBox()
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            for i in 0..<(image.width * image.height) {
                pixels[i * 4] = color.0
                pixels[i * 4 + 1] = color.1
                pixels[i * 4 + 2] = color.2
                pixels[i * 4 + 3] = 255
            }
            return BitmapImage(width: image.width, height: image.height, colorSpace: BitmapImage.sRGB, pixels: pixels)
        }
    }

    private func makeImage(width: Int, height: Int) -> BitmapImage {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let p = (y * width + x) * 4
                pixels[p] = UInt8(x % 256)
                pixels[p + 1] = UInt8(y % 256)
                pixels[p + 2] = UInt8((x + y) % 256)
                pixels[p + 3] = 255
            }
        }
        return BitmapImage(width: width, height: height, colorSpace: BitmapImage.sRGB, pixels: pixels)
    }

    @Test func testRepairOnlyChangesMaskPixels() async throws {
        let image = makeImage(width: 120, height: 80)
        var mask = AlphaMask(width: 120, height: 80)
        mask.paint(rect: PixelRect(x: 40, y: 20, width: 20, height: 10))
        let engine = SolidEngine((10, 200, 30))

        let result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
        #expect(result.width == image.width)
        #expect(result.height == image.height)

        for i in 0..<(120 * 80) {
            let p = i * 4
            if mask.pixels[i] != 0 {
                #expect(result.pixels[p] == 10)
                #expect(result.pixels[p + 1] == 200)
                #expect(result.pixels[p + 2] == 30)
                #expect(result.pixels[p + 3] == 255)
            } else {
                #expect(result.pixels[p] == image.pixels[p])
                #expect(result.pixels[p + 1] == image.pixels[p + 1])
                #expect(result.pixels[p + 2] == image.pixels[p + 2])
                #expect(result.pixels[p + 3] == image.pixels[p + 3])
            }
        }
    }

    @Test func testPatchIsSquareAndCoversMaskWithContext() async throws {
        let image = makeImage(width: 200, height: 120)
        var mask = AlphaMask(width: 200, height: 120)
        mask.paint(rect: PixelRect(x: 100, y: 60, width: 20, height: 10))
        let engine = SolidEngine((1, 2, 3))
        _ = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)

        let recorded = try #require(engine.recordedInput)
        #expect(recorded.width == recorded.height)
        // 20px wide mask + 64px margin on both sides => 148, rounded to even.
        #expect(recorded.width == 148)
        let box = try #require(engine.recordedMaskBox)
        // The pipeline hands the engine the undilated mask; engine-specific dilation
        // happens inside the engine (LaMa dilates at model resolution).
        #expect(box.width == 20)
        #expect(box.height == 10)
        #expect(recorded.maskCount == 200)
    }

    @Test func testMaskAtImageEdgePadsPatch() async throws {
        let image = makeImage(width: 60, height: 40)
        var mask = AlphaMask(width: 60, height: 40)
        mask.paint(rect: PixelRect(x: 0, y: 0, width: 6, height: 5))
        let engine = SolidEngine((250, 250, 250))
        let result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
        #expect(result.width == 60)
        #expect(result.height == 40)
        #expect(result.pixels[3] == 255)
        #expect(result.pixels[0] == 250)
    }

    @Test func testEmptyMaskThrows() async {
        let image = makeImage(width: 10, height: 10)
        let mask = AlphaMask(width: 10, height: 10)
        let engine = SolidEngine((0, 0, 0))
        do {
            _ = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
            Issue.record("expected error")
        } catch let error as UnveilError {
            #expect(error == .noSelection)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func testMaskSizeMismatchThrows() async {
        let image = makeImage(width: 10, height: 10)
        let mask = AlphaMask(width: 9, height: 10)
        let engine = SolidEngine((0, 0, 0))
        do {
            _ = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
            Issue.record("expected error")
        } catch let error as UnveilError {
            #expect(error == .maskSizeMismatch)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func testAlphaIsPreservedInsideMask() async throws {
        var pixels = [UInt8](repeating: 0, count: 20 * 20 * 4)
        for i in 0..<(20 * 20) {
            pixels[i * 4] = 64
            pixels[i * 4 + 1] = 32
            pixels[i * 4 + 2] = 16
            pixels[i * 4 + 3] = 128
        }
        let image = BitmapImage(width: 20, height: 20, colorSpace: BitmapImage.sRGB, pixels: pixels)
        var mask = AlphaMask(width: 20, height: 20)
        mask.paint(rect: PixelRect(x: 5, y: 5, width: 4, height: 4))
        let engine = SolidEngine((200, 100, 50))
        let result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
        let p = (8 * 20 + 8) * 4
        #expect(result.pixels[p + 3] == 128)
        // premultiplied: 200 * 128 / 255 = 100.4 -> 100
        #expect(Int(result.pixels[p]) == Int((200.0 * 128.0 / 255.0).rounded()))
        #expect(Int(result.pixels[p + 1]) == Int((100.0 * 128.0 / 255.0).rounded()))
        #expect(Int(result.pixels[p + 2]) == Int((50.0 * 128.0 / 255.0).rounded()))
    }
}

@Suite struct ReplicateParsingTests {
    @Test func testPredictionOutputString() throws {
        let json = #"{"id":"abc","status":"succeeded","output":"https://example.com/out.png","urls":{"get":"https://api.replicate.com/v1/predictions/abc"}}"#
        let prediction = try JSONDecoder().decode(ReplicatePrediction.self, from: Data(json.utf8))
        #expect(prediction.status == "succeeded")
        #expect(prediction.output?.firstURL?.absoluteString == "https://example.com/out.png")
        #expect(prediction.id == "abc")
    }

    @Test func testPredictionOutputArray() throws {
        let json = #"{"status":"succeeded","output":["https://example.com/a.png","https://example.com/b.png"]}"#
        let prediction = try JSONDecoder().decode(ReplicatePrediction.self, from: Data(json.utf8))
        #expect(prediction.output?.firstURL?.absoluteString == "https://example.com/a.png")
    }

    @Test func testPredictionErrorDetail() {
        let data = Data(#"{"detail":"Invalid token"}"#.utf8)
        #expect(ReplicateInpaintingEngine.errorDetail(from: data) == "：Invalid token")
    }
}

#if canImport(COrt)
@Suite struct LocalEngineIntegrationTests {
    /// Integration test: set RUN_MODEL_TESTS=1 to execute (loads LaMa.onnx, takes several seconds).
    @Test func testRealLocalRepair() async throws {
        guard ProcessInfo.processInfo.environment["RUN_MODEL_TESTS"] == "1" else { return }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // UnveilCoreTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // package root
        let modelURL = root.appendingPathComponent("Model/LaMa.onnx")
        guard FileManager.default.fileExists(atPath: modelURL.path) else { return }

        // Flat blue image with a white bar; the repair should change the bar region.
        var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
        for y in 0..<64 {
            for x in 0..<64 {
                let p = (y * 64 + x) * 4
                let inBar = (y >= 24 && y < 32 && x >= 12 && x < 52)
                pixels[p] = inBar ? 255 : 40
                pixels[p + 1] = inBar ? 255 : 80
                pixels[p + 2] = inBar ? 255 : 140
                pixels[p + 3] = 255
            }
        }
        let image = BitmapImage(width: 64, height: 64, colorSpace: BitmapImage.sRGB, pixels: pixels)
        var mask = AlphaMask(width: 64, height: 64)
        // Cover the whole white bar; a partial mask would let the model continue the bar.
        mask.paint(rect: PixelRect(x: 12, y: 24, width: 40, height: 8))
        let engine = LamaOnnxEngine(modelURL: modelURL)
        let result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
        #expect(result.width == 64)
        #expect(result.height == 64)
        // Masked pixels should no longer be pure white and outside pixels must be identical.
        let inside = (28 * 64 + 30) * 4
        #expect(Int(result.pixels[inside]) < 200)
        #expect(result.pixels[(0 * 64 + 0) * 4] == 40)
    }
}
#endif

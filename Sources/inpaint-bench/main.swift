import Foundation
import CoreGraphics
import UnveilCore

// Dev/benchmark CLI: runs the local inpainting engine on one image + mask.
// Usage:
//   inpaint-bench --image path --mask path --output path [--model path] [--repeat N]
//   inpaint-bench --image path --rect x,y,w,h --output path [--model path] [--repeat N]

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

struct Arguments {
    var image: String?
    var mask: String?
    var output: String?
    var model: String?
    var rect: String?
    var repeatCount = 1

    init(_ args: [String]) {
        var i = 0
        while i < args.count {
            let key = args[i]
            func next() -> String {
                guard i + 1 < args.count else { fail("missing value for \(key)") }
                i += 1
                return args[i]
            }
            switch key {
            case "--image": image = next()
            case "--mask": mask = next()
            case "--output": output = next()
            case "--model": model = next()
            case "--rect": rect = next()
            case "--repeat": repeatCount = max(1, Int(next()) ?? 1)
            default: fail("unknown argument \(key)")
            }
            i += 1
        }
    }
}

let args = Arguments(Array(CommandLine.arguments.dropFirst()))
guard let imagePath = args.image, let outputPath = args.output else {
    fail("usage: inpaint-bench --image path --mask path|--rect x,y,w,h --output path [--model path] [--repeat N]")
}

do {
    let image = try ImageLoader.load(url: URL(fileURLWithPath: imagePath))
    var mask = AlphaMask(width: image.width, height: image.height)
    if let maskPath = args.mask {
        let maskImage = try ImageLoader.load(url: URL(fileURLWithPath: maskPath))
        guard maskImage.width == image.width, maskImage.height == image.height else {
            fail("mask size \(maskImage.width)x\(maskImage.height) does not match image \(image.width)x\(image.height)")
        }
        for i in 0..<(image.width * image.height) where maskImage.pixels[i * 4] > 127 || maskImage.pixels[i * 4 + 3] > 127 {
            mask.pixels[i] = 255
        }
    } else if let rectArg = args.rect {
        let parts = rectArg.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 4 else { fail("--rect expects x,y,w,h") }
        mask.paint(rect: PixelRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]))
    } else {
        fail("provide --mask or --rect")
    }

    let modelURL: URL
    if let modelArg = args.model {
        modelURL = URL(fileURLWithPath: modelArg)
    } else if let found = ModelLocator.locateLaMa() {
        modelURL = found
    } else {
        fail("could not locate LaMa.onnx; pass --model")
    }

    let engine = LamaOnnxEngine(modelURL: modelURL)
    print("image: \(image.width)x\(image.height) (\(image.colorSpace.name as String? ?? "?"))")
    print("model: \(modelURL.path)")
    print("mask pixels: \(mask.selectedPixelCount)")

    var result: BitmapImage?
    for iteration in 0..<args.repeatCount {
        let start = Date()
        result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine) { _ in }
        let elapsed = Date().timeIntervalSince(start)
        print(String(format: "run %d: %.2f s", iteration + 1, elapsed))
    }

    guard let result else { fail("no result") }

    // Invariant check: pixels outside the mask must be untouched.
    var outsideChanges = 0
    for i in 0..<(image.width * image.height) where mask.pixels[i] == 0 {
        let p = i * 4
        if image.pixels[p] != result.pixels[p]
            || image.pixels[p + 1] != result.pixels[p + 1]
            || image.pixels[p + 2] != result.pixels[p + 2]
            || image.pixels[p + 3] != result.pixels[p + 3] {
            outsideChanges += 1
        }
    }
    print("outside-mask changed pixels: \(outsideChanges)")

    try ImageWriter.write(result, to: URL(fileURLWithPath: outputPath), format: .png)
    print("wrote \(outputPath)")
} catch {
    fail("error: \(error.localizedDescription)")
}

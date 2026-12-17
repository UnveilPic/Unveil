import AppKit
import UnveilCore

/// Optional developer hooks driven by environment variables:
/// - UNVEIL_SELFTEST=<png path>: run a local repair inside the app bundle and exit
/// - UNVEIL_SNAPSHOT=<png path> [UNVEIL_SNAPSHOT_DELAY=seconds]: snapshot the window and exit
/// - UNVEIL_CANVAS_SMOKE=1: synthesize mouse events against CanvasNSView and exit
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var bypassTerminationPrompt = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let env = ProcessInfo.processInfo.environment
        bypassTerminationPrompt = env["UNVEIL_SNAPSHOT"] != nil
            || env["UNVEIL_SELFTEST"] != nil
            || env["UNVEIL_CANVAS_SMOKE"] == "1"
        if let output = env["UNVEIL_SELFTEST"], !output.isEmpty {
            runSelfTest(outputPath: output)
            return
        }
        if env["UNVEIL_CANVAS_SMOKE"] == "1" {
            Task { @MainActor in
                self.runCanvasSmokeTest()
            }
            return
        }
        if let snapshotPath = env["UNVEIL_SNAPSHOT"], !snapshotPath.isEmpty {
            let delay = max(0.1, Double(env["UNVEIL_SNAPSHOT_DELAY"] ?? "2.5") ?? 2.5)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                self.writeSnapshot(to: snapshotPath)
                NSApp.terminate(nil)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if bypassTerminationPrompt { return .terminateNow }
        guard let model = AppModel.shared else { return .terminateNow }
        let busy = model.isRepairing
        let dirty = model.hasUnexportedEdits
        guard busy || dirty else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = busy ? "正在修复图片" : "当前图片有未导出的修改"
        alert.informativeText = busy
            ? "退出会取消正在进行的修复。"
            : "退出会丢失这些修改，可先导出结果。"
        alert.addButton(withTitle: "退出")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }


    /// Headless-ish smoke test for CanvasNSView mouse handling using synthesized events.
    @MainActor
    private func runCanvasSmokeTest() {
        var pixels = [UInt8](repeating: 255, count: 100 * 100 * 4)
        for i in 0..<(100 * 100) { pixels[i * 4 + 3] = 255 }
        let image = BitmapImage(width: 100, height: 100, colorSpace: BitmapImage.sRGB, pixels: pixels)
        let empty = AlphaMask(width: 100, height: 100)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let canvas = CanvasNSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = canvas
        window.orderFrontRegardless()
        canvas.layoutSubtreeIfNeeded()

        var beginCount = 0
        var committed: AlphaMask?
        canvas.onBeginMaskEdit = { beginCount += 1 }
        canvas.onCommitMask = { mask in committed = mask }

        func event(_ type: NSEvent.EventType, viewPoint: CGPoint) -> NSEvent {
            let windowPoint = canvas.convert(viewPoint, to: nil)
            return NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
        }

        func sync(tool: EditorTool, mask: AlphaMask) {
            canvas.sync(
                image: image,
                imageVersion: UUID(),
                compareBefore: nil,
                compareVersion: UUID(),
                showingBefore: false,
                mask: mask,
                maskVersion: UUID(),
                tool: tool,
                brushSize: 12,
                resetToken: UUID()
            )
        }

        // Rectangle tool: drag inside the image and commit.
        sync(tool: .rectangle, mask: empty)
        canvas.mouseDown(with: event(.leftMouseDown, viewPoint: CGPoint(x: 200, y: 500)))
        canvas.mouseDragged(with: event(.leftMouseDragged, viewPoint: CGPoint(x: 400, y: 300)))
        canvas.mouseUp(with: event(.leftMouseUp, viewPoint: CGPoint(x: 400, y: 300)))
        let rectMask = committed
        print("CANVAS SMOKE rect begin=\(beginCount) pixels=\(rectMask?.selectedPixelCount ?? 0) box=\(String(describing: rectMask?.boundingBox()))")

        // Brush tool: stroke inside the image and commit.
        beginCount = 0
        committed = nil
        sync(tool: .brush, mask: empty)
        canvas.mouseDown(with: event(.leftMouseDown, viewPoint: CGPoint(x: 300, y: 400)))
        canvas.mouseDragged(with: event(.leftMouseDragged, viewPoint: CGPoint(x: 340, y: 360)))
        canvas.mouseDragged(with: event(.leftMouseDragged, viewPoint: CGPoint(x: 380, y: 320)))
        canvas.mouseUp(with: event(.leftMouseUp, viewPoint: CGPoint(x: 380, y: 320)))
        let brushMask = committed
        print("CANVAS SMOKE brush begin=\(beginCount) pixels=\(brushMask?.selectedPixelCount ?? 0) box=\(String(describing: brushMask?.boundingBox()))")

        let ok = rectMask != nil && (rectMask?.selectedPixelCount ?? 0) > 0
            && brushMask != nil && (brushMask?.selectedPixelCount ?? 0) > 0
            && beginCount == 1
        print(ok ? "CANVAS SMOKE OK" : "CANVAS SMOKE FAILED")
        exit(ok ? 0 : 1)
    }

    private func writeSnapshot(to path: String) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.isVisible })
            ?? NSApp.windows.first(where: { $0.contentView != nil }),
              let view = window.contentView
        else {
            FileHandle.standardError.write(Data("SNAPSHOT: no window\n".utf8))
            return
        }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()

        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            FileHandle.standardError.write(Data("SNAPSHOT: cannot create bitmap\n".utf8))
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("SNAPSHOT: cannot encode png\n".utf8))
            return
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("SNAPSHOT \(path) \(rep.pixelsWide)x\(rep.pixelsHigh)")
        } catch {
            FileHandle.standardError.write(Data("SNAPSHOT write failed: \(error)\n".utf8))
        }
    }

    private func runSelfTest(outputPath: String) {
        Task.detached {
            do {
                guard let modelURL = ModelLocator.locateLaMa() else {
                    throw UnveilError.modelMissing("LaMa.onnx")
                }
                let width = 160
                let height = 120
                var pixels = [UInt8](repeating: 0, count: width * height * 4)
                for y in 0..<height {
                    for x in 0..<width {
                        let p = (y * width + x) * 4
                        let inBar = (y >= 40 && y < 62 && x >= 30 && x < 130)
                        pixels[p] = inBar ? 250 : 60
                        pixels[p + 1] = inBar ? 250 : 110
                        pixels[p + 2] = inBar ? 250 : 170
                        pixels[p + 3] = 255
                    }
                }
                let image = BitmapImage(width: width, height: height, colorSpace: BitmapImage.sRGB, pixels: pixels)
                var mask = AlphaMask(width: width, height: height)
                mask.paint(rect: PixelRect(x: 28, y: 38, width: 104, height: 26))
                let engine = LamaOnnxEngine(modelURL: modelURL)
                let result = try await RepairPipeline.repair(image: image, mask: mask, engine: engine)
                try ImageWriter.write(result, to: URL(fileURLWithPath: outputPath), format: .png)
                print("SELFTEST OK model=\(modelURL.path) output=\(outputPath)")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("SELFTEST FAILED: \(error)\n".utf8))
                exit(1)
            }
        }
    }
}

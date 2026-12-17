import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UnveilCore

enum EditorTool: String, CaseIterable, Identifiable {
    case rectangle
    case brush

    var id: String { rawValue }
    var title: String { self == .rectangle ? "矩形选区" : "画笔" }
    var systemImage: String { self == .rectangle ? "rectangle.dashed" : "paintbrush.pointed" }
}

enum EngineMode: String, CaseIterable, Identifiable {
    case local
    case cloud

    var id: String { rawValue }
    var title: String { self == .local ? "本地修复" : "云端修复" }
    var shortTitle: String { self == .local ? "本地" : "云端" }
    var systemImage: String { self == .local ? "cpu" : "cloud" }
}

struct UndoSnapshot {
    let image: BitmapImage
    let mask: AlphaMask
    let label: String
    let edited: Bool
}

enum DefaultsKey {
    static let cloudEnabled = "cloudEnabled"
    static let cloudModel = "cloudModel"
    static let cloudConsentAcknowledged = "cloudConsentAcknowledged"
    static let engineMode = "engineMode"
}

@MainActor
final class AppModel: ObservableObject {
    /// Weak reference used by the app delegate for quit/close confirmation.
    private(set) static weak var shared: AppModel?

    // Document
    @Published var image: BitmapImage?
    @Published var mask: AlphaMask?
    @Published var imageVersion = UUID()
    @Published var maskVersion = UUID()
    @Published var compareBefore: BitmapImage?
    @Published var compareVersion = UUID()
    @Published var showBefore = false
    @Published var viewResetToken = UUID()
    @Published var displayName = "未打开图片"
    @Published var sourceURL: URL?
    @Published var hasUnexportedEdits = false

    // Tools
    @Published var tool: EditorTool = .rectangle
    @Published var brushSize: CGFloat = 40
    @Published var engineMode: EngineMode = .local

    // Repair state
    @Published var isRepairing = false
    @Published var repairStatus: String?
    @Published var lastRepairSeconds: Double?
    @Published var zoomPercent = 100

    // History
    @Published var undoStack: [UndoSnapshot] = []
    @Published var redoStack: [UndoSnapshot] = []

    // Local model
    @Published var modelAvailable = false
    @Published var modelStatusText = ""

    // Cloud settings
    @Published var cloudEnabled = false
    @Published var cloudModel = "black-forest-labs/flux-fill-pro"
    @Published var cloudToken = ""

    // UI
    @Published var errorMessage: String?
    @Published var showSettings = false

    private var localEngine: LamaOnnxEngine?
    private var repairTask: Task<Void, Never>?
    private var documentGeneration = 0
    private var pendingLoadID: UUID?
    private var didApplyLaunchAutomation = false

    init() {
        AppModel.shared = self
        let defaults = UserDefaults.standard
        cloudEnabled = defaults.bool(forKey: DefaultsKey.cloudEnabled)
        cloudModel = defaults.string(forKey: DefaultsKey.cloudModel) ?? "black-forest-labs/flux-fill-pro"
        cloudToken = (try? KeychainStore.readToken()) ?? ""
        if let raw = defaults.string(forKey: DefaultsKey.engineMode),
           let saved = EngineMode(rawValue: raw) {
            engineMode = saved
        }

        if let url = ModelLocator.locateLaMa(), FileManager.default.fileExists(atPath: url.path) {
            localEngine = LamaOnnxEngine(modelURL: url)
            modelAvailable = true
            modelStatusText = "本地模型已就绪"
        } else {
            modelAvailable = false
            modelStatusText = "未找到本地模型 LaMa.onnx"
        }

        if engineMode == .cloud && (!cloudEnabled || cloudToken.isEmpty) {
            engineMode = .local
        }
    }

    // MARK: - Derived state

    var canRepair: Bool {
        !isRepairing && image != nil && (mask?.isEmpty == false)
    }

    var canClearMask: Bool {
        !isRepairing && (mask?.isEmpty == false)
    }

    var canUndo: Bool {
        !isRepairing && !undoStack.isEmpty
    }

    var canRedo: Bool {
        !isRepairing && !redoStack.isEmpty
    }

    var canCompare: Bool {
        compareBefore != nil && image != nil
    }

    var cloudConfigured: Bool {
        cloudEnabled && !cloudToken.isEmpty && cloudModel.contains("/")
    }

    // MARK: - Opening images

    func chooseImage() {
        let panel = NSOpenPanel()
        panel.title = "打开图片"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.isExtensionHidden = false
        if panel.runModal() == .OK, let url = panel.url {
            open(url: url)
        }
    }

    func open(url: URL) {
        guard url.isFileURL else { return }
        if hasUnexportedEdits && image != nil {
            let alert = NSAlert()
            alert.messageText = "当前图片有未导出的修改"
            alert.informativeText = "继续打开新图片会丢弃这些修改。"
            alert.addButton(withTitle: "继续打开")
            alert.addButton(withTitle: "取消")
            alert.alertStyle = .warning
            if alert.runModal() != .alertFirstButtonReturn { return }
        }

        if let dims = ImageLoader.dimensions(at: url) {
            let pixels = Int64(dims.width) * Int64(dims.height)
            if pixels > 80_000_000 || max(dims.width, dims.height) > 16384 {
                errorMessage = "图片过大（\(dims.width)×\(dims.height)）。当前版本最多支持 8000 万像素、单边不超过 16384 像素。"
                return
            }
        }

        let name = url.lastPathComponent
        let loadID = UUID()
        pendingLoadID = loadID
        Task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try ImageLoader.load(url: url)
                }.value
                guard self.pendingLoadID == loadID else { return }
                self.applyLoaded(image: loaded, url: url, loadID: loadID)
            } catch {
                guard self.pendingLoadID == loadID else { return }
                self.errorMessage = "无法打开“\(name)”：\(error.localizedDescription)"
            }
        }
    }

    private func applyLoaded(image loaded: BitmapImage, url: URL, loadID: UUID) {
        guard pendingLoadID == loadID else { return }
        pendingLoadID = nil
        documentGeneration += 1
        repairTask?.cancel()
        repairTask = nil
        isRepairing = false
        repairStatus = nil

        image = loaded
        imageVersion = UUID()
        mask = AlphaMask(width: loaded.width, height: loaded.height)
        maskVersion = UUID()
        compareBefore = nil
        compareVersion = UUID()
        showBefore = false
        undoStack = []
        redoStack = []
        hasUnexportedEdits = false
        lastRepairSeconds = nil
        displayName = url.lastPathComponent
        sourceURL = url
        viewResetToken = UUID()
        zoomPercent = 100
        applyLaunchAutomationIfNeeded()
    }

    /// Developer automation: UNVEIL_OPEN / UNVEIL_OPEN_RECT / UNVEIL_OPEN_REPAIR.
    func performLaunchAutomationIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard image == nil, let path = env["UNVEIL_OPEN"], !path.isEmpty else { return }
        open(url: URL(fileURLWithPath: path))
    }

    private func applyLaunchAutomationIfNeeded() {
        let env = ProcessInfo.processInfo.environment
        guard !didApplyLaunchAutomation,
              let rectString = env["UNVEIL_OPEN_RECT"], let image else { return }
        didApplyLaunchAutomation = true
        let parts = rectString.split(separator: ",").compactMap { Int($0) }
        guard parts.count == 4 else { return }
        var newMask = AlphaMask(width: image.width, height: image.height)
        newMask.paint(rect: PixelRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3]))
        mask = newMask
        maskVersion = UUID()
        if env["UNVEIL_OPEN_REPAIR"] == "1" {
            repair()
        }
    }

    // MARK: - Mask editing

    func beginMaskEdit() {
        guard !isRepairing, let image, let mask else { return }
        undoStack.append(UndoSnapshot(image: image, mask: mask, label: "选区", edited: hasUnexportedEdits))
        trimHistory()
        redoStack.removeAll()
    }

    func commitMask(_ newMask: AlphaMask) {
        guard let image, newMask.width == image.width, newMask.height == image.height else { return }
        mask = newMask
        maskVersion = UUID()
        showBefore = false
    }

    func clearMask() {
        guard !isRepairing, canClearMask, let image, let mask else { return }
        undoStack.append(UndoSnapshot(image: image, mask: mask, label: "清除选区", edited: hasUnexportedEdits))
        trimHistory()
        redoStack.removeAll()
        self.mask = AlphaMask(width: image.width, height: image.height)
        maskVersion = UUID()
        showBefore = false
    }

    func undo() {
        guard !isRepairing, let image, let mask, let previous = undoStack.popLast() else { return }
        redoStack.append(UndoSnapshot(image: image, mask: mask, label: previous.label, edited: hasUnexportedEdits))
        restore(previous)
    }

    func redo() {
        guard !isRepairing, let image, let mask, let next = redoStack.popLast() else { return }
        undoStack.append(UndoSnapshot(image: image, mask: mask, label: next.label, edited: hasUnexportedEdits))
        restore(next)
    }

    private func restore(_ snapshot: UndoSnapshot) {
        image = snapshot.image
        imageVersion = UUID()
        mask = snapshot.mask
        maskVersion = UUID()
        hasUnexportedEdits = snapshot.edited
        compareBefore = nil
        compareVersion = UUID()
        showBefore = false
        lastRepairSeconds = nil
    }

    private func trimHistory() {
        let maxSteps = 10
        let maxBytes = 512 * 1024 * 1024
        while undoStack.count > maxSteps {
            undoStack.removeFirst()
        }
        while undoStack.count > 1 {
            let total = undoStack.reduce(0) { $0 + $1.image.byteCount + $1.mask.pixels.count }
            if total <= maxBytes { break }
            undoStack.removeFirst()
        }
    }

    // MARK: - Repair

    func setEngine(_ mode: EngineMode) {
        if mode == .cloud, !cloudConfigured {
            errorMessage = "请先在设置中启用云端修复并填写 API Token。"
            showSettings = true
            return
        }
        engineMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: DefaultsKey.engineMode)
    }

    func repair() {
        guard !isRepairing, let image, let mask else { return }
        guard mask.boundingBox() != nil else {
            errorMessage = UnveilError.noSelection.localizedDescription
            return
        }

        let engine: InpaintingEngine
        switch engineMode {
        case .local:
            guard let localEngine else {
                errorMessage = "未找到本地修复模型 LaMa.onnx。请重新构建应用，或在设置中启用云端修复。"
                return
            }
            engine = localEngine
        case .cloud:
            guard cloudConfigured else {
                errorMessage = UnveilError.cloudNotConfigured.localizedDescription
                showSettings = true
                return
            }
            let acknowledged = UserDefaults.standard.bool(forKey: DefaultsKey.cloudConsentAcknowledged)
            if !acknowledged {
                let patch = try? RepairPipeline.makePatch(image: image, mask: mask)
                let sizeText = patch.map { "\($0.side) × \($0.side) 像素" } ?? "选区附近"
                let alert = NSAlert()
                alert.messageText = "将选区和周边图片上传到云端处理？"
                alert.informativeText = "仅发送选区附近的裁剪图（本次约 \(sizeText)，不会发送整张图片）到第三方服务 \(cloudModel)，并按该服务规则计费。\n\n图片将离开本机，请确认你有权编辑这张图片并同意上传。"
                alert.addButton(withTitle: "继续上传")
                alert.addButton(withTitle: "取消")
                alert.alertStyle = .informational
                if alert.runModal() != .alertFirstButtonReturn { return }
                UserDefaults.standard.set(true, forKey: DefaultsKey.cloudConsentAcknowledged)
            }
            guard let cloudEngine = makeCloudEngine() else { return }
            engine = cloudEngine
        }

        startRepair(image: image, mask: mask, engine: engine)
    }

    private func makeCloudEngine() -> InpaintingEngine? {
        let slug = cloudModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = cloudToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard slug.contains("/"), !token.isEmpty else {
            errorMessage = UnveilError.cloudNotConfigured.localizedDescription
            return nil
        }
        return ReplicateInpaintingEngine(config: CloudConfig(modelSlug: slug, token: token))
    }

    private func startRepair(image: BitmapImage, mask: AlphaMask, engine: InpaintingEngine) {
        let generation = documentGeneration
        let previousImage = image
        let previousMask = mask
        let previousEdited = hasUnexportedEdits

        isRepairing = true
        repairStatus = "正在修复…"
        showBefore = false
        let start = Date()
        debugLog("repair start engine=\(engine.id) mask=\(mask.selectedPixelCount)px")

        let task = Task { [weak self] in
            do {
                let result = try await RepairPipeline.repair(
                    image: image,
                    mask: mask,
                    engine: engine,
                    progress: nil
                )
                guard let self else { return }
                guard !Task.isCancelled, self.documentGeneration == generation else { return }
                self.debugLog(String(format: "repair finished in %.2f s", Date().timeIntervalSince(start)))
                self.undoStack.append(
                    UndoSnapshot(image: previousImage, mask: previousMask, label: "修复", edited: previousEdited)
                )
                self.trimHistory()
                self.redoStack.removeAll()
                self.image = result
                self.imageVersion = UUID()
                self.mask = AlphaMask(width: result.width, height: result.height)
                self.maskVersion = UUID()
                self.compareBefore = previousImage
                self.compareVersion = UUID()
                self.showBefore = false
                self.hasUnexportedEdits = true
                self.lastRepairSeconds = Date().timeIntervalSince(start)
                self.isRepairing = false
                self.repairStatus = nil
                self.repairTask = nil
            } catch {
                guard let self else { return }
                guard self.documentGeneration == generation else { return }
                self.isRepairing = false
                self.repairStatus = nil
                self.repairTask = nil
                let cancelled = error is CancellationError
                    || (error as? UnveilError) == .cancelled
                if !cancelled {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
        repairTask = task
    }

    func cancelRepair() {
        guard isRepairing else { return }
        repairStatus = "正在取消…"
        repairTask?.cancel()
    }

    func debugLog(_ message: String) {
        guard ProcessInfo.processInfo.environment["UNVEIL_DEBUG"] == "1" else { return }
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    func updateZoom(_ percent: Int) {
        if zoomPercent != percent { zoomPercent = percent }
    }

    func fitToWindow() {
        viewResetToken = UUID()
    }

    // MARK: - Export

    func export(_ format: ImageFormat) {
        guard let image else { return }
        let panel = NSSavePanel()
        panel.title = format == .png ? "导出为 PNG" : "导出为 JPEG"
        panel.allowedContentTypes = [format == .png ? .png : .jpeg]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let base = sourceURL?.deletingPathExtension().lastPathComponent ?? "image"
        panel.nameFieldStringValue = "\(base)-clean.\(format.fileExtension)"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try ImageWriter.write(image, to: url, format: format, jpegQuality: 0.92)
                hasUnexportedEdits = false
            } catch {
                errorMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: - Cloud settings

    func saveCloudSettings(enabled: Bool, model: String, token: String) {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)

        cloudEnabled = enabled
        cloudModel = trimmedModel
        cloudToken = trimmedToken
        UserDefaults.standard.set(enabled, forKey: DefaultsKey.cloudEnabled)
        UserDefaults.standard.set(trimmedModel, forKey: DefaultsKey.cloudModel)
        do {
            try KeychainStore.saveToken(trimmedToken)
        } catch {
            errorMessage = "无法保存 API Token：\(error.localizedDescription)"
        }

        if enabled && !trimmedToken.isEmpty && trimmedModel.contains("/") {
            engineMode = .cloud
            UserDefaults.standard.set(EngineMode.cloud.rawValue, forKey: DefaultsKey.engineMode)
        } else if !enabled && engineMode == .cloud {
            engineMode = .local
            UserDefaults.standard.set(EngineMode.local.rawValue, forKey: DefaultsKey.engineMode)
        }
    }
}

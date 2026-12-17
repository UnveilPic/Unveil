import SwiftUI
import AppKit
import UnveilCore

struct CanvasView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeNSView(context: Context) -> CanvasNSView {
        let view = CanvasNSView()
        view.onBeginMaskEdit = { [weak model] in model?.beginMaskEdit() }
        view.onCommitMask = { [weak model] mask in model?.commitMask(mask) }
        view.onDropFile = { [weak model] url in model?.open(url: url) }
        view.onZoomChange = { [weak model] percent in model?.updateZoom(percent) }
        return view
    }

    func updateNSView(_ view: CanvasNSView, context: Context) {
        view.sync(
            image: model.image,
            imageVersion: model.imageVersion,
            compareBefore: model.compareBefore,
            compareVersion: model.compareVersion,
            showingBefore: model.showBefore,
            mask: model.mask,
            maskVersion: model.maskVersion,
            tool: model.tool,
            brushSize: model.brushSize,
            resetToken: model.viewResetToken
        )
    }
}

@MainActor
final class CanvasNSView: NSView {
    var onBeginMaskEdit: (() -> Void)?
    var onCommitMask: ((AlphaMask) -> Void)?
    var onDropFile: ((URL) -> Void)?
    var onZoomChange: ((Int) -> Void)?

    private var image: BitmapImage?
    private var imageVersion: UUID?
    private var imageCG: CGImage?

    private var compareImage: BitmapImage?
    private var compareVersion: UUID?
    private var compareCG: CGImage?

    private var showingBefore = false

    private var localMask: AlphaMask?
    private var maskVersion: UUID?
    private var maskCG: CGImage?
    private var maskCGDirty = true

    private var tool: EditorTool = .rectangle
    private var brushSize: CGFloat = 40

    private var zoom: CGFloat = 1
    private var pan: CGPoint = .zero
    private var lastResetToken: UUID?

    private var isEditingMask = false
    private var dragStartImagePoint: CGPoint?
    private var dragCurrentImagePoint: CGPoint?
    private var rectDidDrag = false
    private var lastBrushPoint: CGPoint?

    private var isPanning = false
    private var lastPanPoint: CGPoint?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - Sync from the model

    func sync(
        image: BitmapImage?,
        imageVersion: UUID,
        compareBefore: BitmapImage?,
        compareVersion: UUID,
        showingBefore: Bool,
        mask: AlphaMask?,
        maskVersion: UUID,
        tool: EditorTool,
        brushSize: CGFloat,
        resetToken: UUID
    ) {
        var redraw = false

        if self.imageVersion != imageVersion {
            self.image = image
            self.imageVersion = imageVersion
            self.imageCG = image?.makeCGImage()
            redraw = true
        }
        if self.compareVersion != compareVersion {
            self.compareImage = compareBefore
            self.compareVersion = compareVersion
            self.compareCG = compareBefore?.makeCGImage()
            redraw = true
        }
        if self.showingBefore != showingBefore {
            self.showingBefore = showingBefore
            redraw = true
        }
        if (!isEditingMask && self.maskVersion != maskVersion) || self.localMask == nil {
            self.localMask = mask
            self.maskVersion = maskVersion
            self.maskCG = nil
            self.maskCGDirty = true
            redraw = true
        }
        if self.tool != tool {
            self.tool = tool
            redraw = true
        }
        if self.brushSize != brushSize {
            self.brushSize = brushSize
        }
        if lastResetToken != resetToken {
            lastResetToken = resetToken
            zoom = 1
            pan = .zero
            redraw = true
        }

        if redraw {
            needsDisplay = true
            notifyZoom()
        }
    }

    // MARK: - Geometry

    private var displayedCG: CGImage? {
        if showingBefore, let compareCG { return compareCG }
        return imageCG
    }

    private func imageDisplayRect(for cg: CGImage) -> CGRect {
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        let fit = min(bounds.width / w, bounds.height / h) * 0.96
        let scale = max(0.0001, fit * zoom)
        let size = CGSize(width: w * scale, height: h * scale)
        return CGRect(
            x: bounds.midX - size.width / 2 + pan.x,
            y: bounds.midY - size.height / 2 + pan.y,
            width: size.width,
            height: size.height
        )
    }

    private func currentDisplayRect() -> CGRect {
        guard let cg = displayedCG ?? imageCG else { return .zero }
        return imageDisplayRect(for: cg)
    }

    private func imagePoint(from viewPoint: CGPoint) -> CGPoint? {
        guard let cg = imageCG, bounds.width > 0, bounds.height > 0 else { return nil }
        let rect = imageDisplayRect(for: cg)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let x = (viewPoint.x - rect.minX) / rect.width * CGFloat(cg.width)
        let y = (rect.maxY - viewPoint.y) / rect.height * CGFloat(cg.height)
        return CGPoint(x: x, y: y)
    }

    private func viewPoint(fromImagePoint point: CGPoint) -> CGPoint? {
        guard let cg = imageCG else { return nil }
        let rect = imageDisplayRect(for: cg)
        let x = rect.minX + point.x / CGFloat(cg.width) * rect.width
        let y = rect.maxY - point.y / CGFloat(cg.height) * rect.height
        return CGPoint(x: x, y: y)
    }

    private func clampedImagePoint(from event: NSEvent) -> CGPoint? {
        guard let cg = imageCG else { return nil }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let raw = imagePoint(from: viewPoint) else { return nil }
        let maxX = max(0, CGFloat(cg.width) - 0.001)
        let maxY = max(0, CGFloat(cg.height) - 0.001)
        return CGPoint(x: min(max(0, raw.x), maxX), y: min(max(0, raw.y), maxY))
    }

    private func notifyZoom() {
        guard let cg = imageCG, bounds.width > 0, bounds.height > 0 else { return }
        let fit = min(bounds.width / CGFloat(cg.width), bounds.height / CGFloat(cg.height)) * 0.96
        let scale = fit * zoom
        onZoomChange?(max(1, Int((scale * 100).rounded())))
    }

    override func layout() {
        super.layout()
        notifyZoom()
        needsDisplay = true
    }

    // MARK: - Drawing

    private func currentMaskCG() -> CGImage? {
        guard let localMask else { return nil }
        if maskCG == nil || maskCGDirty {
            maskCG = localMask.makeCGImage()
            maskCGDirty = false
        }
        return maskCG
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(calibratedWhite: 0.12, alpha: 1).cgColor)
        ctx.fill(bounds)

        guard let cg = displayedCG else { return }
        let rect = imageDisplayRect(for: cg)
        guard rect.width > 1, rect.height > 1 else { return }

        ctx.saveGState()
        ctx.interpolationQuality = zoom < 0.6 ? .medium : .high
        ctx.draw(cg, in: rect)
        ctx.restoreGState()

        if !showingBefore, let maskImage = currentMaskCG() {
            ctx.saveGState()
            ctx.clip(to: rect, mask: maskImage)
            ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.42).cgColor)
            ctx.fill(rect)
            ctx.restoreGState()

            // Live brush indicator.
            if isEditingMask, tool == .brush, let last = lastBrushPoint, let view = viewPoint(fromImagePoint: last) {
                let radius = max(2, brushSize / 2 * rect.width / CGFloat(cg.width))
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: CGRect(x: view.x - radius, y: view.y - radius, width: radius * 2, height: radius * 2))
            }
        }

        // Rubber-band rectangle preview.
        if isEditingMask, tool == .rectangle, rectDidDrag,
           let start = dragStartImagePoint, let current = dragCurrentImagePoint,
           let s = viewPoint(fromImagePoint: start), let c = viewPoint(fromImagePoint: current) {
            let r = CGRect(x: min(s.x, c.x), y: min(s.y, c.y), width: abs(c.x - s.x), height: abs(c.y - s.y))
            ctx.setFillColor(NSColor.systemRed.withAlphaComponent(0.25).cgColor)
            ctx.fill(r)
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [5, 3])
            ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
            ctx.setLineDash(phase: 0, lengths: [])
        }
    }

    // MARK: - Interactions

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)

        if event.modifierFlags.contains(.option) {
            isPanning = true
            lastPanPoint = convert(event.locationInWindow, from: nil)
            NSCursor.closedHand.push()
            return
        }

        guard !showingBefore, let cg = imageCG, localMask != nil else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard let p = imagePoint(from: viewPoint),
              p.x >= 0, p.y >= 0, p.x < CGFloat(cg.width), p.y < CGFloat(cg.height)
        else { return }

        isEditingMask = true

        if tool == .rectangle {
            dragStartImagePoint = p
            dragCurrentImagePoint = p
            rectDidDrag = false
            needsDisplay = true
        } else {
            onBeginMaskEdit?()
            guard var newMask = localMask else { return }
            newMask.drawLine(from: p, to: p, diameter: brushSize)
            localMask = newMask
            maskCGDirty = true
            lastBrushPoint = p
            dragCurrentImagePoint = p
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if isPanning {
            let point = convert(event.locationInWindow, from: nil)
            if let last = lastPanPoint {
                pan.x += point.x - last.x
                pan.y += point.y - last.y
            }
            lastPanPoint = point
            needsDisplay = true
            return
        }

        guard isEditingMask, let p = clampedImagePoint(from: event) else { return }

        if tool == .rectangle {
            if let start = dragStartImagePoint, hypot(p.x - start.x, p.y - start.y) > 2 {
                rectDidDrag = true
            }
            dragCurrentImagePoint = p
            needsDisplay = true
        } else {
            guard var newMask = localMask else { return }
            let from = lastBrushPoint ?? p
            newMask.drawLine(from: from, to: p, diameter: brushSize)
            localMask = newMask
            maskCGDirty = true
            lastBrushPoint = p
            dragCurrentImagePoint = p
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isPanning {
            isPanning = false
            lastPanPoint = nil
            NSCursor.pop()
            return
        }

        guard isEditingMask else { return }

        if tool == .rectangle {
            if rectDidDrag,
               let start = dragStartImagePoint,
               let current = dragCurrentImagePoint,
               var newMask = localMask {
                let rect = Self.pixelRect(from: start, to: current)
                if rect.width > 0, rect.height > 0 {
                    onBeginMaskEdit?()
                    newMask.paint(rect: rect)
                    localMask = newMask
                    maskCGDirty = true
                    onCommitMask?(newMask)
                }
            }
        } else if let newMask = localMask {
            onCommitMask?(newMask)
        }

        isEditingMask = false
        dragStartImagePoint = nil
        dragCurrentImagePoint = nil
        rectDidDrag = false
        lastBrushPoint = nil
        needsDisplay = true
    }

    private static func pixelRect(from a: CGPoint, to b: CGPoint) -> PixelRect {
        let x0 = Int(floor(min(a.x, b.x)))
        let y0 = Int(floor(min(a.y, b.y)))
        let x1 = Int(ceil(max(a.x, b.x)))
        let y1 = Int(ceil(max(a.y, b.y)))
        return PixelRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    override func scrollWheel(with event: NSEvent) {
        guard imageCG != nil else {
            super.scrollWheel(with: event)
            return
        }
        if event.modifierFlags.contains(.command) {
            let sensitivity: CGFloat = event.hasPreciseScrollingDeltas ? 0.012 : 0.06
            let factor = exp(event.scrollingDeltaY * sensitivity)
            zoom(by: factor, at: convert(event.locationInWindow, from: nil))
        } else {
            pan.x += event.scrollingDeltaX
            pan.y += event.scrollingDeltaY
            needsDisplay = true
        }
    }

    override func magnify(with event: NSEvent) {
        guard imageCG != nil else {
            super.magnify(with: event)
            return
        }
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    private func zoom(by factor: CGFloat, at viewPoint: CGPoint) {
        guard let cg = imageCG else { return }
        let newZoom = min(max(zoom * factor, 0.05), 40)
        guard newZoom != zoom else { return }
        let oldRect = imageDisplayRect(for: cg)
        guard oldRect.width > 0, oldRect.height > 0 else { return }
        let u = (viewPoint.x - oldRect.minX) / oldRect.width
        let v = (viewPoint.y - oldRect.minY) / oldRect.height

        zoom = newZoom
        let newRect = imageDisplayRect(for: cg)
        pan.x += (viewPoint.x - u * newRect.width) - newRect.minX
        pan.y += (viewPoint.y - v * newRect.height) - newRect.minY

        needsDisplay = true
        notifyZoom()
    }

    // MARK: - Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        fileURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = fileURL(from: sender) else { return false }
        onDropFile?(url)
        return true
    }

    private func fileURL(from info: NSDraggingInfo) -> URL? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let objects = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options)
        guard let urls = objects as? [URL], let first = urls.first else { return nil }
        return first
    }
}

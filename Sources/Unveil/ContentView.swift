import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            ToolbarBar(model: model)
            Divider()
            ZStack {
                if model.image != nil {
                    CanvasView(model: model)
                } else {
                    EmptyStateView(model: model)
                }

                if model.isRepairing {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.large)
                        Text(model.repairStatus ?? "正在修复…")
                            .font(.callout)
                        Button("取消") { model.cancelRepair() }
                            .controlSize(.small)
                    }
                    .padding(22)
                    .frame(minWidth: 190)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(radius: 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            StatusBar(model: model)
        }
        .frame(minWidth: 1080, minHeight: 680)
        .navigationTitle(model.image == nil ? "Unveil" : model.displayName)
        .sheet(isPresented: $model.showSettings) {
            SettingsView(model: model)
        }
        .alert("提示", isPresented: errorBinding) {
            Button("好") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .task {
            model.performLaunchAutomationIfNeeded()
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage != nil },
            set: { newValue in
                if !newValue { model.errorMessage = nil }
            }
        )
    }

}

struct ToolbarBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.chooseImage()
            } label: {
                Label("打开", systemImage: "folder")
            }
            .help("打开图片 (⌘O)")

            Divider().frame(height: 18)

            Picker("工具", selection: $model.tool) {
                Image(systemName: EditorTool.rectangle.systemImage).tag(EditorTool.rectangle)
                Image(systemName: EditorTool.brush.systemImage).tag(EditorTool.brush)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 84)
            .help("矩形选区 / 画笔")

            HStack(spacing: 6) {
                Slider(value: $model.brushSize, in: 4...200)
                    .frame(width: 100)
                    .disabled(model.tool != .brush)
                Text("\(Int(model.brushSize)) px")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 46, alignment: .leading)
            }
            .opacity(model.tool == .brush ? 1 : 0.45)
            .help("画笔直径（图片像素）")

            Button {
                model.clearMask()
            } label: {
                Label("清除选区", systemImage: "xmark.rectangle")
            }
            .disabled(!model.canClearMask)
            .help("清除当前选区")

            Divider().frame(height: 18)

            Button {
                model.undo()
            } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!model.canUndo)
            .help("撤销 (⌘Z)")

            Button {
                model.redo()
            } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!model.canRedo)
            .help("重做 (⇧⌘Z)")

            Spacer(minLength: 8)

            Menu {
                Button {
                    model.setEngine(.local)
                } label: {
                    Label("本地修复（离线）", systemImage: "cpu")
                }
                Button {
                    model.setEngine(.cloud)
                } label: {
                    Label("云端修复（高质量，需联网）", systemImage: "cloud")
                }
            } label: {
                Label(
                    model.engineMode == .local ? "本地" : "云端",
                    systemImage: model.engineMode == .local ? "cpu" : "cloud"
                )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("选择修复引擎")

            Button {
                model.repair()
            } label: {
                Label("修复", systemImage: "wand.and.stars")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canRepair)
            .help("修复选区 (⌘↩)")

            Menu {
                Button("导出为 PNG…") { model.export(.png) }
                Button("导出为 JPEG…") { model.export(.jpeg) }
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.image == nil)
            .help("导出图片")

            Button {
                model.showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
            .help("设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

struct EmptyStateView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.secondary)
            Text("拖入图片，或点击打开")
                .font(.title3.weight(.medium))
            Text("支持 PNG、JPEG、HEIC、TIFF。圈出水印区域后，一键在本地修复。")
                .font(.callout)
                .foregroundStyle(.secondary)
            Button("打开图片…") {
                model.chooseImage()
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let itemURL = item as? URL {
                    url = itemURL
                } else if let path = item as? String {
                    url = URL(fileURLWithPath: path)
                }
                guard let url else { return }
                Task { @MainActor in
                    model.open(url: url)
                }
            }
            return true
        }
    }
}

struct StatusBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            if let image = model.image {
                Text("\(image.width) × \(image.height) px")
                Divider().frame(height: 12)
                Text(model.engineMode == .local ? "本地引擎" : "云端引擎")
                if let seconds = model.lastRepairSeconds {
                    Divider().frame(height: 12)
                    Text(String(format: "上次修复 %.2f 秒", seconds))
                }
                if model.canCompare {
                    Divider().frame(height: 12)
                    Picker("对比", selection: $model.showBefore) {
                        Text("修复后").tag(false)
                        Text("修复前").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 150)
                    .help("切换查看修复前后的图片")
                }
            } else {
                Text("未打开图片")
            }

            Spacer()

            Text("缩放 \(model.zoomPercent)%")
            Divider().frame(height: 12)
            HStack(spacing: 4) {
                Circle()
                    .fill(model.modelAvailable ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(model.modelAvailable ? "本地模型就绪" : "本地模型缺失")
            }
            .help(model.modelStatusText)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

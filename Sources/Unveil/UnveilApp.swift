import SwiftUI
import UnveilCore

@main
struct UnveilApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Unveil", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1280, height: 840)
        .commands {
            AppCommands(model: model)
        }
    }
}

struct AppCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开图片…") {
                model.chooseImage()
            }
            .keyboardShortcut("o", modifiers: .command)
        }

        CommandGroup(replacing: .undoRedo) {
            Button("撤销") {
                model.undo()
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!model.canUndo)

            Button("重做") {
                model.redo()
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!model.canRedo)
        }

        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                model.showSettings = true
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .saveItem) {
            Button("导出为 PNG…") {
                model.export(.png)
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled(model.image == nil)

            Button("导出为 JPEG…") {
                model.export(.jpeg)
            }
            .disabled(model.image == nil)
        }

        CommandMenu("图像") {
            Button("修复") {
                model.repair()
            }
            .keyboardShortcut(.return, modifiers: [.command])
            .disabled(!model.canRepair)

            Button("清除选区") {
                model.clearMask()
            }
            .keyboardShortcut(.delete, modifiers: [.command])
            .disabled(!model.canClearMask)

            Button("适应窗口") {
                model.fitToWindow()
            }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(model.image == nil)

            Divider()

            Button("工具：矩形选区") {
                model.tool = .rectangle
            }
            .keyboardShortcut("1", modifiers: .option)

            Button("工具：画笔") {
                model.tool = .brush
            }
            .keyboardShortcut("2", modifiers: .option)

        }
    }
}

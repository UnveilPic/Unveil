import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var cloudEnabled = false
    @State private var cloudModel = ""
    @State private var cloudToken = ""
    @State private var didLoad = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置")
                .font(.title2.weight(.semibold))

            GroupBox("本地修复") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: model.modelAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(model.modelAvailable ? .green : .orange)
                        Text(model.modelStatusText)
                        Spacer()
                    }
                    Text("本地修复完全离线运行，图片不会离开这台 Mac。模型为 LaMa（Apache-2.0），内部工作分辨率 512×512，导出保持原始分辨率。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            GroupBox("云端修复（可选）") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("启用云端修复（默认关闭）", isOn: $cloudEnabled)
                    TextField("模型（owner/name）", text: $cloudModel)
                        .textFieldStyle(.roundedBorder)
                    SecureField("Replicate API Token", text: $cloudToken)
                        .textFieldStyle(.roundedBorder)
                    Link("在 replicate.com 获取 API Token", destination: URL(string: "https://replicate.com/account/api-tokens")!)
                        .font(.callout)
                    Text("默认模型 black-forest-labs/flux-fill-pro。API Token 保存在 macOS 钥匙串中，不会写入偏好设置或日志。\n云端仅在显式选择“云端修复”时使用：只上传选区附近的裁剪图（不会上传整张图片），首次使用会再次确认，并按服务方规则计费。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(6)
            }

            Text("模型与致谢：LaMa © Roman Suvorov et al.（Apache-2.0）；推理使用 ONNX Runtime（MIT）。本应用不附带任何云端 API 密钥。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    model.saveCloudSettings(enabled: cloudEnabled, model: cloudModel, token: cloudToken)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 580)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            cloudEnabled = model.cloudEnabled
            cloudModel = model.cloudModel
            cloudToken = model.cloudToken
        }
    }
}

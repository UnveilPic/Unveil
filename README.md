# Unveil · 去水印（macOS）

> **Unveil** — Reveal what's underneath. 揭开水印，还原画面。

原生 macOS 应用：圈出图片上的水印区域，一键在本地修复，修复前后对比、撤销、另存为。**默认完全离线**；云端修复是可选的、由用户显式开启的高级功能。

![修复前后对比](docs/before-after.png)

> 演示图由 `Fixtures/scene.png` 合成素材生成；结果仍有轻微涂抹感，这是 512×512 本地模型的已知限制，详见下文。

## 功能

- 打开或拖入 PNG、JPEG、HEIC、TIFF；导出 PNG（无损）或 JPEG，保持原始分辨率与透明通道。
- 矩形选区、圆形画笔选区（笔刷直径可调）、清除选区、撤销/重做（最多 10 步 / 约 512MB 内存上限）。
- **本地修复**：LaMa（ONNX Runtime，内部 512×512 工作分辨率）；图片不出本机、无按次费用。
- 修复前后对比切换、上次修复耗时、缩放与平移（⌘+滚轮/捏合缩放、⌥ 拖拽平移、⌘0 适应窗口）。
- **可选云端修复**：默认接 Replicate 的 Flux Fill Pro（用户自填 API Token，保存在 macOS 钥匙串）；只在用户显式选择并确认后上传选区附近的裁剪图。
- 未导出修改在退出/关闭窗口时提示；默认“另存为”，不覆盖原图。

## 直接运行

已在本机构建好（Intel x86_64）：

```sh
open dist/Unveil.app
```

- 应用约 133MB，ad-hoc 签名，仅适合本机使用；最低 macOS 14。
- 模型与 ONNX Runtime 已打入应用包，首次运行不需要下载。
- 对外分发需要 Developer ID 签名与公证；未做 App Store 沙盒适配。
- Apple Silicon：`scripts/fetch_ort.sh` 会按本机架构下载对应运行库；在 arm64 上重新执行 `scripts/build_app.sh` 即可构建（**尚未在 Apple Silicon 上实测**）。

## 使用步骤

1. 点“打开”（⌘O）或把图片拖进窗口。
2. 选择“矩形”（默认）或“画笔”，在图片上拖出/涂抹要移除的水印区域。红色半透明叠加就是选区，可多次添加；用“清除选区”或撤销调整。
3. 点“修复”（⌘↩）。修复中可取消；成功后自动显示结果并清空选区。
4. 底部“修复后 / 修复前”切换对比。满意后点“导出”（⌘S 为 PNG，也可选 JPEG）。
5. 若还有残影，重新圈选残留区域再修复即可。**选区外的像素不会被修改。**

## 云端（可选）

- “设置”（⌘,）→“云端修复”：启用开关、模型 slug（默认 `black-forest-labs/flux-fill-pro`）和 Replicate API Token。Token 只保存在钥匙串中，不写入偏好设置或日志。
- 首次云端修复会弹出确认，说明上传范围与第三方处理；之后可在设置中随时关闭。
- 只上传**选区附近的裁剪图**（选区 + 上下文），不上传整张图片；应用不内置任何共享密钥。
- 需要自备 Replicate 账号并按服务方规则计费。**未用真实 Token 做线上验证**；自动测试用 mock 覆盖了请求、轮询、下载和错误路径。第三方模型参数/政策变更可能影响可用性。

## 从源码构建

环境：macOS 14+、Swift 6 工具链（本机 6.3.2，仅 Command Line Tools，**不需要完整 Xcode**）。

```sh
# 首次构建前，若缺少依赖：
scripts/fetch_ort.sh   [mirror-prefix]   # ONNX Runtime 1.23.2（按本机架构）
scripts/fetch_model.sh [mirror-prefix]   # LaMa int8 ONNX，SHA-256 校验

scripts/build_app.sh                     # swift build -c release + 组装 .app + ad-hoc 签名
open dist/Unveil.app
```

- 本环境直连 GitHub Release 不通，可传镜像前缀，例如 `scripts/fetch_model.sh https://ghfast.top/`。下载后脚本会校验 SHA-256（模型：`9946360396cf828fbcaa3455a9dffe43fb9524254ed88852283cddb1432929c7`）。
- `tools/ort/runtime` 与 `Model/LaMa.onnx` 是构建输入，体积大、未纳入版本管理；当前工作区已备好。
- 本机没有 `xcodebuild` / `coremlcompiler` / `actool`，因此应用通过 SwiftPM 构建、用脚本手工组装 `.app`（Info.plist、`iconutil` 图标、模型、`codesign -s -`）。

## 项目结构

```
Sources/
  UnveilCore/   位图、蒙版、修复管线、引擎协议、ONNX 本地引擎、Replicate 云端引擎
  Unveil/       SwiftUI 界面、AppKit 画布（CanvasView）、AppModel、设置、钥匙串
  COrt/                 ONNX Runtime C API 的轻量 shim（SwiftPM C target）
  inpaint-bench/        无界面测速/回归 CLI
Tests/UnveilCoreTests/   24 个测试（Swift Testing）
Resources/              Info.plist、AppIcon.icns、第三方许可
scripts/                build_app / fetch_ort / fetch_model / run_tests / 图标生成
Fixtures/               合成测试图（无第三方版权素材）
docs/                   截图、Phase 0 记录
Model/                  LaMa.onnx（由 fetch_model.sh 获取）
tools/                  ONNX Runtime 运行时（由 fetch_ort.sh 获取；大文件不纳入版本管理）
dist/                   构建产物 Unveil.app
```

## 工作原理

1. 图片被解码为内存中的 RGBA8 位图（保留源 RGB 色彩空间，EXIF 方向转正）。
2. 画布用 AppKit 自绘：`CanvasView` 把视图坐标精确映射到图片像素坐标，矩形/画笔直接写入原分辨率二值蒙版。
3. 修复管线（`RepairPipeline`）取蒙版包围盒，四周加 25% 上下文（至少 64px）裁成正方形。只处理这块裁剪，不把整图交给模型。
4. `LamaOnnxEngine` 把裁剪缩放到模型固定的 512×512，蒙版外扩 2px、洞内像素清零，调用 ONNX Runtime 推理；输出放大回裁剪尺寸。
5. 管线**只把用户原始蒙版内的像素**写回基图；其余像素逐位保留（不透明 sRGB PNG 有单测验证）。
6. 撤销栈保存修复前（或选区编辑前）的图片与蒙版快照，最多 10 步 / 约 512MB。云端引擎走相同的裁剪与写回逻辑，只上传裁剪块。

模型与运行时的选型结论见下一节和 [docs/phase0.md](docs/phase0.md)。

## 本地引擎选型（Phase 0 结论）

计划里首选 CoreML、兜底 ONNX Runtime。实测 **CoreML 路线不可行**：LaMa 的 Fourier 卷积使用 `aten::fft_rfftn` / `aten::fft_irfftn`，coremltools 7.2 不支持这些算子；以 CoreMLaMa 的脚本转换时，MIL 层抛出未支持异常，进程以 SIGSEGV 退出（试过脚本化与 trace 两种 TorchScript 导出）。普通卷积网络可正常转换，问题只出在 FFT 算子。

因此按计划走兜底方案：**ONNX Runtime + LaMa int8 ONNX**。

- 模型：`rahmanazhar/lama-onnx-int8` v1（Apache-2.0；源自 `Carve/LaMa-ONNX` 与 `advimman/lama` 的 int8 变体），固定 512×512 输入，约 93MB。
- 运行时：ONNX Runtime 1.23.2（MIT），以 C shim + 动态库方式内嵌。
- 本机 Intel 实测：1400×900 图、440×104 选区（裁剪 660×660），release 构建的应用内修复约 **7–9 秒**（含模型加载）；无界面 CLI 预热后一次约 6.5 秒；选区外变更像素数为 0。

## 测试

```sh
./scripts/run_tests.sh                    # 快速单测（跳过真实模型推理）
RUN_MODEL_TESTS=1 ./scripts/run_tests.sh  # 连同本地 LaMa 集成测试（约多 6–10 秒）
```

- 共 24 个测试、6 个 suite：蒙版/画笔/缩放、PNG/JPEG 往返、广色域色彩空间保留、Alpha 保留、选区外像素不变、裁剪/补齐、云端请求与轮询（URLProtocol mock）、Cloud 错误路径、真实 LaMa 推理。
- 环境里只有 Command Line Tools，**没有 XCTest**；测试使用随工具链提供的 Swift Testing。它不在默认搜索路径，`run_tests.sh` 已自动补上框架路径与 rpath。
- 其它开发期验证：
  ```sh
  UNVEIL_SELFTEST=/tmp/out.png dist/Unveil.app/Contents/MacOS/Unveil   # 包内链路自检
  UNVEIL_CANVAS_SMOKE=1 dist/Unveil.app/Contents/MacOS/Unveil          # 合成鼠标事件测试画布
  UNVEIL_SNAPSHOT=/tmp/ui.png UNVEIL_SNAPSHOT_DELAY=25 \
    UNVEIL_OPEN=Fixtures/scene.png UNVEIL_OPEN_RECT=510,410,440,104 \
    UNVEIL_OPEN_REPAIR=1 dist/Unveil.app/Contents/MacOS/Unveil        # 自动打开+选区+修复后截图
  ```

## 已知限制

- 修复是“合理重建”而不是找回被遮挡的真实像素；半透明水印可能留残影，大选区/复杂纹理细节会模糊。
- 本地内部工作分辨率固定 512×512，大选区会被缩小后再放大，细节有限（可后续换模型或做分块推理）。
- 只有手动选区；没有自动水印检测、批量处理或视频。
- 图片上限：8000 万像素、单边 16384px，超出会提示。
- 仅中文界面；未做完整本地化/无障碍适配。
- 应用未沙盒化、ad-hoc 签名，不适用于外部分发。
- 云端路径未做真实 Replicate 端到端验证。
- 选区外的“逐位一致”在应用内工作图与 PNG 导出时成立；JPEG 为有损编码，整图都会重新编码。

## 许可与致谢

- LaMa（Roman Suvorov et al.）— Apache-2.0；ONNX 导出来源 Carve/LaMa-ONNX；int8 变体 rahmanazhar/lama-onnx-int8。
- ONNX Runtime（Microsoft）— MIT，ThirdPartyNotices 随包。
- 完整文本见 `Resources/Licenses/`（也会复制到应用的 `Contents/Resources/Licenses`）。
- 请仅对你有权编辑的图片使用本工具。

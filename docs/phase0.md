# Phase 0 记录：环境、引擎选型与实测

日期：2026-12-16（Asia/Shanghai）

## 环境

- macOS 26.5.1，Intel x86_64，16GB 内存。
- Swift 6.3.2，只有 Command Line Tools：**没有 Xcode / xcodebuild / coremlcompiler / actool**。有 `iconutil`、`codesign`。
- SwiftPM 在受限沙盒里运行需要 `--disable-sandbox`，并把模块/用户缓存指向工作区内部（脚本已设置）。
- Python 3.9（conda）带 torch 2.2.2、onnxruntime 1.19.2、opencv、Pillow。
- 本机直连 GitHub Release / Hugging Face 很慢或不可达；ONNX Runtime 与模型通过 GitHub 镜像前缀下载，模型做了 SHA-256 校验。

## 结论

**本地引擎 = ONNX Runtime 1.23.2 + LaMa int8 ONNX（固定 512×512）**。
计划中的首选 CoreML 路线因 LaMa 的 FFT 算子不可转换而放弃；其余结构按原计划实现（SwiftUI + AppKit 画布、SwiftPM、ONNX 兜底、云端可选）。

## CoreML 尝试（未采用）

1. 用 [CoreMLaMa](https://github.com/mallman/CoreMLaMa) 的 wrapper（`CoreMLaMa.py`）包装 IOPaint 的 Big-LaMa TorchScript 模型，`torch.jit.script` / `torch.jit.trace` 均可导出成功。
2. 直接执行转换脚本时，进程在 `ct.convert` 阶段无 Python traceback 直接 `SIGSEGV`（exit 139）。崩溃栈落在 `libmilstoragepython.so` + C++ 异常展开路径。
3. 逐项排查：
   - 普通 `Conv2d` 小模型可以正常转换为 `mlprogram`。
   - 一个最小 `torch.fft.rfft2 / irfft2` 模型会在 coremltools 7.2 报 `PyTorch convert function for op 'fft_rfft2' not implemented`。
   - LaMa 的 TorchScript 图中存在 `aten::fft_rfftn`、`aten::fft_irfftn`（Fourier 卷积 FFC）；CoreMLaMa 的转换脚本同样会碰到它们。
   - 尝试过：脚本化模型 / traced 模型、`skip_model_load`、屏蔽 TensorFlow 导入（避免与 torch 冲突）、独立 venv（后续因网络/依赖未完成安装）。脚本化与 trace 均在 MIL 转换阶段崩溃。
4. 结论：在当前 coremltools 7.2 + PyTorch 2.2.x 环境无法把 LaMa 转成 CoreML；即便能转换，Intel 上也只能走 CPU/GPU，性能未必优于 ONNX Runtime。

> 注：仓库 README 声称 CoreMLaMa 可以转换成功；本次未能复现，不排除是 macOS 26 / 依赖版本差异。后续如有新版本 coremltools 或现成 CoreML 权重，可再评估。

## ONNX Runtime 路线（采用）

- 模型：`rahmanazhar/lama-onnx-int8` release v1 的 `lama_int8.onnx`
  - 来源链路：advimman/lama → Carve/LaMa-ONNX（`lama_fp32.onnx`，commit c3c0c9e468934d62e79c329e35d82dd09ff8c444）→ int8 变体
  - Apache-2.0；93MB；SHA-256 `9946360396cf828fbcaa3455a9dffe43fb9524254ed88852283cddb1432929c7`
  - 输入：`image` float32 [1,3,512,512] RGB 0..1（洞内清零）、`mask` float32 [1,1,512,512] 1=修复区；输出：`output` float32 [1,3,512,512] RGB 0..255。固定 batch=1、固定 512×512。
- 运行时：ONNX Runtime 1.23.2 macOS 动态库（MIT）。C shim（`Sources/COrt`）封装 `OrtApi`，Swift 侧 `LamaOnnxEngine` 走串行队列。
- 曾测试但未采用的 fp32 模型：ZHEQIUSHUI `big_lama_regular_inpaint.onnx` 固定 1000×1504、输出布局不同，不适合本应用的方形裁剪；Carve 的 fp32 ONNX 因镜像带宽太低未下载。

## 实测数据（Intel，仅作相对参考）

| 测试 | 结果 |
|---|---|
| `inpaint-bench`（1400×900，选区 440×104，裁剪 660×660，含模型加载） | 6.48 s；选区外变更像素 0 |
| 应用内（release 包 + 调试日志）同图 | 引擎 `ort run` 7.02 s；总 `repair` 8.64 s |
| 应用内快照自动修复 | 7.07 s / 7.36 s（多次运行波动） |
| Python ORT 1.19.2 跑 int8 512×512 | 首次约 6.2 s，之后约 2.9–3.0 s |
| PyTorch CPU forward Big-LaMa 800×800 | 约 9.4–10.3 s |
| 单测中 64×64 合成图 + 大块白色选区 | 6.5–9.3 s（含首次加载模型） |

质量观察：合成场景的水印区域能被抹除，但半透明条带会在结果中留下轻微涂抹/残影；模型输出与原图在选区外完全一致（模型本身似乎保留了非掩膜区域，管线再做一次严格写回）。

## 打包与验证

- 无 Xcode：`swift build -c release`，脚本手工组装 `dist/Unveil.app`（Info.plist、AppIcon.icns、`LaMa.onnx`、`libonnxruntime.1.23.2.dylib`、许可文件），`codesign --force --sign -` 做 ad-hoc 签名。
- 运行期依赖通过 rpath `@executable_path/../Frameworks` 找到 ORT 动态库；模型从 `Bundle.main` 的 `LaMa.onnx` 找到（`UNVEIL_SELFTEST` 在包内验证通过）。
- 环境无法给终端授予屏幕录制/辅助功能权限，GUI 交互不能外部自动化；改为在应用内做开发钩子：
  - `UNVEIL_CANVAS_SMOKE=1`：构造窗口与 CanvasNSView，用合成的 `NSEvent` 测试矩形与画笔的 mouseDown/Dragged/Up，验证坐标映射与提交（已通过）。
  - `UNVEIL_SNAPSHOT`：用 `cacheDisplay` 截取窗口内容。SwiftUI 的纯文本/图片层在缓存渲染中可能缺失（空状态、设置面板无法完整截图），但 AppKit 画布、工具栏、状态栏、对比控件都能看到并对齐。
  - `UNVEIL_SNAPSHOT` + `UNVEIL_OPEN*`：自动打开图片、设置选区、修复并截图，用来验证完整主流程（`docs/ui-after.png`）。
- 测试环境没有 XCTest，改用 Swift Testing；`run_tests.sh` 手动添加 `Testing.framework` 和 `lib_TestingInterop.dylib` 的搜索/rpath 路径。

## 仍待验证 / 后续

- 真实 Replicate 云端调用（只做了 URLProtocol mock）。
- Apple Silicon 上构建与性能（脚本支持按架构拉取 ORT，但未实测）。
- 鼠标真实拖拽的手感、滚轮/捏合方向、设置面板真实渲染（当前只能代码审查 + 合成事件测试）。
- 大选区质量优化（更高分辨率模型、分块推理或 tile 方案）。
- 分发：Developer ID 签名、公证、App Store 沙盒与网络权限声明。

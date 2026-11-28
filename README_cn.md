![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | **简体中文** | [繁體中文](README_tw.md) | [日本語](README_ja.md) | [한국어](README_kr.md) | [Português (Brasil)](README_pt.md)

基于 Flutter 的跨平台 E-Hentai / ExHentai 客户端，支持 **Android、iOS、Windows、macOS 和 Linux**。

**JHenTai-Next** 是基于 [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai) 持续演进的独立衍生版本，重点围绕**桌面端与 Apple 视觉体验、端侧图片翻译与超分管线、局域网多设备协同与算力共享、阅读器与网络稳定性**进行了大量优化与升级。

---

## 相较于原仓库的优化与升级

### 1. Apple 视觉风格与桌面端体验升级
- **全平台可选 Apple Visual Style**：支持单色高对比度 Apple 主题、Liquid Glass 玻璃态对话框与工具栏、macOS 毛玻璃侧边栏，以及更精细的控件分组与排版。
- **macOS 原生细节适配**：优化阅读页返回按钮对 macOS 交通灯区域的避让、应用启动过渡页及桌面端交互体验。

### 2. 图片翻译、OCR 与气泡修复管线
- **OCR 与翻译引擎解耦**：
  - **OCR 识别**：支持端侧 **ONNX（PP-OCRv6）**、Apple 平台原生 **Live Text（Vision）**，并增加竖排漫画 OCR 布局与契约适配。
  - **文本翻译**：支持 **OpenAI 兼容 / Anthropic 在线 API**、**Apple 端侧翻译**，以及基于 `llama.cpp` 的**本地 GGUF 模型**（全平台统一通过 `lib_llama_cpp` FFI 进程内推理）。
- **气泡检测与上下文翻译**：支持自动识别漫画气泡并合并同气泡文本行、结合上下文的批量翻译、OCR 结果压缩缓存以及长画廊翻译状态持久化。
- **可选 CTD + MI-GAN 图像修复（Inpainting）**：支持擦除原图气泡文字后再叠加译文，提升阅读观感。

### 3. 统一端侧推理后端与图像超分
- **统一推理后端入口**：OCR 与图像超分（**Real-ESRGAN / CUGAN**）共用全局推理后端配置，支持 `Auto`、`CoreML`、`DirectML`、`CUDA`、`OpenVINO`、`Vulkan`、`XNNPACK`、`NNAPI` 与 CPU 自动回退。
- **Worker Isolate 安全隔离**：将 ONNX 重型推理放入独立 Worker Isolate 运行，提供崩溃防护，并支持阅读页实时超分任务的抢占与恢复。

### 4. 局域网多设备协同（LAN Sharing v2）与算力共享
- **受信任设备发现与配对**：基于 mDNS / Bonsoir 局域网自动发现与加密凭据配对，支持断线自动重连。
- **统一状态与设置同步**：跨设备同步阅读进度、浏览历史、阅读书签与全局应用设置（支持墓碑删除同步）。
- **图片缓存互传与算力共享**：支持局域网设备间直接传输已缓存画廊与图片（对局域网节点自动绕过代理），并可将 OCR、翻译、超分任务调度至局域网内高性能设备协同处理。

### 5. 阅读器、缓存与网络稳定性优化
- **智能磁盘缓存与预取调度**：支持可选智能缓存空间上限与自动淘汰策略、阅读器纯磁盘预取队列、按比例可恢复缩略图，以及卡顿图片自动重试控制器。
- **网络健康感知与系统代理监听**：针对不同域名自动监测限流与降级（`429`/`509` 冷却退避），动态监听系统代理和网卡变化并触发重连，同时合并重复图片请求以提升加载与下载稳定性。
- **全平台构建与 CI 完善**：支持 Android、iOS、macOS、Windows 以及 Linux（`x64` / `arm64`）自动化构建与发布。

---

## 下载与安装

前往 [GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases) 下载对应平台安装包：

- **Android**：按设备架构下载 `JHenTai-Next-<version>-<abi>.apk`（主流设备选 `arm64-v8a`，另有 `armeabi-v7a`、`x64`）直接安装。
- **iOS**：下载 `JHenTai-Next_<version>.ipa`，使用 AltStore、SideStore、Sideloadly 等工具自签名安装。
- **macOS**：下载 `JHenTai-Next-<version>.dmg` 拖入应用程序目录，首次打开若提示受限请在「系统设置 → 隐私与安全性」中允许。
- **Windows**：下载 `JHenTai-Next_<version>_Windows.zip` 解压后运行 `jhentai.exe`。
- **Linux**：下载 `JHenTai-Next-<version>-Linux-x64.deb` 或 `JHenTai-Next-<version>-Linux-arm64.deb` 安装（视环境可能需要 `webkit2gtk-4.1`）。

> 如需代理访问，可在应用内「设置 → 网络 → 代理」中配置。

---

## 本地编译与命令行启动

1. 安装 [Flutter](https://docs.flutter.dev/get-started/install)（桌面端与 iOS 建议 `3.50.x`，Android 建议 `3.47.x`；Dart SDK `>=3.13.0 <4.0.0`）。
2. 执行 `flutter pub get` 后使用 `flutter run` / `flutter build` 构建目标平台（Android 发布包需自行配置签名）。

桌面端支持启动参数 `-g <url>` 或 `--gallery=<url>` 直接打开指定画廊或单图页（macOS 需直接调用 `jhentai.app/Contents/MacOS/` 下的可执行文件）。

---

## 致谢与开源协议

- **上游原项目**：[jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **布局与生态致谢**：[FEhViewer](https://github.com/honjow/FEhViewer)、[EhPanda](https://github.com/tatsuz0u/EhPanda)、[EhViewer](https://gitlab.com/NekoInverter/EhViewer)、[EhTagTranslation](https://github.com/EhTagTranslation/Database) 以及所有原项目的翻译与代码贡献者。
- **开源协议**：[Apache License 2.0](LICENSE)

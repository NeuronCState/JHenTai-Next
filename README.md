![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

**English** | [简体中文](README_cn.md) | [繁體中文](README_tw.md) | [日本語](README_ja.md) | [한국어](README_kr.md) | [Português (Brasil)](README_pt.md)

A cross-platform E-Hentai / ExHentai client built with Flutter, supporting **Android, iOS, Windows, macOS, and Linux**.

**JHenTai-Next** is an actively maintained, independently evolved fork based on [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai), featuring major upgrades across UI design, on-device AI image translation & super-resolution, LAN multi-device sync & compute sharing, and network/reader reliability.

---

## Upgrades & Optimizations over Upstream JHenTai

### 1. Apple Visual Style & Desktop Experience
- **Opt-in Apple Visual Style (Cross-Platform)**: Monochrome high-contrast Apple theme with Liquid Glass toolbars and dialogs, macOS frosted glass sidebar, and refined control spacing.
- **macOS Desktop Ergonomics**: Proper window traffic-light clearance (e.g., reader back button inset), custom Flutter launch splash, and polished desktop navigation/interaction details.

### 2. Image Translation, OCR & Inpainting Pipeline
- **Decoupled OCR & Translation Engines**:
  - **OCR**: On-device **ONNX (PP-OCRv6)**, **Apple Live Text (Vision)** on iOS/macOS, and vertical manga-OCR layout/contract support.
  - **Translation**: **OpenAI-compatible / Anthropic APIs**, **Apple On-Device Translation**, and **Local GGUF Models** (via the unified in-process `llama.cpp` FFI runtime across all supported platforms).
- **Bubble Detection & Context-Aware Translation**: Optional speech-bubble segmentation/grouping and batch context translation with gzipped OCR result caching and persistent per-gallery translation lifecycle.
- **CTD + MI-GAN Inpainting**: Optional text-region masking and background inpainting before rendering translated text overlays.

### 3. Unified On-Device Inference & Super-Resolution
- **Shared Inference Backend Hub**: Single backend configuration shared by OCR and Super-Resolution (**Real-ESRGAN / CUGAN**), supporting `Auto`, `CoreML`, `DirectML`, `CUDA`, `OpenVINO`, `Vulkan`, `XNNPACK`, `NNAPI`, and automatic CPU fallback.
- **Worker Isolate Execution**: Offloads heavy ONNX inference into worker isolates with crash/safety guards and preemptible/resumable reader super-resolution tasks.

### 4. LAN Sharing v2 & Distributed Compute
- **Trusted Device Pairing**: mDNS/Bonsoir local discovery with encrypted trust credentials and automatic reconnection.
- **Unified State & Settings Sync**: Sync reading progress, browsing history, reader bookmarks, and application settings (with tombstone deletion tracking) across paired devices.
- **Cache Transfer & Shared LAN Compute**: Stream cached galleries/images directly over LAN (bypassing proxies for local peers) and offload OCR, translation, or super-resolution jobs to more capable devices on the same network.

### 5. Reader, Caching & Network Resilience
- **Smart Disk Cache & Prefetch Queue**: Configurable cache space limits with eviction policies, non-decoding reader disk prefetch queue, proportional recoverable thumbnails, and stalled-image retry controller.
- **Network Health & System Proxy Monitor**: Per-origin rate-limit/degradation awareness (`429`/`509` cooldown backoff), automatic detection of OS proxy & network-interface changes, and coalesced image requests.
- **Expanded Cross-Platform CI**: Automated release builds covering Android, iOS, macOS, Windows, and Linux (`x64` & `arm64`).

---

## Download & Install

Get the latest builds from [GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases):

- **Android**: Download `JHenTai-Next-<version>-<abi>.apk` matching your ABI (`arm64-v8a` for most modern devices, `armeabi-v7a`, or `x64`) and install.
- **iOS**: Download `JHenTai-Next_<version>.ipa` and sideload/sign using AltStore, SideStore, or Sideloadly.
- **macOS**: Download `JHenTai-Next-<version>.dmg`, drag into Applications, and allow it in *System Settings → Privacy & Security* if prompted.
- **Windows**: Download `JHenTai-Next_<version>_Windows.zip`, extract, and launch `jhentai.exe`.
- **Linux**: Download `JHenTai-Next-<version>-Linux-x64.deb` or `JHenTai-Next-<version>-Linux-arm64.deb` and install via `apt` / `dpkg` (`webkit2gtk-4.1` may be required).

> If you use a proxy, configure it in **Settings → Network → Proxy**.

---

## Build from Source

1. Install [Flutter](https://docs.flutter.dev/get-started/install) (`3.50.x` for Desktop/iOS or `3.47.x` for Android; Dart SDK `>=3.13.0 <4.0.0`).
2. Run `flutter pub get`.
3. Build or run for your target platform via `flutter run` / `flutter build` (for Android release builds, configure your own signing keystore).

Desktop CLI support: launch with `-g <url>` or `--gallery=<url>` to open a gallery or single image directly on startup (on macOS, invoke the binary inside `jhentai.app/Contents/MacOS/`).

---

## Credits & License

- **Upstream Project**: [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **Original Layout & Ecosystem Credits**: [FEhViewer](https://github.com/honjow/FEhViewer), [EhPanda](https://github.com/tatsuz0u/EhPanda), [EhViewer](https://gitlab.com/NekoInverter/EhViewer), [EhTagTranslation](https://github.com/EhTagTranslation/Database), and all original JHenTai translators & contributors.
- **License**: [Apache License 2.0](LICENSE)

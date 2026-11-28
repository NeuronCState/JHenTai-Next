![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | [简体中文](README_cn.md) | **繁體中文** | [日本語](README_ja.md) | [한국어](README_kr.md) | [Português (Brasil)](README_pt.md)

基於 Flutter 建置的跨平台 E-Hentai / ExHentai 用戶端，支援 **Android、iOS、Windows、macOS 與 Linux**。

**JHenTai-Next** 是基於 [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai) 持續演進的獨立衍生版本，重點針對 **Apple 視覺體驗與桌面端最佳化、裝置端 AI 圖片翻譯與超解析度管線、區域網路多裝置協同與算力共享、閱讀器與網路穩定性** 進行了全面升級。

---

## 相較於原專案的升級與最佳化

### 1. Apple 視覺風格與桌面端體驗升級
- **全平台可選 Apple Visual Style**：支援單色高對比 Apple 主題、Liquid Glass 玻璃態對話框與工具列、macOS 毛玻璃側邊欄，以及更細緻的控制項間距與排版。
- **macOS 原生細節適配**：最佳化閱讀頁返回按鈕對 macOS 紅綠燈按鈕區域的避讓、自訂 Flutter 啟動過渡頁與桌面端操作手感。

### 2. 圖片翻譯、OCR 與氣泡修復管線
- **OCR 與翻譯引擎解耦**：
  - **OCR 辨識**：支援裝置端 **ONNX（PP-OCRv6）**、iOS/macOS 原生 **Apple Live Text（Vision）**，並支援直式漫畫 OCR 版面與輸出規格適配。
  - **文字翻譯**：支援 **OpenAI 相容 / Anthropic 線上 API**、**Apple 裝置端翻譯**，以及基於 `llama.cpp` 的**本機 GGUF 模型**（全平台統一透過 `lib_llama_cpp` FFI 行程內推論）。
- **對話氣泡偵測與上下文翻譯**：支援可選對話氣泡分割與同行合併、結合上下文的批次翻譯、OCR 結果壓縮快取，以及長篇畫廊翻譯狀態持久化。
- **可選 CTD + MI-GAN 圖像修復（Inpainting）**：可在疊加譯文前遮罩並修復原圖文字區域背景，提升閱讀觀感。

### 3. 統一裝置端推論後端與圖片超解析度
- **統一推論後端入口**：OCR 與圖片超解析度（**Real-ESRGAN / CUGAN**）共用同一套全域後端設定，支援 `Auto`、`CoreML`、`DirectML`、`CUDA`、`OpenVINO`、`Vulkan`、`XNNPACK`、`NNAPI` 與 CPU 自動退回。
- **Worker Isolate 安全隔離**：將繁重的 ONNX 推論移至獨立 Worker Isolate 中執行，提供當機防護，並支援閱讀頁即時超解析度任務的搶占與恢復。

### 4. 區域網路多裝置協同（LAN Sharing v2）與算力共享
- **受信任裝置探索與配對**：透過 mDNS / Bonsoir 區域網路自動探索與加密憑證配對，支援斷線自動重連。
- **統一狀態與設定同步**：跨裝置同步閱讀進度、瀏覽歷史、閱讀書籤與全域應用設定（支援墓碑刪除同步）。
- **快取互傳與區域網路算力共享**：支援裝置間透過區域網路直接傳輸已快取畫廊與圖片（對區域網路節點自動略過代理），並可將 OCR、翻譯或超解析度工作派發至同一網路中效能更強的裝置協同運算。

### 5. 閱讀器、快取與網路穩定性最佳化
- **智慧磁碟快取與預取排程**：支援可設定的快取空間上限與淘汰策略、閱讀器不解碼純磁碟預取佇列、等比例可恢復縮圖，以及載入停滯圖片自動重試控制器。
- **網路健康感知與系統代理監聽**：針對不同網域自動追蹤限流與降級（`429`/`509` 冷卻退避），動態偵測系統代理與網路介面變更並重新連線，同時合併重複圖片請求。
- **全平台自動化建置與 CI 完善**：涵蓋 Android、iOS、macOS、Windows 與 Linux（`x64` / `arm64`）自動編譯與發布。

---

## 下載與安裝

請前往 [GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases) 下載對應平台版本：

- **Android**：依裝置架構下載 `JHenTai-Next-<version>-<abi>.apk`（多數現代手機選 `arm64-v8a`，另提供 `armeabi-v7a` 與 `x64`）後直接安裝。
- **iOS**：下載 `JHenTai-Next_<version>.ipa`，使用 AltStore、SideStore 或 Sideloadly 等工具自簽安裝。
- **macOS**：下載 `JHenTai-Next-<version>.dmg` 拖入應用程式資料夾，若首次開啟受阻請至「系統設定 → 隱私權與安全性」允許執行。
- **Windows**：下載 `JHenTai-Next_<version>_Windows.zip`，解壓縮後執行 `jhentai.exe`。
- **Linux**：下載 `JHenTai-Next-<version>-Linux-x64.deb` 或 `JHenTai-Next-<version>-Linux-arm64.deb` 並透過 `apt` / `dpkg` 安裝（部分環境可能需先安裝 `webkit2gtk-4.1`）。

> 若需使用網路代理，請至應用內「設定 → 網路 → 代理」中設定。

---

## 從原始碼建置

1. 安裝 [Flutter](https://docs.flutter.dev/get-started/install)（桌面端與 iOS 建議 `3.50.x`，Android 建議 `3.47.x`；Dart SDK `>=3.13.0 <4.0.0`）。
2. 執行 `flutter pub get`。
3. 透過 `flutter run` / `flutter build` 針對目標平台編譯或執行（Android 正式發布包需自行設定簽署金鑰）。

桌面端命令列參數支援：啟動時加上 `-g <url>` 或 `--gallery=<url>` 可直接開啟指定畫廊或單張圖片（macOS 請直接呼叫 `jhentai.app/Contents/MacOS/` 內的可執行檔）。

---

## 致謝與開源授權

- **上游原專案**：[jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **版面與生態致謝**：[FEhViewer](https://github.com/honjow/FEhViewer)、[EhPanda](https://github.com/tatsuz0u/EhPanda)、[EhViewer](https://gitlab.com/NekoInverter/EhViewer)、[EhTagTranslation](https://github.com/EhTagTranslation/Database) 以及所有原專案的譯者與貢獻者。
- **授權條款**：[Apache License 2.0](LICENSE)

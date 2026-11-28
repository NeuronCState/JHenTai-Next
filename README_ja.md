![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | [简体中文](README_cn.md) | [繁體中文](README_tw.md) | **日本語** | [한국어](README_kr.md) | [Português (Brasil)](README_pt.md)

Flutter で構築されたクロスプラットフォーム対応 E-Hentai / ExHentai クライアントです。**Android、iOS、Windows、macOS、Linux** に対応しています。

**JHenTai-Next** は [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai) をベースに独自進化を続けるフォークであり、**Apple スタイル UI とデスクトップ体験、オンデバイス AI 画像翻訳・超解像パイプライン、LAN マルチデバイス同期・計算オフロード、リーダーとネットワークの安定性**を中心に大幅な強化を行っています。

---

## 本家 JHenTai からの主な強化点

### 1. Apple ビジュアルスタイル & デスクトップ体験
- **全プラットフォーム対応 Apple Visual Style**：モノクロ・高コントラストの Apple テーマ、Liquid Glass 風ツールバー／ダイアログ、macOS すりガラスサイドバー、洗練されたコントロール余白を選択可能。
- **macOS デスクトップ最適化**：ウィンドウ信号ボタン（トラフィックライト）との干渉回避（リーダー戻るボタン余白など）、カスタム Flutter 起動画面、デスクトップ向け操作性を改善。

### 2. 画像翻訳・OCR・インペインティングパイプライン
- **OCR と翻訳エンジンの分離設計**：
  - **OCR**：オンデバイス **ONNX（PP-OCRv6）**、iOS/macOS ネイティブ **Apple Live Text（Vision）** に加え、縦書き漫画 OCR レイアウト契約に対応。
  - **翻訳**：**OpenAI 互換 / Anthropic API**、**Apple オンデバイス翻訳**、全プラットフォーム統一の `llama.cpp` FFI インプロセス実行による **ローカル GGUF モデル** に対応。
- **吹き出し検出 & 文脈翻訳**：吹き出し単位での領域検出・行グループ化、文脈を考慮したバッチ翻訳、gzip 圧縮 OCR キャッシュ、ギャラリー単位の永続翻訳状態管理をサポート。
- **CTD + MI-GAN インペインティング**：訳文オーバーレイ描画前に文字領域をマスク・背景補完するオプション機能を搭載。

### 3. 統合オンデバイス推論バックエンド & 超解像
- **共通推論バックエンドハブ**：OCR と超解像（**Real-ESRGAN / CUGAN**）で単一のバックエンド設定を共有し、`Auto`、`CoreML`、`DirectML`、`CUDA`、`OpenVINO`、`Vulkan`、`XNNPACK`、`NNAPI` および CPU 自動フォールバックに対応。
- **Worker Isolate 実行**：重い ONNX 推論を独立した Worker Isolate に分離し、クラッシュ／メモリ保護やリーダー超解像タスクの割り込み・再開を制御。

### 4. LAN Sharing v2 & 分散計算オフロード
- **信頼済みデバイスペアリング**：mDNS / Bonsoir によるローカル自動検出と暗号化クレデンシャルでのペアリング、自動再接続に対応。
- **状態・設定の統合同期**：閲覧履歴、読書進捗、リーダーブックマーク、アプリ設定（トゥームストーン削除追跡付き）をペアリング済みデバイス間で同期。
- **キャッシュ転送 & LAN 計算共有**：キャッシュ済みギャラリー／画像を LAN 経由で直接転送（ローカルピアはプロキシ自動バイパス）し、OCR・翻訳・超解像ジョブを同一ネットワーク内の高性能デバイスへオフロード可能。

### 5. リーダー・キャッシュ・ネットワーク耐障害性
- **スマートディスクキャッシュ & プリフェッチキュー**：容量上限と削除ポリシー、デコードを行わない純ディスクプリフェッチ、比率保持リカバリ可能なサムネイル、停滞画像の自動リトライ制御を搭載。
- **ネットワーク健全性 & システムプロキシ監視**：オリジン別のレート制限／劣化検知（`429`/`509` クールダウンバックオフ）、OS プロキシおよびネットワーク切替の自動検知、重複画像リクエストの統合を実施。
- **クロスプラットフォーム CI 拡張**：Android、iOS、macOS、Windows、Linux（`x64` / `arm64`）の自動ビルド・リリースに対応。

---

## ダウンロード & インストール

最新のビルドは [GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases) から入手できます：

- **Android**：端末の ABI に合う `JHenTai-Next-<version>-<abi>.apk`（一般的な端末は `arm64-v8a`、他に `armeabi-v7a`・`x64`）をダウンロードしてインストール。
- **iOS**：`JHenTai-Next_<version>.ipa` をダウンロードし、AltStore / SideStore / Sideloadly などで署名してサイドロード。
- **macOS**：`JHenTai-Next-<version>.dmg` を開いて Applications フォルダへ移動し、警告が出た場合は「システム設定 → プライバシーとセキュリティ」で許可。
- **Windows**：`JHenTai-Next_<version>_Windows.zip` を展開し、`jhentai.exe` を起動。
- **Linux**：`JHenTai-Next-<version>-Linux-x64.deb` または `JHenTai-Next-<version>-Linux-arm64.deb` をダウンロードし、`apt` / `dpkg` でインストール（環境により `webkit2gtk-4.1` が必要になる場合があります）。

> プロキシを利用する場合は、アプリ内の **設定 → ネットワーク → プロキシ** から設定してください。

---

## ソースからのビルド

1. [Flutter](https://docs.flutter.dev/get-started/install) をインストールします（デスクトップ／iOS は `3.50.x`、Android は `3.47.x` 推奨；Dart SDK `>=3.13.0 <4.0.0`）。
2. `flutter pub get` を実行します。
3. 対象プラットフォーム向けに `flutter run` / `flutter build` でビルド・実行します（Android リリースビルドには署名キーストアの設定が必要です）。

デスクトップ CLI オプション：起動時に `-g <url>` または `--gallery=<url>` を指定すると、対象のギャラリーや単一画像を直接開きます（macOS では `jhentai.app/Contents/MacOS/` 内の実行ファイルを指定してください）。

---

## クレジット & ライセンス

- **上流プロジェクト**：[jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **レイアウト・エコシステム謝辞**：[FEhViewer](https://github.com/honjow/FEhViewer)、[EhPanda](https://github.com/tatsuz0u/EhPanda)、[EhViewer](https://gitlab.com/NekoInverter/EhViewer)、[EhTagTranslation](https://github.com/EhTagTranslation/Database)、およびオリジナル JHenTai のすべての翻訳者・貢献者。
- **ライセンス**：[Apache License 2.0](LICENSE)

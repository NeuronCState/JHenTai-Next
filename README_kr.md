![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | [简体中文](README_cn.md) | [繁體中文](README_tw.md) | [日本語](README_ja.md) | **한국어** | [Português (Brasil)](README_pt.md)

Flutter로 제작된 크로스 플랫폼 E-Hentai / ExHentai 클라이언트입니다. **Android, iOS, Windows, macOS, Linux**를 지원합니다.

**JHenTai-Next**는 [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)를 기반으로 독립적으로 발전시킨 파생 버전으로, **Apple 스타일 UI 및 데스크톱 경험, 온디바이스 AI 이미지 번역·초해상도(Super-Resolution), LAN 다중 기기 동기화·연산 공유, 리더 및 네트워크 안정성**을 대폭 강화했습니다.

---

## 원본 저장소 대비 주요 개선 및 업그레이드

### 1. Apple 스타일 UI 및 데스크톱 경험
- **전 플랫폼 선택형 Apple Visual Style**: 모노크롬 고대비 Apple 테마, Liquid Glass 툴바 및 대화상자, macOS 반투명 사이드바, 정교한 컨트롤 간격 및 레이아웃을 지원합니다.
- **macOS 데스크톱 최적화**: 창 신호등 버튼 영역 여백 보정(리더 뒤로 가기 버튼 등), 커스텀 Flutter 시작 스플래시 및 데스크톱 탐색 경험을 개선했습니다.

### 2. 이미지 번역, OCR 및 인페인팅 파이프라인
- **OCR 및 번역 엔진 분리 설계**:
  - **OCR**: 온디바이스 **ONNX(PP-OCRv6)**, iOS/macOS 기본 **Apple Live Text(Vision)** 및 세로쓰기 만화 OCR 레이아웃 계약을 지원합니다.
  - **번역**: **OpenAI 호환 / Anthropic API**, **Apple 온디바이스 번역**, 전 플랫폼 통합 `llama.cpp` FFI 인프로세스 런타임 기반 **로컬 GGUF 모델**을 지원합니다.
- **말풍선 감지 및 문맥 번역**: 선택적 말풍선 분할/행 그룹화, 문맥 기반 배치 번역, gzip 압축 OCR 결과 캐시 및 갤러리별 번역 상태 영속 관리를 제공합니다.
- **CTD + MI-GAN 인페인팅**: 번역 텍스트 오버레이 렌더링 전에 원문 영역을 마스킹하고 배경을 복원(Inpainting)하는 옵션을 지원합니다.

### 3. 통합 온디바이스 추론 백엔드 및 초해상도
- **공유 추론 백엔드 허브**: OCR과 이미지 초해상도(**Real-ESRGAN / CUGAN**)가 단일 백엔드 설정을 공유하며 `Auto`, `CoreML`, `DirectML`, `CUDA`, `OpenVINO`, `Vulkan`, `XNNPACK`, `NNAPI` 및 CPU 자동 폴백을 지원합니다.
- **Worker Isolate 실행 격리**: 무거운 ONNX 추론을 독립 Worker Isolate로 분리하여 충돌/메모리 보호를 제공하고, 리더 실시간 초해상도 작업의 선점 및 재개를 지원합니다.

### 4. LAN Sharing v2 및 분산 연산 공유
- **신뢰된 기기 페어링**: mDNS / Bonsoir 로컬 자동 검색 및 암호화된 신뢰 자격 증명 페어링, 자동 재연결을 지원합니다.
- **통합 상태 및 설정 동기화**: 페어링된 기기 간 읽기 진행률, 열람 기록, 리더 북마크 및 앱 설정(삭제 툼스톤 추적 포함)을 동기화합니다.
- **캐시 전송 및 LAN 연산 공유**: 캐시된 갤러리 및 이미지를 LAN으로 직접 스트리밍하며(로컬 피어는 프록시 자동 우회), OCR·번역·초해상도 작업을 같은 네트워크의 고성능 기기로 오프로드할 수 있습니다.

### 5. 리더, 캐시 및 네트워크 안정성
- **스마트 디스크 캐시 및 프리페치 큐**: 설정 가능한 캐시 용량 상한 및 정리 정책, 디코딩 없는 순수 디스크 프리페치 큐, 비율 유지 복구형 썸네일, 지연 이미지 재시도 컨트롤러를 제공합니다.
- **네트워크 상태 및 시스템 프록시 감지**: 도메인별 속도 제한/저하 감지(`429`/`509` 쿨다운 백오프), OS 프록시 및 네트워크 인터페이스 변경 자동 감지, 중복 이미지 요청 병합을 지원합니다.
- **확장된 크로스 플랫폼 CI**: Android, iOS, macOS, Windows 및 Linux(`x64` / `arm64`) 자동 빌드 및 릴리스를 지원합니다.

---

## 다운로드 및 설치

[GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases)에서 플랫폼별 최신 빌드를 받을 수 있습니다:

- **Android**: 기기 ABI에 맞는 `JHenTai-Next-<version>-<abi>.apk`(대부분의 최신 기기는 `arm64-v8a`, 그 외 `armeabi-v7a`, `x64`)를 받아 설치하세요.
- **iOS**: `JHenTai-Next_<version>.ipa`를 다운로드한 뒤 AltStore, SideStore, Sideloadly 등으로 서명하여 설치하세요.
- **macOS**: `JHenTai-Next-<version>.dmg`를 열어 Applications 폴더로 옮기고, 보안 경고가 나타나면 *시스템 설정 → 개인정보 보호 및 보안*에서 허용하세요.
- **Windows**: `JHenTai-Next_<version>_Windows.zip`의 압축을 해제하고 `jhentai.exe`를 실행하세요.
- **Linux**: `JHenTai-Next-<version>-Linux-x64.deb` 또는 `JHenTai-Next-<version>-Linux-arm64.deb`를 받아 `apt` / `dpkg`로 설치하세요(환경에 따라 `webkit2gtk-4.1`이 필요할 수 있습니다).

> 프록시 사용 시 **설정 → 네트워크 → 프록시**에서 구성하세요.

---

## 소스에서 빌드

1. [Flutter](https://docs.flutter.dev/get-started/install)를 설치합니다(데스크톱/iOS는 `3.50.x`, Android는 `3.47.x` 권장; Dart SDK `>=3.13.0 <4.0.0`).
2. `flutter pub get`을 실행합니다.
3. 대상 플랫폼에 맞게 `flutter run` / `flutter build`를 실행합니다(Android 릴리스 빌드는 서명 키스토어 설정 필요).

데스크톱 CLI 지원: 실행 시 `-g <url>` 또는 `--gallery=<url>` 옵션을 전달하면 시작과 동시에 해당 갤러리 또는 이미지를 바로 열 수 있습니다(macOS에서는 `jhentai.app/Contents/MacOS/` 내부 실행 파일을 호출하세요).

---

## 감사 및 라이선스

- **원본 프로젝트**: [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **레이아웃 및 생태계 기여**: [FEhViewer](https://github.com/honjow/FEhViewer), [EhPanda](https://github.com/tatsuz0u/EhPanda), [EhViewer](https://gitlab.com/NekoInverter/EhViewer), [EhTagTranslation](https://github.com/EhTagTranslation/Database) 및 원본 JHenTai의 모든 번역가·기여자.
- **라이선스**: [Apache License 2.0](LICENSE)

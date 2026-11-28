![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | [简体中文](README_cn.md) | 한국어

Flutter로 제작된 크로스 플랫폼 E-Hentai / ExHentai 클라이언트입니다. **Android, iOS, Windows, macOS, Linux**를 지원합니다.

**JHenTai-Next**는 [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)를 기반으로 독립적으로 발전시킨 파생 버전으로, Apple 스타일 UI, 온디바이스 이미지 번역 및 초해상도(Super-Resolution), LAN 기기 간 동기화·연산 공유, 리더 및 네트워크 안정성을 대폭 강화했습니다.

---

## 원본 저장소 대비 주요 개선 및 업그레이드

1. **Apple 스타일 UI 및 데스크톱 경험 개선**: 전 플랫폼 선택형 Apple Visual Style(Liquid Glass 툴바/대화상자, 모노크롬 고대비 테마, macOS 반투명 사이드바, macOS 신호등 버튼 여백 보정 및 커스텀 시작 스플래시).
2. **이미지 번역, OCR 및 인페인팅 파이프라인**:
   - **OCR**: 온디바이스 **ONNX(PP-OCRv6)**, **Apple Live Text(Vision)**, 세로쓰기 만화 OCR 레이아웃 계약 지원.
   - **번역**: **OpenAI 호환 / Anthropic API**, **Apple 온디바이스 번역**, 전 플랫폼 통합 `llama.cpp` FFI 기반 **로컬 GGUF 모델**.
   - 말풍선 감지·병합, 문맥 기반 배치 번역, 선택적 **CTD + MI-GAN** 배경 인페인팅 지원.
3. **통합 온디바이스 추론 백엔드 및 초해상도**: OCR과 이미지 초해상도(Real-ESRGAN / CUGAN)가 단일 백엔드 설정(`Auto`, `CoreML`, `DirectML`, `CUDA`, `OpenVINO`, `Vulkan`, `XNNPACK`, `NNAPI`, CPU 자동 폴백)과 Worker Isolate 격리를 공유합니다.
4. **LAN 기기 간 협업(LAN Sharing v2) 및 연산 공유**: mDNS/Bonsoir 페어링, 암호화된 신뢰 자격 증명, 읽기 진행률/기록/북마크/설정 동기화, 캐시 이미지 전송 및 LAN 내 연산 위임 지원.
5. **리더, 캐시 및 네트워크 안정성**: 스마트 디스크 캐시 용량 제한, 디코딩 없는 프리페치 큐, 지연 이미지 재시도, 도메인별 속도 제한(`429`/`509`) 감지 및 시스템 프록시 변화 자동 감지.

---

## 다운로드 및 설치

[GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases)에서 플랫폼별 빌드를 내려받을 수 있습니다:

- **Android**: 기기 아키텍처(`arm64-v8a`, `armeabi-v7a`, `x86_64`)에 맞는 `.apk` 설치.
- **iOS**: `.ipa` 다운로드 후 AltStore, SideStore, Sideloadly 등으로 서명하여 설치.
- **macOS**: `.dmg`를 열어 Applications 폴더로 이동(실행 제한 시 *시스템 설정 → 개인정보 보호 및 보안*에서 허용).
- **Windows**: `JHenTai_<version>_Windows.zip` 압축 해제 후 `jhentai.exe` 실행.
- **Linux**: 아키텍처(`x64` 또는 `arm64`)에 맞는 `.deb` 패키지 설치(`webkit2gtk-4.1` 필요할 수 있음).

> 프록시 사용 시 **설정 → 네트워크 → 프록시**에서 구성하세요.

---

## 소스 빌드

1. [Flutter](https://docs.flutter.dev/get-started/install) (`3.50.x`, Dart SDK `>=3.13.0 <4.0.0`) 설치.
2. `flutter pub get` 실행 후 대상 플랫폼에 맞게 `flutter run` / `flutter build` 실행.

---

## 감사 및 라이선스

- **원본 프로젝트**: [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **기여자**: [FEhViewer](https://github.com/honjow/FEhViewer), [EhPanda](https://github.com/tatsuz0u/EhPanda), [EhViewer](https://gitlab.com/NekoInverter/EhViewer), [EhTagTranslation](https://github.com/EhTagTranslation/Database) 및 원본 JHenTai 모든 기여자·번역가.
- **라이선스**: [Apache License 2.0](LICENSE)

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart' hide Response;
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart';

import '../engine/download/app_download_proxy.dart';
import '../engine/download/download_engine.dart';
import '../engine/download/download_files.dart';
import '../engine/download/selecting_download_engine.dart';
import 'onnx_runtime.dart';

enum OnnxModelSource { modelScope, huggingFace, github, gitee }

extension OnnxModelSourceLabel on OnnxModelSource {
  String get displayName => switch (this) {
    OnnxModelSource.modelScope => 'ModelScope',
    OnnxModelSource.huggingFace => 'Hugging Face',
    OnnxModelSource.github => 'GitHub',
    OnnxModelSource.gitee => 'Gitee',
  };
}

enum OnnxModelInstallState { notInstalled, validating, ready, invalid }

/// Versioned, integrity-checked model storage shared by every AI Core domain.
///
/// A model becomes runnable only after every file has the exact manifest size
/// and SHA-256. Downloads are serialized, bounded, staged in a temporary
/// directory, and published by directory rename. A verified marker makes UI
/// readiness checks cheap without weakening the initial validation.
class OnnxModelStore extends GetxController {
  OnnxModelStore._();

  static final OnnxModelStore instance = OnnxModelStore._();

  static const String ocrManifestId = 'rapidocr-ppocrv6-small-multilingual';

  /// Lighter OCR tier of the same PP-OCRv6 family: a reduced dictionary and
  /// smaller det/rec networks — fastest and smallest, lower accuracy on
  /// complex glyphs.
  static const String ocrTinyManifestId = 'rapidocr-ppocrv6-tiny-multilingual';

  static const String superResolutionManifestId = 'realesrgan-x4plus-anime-6b';

  /// Lighter tier of the same anime model family (4 blocks x 32 features vs
  /// 6 x 64), x4, identical [0,1] RGB contract — a fast/light anime preset.
  static const String superResolutionFastManifestId =
      'realesrgan-x4plus-anime-4b32f';

  /// Ultra-lightweight SPAN x4 super-resolution model (1.7 MB, opset 17).
  static const String spanX4ManifestId = 'span-x4-nomosuni';

  static const String miganInpaintManifestId = 'migan-pipeline-v2';
  static const String bigLamaInt8InpaintManifestId = 'biglama-int8';
  static const String adaptive3dLutManifestId = 'image-adaptive-3dlut';
  static const String hdrtvnetManifestId = 'hdrtvnet-pp';
  static const String ctdDetectionManifestId = 'comic-text-detector-beta-0.3';
  static const String ppocrDetDetectionManifestId =
      'ppocr-v6-det-small-detection';
  static const String bubbleSegmentationManifestId =
      'manga109-segmentation-bubble-onnx';
  static const String asrWhisperTinyManifestId = 'whisper-tiny-int8';

  static const List<OnnxModelManifest> manifests = [
    OnnxModelManifest(
      id: ocrManifestId,
      kind: 'ocr',
      version: 'RapidOCR-v3.9.2-PP-OCRv6-small',
      displayName: 'RapidOCR · PP-OCRv6 small（多语言）',
      description: 'onnxModelDescRapidOcrSmall',
      licenseName: 'Apache-2.0',
      licenseUrl: 'https://github.com/RapidAI/RapidOCR/blob/main/LICENSE',
      sourceProjectUrl: 'https://github.com/RapidAI/RapidOCR',
      files: [
        OnnxModelFile(
          id: 'det',
          fileName: 'PP-OCRv6_det_small.onnx',
          sha256:
              '090f04abcd9d9a7498bc4ebf677e4cb9bdce1fe4197ddb7e529f1ef44e1ff94f',
          sizeBytes: 9929594,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv6/det/PP-OCRv6_det_small.onnx',
          },
        ),
        OnnxModelFile(
          id: 'rec',
          fileName: 'PP-OCRv6_rec_small.onnx',
          sha256:
              '6f327246b50388f3c176ae304bd95767ea6dc0c9ae92153ef8cbe210b3c14884',
          sizeBytes: 21234383,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv6/rec/PP-OCRv6_rec_small.onnx',
          },
        ),
        OnnxModelFile(
          id: 'cls',
          fileName: 'ch_ppocr_mobile_v2.0_cls_mobile.onnx',
          sha256:
              'e47acedf663230f8863ff1ab0e64dd2d82b838fceb5957146dab185a89d6215c',
          sizeBytes: 585532,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv4/cls/ch_ppocr_mobile_v2.0_cls_mobile.onnx',
          },
        ),
        OnnxModelFile(
          id: 'dict',
          fileName: 'ppocrv6_dict.txt',
          sha256:
              'b5f2bfe2bdd9448429e3e82b51c789775d9b42f2403d082b00662eb77e401c5d',
          sizeBytes: 74947,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/paddle/PP-OCRv6/rec/PP-OCRv6_rec_small/ppocrv6_dict.txt',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: ocrTinyManifestId,
      kind: 'ocr',
      version: 'RapidOCR-v3.9.2-PP-OCRv6-tiny',
      displayName: 'RapidOCR · PP-OCRv6 tiny（轻量·多语言）',
      description: 'onnxModelDescRapidOcrTiny',
      licenseName: 'Apache-2.0',
      licenseUrl: 'https://github.com/RapidAI/RapidOCR/blob/main/LICENSE',
      sourceProjectUrl: 'https://github.com/RapidAI/RapidOCR',
      files: [
        OnnxModelFile(
          id: 'det',
          fileName: 'PP-OCRv6_det_tiny.onnx',
          sha256:
              'f42c0fbd294d95eac1a550e131b277dac97462c8025fa4b6c3cec1b7894bd3d5',
          sizeBytes: 1829618,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv6/det/PP-OCRv6_det_tiny.onnx',
          },
        ),
        OnnxModelFile(
          id: 'rec',
          fileName: 'PP-OCRv6_rec_tiny.onnx',
          sha256:
              'e16e242de5937ad92609223f19bc2aff3727ee40b095f996907c24749bad251b',
          sizeBytes: 4489813,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv6/rec/PP-OCRv6_rec_tiny.onnx',
          },
        ),
        OnnxModelFile(
          id: 'cls',
          fileName: 'ch_ppocr_mobile_v2.0_cls_mobile.onnx',
          sha256:
              'e47acedf663230f8863ff1ab0e64dd2d82b838fceb5957146dab185a89d6215c',
          sizeBytes: 585532,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv4/cls/ch_ppocr_mobile_v2.0_cls_mobile.onnx',
          },
        ),
        OnnxModelFile(
          id: 'dict',
          fileName: 'ppocrv6_tiny_dict.txt',
          sha256:
              'c5cbe34ef40c29c4df07ed012bf96569cb69a2d2a01a07027e9f13cb832bd9cd',
          sizeBytes: 27156,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/paddle/PP-OCRv6/rec/PP-OCRv6_rec_tiny/ppocrv6_tiny_dict.txt',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: superResolutionManifestId,
      kind: 'superResolution',
      architecture: 'CNN',
      version: 'Real-ESRGAN-v0.2.2.4-onnx-deepghs-35e0ed8',
      displayName: 'Real-ESRGAN x4plus-anime-6B',
      description: 'onnxModelDescRealEsrgan6B',
      licenseName: 'BSD-3-Clause',
      licenseUrl: 'https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE',
      sourceProjectUrl: 'https://github.com/xinntao/Real-ESRGAN',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'RealESRGAN_x4plus_anime_6B.onnx',
          sha256:
              '2648cab4c4343541c1aa291c6754e9e8edbe7a813fffc2a677423dd12cb6b7f7',
          sizeBytes: 17906556,
          urls: {
            // ModelScope first so domestic downloads work out of the box; the
            // byte-identical HuggingFace copy stays as a fallback source.
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/deepghs/imgutils-models/resolve/master/real_esrgan/RealESRGAN_x4plus_anime_6B.onnx',
            OnnxModelSource.huggingFace:
                'https://huggingface.co/deepghs/imgutils-models/resolve/main/real_esrgan/RealESRGAN_x4plus_anime_6B.onnx?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: superResolutionFastManifestId,
      kind: 'superResolution',
      architecture: 'CNN',
      version: 'Real-ESRGAN-v0.2.5.0-anime-4B32F',
      displayName: 'Real-ESRGAN anime 4B32F（快速档）',
      description: 'onnxModelDescRealEsrgan4B32F',
      licenseName: 'BSD-3-Clause',
      licenseUrl: 'https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE',
      sourceProjectUrl: 'https://github.com/xinntao/Real-ESRGAN',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'RealESRGAN_x4plus_anime_4B32F.onnx',
          sha256:
              '2208c7ae8db793330abf1248fbce15585ad317e921c456265572836b92926c9a',
          sizeBytes: 5156099,
          urls: {
            // ModelScope first so domestic downloads work out of the box; the
            // byte-identical HuggingFace copy stays as a fallback source.
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/deepghs/imgutils-models/resolve/master/real_esrgan/RealESRGAN_x4plus_anime_4B32F.onnx',
            OnnxModelSource.huggingFace:
                'https://huggingface.co/deepghs/imgutils-models/resolve/main/real_esrgan/RealESRGAN_x4plus_anime_4B32F.onnx?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: spanX4ManifestId,
      kind: 'superResolution',
      architecture: 'SPAN',
      version: 'NomosUni-SPAN-x4-fp32-opset17',
      displayName: 'SPAN x4 · NomosUni (超轻量高速)',
      description: '1.7 MB · 低分辨率老图 / 高压缩网图（4 倍，ModelScope 直连）',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosUni_span_multijpg_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosUni_span_multijpg_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4xNomosUni_span_multijpg_fp32_opset17.onnx',
          sizeBytes: 1717409,
          sha256:
              'a435b009109e72c50ce95927dab0a6dde63e594cf57ba5a18ba63da67355698a',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/4xNomosUni_span_multijpg_fp32_opset17/resolve/master/4xNomosUni_span_multijpg_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    // HAT (Hybrid Attention Transformer — desktop host quality tier)
    OnnxModelManifest(
      id: 'hat-s-nomos8k-x4',
      kind: 'superResolution',
      architecture: 'HAT',
      scale: 4,
      version: 'Nomos8kSCHAT-S-fp32-opset17',
      displayName: 'Nomos8k HAT-S (x4)',
      description: '111 MB · 画集、高精度 CG（主机推荐）',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomos8kSCHAT-S_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomos8kSCHAT-S_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4xNomos8kSCHAT-S_fp32_opset17.onnx',
          sizeBytes: 116353993,
          sha256:
              '13a11e6fcde018402a742d088f957a10c5347d769996e0d37b3e39a8699c6882',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/4xNomos8kSCHAT-S_fp32_opset17/resolve/master/4xNomos8kSCHAT-S_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'hat-l-nomos8k-x4',
      kind: 'superResolution',
      architecture: 'HAT',
      scale: 4,
      version: 'Nomos8kHAT-L-otf-fp32-opset17',
      displayName: 'Nomos8k HAT-L (x4)',
      description: '304 MB · 顶级画集与精细插画（仅建议桌面主机）',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomos8kHAT-L_otf_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomos8kHAT-L_otf_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4xNomos8kHAT-L_otf_fp32_opset17.onnx',
          sizeBytes: 319037798,
          sha256:
              'fa7091cf780af277f446a21f73928e9a177d37d4b703c53c5ad9f772535a1862',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/4xNomos8kHAT-L_otf_fp32_opset17/resolve/master/4xNomos8kHAT-L_otf_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    // DAT / DAT2 (Dual Aggregation Transformer)
    OnnxModelManifest(
      id: 'dat2-evangelion-x2',
      kind: 'superResolution',
      architecture: 'DAT',
      scale: 2,
      version: 'Evangelion-DAT2-fp32-op17',
      displayName: 'Evangelion DAT2 (x2)',
      description: '45.9 MB · 动漫、彩漫、二次元 CG / 插画',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/2xEvangelion_dat2_fp32_op17_optim',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/2xEvangelion_dat2_fp32_op17_optim',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2xEvangelion_dat2_fp32_op17_optim.onnx',
          sizeBytes: 48169592,
          sha256:
              '6ad7486778754a710fa3a3acf0f53cce395561119d4b67500245feb7f9ad5f33',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/2xEvangelion_dat2_fp32_op17_optim/resolve/master/2xEvangelion_dat2_fp32_op17_optim.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'dat2-nomosuni-multijpg-x4',
      kind: 'superResolution',
      architecture: 'DAT',
      scale: 4,
      version: 'NomosUniDAT2-multijpg-fp32-opset17',
      displayName: 'NomosUni DAT2 MultiJPG (x4)',
      description: '46.5 MB · 高压缩扫描图、网图、复杂纹理修复',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosUniDAT2_multijpg_ldl_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosUniDAT2_multijpg_ldl_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4xNomosUniDAT2_multijpg_ldl_fp32_opset17.onnx',
          sizeBytes: 48752245,
          sha256:
              'd40110d49c940d9a9dbccde029b02d56eaea442461f0edf74f3750e9b96257a9',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/4xNomosUniDAT2_multijpg_ldl_fp32_opset17/resolve/master/4xNomosUniDAT2_multijpg_ldl_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    // PLKSR (Balanced tier)
    OnnxModelManifest(
      id: 'plksr-nomoswebphoto-x4',
      kind: 'superResolution',
      architecture: 'PLKSR',
      scale: 4,
      version: 'NomosWebPhoto-RealPLKSR-fp32-opset17',
      displayName: 'NomosWebPhoto RealPLKSR (x4)',
      description: '28.4 MB · 写实画集、同人本扫描、混合图文',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosWebPhoto_RealPLKSR_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/4xNomosWebPhoto_RealPLKSR_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4xNomosWebPhoto_RealPLKSR_fp32_opset17.onnx',
          sizeBytes: 29805849,
          sha256:
              '146669e66cd3b22a4b97b0cf83f9bb2bcf20cd4ffd51fe76f91b95a4a8002df6',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/4xNomosWebPhoto_RealPLKSR_fp32_opset17/resolve/master/4xNomosWebPhoto_RealPLKSR_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    // SPAN (On-device recommended fast tier)
    OnnxModelManifest(
      id: 'span-hfa2k-x2',
      kind: 'superResolution',
      architecture: 'SPAN',
      scale: 2,
      version: 'HFA2kSPAN-fp32-opset17',
      displayName: 'HFA2k SPAN (x2)',
      description: '1.6 MB · 干净二次元 CG、插画、高清彩漫',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/2xHFA2kSPAN_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/2xHFA2kSPAN_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2xHFA2kSPAN_fp32_opset17.onnx',
          sizeBytes: 1655053,
          sha256:
              'c2a18389b5dbf67fd83825db076d88c6d0b0a52974d974dd1c32e7fa50e1558b',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/2xHFA2kSPAN_fp32_opset17/resolve/master/2xHFA2kSPAN_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'span-hfa2k-ludvae-x2',
      kind: 'superResolution',
      architecture: 'SPAN',
      scale: 2,
      version: 'HFA2k-LUDVAE-SPAN-fp32-opset17',
      displayName: 'HFA2k LUDVAE SPAN (x2)',
      description: '1.6 MB · 柔和光影 CG、彩漫、视觉小说',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/2xHFA2k_LUDVAE_SPAN_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/2xHFA2k_LUDVAE_SPAN_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2xHFA2k_LUDVAE_SPAN_fp32_opset17.onnx',
          sizeBytes: 1655053,
          sha256:
              '9302e8bdacfb66da0c83d6121cb55b39f34341896fc6b7141133640f9c0f85b4',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/2xHFA2k_LUDVAE_SPAN_fp32_opset17/resolve/master/2xHFA2k_LUDVAE_SPAN_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'span-nomosuni-x2',
      kind: 'superResolution',
      architecture: 'SPAN',
      scale: 2,
      version: 'NomosUni-SPAN-x2-fp32-opset17',
      displayName: 'NomosUni SPAN MultiJPG (x2)',
      description: '1.6 MB · 中轻度压缩漫画 / 扫描图去 JPEG 噪点',
      licenseName: 'CC0-1.0',
      licenseUrl:
          'https://www.modelscope.cn/models/nesaorg/2xNomosUni_span_multijpg_fp32_opset17',
      sourceProjectUrl:
          'https://www.modelscope.cn/models/nesaorg/2xNomosUni_span_multijpg_fp32_opset17',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2xNomosUni_span_multijpg_fp32_opset17.onnx',
          sizeBytes: 1655053,
          sha256:
              '4c088922fcb40584a95a1b98009e3042a61ada46f237a9e72e8a2ed127832004',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/nesaorg/2xNomosUni_span_multijpg_fp32_opset17/resolve/master/2xNomosUni_span_multijpg_fp32_opset17.onnx',
          },
        ),
      ],
    ),
    // CNN (Ultra-fast & manga halftone specialists)
    OnnxModelManifest(
      id: 'animejanai-v2-suc-x2',
      kind: 'superResolution',
      architecture: 'CNN',
      scale: 2,
      version: 'AnimeJaNai-V2-SUC-100k-op18',
      displayName: 'AnimeJaNai V2 SuperUltraCompact (x2)',
      description: '0.18 MB · 移动端实时翻页超分、彩漫线条极速增强',
      licenseName: 'MIT',
      licenseUrl:
          'https://www.modelscope.cn/models/OndeviceKit/ondevice-kit-superres',
      sourceProjectUrl: 'https://github.com/the-database/mpv-AnimeJaNai',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2x_AnimeJaNai_V2_SuperUltraCompact_100k_op18_clamp.onnx',
          sizeBytes: 185002,
          sha256:
              '3ec10bbfddfe5bbbb2ed16a745e5752b8aa42d1839fc988649c90237d5d67aaf',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/OndeviceKit/ondevice-kit-superres/resolve/master/2x_AnimeJaNai_V2_SuperUltraCompact_100k_op18_clamp.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'realcugan-pro-conservative-x2',
      kind: 'superResolution',
      architecture: 'CNN',
      scale: 2,
      version: 'RealCUGAN-pro-conservative-2x-op18',
      displayName: 'Real-CUGAN Pro Conservative (x2)',
      description: '4.9 MB · 黑白日漫正文、细网点保真',
      licenseName: 'MIT',
      licenseUrl:
          'https://www.modelscope.cn/models/OndeviceKit/ondevice-kit-superres',
      sourceProjectUrl: 'https://github.com/bilibili/ailab',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'cugan_pro-conservative-up2x_op18_clamp_colorfix.onnx',
          sizeBytes: 5164960,
          sha256:
              '72ed47c1b049092529285610efb69452d71c9ae408b1779d1320a0830f033f42',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/OndeviceKit/ondevice-kit-superres/resolve/master/cugan_pro-conservative-up2x_op18_clamp_colorfix.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'mangajanai-v1-1600p-x2',
      kind: 'superResolution',
      architecture: 'CNN',
      scale: 2,
      version: 'MangaJaNai-V1-1600p-ESRGAN-90k',
      displayName: 'MangaJaNai V1 1600p (x2)',
      description: '64.1 MB · 黑白漫画正文与精细网点（2 倍，HF 镜像）',
      licenseName: 'MIT',
      licenseUrl: 'https://github.com/the-database/MangaJaNai',
      sourceProjectUrl: 'https://huggingface.co/haesslerian/MangaJaNai_V1_ONNX',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '2x_MangaJaNai_1600p_V1_ESRGAN_90k.onnx',
          sizeBytes: 67191396,
          sha256:
              '214a387e64a71c1e41751453269ee2ff1ee9f33b32429c615dc7ea91238d9ee0',
          urls: {
            OnnxModelSource.huggingFace:
                'https://hf-mirror.com/haesslerian/MangaJaNai_V1_ONNX/resolve/main/2x_MangaJaNai_1600p_V1_ESRGAN_90k.onnx?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: 'mangajanai-v1-1600p-x4',
      kind: 'superResolution',
      architecture: 'CNN',
      scale: 4,
      version: 'MangaJaNai-V1-1600p-ESRGAN-70k',
      displayName: 'MangaJaNai V1 1600p (x4)',
      description: '64.1 MB · 黑白漫画正文与精细网点（4 倍，HF 镜像）',
      licenseName: 'MIT',
      licenseUrl: 'https://github.com/the-database/MangaJaNai',
      sourceProjectUrl: 'https://huggingface.co/haesslerian/MangaJaNai_V1_ONNX',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: '4x_MangaJaNai_1600p_V1_ESRGAN_70k.onnx',
          sizeBytes: 67167193,
          sha256:
              '96889eba011e903e8fe9927ca44aaa51c6452774328cfdd253906e516f37d4e0',
          urls: {
            OnnxModelSource.huggingFace:
                'https://hf-mirror.com/haesslerian/MangaJaNai_V1_ONNX/resolve/main/4x_MangaJaNai_1600p_V1_ESRGAN_70k.onnx?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: bubbleSegmentationManifestId,
      kind: 'detection',
      version: 'NeuronCState-2026-08-12',
      displayName: 'Manga109 Speech Bubble Segmentation',
      description: 'Manga109 YOLO11 speech-bubble instance segmentation.',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://huggingface.co/NeuronCState/manga109-segmentation-bubble-onnx',
      sourceProjectUrl:
          'https://huggingface.co/NeuronCState/manga109-segmentation-bubble-onnx',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'best.onnx',
          sizeBytes: 12509314,
          sha256:
              '760146a01c3e9f547bc271751bedacd30ae973bfa043dd7761069be7ae0b1336',
          urls: {
            OnnxModelSource.huggingFace:
                'https://huggingface.co/NeuronCState/manga109-segmentation-bubble-onnx/resolve/main/best.onnx?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: ctdDetectionManifestId,
      kind: 'detection',
      version: 'beta-0.3-2022-04-23',
      displayName: 'Comic Text Detector · CTD',
      description: 'onnxModelDescComicTextDetector',
      // The model is downloaded at runtime and is never bundled into the
      // Apache-2.0 application. Keep the upstream copyleft terms visible.
      licenseName: 'GPL-3.0-only (runtime download)',
      licenseUrl:
          'https://github.com/dmMaze/comic-text-detector/blob/master/LICENSE',
      sourceProjectUrl: 'https://github.com/dmMaze/comic-text-detector',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'comictextdetector.pt.onnx',
          sizeBytes: 94669756,
          sha256:
              '1a86ace74961413cbd650002e7bb4dcec4980ffa21b2f19b86933372071d718f',
          urls: {
            OnnxModelSource.github:
                'https://github.com/zyddnys/manga-image-translator/releases/download/beta-0.3/comictextdetector.pt.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: ppocrDetDetectionManifestId,
      kind: 'detection',
      version: 'RapidOCR-v3.9.2-PP-OCRv6-small',
      displayName: 'PP-OCRv6 det small（轻量文字检测）',
      description: 'onnxModelDescPpocrDetSmall',
      licenseName: 'Apache-2.0',
      licenseUrl: 'https://github.com/RapidAI/RapidOCR/blob/main/LICENSE',
      sourceProjectUrl: 'https://github.com/RapidAI/RapidOCR',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'PP-OCRv6_det_small.onnx',
          sha256:
              '090f04abcd9d9a7498bc4ebf677e4cb9bdce1fe4197ddb7e529f1ef44e1ff94f',
          sizeBytes: 9929594,
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/RapidAI/RapidOCR/resolve/v3.9.2/onnx/PP-OCRv6/det/PP-OCRv6_det_small.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: miganInpaintManifestId,
      kind: 'inpaint',
      // ModelScope API revision 78aada3f; artifact SHA-256 is pinned below.
      version: 'ModelScope-master-78aada3f',
      displayName: 'MI-GAN Pipeline V2（文字背景修复）',
      description: 'Verified ModelScope MI-GAN ONNX pipeline.',
      // The model card README declares Apache-2.0 while the structured
      // ModelScope license fields are empty. Keep that uncertainty visible.
      licenseName: 'Apache-2.0 (ModelScope README; metadata unset)',
      licenseUrl: 'https://www.modelscope.cn/models/phodit/migan-pipeline-v2',
      sourceProjectUrl: 'https://github.com/lxfater/inpaint-web',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'migan_pipeline_v2.onnx',
          sizeBytes: 28079181,
          sha256:
              '6f1f3530a1a2324b19752018ce756088b07973cda8d7d890034ace5c8a48c40b',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/phodit/migan-pipeline-v2/resolve/master/migan_pipeline_v2.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: bigLamaInt8InpaintManifestId,
      kind: 'inpaint',
      version: 'Feng94-agit-sqrtmid-int8',
      displayName: 'Big-LaMa INT8（高质量文字背景修复）',
      description: '62.7 MB · Big-LaMa 静态 INT8 量化修复模型（ModelScope），彩页与网点还原更佳',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://www.modelscope.cn/models/Feng94/video-subtitle-removal-int8',
      sourceProjectUrl:
          'https://huggingface.co/AUXOUT-TEAM/agit-lama-inpainting',
      files: [
        OnnxModelFile(
          id: 'model',
          fileName: 'agit-sqrtmid.onnx',
          sizeBytes: 65722413,
          sha256:
              '5075643b6d700eb318994be7a7d6b350e44bf28a0631a25b66ce56f79c94d670',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/Feng94/video-subtitle-removal-int8/resolve/master/agit-sqrtmid.onnx',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: adaptive3dLutManifestId,
      kind: 'colorEnhancement',
      version: 'square-zero-labs-srgb-2026-07',
      displayName: 'Image-Adaptive 3D LUT（色彩与明暗增强）',
      description: '2.3 MB · 自适应 3D 色彩查找表（Apache-2.0），实时优化彩图明暗与饱和度',
      licenseName: 'Apache-2.0',
      licenseUrl:
          'https://huggingface.co/square-zero-labs/image_adaptive_3dlut',
      sourceProjectUrl: 'https://github.com/HuiZeng/Image-Adaptive-3DLUT',
      files: [
        OnnxModelFile(
          id: 'classifier',
          fileName: 'image_adaptive_3dlut_classifier_srgb.onnx',
          sizeBytes: 1084765,
          sha256:
              '8f29f082017c1864de6757b1f180c5cae6c1bff087163926305c03db5a403de9',
          urls: {
            OnnxModelSource.huggingFace:
                'https://hf-mirror.com/square-zero-labs/image_adaptive_3dlut/resolve/main/image_adaptive_3dlut_classifier_srgb.onnx?download=true',
          },
        ),
        OnnxModelFile(
          id: 'luts',
          fileName: 'image_adaptive_3dlut_luts_srgb.bin',
          sizeBytes: 1293756,
          sha256:
              '6df8549b6e5ccce9a6f93ef1799b5b1020e7b4426746ddbc5ca17685046dbe2d',
          urls: {
            OnnxModelSource.huggingFace:
                'https://hf-mirror.com/square-zero-labs/image_adaptive_3dlut/resolve/main/image_adaptive_3dlut_luts_srgb.bin?download=true',
          },
        ),
      ],
    ),
    OnnxModelManifest(
      id: asrWhisperTinyManifestId,
      kind: 'asr',
      version: 'openai-whisper-tiny-hybrid-int8',
      displayName: 'Whisper Tiny INT8（参考音频转写）',
      description: '端侧多语言轻量语音转写模型（~64 MB），用于自动识别参考音频文本',
      licenseName: 'MIT',
      licenseUrl: 'https://github.com/openai/whisper/blob/main/LICENSE',
      sourceProjectUrl: 'https://huggingface.co/onnx-community/whisper-tiny',
      files: [
        OnnxModelFile(
          id: 'encoder',
          fileName: 'encoder_model.onnx',
          sizeBytes: 32904992,
          sha256:
              '6642befb640f950d4a8cbbd17834d59e7e75f575b81ccf213e06b050623ab1dd',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/onnx-community/whisper-tiny/resolve/master/onnx/encoder_model.onnx',
            OnnxModelSource.huggingFace:
                'https://huggingface.co/onnx-community/whisper-tiny/resolve/main/onnx/encoder_model.onnx',
          },
        ),
        OnnxModelFile(
          id: 'decoder',
          fileName: 'decoder_model_int8.onnx',
          sizeBytes: 30461071,
          sha256:
              '2a160a2a5ccf901f83aa4d4ceec580a269bd2cec582871e0816e98c610594f12',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/onnx-community/whisper-tiny/resolve/master/onnx/decoder_model_int8.onnx',
            OnnxModelSource.huggingFace:
                'https://huggingface.co/onnx-community/whisper-tiny/resolve/main/onnx/decoder_model_int8.onnx',
          },
        ),
        OnnxModelFile(
          id: 'vocab',
          fileName: 'vocab.json',
          sizeBytes: 1036584,
          sha256:
              '50d6a919f0a0601d56a04eb583c780d18553aa388254ba3158eb6a00f13e2c1a',
          urls: {
            OnnxModelSource.modelScope:
                'https://www.modelscope.cn/models/onnx-community/whisper-tiny/resolve/master/vocab.json',
            OnnxModelSource.huggingFace:
                'https://huggingface.co/onnx-community/whisper-tiny/resolve/main/vocab.json',
          },
        ),
      ],
    ),
  ];

  final Rx<LoadingState> downloadState = LoadingState.idle.obs;
  final RxString downloadProgress = ''.obs;
  final RxnString downloadingManifestId = RxnString();
  final RxnString downloadingFileId = RxnString();
  final RxnString lastError = RxnString();

  /// Called when a model finishes downloading and passes verification.
  void Function(String manifestId)? onModelInstalled;
  final RxMap<String, OnnxModelInstallState> installStates =
      <String, OnnxModelInstallState>{}.obs;
  final RxMap<String, OnnxModelSource> selectedSources =
      <String, OnnxModelSource>{}.obs;

  /// Replaced by tests.
  @visibleForTesting
  DownloadEngine engine = SelectingDownloadEngine.shared;

  @visibleForTesting
  Directory? rootOverride;

  final Map<String, Future<void>> _activeDownloads = <String, Future<void>>{};
  final Map<String, CancelToken> _downloadCancelTokens =
      <String, CancelToken>{};

  Directory rootDir() =>
      rootOverride ??
      Directory(join(pathService.jhOcrModelDir.path, 'onnx'));

  /// Stable, so an interrupted download resumes on the next attempt.
  Directory _stagingDir(String manifestId) =>
      Directory(join(rootDir().path, '.$manifestId.staging'));

  Directory manifestDir(String manifestId) =>
      Directory(join(rootDir().path, manifestId));

  OnnxModelManifest? manifestOf(String manifestId) {
    for (final OnnxModelManifest manifest in manifests) {
      if (manifest.id == manifestId) {
        return manifest;
      }
    }
    return null;
  }

  /// All manifests of [kind] (e.g. 'superResolution'), in catalog order — the
  /// list a model picker offers.
  List<OnnxModelManifest> manifestsOfKind(String kind) => manifests
      .where((OnnxModelManifest manifest) => manifest.kind == kind)
      .toList();

  int superResolutionScaleFor(String manifestId) =>
      manifestOf(manifestId)?.scale ?? 4;

  List<OnnxModelSource> availableSources(String manifestId) =>
      manifestOf(manifestId)?.availableSources ?? const [];

  OnnxModelSource preferredSource(
    String manifestId, {
    OnnxModelSource? requested,
  }) {
    final List<OnnxModelSource> sources = availableSources(manifestId);
    if (requested != null && sources.contains(requested)) {
      return requested;
    }
    final OnnxModelSource? selected = selectedSources[manifestId];
    if (selected != null && sources.contains(selected)) {
      return selected;
    }
    if (sources.isEmpty) {
      throw StateError('no model source for $manifestId');
    }
    if (sources.contains(OnnxModelSource.modelScope)) {
      return OnnxModelSource.modelScope;
    }
    return sources.first;
  }

  void selectSource(String manifestId, OnnxModelSource source) {
    if (!availableSources(manifestId).contains(source)) {
      return;
    }
    selectedSources[manifestId] = source;
    update();
  }

  bool isManifestDownloaded(String manifestId) {
    final OnnxModelManifest? manifest = manifestOf(manifestId);
    if (manifest == null) {
      return false;
    }
    if (installStates[manifestId] == OnnxModelInstallState.invalid ||
        installStates[manifestId] == OnnxModelInstallState.validating) {
      return false;
    }
    final Directory dir = manifestDir(manifestId);
    final File marker = File(join(dir.path, '.verified.json'));
    if (!marker.existsSync()) {
      return false;
    }
    try {
      final Map<String, dynamic> data =
          jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
      if (data['id'] != manifest.id || data['version'] != manifest.version) {
        return false;
      }
      final Map<String, dynamic> hashes = Map<String, dynamic>.from(
        data['sha256'] as Map? ?? const {},
      );
      for (final OnnxModelFile file in manifest.files) {
        final File installed = File(join(dir.path, file.fileName));
        if (!installed.existsSync() ||
            installed.lengthSync() != file.sizeBytes ||
            hashes[file.id] != file.sha256) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Expected local ONNX file path for user-supplied HDRTVNet / HDRTVNet++
  /// weights (Full edition only).
  String hdrtvnetModelFilePath() =>
      join(manifestDir(hdrtvnetManifestId).path, 'hdrtvnetpp.onnx');

  Map<String, String>? manifestFilePaths(String manifestId) {
    final OnnxModelManifest? manifest = manifestOf(manifestId);
    if (manifest == null || !isManifestDownloaded(manifestId)) {
      return null;
    }
    final Directory dir = manifestDir(manifestId);
    return {
      for (final OnnxModelFile file in manifest.files)
        file.id: join(dir.path, file.fileName),
    };
  }

  String? filePath(String manifestId, String fileId) =>
      manifestFilePaths(manifestId)?[fileId];

  String? fingerprintOf(String manifestId) =>
      manifestOf(manifestId)?.fingerprint;

  /// Without [force], files unchanged since their last check are not hashed
  /// again.
  Future<void> refreshInstalledState({bool force = false}) async {
    for (final OnnxModelManifest manifest in manifests) {
      await validateManifest(manifest.id, force: force);
    }
  }

  Future<bool> validateManifest(String manifestId, {bool force = false}) async {
    final OnnxModelManifest? manifest = manifestOf(manifestId);
    if (manifest == null) {
      return false;
    }
    final Directory dir = manifestDir(manifestId);
    if (!await dir.exists()) {
      installStates[manifestId] = OnnxModelInstallState.notInstalled;
      update();
      return false;
    }
    if (!force && await _unchangedSinceVerified(dir, manifest)) {
      installStates[manifestId] = OnnxModelInstallState.ready;
      update();
      return true;
    }
    installStates[manifestId] = OnnxModelInstallState.validating;
    update();
    try {
      for (final OnnxModelFile file in manifest.files) {
        final File installed = File(join(dir.path, file.fileName));
        if (!await installed.exists() ||
            await installed.length() != file.sizeBytes ||
            await _sha256Of(installed) != file.sha256) {
          installStates[manifestId] = OnnxModelInstallState.invalid;
          update();
          return false;
        }
      }
      await _writeVerifiedMarker(dir, manifest);
      installStates[manifestId] = OnnxModelInstallState.ready;
      update();
      return true;
    } catch (e, s) {
      log.error('validate ONNX manifest failed: $manifestId', e, s);
      installStates[manifestId] = OnnxModelInstallState.invalid;
      update();
      return false;
    }
  }

  /// [onProgress] reports bytes of the whole manifest, not of one file.
  Future<void> downloadManifest(
    String manifestId, {
    OnnxModelSource? source,
    void Function(String fileId, int receivedBytes, int totalBytes)? onProgress,
    void Function()? onVerifying,
  }) {
    final Future<void>? existing = _activeDownloads[manifestId];
    if (existing != null) {
      return existing;
    }
    final Future<void> task = _downloadManifest(
      manifestId,
      source: preferredSource(manifestId, requested: source),
      onProgress: onProgress,
      onVerifying: onVerifying,
    );
    _activeDownloads[manifestId] = task;
    return task.whenComplete(() {
      if (identical(_activeDownloads[manifestId], task)) {
        _activeDownloads.remove(manifestId);
      }
    });
  }

  Future<void> _downloadManifest(
    String manifestId, {
    required OnnxModelSource source,
    void Function(String fileId, int receivedBytes, int totalBytes)? onProgress,
    void Function()? onVerifying,
  }) async {
    final OnnxModelManifest? manifest = manifestOf(manifestId);
    if (manifest == null) {
      throw StateError('unknown ONNX model manifest: $manifestId');
    }
    if (!manifest.availableSources.contains(source)) {
      throw StateError(
        '${source.displayName} is not available for $manifestId',
      );
    }

    await rootDir().create(recursive: true);
    // Staging directories of earlier app versions can never be resumed.
    await for (final FileSystemEntity entry in rootDir().list()) {
      if (basename(entry.path).startsWith('.${manifest.id}.staging-')) {
        await entry.delete(recursive: true);
      }
    }
    final Directory staging = _stagingDir(manifest.id);
    await staging.create(recursive: true);
    final CancelToken cancelToken = CancelToken();
    _downloadCancelTokens[manifestId] = cancelToken;
    downloadState.value = LoadingState.loading;
    downloadingManifestId.value = manifestId;
    downloadProgress.value = '0%';
    lastError.value = null;
    update();

    try {
      int completedBytes = 0;
      final int totalBytes = manifest.totalBytes;
      for (final OnnxModelFile file in manifest.files) {
        downloadingFileId.value = file.id;
        update();
        await _downloadFile(
          file: file,
          url: Uri.parse(file.urls[source]!),
          target: File(join(staging.path, file.fileName)),
          cancelToken: cancelToken,
          onReceived: (int received) {
            final int overall = completedBytes + received;
            downloadProgress.value =
                '${(overall / totalBytes * 100).toStringAsFixed(1)}%';
            onProgress?.call(file.id, overall, totalBytes);
            update();
          },
          onVerifying: onVerifying,
        );
        completedBytes += file.sizeBytes;
      }

      await _writeVerifiedMarker(staging, manifest);
      final Directory destination = manifestDir(manifest.id);
      final Directory backup = Directory('${destination.path}.backup');
      await OnnxRuntime.instance.withPathsInvalidated<void>(
        manifest.files.map(
          (OnnxModelFile file) => join(destination.path, file.fileName),
        ),
        () async {
          if (await backup.exists()) {
            await backup.delete(recursive: true);
          }
          if (await destination.exists()) {
            await destination.rename(backup.path);
          }
          try {
            await staging.rename(destination.path);
            if (await backup.exists()) {
              await backup.delete(recursive: true);
            }
          } catch (_) {
            if (!await destination.exists() && await backup.exists()) {
              await backup.rename(destination.path);
            }
            rethrow;
          }
        },
      );
      installStates[manifestId] = OnnxModelInstallState.ready;
      downloadState.value = LoadingState.success;
      try {
        unawaited(lanSharingRuntime.refreshComputeCapabilities());
      } catch (_) {}
      try {
        onModelInstalled?.call(manifestId);
      } catch (_) {}
      log.info(
        'ONNX model installed: ${manifest.displayName} from ${source.displayName}',
      );
    } on DioException catch (e, s) {
      final String message = CancelToken.isCancel(e)
          ? 'download cancelled'
          : (e.message ?? e.toString());
      lastError.value = message;
      downloadState.value = LoadingState.error;
      log.error('ONNX model download failed: $manifestId', e, s);
      rethrow;
    } catch (e, s) {
      lastError.value = e.toString();
      downloadState.value = LoadingState.error;
      log.error('ONNX model download failed: $manifestId', e, s);
      rethrow;
    } finally {
      // Cancelling discards; other failures keep the data for resume.
      if (cancelToken.isCancelled && await staging.exists()) {
        await staging.delete(recursive: true);
      }
      if (identical(_downloadCancelTokens[manifestId], cancelToken)) {
        _downloadCancelTokens.remove(manifestId);
      }
      if (_downloadCancelTokens.isEmpty) {
        downloadingManifestId.value = null;
        downloadingFileId.value = null;
        if (downloadState.value == LoadingState.loading) {
          downloadState.value = LoadingState.idle;
        }
      } else {
        downloadingManifestId.value = _downloadCancelTokens.keys.first;
      }
      update();
    }
  }

  /// Downloads one file, verified against the manifest, into staging.
  Future<void> _downloadFile({
    required OnnxModelFile file,
    required Uri url,
    required File target,
    required CancelToken cancelToken,
    required void Function(int received) onReceived,
    void Function()? onVerifying,
  }) async {
    DioException cancelled() => DioException(
      requestOptions: RequestOptions(path: '$url'),
      type: DioExceptionType.cancel,
    );
    if (cancelToken.isCancelled) {
      throw cancelled();
    }
    final DownloadHandle handle = engine.start(
      DownloadRequest(
        uris: <Uri>[url],
        targetFile: target,
        proxy: appDownloadProxyFor(
          url,
          bypassProxy: url.host.toLowerCase().contains('modelscope.cn'),
        ),
        expectedSize: file.sizeBytes,
        sha256: file.sha256,
      ),
    );
    var finished = false;
    unawaited(
      cancelToken.whenCancel.then((_) async {
        if (!finished) {
          await handle.cancel();
        }
      }),
    );
    final StreamSubscription<DownloadProgress> subscription = handle.progress
        .listen((DownloadProgress progress) {
          onReceived(progress.receivedBytes);
          if (progress.status == DownloadStatus.verifying) {
            onVerifying?.call();
          }
        });
    try {
      await handle.result;
      onReceived(file.sizeBytes);
    } on DownloadCancelledException {
      throw cancelled();
    } on DownloadChecksumException catch (error) {
      throw StateError(
        'model integrity check failed for ${file.fileName}: ${error.message}',
      );
    } on DownloadHttpException catch (error) {
      final RequestOptions options = RequestOptions(path: '$url');
      throw DioException(
        requestOptions: options,
        response: Response<void>(
          requestOptions: options,
          statusCode: error.statusCode,
        ),
        type: DioExceptionType.badResponse,
        message: 'ONNX download failed for ${file.fileName}: ${error.message}',
      );
    } on DownloadException catch (error) {
      throw StateError(
        'ONNX download failed for ${file.fileName}: ${error.message}',
      );
    } finally {
      finished = true;
      await subscription.cancel();
    }
  }

  void cancelDownload([String? manifestId]) {
    if (manifestId != null) {
      _downloadCancelTokens[manifestId]?.cancel('cancelled by user');
      return;
    }
    for (final CancelToken token in _downloadCancelTokens.values.toList()) {
      token.cancel('cancelled by user');
    }
  }

  Future<void> deleteManifest(String manifestId) async {
    final Future<void>? active = _activeDownloads[manifestId];
    if (active != null) {
      cancelDownload(manifestId);
      try {
        await active;
      } catch (_) {}
    }
    final OnnxModelManifest? manifest = manifestOf(manifestId);
    final Directory dir = manifestDir(manifestId);
    final Directory staging = _stagingDir(manifestId);
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    if (manifest != null) {
      await OnnxRuntime.instance.withPathsInvalidated<void>(
        manifest.files.map(
          (OnnxModelFile file) => join(dir.path, file.fileName),
        ),
        () async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        },
      );
    } else if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    installStates[manifestId] = OnnxModelInstallState.notInstalled;
    try {
      unawaited(lanSharingRuntime.refreshComputeCapabilities());
    } catch (_) {}
    update();
  }

  Future<String> _sha256Of(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<bool> _unchangedSinceVerified(
    Directory dir,
    OnnxModelManifest manifest,
  ) async {
    try {
      final Map<String, dynamic> data =
          jsonDecode(
                await File(join(dir.path, '.verified.json')).readAsString(),
              )
              as Map<String, dynamic>;
      final Map<dynamic, dynamic> hashes = data['sha256'] as Map;
      final Map<dynamic, dynamic> stamps = data['stamps'] as Map;
      if (data['id'] != manifest.id || data['version'] != manifest.version) {
        return false;
      }
      for (final OnnxModelFile file in manifest.files) {
        final String? stamp = await fileStamp(
          File(join(dir.path, file.fileName)),
        );
        if (stamp == null ||
            stamp != stamps[file.id] ||
            hashes[file.id] != file.sha256) {
          return false;
        }
      }
      return true;
    } on Object {
      // Missing, damaged or older marker: check the files themselves.
      return false;
    }
  }

  Future<void> _writeVerifiedMarker(
    Directory dir,
    OnnxModelManifest manifest,
  ) async {
    final File marker = File(join(dir.path, '.verified.json'));
    final File temporary = File('${marker.path}.tmp');
    await temporary.writeAsString(
      jsonEncode({
        'id': manifest.id,
        'version': manifest.version,
        'sha256': {
          for (final OnnxModelFile file in manifest.files) file.id: file.sha256,
        },
        'stamps': {
          for (final OnnxModelFile file in manifest.files)
            file.id: await fileStamp(File(join(dir.path, file.fileName))),
        },
      }),
      flush: true,
    );
    if (await marker.exists()) {
      await marker.delete();
    }
    await temporary.rename(marker.path);
  }
}

class OnnxModelManifest {
  const OnnxModelManifest({
    required this.id,
    required this.kind,
    required this.version,
    required this.displayName,
    required this.description,
    required this.licenseName,
    required this.licenseUrl,
    required this.sourceProjectUrl,
    required this.files,
    this.scale = 4,
    this.architecture,
  });

  final String id;
  final String kind;
  final String version;
  final String displayName;

  /// i18n key describing how this tier differs from the others (speed, size,
  /// accuracy). Shown under the model name in the model picker.
  final String description;

  final String licenseName;
  final String licenseUrl;
  final String sourceProjectUrl;
  final List<OnnxModelFile> files;
  final int scale;
  final String? architecture;

  int get totalBytes => files.fold<int>(
    0,
    (int total, OnnxModelFile file) => total + file.sizeBytes,
  );

  String get fingerprint =>
      '$id@$version:${files.map((OnnxModelFile file) => file.sha256).join(':')}';

  List<OnnxModelSource> get availableSources => OnnxModelSource.values
      .where(
        (OnnxModelSource source) =>
            files.every((OnnxModelFile file) => file.urls.containsKey(source)),
      )
      .toList(growable: false);
}

class OnnxModelFile {
  const OnnxModelFile({
    required this.id,
    required this.fileName,
    required this.sha256,
    required this.sizeBytes,
    required this.urls,
  });

  final String id;
  final String fileName;
  final String sha256;
  final int sizeBytes;
  final Map<OnnxModelSource, String> urls;
}

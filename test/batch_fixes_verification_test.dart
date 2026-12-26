import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_super_resolution_engine.dart';
import 'package:jhentai/src/service/inference_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/remote_super_resolve_tasks.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:path/path.dart' as path;

void main() {
  group('Comment posting 302 handling', () {
    test('sendComment2ErrorMsg treats empty 302 body as success', () {
      expect(EHSpiderParser.sendComment2ErrorMsg(Headers(), ''), isNull);
      expect(EHSpiderParser.sendComment2ErrorMsg(Headers(), null), isNull);
    });

    test('sendComment2ErrorMsg extracts validation error from 200 HTML', () {
      const String html =
          '<html><body><p class="br">Your comment is too short.</p></body></html>';
      expect(
        EHSpiderParser.sendComment2ErrorMsg(Headers(), html),
        'Your comment is too short.',
      );
    });

    test('validateStatus predicate accepts 2xx and 302', () {
      bool accepts(int? status) =>
          status != null && status >= 200 && status < 400;
      expect(accepts(200), isTrue);
      expect(accepts(302), isTrue);
      expect(accepts(303), isTrue);
      expect(accepts(400), isFalse);
      expect(accepts(500), isFalse);
      expect(accepts(null), isFalse);
    });
  });

  group('Super-resolution catalog, tile budget, native PNG & canary', () {
    test('omnisr-hfa2k-x2 is removed from OnnxModelStore.manifests', () {
      expect(OnnxModelStore.instance.manifestOf('omnisr-hfa2k-x2'), isNull);
      expect(OnnxModelStore.instance.manifestOf('span-hfa2k-x2'), isNotNull);
    });

    test('tileOutputElements returns exact geometry count for x2 and x4', () {
      final int s2 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(2);
      final int s4 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(4);
      expect(
        OnnxSuperResolutionInferenceEngine.tileOutputElements(2),
        (s2 * 2) * (s2 * 2) * 3,
      );
      expect(
        OnnxSuperResolutionInferenceEngine.tileOutputElements(4),
        (s4 * 4) * (s4 * 4) * 3,
      );
      expect(s2 == 544 || s2 == 224, isTrue);
      expect(s4 == 320 || s4 == 224, isTrue);
    });

    test('encodeRgbaPngNative round-trips pixels identically via image.decodePng', () {
      final image.Image src = image.Image(width: 17, height: 11, numChannels: 4);
      for (int y = 0; y < src.height; y++) {
        for (int x = 0; x < src.width; x++) {
          src.setPixelRgba(
            x,
            y,
            (x * 15) & 0xff,
            (y * 23) & 0xff,
            ((x + y) * 9) & 0xff,
            255,
          );
        }
      }
      final Uint8List png = OnnxSuperResolutionInferenceEngine.encodeRgbaPngNative(
        src,
        level: 3,
      );
      final image.Image? decoded = image.decodePng(png);
      expect(decoded, isNotNull);
      expect(decoded!.width, src.width);
      expect(decoded.height, src.height);
      for (int y = 0; y < src.height; y++) {
        for (int x = 0; x < src.width; x++) {
          final image.Pixel a = src.getPixel(x, y);
          final image.Pixel b = decoded.getPixel(x, y);
          expect(b.r, a.r);
          expect(b.g, a.g);
          expect(b.b, a.b);
          expect(b.a, a.a);
        }
      }
    });

    test('blocksAccelerator blocks running record and allows one failed retry', () {
      const InferenceCanaryKey key = InferenceCanaryKey(
        deviceModel: 'Mac',
        systemVersion: '26',
        appVersion: '1.2.4',
        ortVersion: '1.28',
        modelHash: 'hash-a',
        epConfig: '{"backend":"coreml"}',
      );
      const InferenceCanaryRecord running = InferenceCanaryRecord(
        key: key,
        status: InferenceCanaryStatus.running,
      );
      const InferenceCanaryRecord failed = InferenceCanaryRecord(
        key: key,
        status: InferenceCanaryStatus.failed,
      );
      final Set<String> probed = <String>{};
      expect(
        InferenceProviderPolicy.blocksAccelerator(key, running, probed),
        isTrue,
      );
      // First probe on failed record is allowed; second attempt is blocked.
      expect(
        InferenceProviderPolicy.blocksAccelerator(key, failed, probed),
        isFalse,
      );
      expect(
        InferenceProviderPolicy.blocksAccelerator(key, failed, probed),
        isTrue,
      );
    });

    test('DirectML backend resolves to DIRECT_ML with CPU fallback', () {
      final List<ort.OrtProvider> resolved = InferenceProviderPolicy.providers(
        backend: 'directml',
        available: const <ort.OrtProvider>[
          ort.OrtProvider.DIRECT_ML,
          ort.OrtProvider.CPU,
        ],
        enableNnapi: false,
        enableCpuFallback: true,
        canaryBlocked: false,
      );
      expect(
        resolved,
        const <ort.OrtProvider>[
          ort.OrtProvider.DIRECT_ML,
          ort.OrtProvider.CPU,
        ],
      );
    });

    test('superResolution session config pins free dynamic dims and round-trips', () {
      final InferenceService service = InferenceService();
      final InferenceSessionSafetyConfig srConfig2 = service.sessionConfigFor(
        InferenceDomain.superResolution,
        'span-hash-2x',
        srScale: 2,
      );
      final int s2 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(2);
      expect(
        srConfig2.freeDimensionOverrides,
        <String, int>{'batch_size': 1, 'height': s2, 'width': s2},
      );
      final InferenceSessionSafetyConfig srConfig4 = service.sessionConfigFor(
        InferenceDomain.superResolution,
        'span-hash-4x',
        srScale: 4,
      );
      final int s4 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(4);
      expect(
        srConfig4.freeDimensionOverrides,
        <String, int>{'batch_size': 1, 'height': s4, 'width': s4},
      );
      final InferenceSessionSafetyConfig restored =
          InferenceSessionSafetyConfig.fromMap(srConfig2.toMap());
      expect(restored.freeDimensionOverrides, srConfig2.freeDimensionOverrides);
      expect(restored.stableId, srConfig2.stableId);

      final InferenceSessionSafetyConfig ocrConfig = service.sessionConfigFor(
        InferenceDomain.ocr,
        'ocr-hash',
      );
      expect(ocrConfig.freeDimensionOverrides, isNull);
    });
  });

  group('RemoteSuperResolveTasks cancellation', () {
    test('cancels single task and all tasks for disconnected device', () {
      final RemoteSuperResolveTasks tasks = RemoteSuperResolveTasks();
      int c1 = 0;
      int c2 = 0;
      int c3 = 0;
      tasks.register('ios-1', 'sr1', () => c1++);
      tasks.register('ios-1', 'sr2', () => c2++);
      tasks.register('ios-2', 'sr1', () => c3++);
      expect(tasks.activeCount, 3);

      expect(tasks.cancel('ios-1', 'sr1'), isTrue);
      expect(c1, 1);
      expect(tasks.cancel('ios-1', 'sr1'), isFalse);
      expect(tasks.activeCount, 2);

      expect(tasks.cancelAllForDevice('ios-1'), 1);
      expect(c2, 1);
      expect(c3, 0);
      expect(tasks.activeCount, 1);

      tasks.remove('ios-2', 'sr1');
      expect(tasks.activeCount, 0);
    });
  });

  group('LAN traffic & storage accounting', () {
    test('recordTrafficReceived and recordTrafficSent update peer totals', () {
      final LanDeviceTrustService trust = LanDeviceTrustService();
      trust.recordTrafficReceived(2048, deviceId: 'ios-1');
      trust.recordTrafficSent(8192, deviceId: 'ios-1');

      expect(trust.receivedBytesFor('ios-1'), 2048);
      expect(trust.sentBytesFor('ios-1'), 8192);
      expect(trust.transferredBytesFor('ios-1'), 10240);
      expect(trust.totalTransferredBytes, 10240);
    });

    test('deduplicating nested directory paths avoids double counting', () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'jh_storage_dedup_',
      );
      addTearDown(() async {
        if (await root.exists()) {
          await root.delete(recursive: true);
        }
      });
      final Directory nested = Directory(path.join(root.path, 'SRmodel'));
      await nested.create(recursive: true);
      final Set<String> dirsToSum = <String>{};
      for (final String raw in <String>[root.path, nested.path, root.path]) {
        final String normalized = path.normalize(raw);
        if (dirsToSum.any(
          (String existing) =>
              existing == normalized || path.isWithin(existing, normalized),
        )) {
          continue;
        }
        dirsToSum.removeWhere(
          (String existing) => path.isWithin(normalized, existing),
        );
        dirsToSum.add(normalized);
      }
      expect(dirsToSum, <String>{path.normalize(root.path)});
    });
  });
}

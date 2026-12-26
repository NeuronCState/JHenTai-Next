import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart' as p;

import 'suites/ai_runtime_smoke.dart';
import 'suites/lan_v2_smoke.dart';
import 'suites/reader_bridge_tts_smoke.dart';
import 'suites/sr_and_media_smoke.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('jhentai_smoke_');
    log.logDirPath = p.join(tempDir.path, 'logs');
  });

  tearDownAll(() {
    OnnxModelStore.instance.rootOverride = null;
    try {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });

  registerAiRuntimeSmokeTests(() => tempDir);
  registerSrAndMediaSmokeTests(() => tempDir);
  registerLanV2SmokeTests();
  registerReaderBridgeTtsSmokeTests(() => tempDir);
}

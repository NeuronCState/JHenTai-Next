import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/local_translation_model_catalog.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/reader_continuous_translation.dart';
import 'package:jhentai/src/service/reader_translation_setup_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

class _Reader {
  _Reader({this.pageCount = 10, this.outcome}) {
    translation = ReaderContinuousTranslation(
      window:
          () => continuousTranslationWindow(
            current: current,
            visible: <int>{current},
            pageCount: pageCount,
            count: 3,
          ),
      visiblePages: () => <int>{current},
      stateOf:
          (int page) =>
              translated.contains(page)
                  ? ContinuousPageState.done
                  : loading.contains(page)
                  ? ContinuousPageState.waiting
                  : ContinuousPageState.pending,
      translate: _translate,
      cancelActive: () {
        cancels++;
        _gate?.complete(true);
        _gate = null;
      },
      onSetupRequired: () => setupRequired++,
      onRepeatedFailure: () => repeatedFailures++,
      pageTurnDebounce: Duration.zero,
      waitingInterval: const Duration(milliseconds: 5),
    );
  }

  final int pageCount;
  final ContinuousPageOutcome? outcome;
  late final ReaderContinuousTranslation translation;
  int current = 0;
  int cancels = 0;
  int setupRequired = 0;
  int repeatedFailures = 0;
  final Set<int> translated = <int>{};
  final Set<int> loading = <int>{};
  final List<int> started = <int>[];

  /// While set, pages only finish through [finish] or a cancel.
  bool manual = false;
  Completer<bool>? _gate;

  void finish() {
    _gate?.complete(false);
    _gate = null;
  }

  Future<Map<int, ContinuousPageOutcome>> _translate(List<int> pages) async {
    started.addAll(pages);
    bool cancelled = false;
    if (manual) {
      cancelled = await (_gate = Completer<bool>()).future;
    } else {
      await Future<void>.delayed(Duration.zero);
    }
    final ContinuousPageOutcome result =
        cancelled
            ? ContinuousPageOutcome.cancelled
            : outcome ?? ContinuousPageOutcome.done;
    if (result == ContinuousPageOutcome.done) {
      translated.addAll(pages);
    }
    return <int, ContinuousPageOutcome>{
      for (final int page in pages) page: result,
    };
  }
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 40));

TranslationSetupPlan _plan({
  ImageOcrEngine ocr = ImageOcrEngine.onnx,
  ImageTranslationEngine translator = ImageTranslationEngine.api,
  List<String> ocrModels = const <String>[],
  List<String> localModels = const <String>[],
  bool api = false,
  bool remote = false,
  bool apple = false,
  bool bundled = true,
}) => planTranslationSetup(
  ocrEngine: ocr,
  ocrModelId: OnnxModelStore.ocrManifestId,
  installedOcrModels: ocrModels,
  remoteOcr: remote,
  translatorEngine: translator,
  apiConfigured: api,
  localModelId: LocalTranslationModelCatalog.defaultModelId,
  installedLocalModels: localModels,
  remoteTranslation: remote,
  appleSystemAi: apple,
  bundledAi: bundled,
);

void main() {
  group('window', () {
    test('visible pages first, then ahead, within the gallery', () {
      expect(
        continuousTranslationWindow(
          current: 4,
          visible: <int>[5, 4],
          pageCount: 10,
          count: 3,
        ),
        <int>[4, 5, 6],
      );
      expect(
        continuousTranslationWindow(
          current: 9,
          visible: <int>[9],
          pageCount: 10,
          count: 3,
        ),
        <int>[9],
      );
    });

    test('a viewport from before a jump is ignored', () {
      expect(
        continuousTranslationWindow(
          current: 7,
          visible: <int>[1, 2],
          pageCount: 10,
          count: 2,
        ),
        <int>[7, 8],
      );
    });
  });

  group('scheduler', () {
    test('translates the page and only a few ahead, following the reader',
        () async {
      final _Reader reader = _Reader();
      reader.translation.start();
      await _settle();
      expect(reader.started, <int>[0, 1, 2]);

      reader.current = 1;
      reader.translation.onPageChanged();
      await _settle();
      expect(reader.started, <int>[0, 1, 2, 3]);
      reader.translation.stop();
    });

    test('a jump cancels stale work and starts with the new page', () async {
      final _Reader reader = _Reader()..manual = true;
      reader.translation.start();
      await _settle();
      expect(reader.started, <int>[0]);

      reader.current = 6;
      reader.translation.onPageChanged();
      await _settle();
      expect(reader.cancels, 1);
      expect(reader.started, <int>[0, 6]);
      reader.translation.stop();
    });

    test('turning to the page being translated keeps that work', () async {
      final _Reader reader = _Reader()..manual = true;
      reader.translation.start();
      await _settle();
      reader.finish();
      await _settle();
      expect(reader.started, <int>[0, 1]);
      expect(reader.translation.isWorkingAhead, isTrue);

      reader.current = 1;
      reader.translation.onPageChanged();
      await _settle();
      expect(reader.cancels, 0);
      expect(reader.translation.isWorkingAhead, isFalse);
      reader.translation.stop();
    });

    test('waits for an image that is still loading', () async {
      final _Reader reader = _Reader(pageCount: 1)..loading.add(0);
      reader.translation.start();
      await _settle();
      expect(reader.started, isEmpty);
      reader.loading.clear();
      await _settle();
      expect(reader.started, <int>[0]);
    });

    test('stops once when no engine can translate', () async {
      final _Reader reader = _Reader(
        outcome: ContinuousPageOutcome.setupRequired,
      );
      reader.translation.start();
      await _settle();
      expect(reader.started, <int>[0]);
      expect(reader.setupRequired, 1);
      expect(reader.translation.enabled, isFalse);
    });

    test('pauses after three failed pages in a row', () async {
      final _Reader reader = _Reader(outcome: ContinuousPageOutcome.failed);
      reader.translation.start();
      await _settle();
      expect(reader.started, <int>[0, 1, 2]);
      expect(reader.repeatedFailures, 1);
      expect(reader.translation.enabled, isFalse);
    });

    test('runExclusive waits for the running page and resumes', () async {
      final _Reader reader = _Reader(pageCount: 1)..manual = true;
      reader.translation.start();
      await _settle();
      bool ran = false;
      await reader.translation.runExclusive(() async {
        ran = true;
        expect(reader.started, <int>[0]);
      });
      expect(ran, isTrue);
      expect(reader.cancels, 1);
      await _settle();
      expect(reader.started, <int>[0, 0]);
      reader.translation.stop();
    });
  });

  group('setup plan', () {
    test('a connected computer needs nothing on this device', () {
      final TranslationSetupPlan plan = _plan(remote: true, bundled: false);
      expect(plan.available, isTrue);
      expect(plan.needsDownload, isFalse);
      expect(plan.translatorEngine, isNull);
    });

    test('a working choice is kept', () {
      final TranslationSetupPlan plan = _plan(
        api: true,
        ocrModels: <String>[OnnxModelStore.ocrManifestId],
        apple: true,
      );
      expect(plan.ocrEngine, isNull);
      expect(plan.translatorEngine, isNull);
      expect(plan.needsDownload, isFalse);
    });

    test('Apple platforms fall back to the built-in engines', () {
      final TranslationSetupPlan plan = _plan(apple: true);
      expect(plan.ocrEngine, ImageOcrEngine.appleLiveText);
      expect(plan.translatorEngine, ImageTranslationEngine.appleOnDevice);
      expect(plan.needsDownload, isFalse);
    });

    test('elsewhere the missing models are offered for download', () {
      final TranslationSetupPlan plan = _plan();
      expect(plan.downloadOcr, isTrue);
      expect(plan.downloadTranslation, isTrue);
      expect(plan.ocrModelId, OnnxModelStore.ocrManifestId);
      expect(plan.translatorEngine, ImageTranslationEngine.localGguf);
      expect(plan.localModelId, LocalTranslationModelCatalog.defaultModelId);
    });

    test('an installed model is used instead of downloading', () {
      final TranslationSetupPlan plan = _plan(
        ocrModels: <String>[OnnxModelStore.ocrTinyManifestId],
        localModels: <String>['hy-mt2-1.8b-q4-k-m'],
      );
      expect(plan.needsDownload, isFalse);
      expect(plan.ocrModelId, OnnxModelStore.ocrTinyManifestId);
      expect(plan.localModelId, 'hy-mt2-1.8b-q4-k-m');
    });

    test('a configured API is not used unless it was selected', () {
      final TranslationSetupPlan plan = _plan(
        translator: ImageTranslationEngine.localGguf,
        ocrModels: <String>[OnnxModelStore.ocrManifestId],
        api: true,
      );
      expect(plan.translatorEngine, isNull);
      expect(plan.downloadTranslation, isTrue);
    });

    test('Lite without Apple engines cannot translate', () {
      expect(_plan(bundled: false).available, isFalse);
    });
  });
}

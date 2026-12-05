import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';

void main() {
  for (final none in [null, '', 'none']) {
    test('native reload selection "$none" clears and persists both bindings', () async {
      final original = keyboardShortcutSetting;
      final settings = _MemoryShortcuts()..resetToDefault();
      keyboardShortcutSetting = settings;
      addTearDown(() => keyboardShortcutSetting = original);

      settings.bindings[ReadAction.reloadCurrentImage] = [
        ReadActionBinding.keyboard(LogicalKeyboardKey.f5.keyId),
        const ReadActionBinding.mouseButton4(),
      ];
      final handlers = NativeBridgeV3Handlers();
      final response = await handlers.handleSettingsUpdateDetailedSection({
        'section': 'read',
        'values': {'reloadImageBinding': none},
      });
      expect(response['updatedKeys'], contains('reloadImageBinding'));
      expect(settings.bindingsFor(ReadAction.reloadCurrentImage), [null, null]);
      expect(settings.saveCount, 1);
      expect(NativeReaderSessionManager(imageResolver: NativeImageResolver()).buildReadSettingsMap()['reloadImageBindings'], isEmpty);

      final reloaded = KeyboardShortcutSetting()..applyBeanConfig(settings.savedConfig!);
      expect(reloaded.bindingsFor(ReadAction.reloadCurrentImage), [null, null]);
      expect(reloaded.bindingsFor(ReadAction.toNext), settings.bindingsFor(ReadAction.toNext));
    });
  }
}

class _MemoryShortcuts extends KeyboardShortcutSetting {
  int saveCount = 0;
  String? savedConfig;

  @override
  Future<int> saveBeanConfig() async {
    saveCount++;
    savedConfig = toConfigString();
    return 1;
  }
}

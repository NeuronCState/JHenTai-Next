import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_search_config_dialog.dart';

void main() {
  testWidgets(
    'double backspace removes the last tag and a chip can delete the remaining tag',
    (tester) async {
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: EHSearchConfigDialog(
              type: EHSearchConfigDialogType.filter,
              searchConfig: SearchConfig(
                tags: [
                  TagData(namespace: '', key: 'first tag'),
                  TagData(namespace: '', key: 'second tag'),
                ],
              ),
            ),
          ),
        ),
      );
      final keyword = find.byType(EHAppleTextField);
      await tester.ensureVisible(keyword);
      await tester.tap(keyword);
      await tester.pump();
      expect(find.byType(InputChip), findsNWidgets(2));

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(find.byType(InputChip), findsNWidgets(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.text('first tag'), findsOneWidget);

      final delete = find.byTooltip('delete');
      await tester.ensureVisible(delete);
      await tester.pumpAndSettle();
      await tester.tap(delete);
      await tester.pump();
      expect(find.byType(InputChip), findsNothing);
    },
  );

  for (final exclude in [false, true]) {
    testWidgets('a visible suggestion can add an ${exclude ? 'excluded' : 'included'} tag', (tester) async {
      final originalTags = tagTranslationService;
      final originalLog = log;
      tagTranslationService = _TestTagSuggestions();
      log = _SilentLog();
      addTearDown(() {
        tagTranslationService = originalTags;
        log = originalLog;
      });

      await tester.pumpWidget(const GetMaterialApp(
        home: Scaffold(body: EHSearchConfigDialog(type: EHSearchConfigDialogType.filter)),
      ));
      final keyword = find.byType(EHAppleTextField);
      await tester.ensureVisible(keyword);
      if (exclude) {
        await tester.tap(find.byTooltip('excludeSearchTag'));
      }
      await tester.enterText(keyword, 'sam');
      await tester.pump(const Duration(milliseconds: 310));
      await tester.pumpAndSettle();

      final suggestions = find.byType(SearchSuggestionList);
      expect(suggestions, findsOneWidget);
      final row = find.descendant(of: suggestions, matching: find.byType(ListTile));
      await tester.tap(row);
      await tester.pumpAndSettle();

      expect(suggestions, findsNothing);
      final chip = tester.widget<InputChip>(find.byType(InputChip));
      expect((chip.label as Text).data, '${exclude ? '-' : ''}artist:"sample\$"');
      expect(tester.widget<EHAppleTextField>(keyword).controller!.text, isEmpty);
    });
  }
}

class _TestTagSuggestions extends TagTranslationService {
  @override
  bool get isReady => true;

  @override
  Future<List<TagAutoCompletionMatch>> searchTags(String searchText, {int? limit}) async => [
    (
      searchText: searchText,
      matchStart: 0,
      matchEnd: searchText.length,
      tagData: TagData(namespace: 'artist', key: 'sample'),
      operator: null,
      namespaceMatch: null,
      translatedNamespaceMatch: null,
      keyMatch: (start: 0, end: 3),
      tagNameMatch: null,
      score: 1.0,
    ),
  ];
}

class _SilentLog extends LogService {
  @override
  Future<void> info(Object msg, [bool withStack = false]) async {}
}

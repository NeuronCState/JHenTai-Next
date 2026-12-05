import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_download_dialog.dart';
import 'package:jhentai/src/widget/eh_group_name_selector.dart';

void main() {
  for (final (label, current, preferred, expected) in [
    ('recent', null, ['removed', 'recent', 'default'], 'recent'),
    ('explicit default', 'default', ['recent'], 'default'),
    ('prioritization disabled', null, <String>[], 'default'),
  ]) {
    testWidgets('preselects and returns the $label group', (tester) async {
      String? result;
      await tester.pumpWidget(
        GetMaterialApp(
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => TextButton(
                    onPressed: () async {
                      final selection = await showDialog<
                        ({String group, bool downloadOriginalImage})
                      >(
                        context: context,
                        builder:
                            (_) => EHDownloadDialog(
                              title: 'Group',
                              candidates: const ['default', 'recent'],
                              currentGroup: current,
                              preferredGroups: preferred,
                            ),
                      );
                      result = selection?.group;
                    },
                    child: const Text('Open'),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final field = tester.widget<EHAppleTextField>(
        find.byType(EHAppleTextField),
      );
      expect(field.controller!.text, expected);
      expect(
        tester
            .widgetList<GroupChip>(find.byType(GroupChip))
            .singleWhere((chip) => chip.selected)
            .text,
        expected,
      );
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(result, expected);
    });
  }
}

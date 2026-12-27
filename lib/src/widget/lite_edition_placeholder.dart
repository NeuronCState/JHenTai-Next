import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';

/// Shown in place of AI settings which the Lite edition does not ship.
class LiteEditionPlaceholder extends StatelessWidget {
  const LiteEditionPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.extension_off, size: 48, color: UIConfig.secondaryTextColor(context)),
            const SizedBox(height: 16),
            Text(
              'liteEditionUnavailableTitle'.tr,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'liteEditionUnavailableHint'.tr,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: UIConfig.secondaryTextColor(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// An enterable but empty settings page for the Lite edition.
class LiteEditionPage extends StatelessWidget {
  const LiteEditionPage({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text(title)),
      body: const LiteEditionPlaceholder(),
    );
  }
}

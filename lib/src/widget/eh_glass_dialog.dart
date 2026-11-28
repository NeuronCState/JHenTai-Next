import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Supplies text and Material defaults to a glass dialog shown in a Get overlay.
class EHGlassDialog extends StatelessWidget {
  const EHGlassDialog({
    super.key,
    required this.actions,
    this.title,
    this.message,
    this.content,
    this.settings,
    this.maxWidth = 280,
  });

  final List<GlassDialogAction> actions;
  final String? title;
  final String? message;
  final Widget? content;
  final LiquidGlassSettings? settings;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle(
      style: Theme.of(context).textTheme.bodyMedium!,
      child: AnimatedPadding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        duration: const Duration(milliseconds: 150),
        child: GlassDialog(
          title: title,
          message: message,
          content: content,
          settings: settings,
          maxWidth: maxWidth,
          actions: actions,
        ),
      ),
    ),
  );
}

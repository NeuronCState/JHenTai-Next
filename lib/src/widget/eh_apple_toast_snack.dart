import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

OverlayEntry? _activeAppleGlassSnackEntry;

/// Builds an iOS/macOS 26 style frosted Liquid Glass toast pill matching
/// SwiftUI's `ToastSnackOverlayView`.
Widget buildAppleGlassToast(
  BuildContext context,
  String msg, {
  VoidCallback? onTap,
}) {
  final bool isDark = Theme.of(context).brightness == Brightness.dark;
  final Color glassFill = isDark
      ? const Color(0xCC1E1E20)
      : const Color(0xE0F5F5F7);
  final Color borderColor = isDark
      ? Colors.white.withValues(alpha: 0.22)
      : Colors.white.withValues(alpha: 0.85);
  final Color textColor = Theme.of(context).colorScheme.onSurface;

  return ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 440),
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: isDark ? 0.34 : 0.14),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                decoration: BoxDecoration(
                  color: glassFill,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: borderColor, width: 0.7),
                ),
                child: Text(
                  msg,
                  textAlign: TextAlign.center,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: textColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Removes any currently visible Apple Liquid Glass snack banner.
void dismissAppleGlassSnack() {
  final OverlayEntry? entry = _activeAppleGlassSnackEntry;
  _activeAppleGlassSnackEntry = null;
  if (entry != null && entry.mounted) {
    entry.remove();
  }
}

/// Shows a top-aligned frosted Liquid Glass snack banner in the root overlay.
/// Returns `false` if no [Overlay] is available in [context].
bool showAppleGlassSnack(
  BuildContext context, {
  required String title,
  required String message,
  bool isShort = true,
  VoidCallback? onPressed,
}) {
  final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) {
    return false;
  }

  dismissAppleGlassSnack();

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (BuildContext overlayContext) => _AppleGlassSnackOverlay(
      title: title,
      message: message,
      duration: Duration(milliseconds: isShort ? 3000 : 5000),
      onPressed: onPressed,
      onDismissed: () {
        if (identical(_activeAppleGlassSnackEntry, entry)) {
          _activeAppleGlassSnackEntry = null;
        }
        if (entry.mounted) {
          entry.remove();
        }
      },
    ),
  );

  _activeAppleGlassSnackEntry = entry;
  overlay.insert(entry);
  return true;
}

class _AppleGlassSnackOverlay extends StatefulWidget {
  const _AppleGlassSnackOverlay({
    required this.title,
    required this.message,
    required this.duration,
    required this.onDismissed,
    this.onPressed,
  });

  final String title;
  final String message;
  final Duration duration;
  final VoidCallback? onPressed;
  final VoidCallback onDismissed;

  @override
  State<_AppleGlassSnackOverlay> createState() =>
      _AppleGlassSnackOverlayState();
}

class _AppleGlassSnackOverlayState extends State<_AppleGlassSnackOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );
  late final Animation<Offset> _offsetAnimation = Tween<Offset>(
    begin: const Offset(0, -1.2),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
  late final Animation<double> _opacityAnimation =
      CurvedAnimation(parent: _controller, curve: Curves.easeOut);

  Timer? _autoDismissTimer;
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    _controller.forward();
    _autoDismissTimer = Timer(widget.duration, _dismiss);
  }

  Future<void> _dismiss() async {
    if (_dismissing || !mounted) {
      return;
    }
    _dismissing = true;
    _autoDismissTimer?.cancel();
    await _controller.reverse();
    if (mounted) {
      widget.onDismissed();
    }
  }

  @override
  void dispose() {
    _autoDismissTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isDark = Theme.of(context).brightness == Brightness.dark;
    final Color glassFill = isDark
        ? const Color(0xD91E1E20)
        : const Color(0xE8F5F5F7);
    final Color borderColor = isDark
        ? Colors.white.withValues(alpha: 0.22)
        : Colors.white.withValues(alpha: 0.88);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    return Positioned(
      top: MediaQuery.paddingOf(context).top + 10,
      left: 16,
      right: 16,
      child: Align(
        alignment: Alignment.topCenter,
        child: SlideTransition(
          position: _offsetAnimation,
          child: FadeTransition(
            opacity: _opacityAnimation,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: isDark ? 0.36 : 0.14),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: widget.onPressed == null
                            ? _dismiss
                            : () {
                                widget.onPressed?.call();
                                _dismiss();
                              },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            color: glassFill,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: borderColor, width: 0.7),
                          ),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    if (widget.title.isNotEmpty)
                                      Text(
                                        widget.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onSurface,
                                        ),
                                      ),
                                    if (widget.message.isNotEmpty)
                                      Padding(
                                        padding: EdgeInsets.only(
                                          top: widget.title.isNotEmpty ? 2 : 0,
                                        ),
                                        child: Text(
                                          widget.message,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              if (widget.onPressed != null) ...<Widget>[
                                const SizedBox(width: 8),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    minimumSize: const Size(0, 28),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  onPressed: () {
                                    widget.onPressed?.call();
                                    _dismiss();
                                  },
                                  child: Text(
                                    'open'.tr,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                              const SizedBox(width: 4),
                              IconButton(
                                iconSize: 16,
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.all(4),
                                constraints: const BoxConstraints(
                                  minWidth: 28,
                                  minHeight: 28,
                                ),
                                color: scheme.onSurfaceVariant,
                                icon: const Icon(CupertinoIcons.xmark),
                                onPressed: _dismiss,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

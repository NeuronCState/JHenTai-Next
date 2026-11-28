import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Genuine UIKit `UISwitch` hosted via `UiKitView` when running on iOS with
/// Apple visual style enabled.
class EHAppleNativeSwitch extends StatefulWidget {
  const EHAppleNativeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.interactive = true,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool interactive;

  @override
  State<EHAppleNativeSwitch> createState() => _EHAppleNativeSwitchState();
}

class _EHAppleNativeSwitchState extends State<EHAppleNativeSwitch> {
  static const String _viewType = 'jhentai/apple_native_switch';
  MethodChannel? _channel;

  Map<String, dynamic> _buildArgs({required bool animated}) => <String, dynamic>{
    'value': widget.value,
    'enabled': widget.onChanged != null,
    'interactive': widget.interactive,
    'themeMode': AppleNativeShellService.instance.themeModeKey,
    'animated': animated,
  };

  @override
  void didUpdateWidget(covariant EHAppleNativeSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        (oldWidget.onChanged != null) != (widget.onChanged != null) ||
        oldWidget.interactive != widget.interactive) {
      _channel?.invokeMethod<void>('update', _buildArgs(animated: true));
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Sized generously enough for iOS 26 Liquid Glass UISwitch thumb stretch.
    return SizedBox(
      width: 64,
      height: 34,
      child: UiKitView(
        viewType: _viewType,
        creationParams: _buildArgs(animated: false),
        creationParamsCodec: const StandardMessageCodec(),
        hitTestBehavior: widget.interactive && widget.onChanged != null
            ? PlatformViewHitTestBehavior.opaque
            : PlatformViewHitTestBehavior.transparent,
        gestureRecognizers: widget.interactive && widget.onChanged != null
            ? const <Factory<OneSequenceGestureRecognizer>>{
                Factory<HorizontalDragGestureRecognizer>(
                  HorizontalDragGestureRecognizer.new,
                ),
                Factory<TapGestureRecognizer>(TapGestureRecognizer.new),
              }
            : const <Factory<OneSequenceGestureRecognizer>>{},
        onPlatformViewCreated: (int id) {
          final MethodChannel channel = MethodChannel('${_viewType}_$id');
          _channel = channel;
          channel.setMethodCallHandler((MethodCall call) async {
            if (call.method == 'onChanged' && call.arguments is bool) {
              widget.onChanged?.call(call.arguments as bool);
            }
          });
        },
      ),
    );
  }
}

/// Genuine UIKit `UISlider` hosted via `UiKitView` when running on iOS with
/// Apple visual style enabled.
class EHAppleNativeSlider extends StatefulWidget {
  const EHAppleNativeSlider({
    super.key,
    required this.value,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChangeEnd;

  @override
  State<EHAppleNativeSlider> createState() => _EHAppleNativeSliderState();
}

class _EHAppleNativeSliderState extends State<EHAppleNativeSlider> {
  static const String _viewType = 'jhentai/apple_native_slider';
  MethodChannel? _channel;

  Map<String, dynamic> _buildArgs() => <String, dynamic>{
    'value': widget.value,
    'min': widget.min,
    'max': widget.max,
    if (widget.divisions != null) 'divisions': widget.divisions,
    'themeMode': AppleNativeShellService.instance.themeModeKey,
  };

  @override
  void didUpdateWidget(covariant EHAppleNativeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value ||
        oldWidget.min != widget.min ||
        oldWidget.max != widget.max ||
        oldWidget.divisions != widget.divisions) {
      _channel?.invokeMethod<void>('update', _buildArgs());
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      width: double.infinity,
      child: UiKitView(
        viewType: _viewType,
        creationParams: _buildArgs(),
        creationParamsCodec: const StandardMessageCodec(),
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{
          Factory<HorizontalDragGestureRecognizer>(
            HorizontalDragGestureRecognizer.new,
          ),
          Factory<TapGestureRecognizer>(TapGestureRecognizer.new),
        },
        onPlatformViewCreated: (int id) {
          final MethodChannel channel = MethodChannel('${_viewType}_$id');
          _channel = channel;
          channel.setMethodCallHandler((MethodCall call) async {
            final num? raw = call.arguments as num?;
            if (raw == null) {
              return;
            }
            final double next = raw.toDouble();
            if (call.method == 'onChanged') {
              widget.onChanged(next);
            } else if (call.method == 'onChangeEnd') {
              widget.onChangeEnd?.call(next);
            }
          });
        },
      ),
    );
  }
}

/// Transparent native `UIButton` with `showsMenuAsPrimaryAction = true` layered
/// over a Flutter menu trigger, popping a genuine UIKit `UIMenu` on iOS.
class EHAppleNativeMenuOverlay extends StatefulWidget {
  const EHAppleNativeMenuOverlay({
    super.key,
    required this.child,
    required this.items,
    this.enabled = true,
  });

  final Widget child;
  final List<GlassMenuItem> items;
  final bool enabled;

  @override
  State<EHAppleNativeMenuOverlay> createState() =>
      _EHAppleNativeMenuOverlayState();
}

class _EHAppleNativeMenuOverlayState extends State<EHAppleNativeMenuOverlay> {
  static const String _viewType = 'jhentai/apple_native_menu_button';
  MethodChannel? _channel;
  String _lastSignature = '';

  List<Map<String, dynamic>> _serializeItems() => widget.items
      .map(
        (GlassMenuItem item) => <String, dynamic>{
          'title': item.title,
          if (item.subtitle != null) 'subtitle': item.subtitle,
          'enabled': item.enabled,
          'isDestructive': item.isDestructive,
          'isSelected': item.isSelected,
          if (_symbolForWidget(item.icon) != null)
            'symbol': _symbolForWidget(item.icon),
        },
      )
      .toList(growable: false);

  String _signatureOf(List<Map<String, dynamic>> serialized) =>
      '${widget.enabled}|${AppleNativeShellService.instance.themeModeKey}|'
      '${serialized.map((m) => '${m['title']}:${m['subtitle']}:${m['enabled']}:${m['isDestructive']}:${m['isSelected']}:${m['symbol']}').join(';')}';

  Map<String, dynamic> _buildArgs() {
    final List<Map<String, dynamic>> items = _serializeItems();
    _lastSignature = _signatureOf(items);
    return <String, dynamic>{
      'enabled': widget.enabled,
      'themeMode': AppleNativeShellService.instance.themeModeKey,
      'items': items,
    };
  }

  @override
  void didUpdateWidget(covariant EHAppleNativeMenuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final List<Map<String, dynamic>> items = _serializeItems();
    final String sig = _signatureOf(items);
    if (sig != _lastSignature) {
      _lastSignature = sig;
      _channel?.invokeMethod<void>('update', <String, dynamic>{
        'enabled': widget.enabled,
        'themeMode': AppleNativeShellService.instance.themeModeKey,
        'items': items,
      });
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        widget.child,
        Positioned.fill(
          child: UiKitView(
            viewType: _viewType,
            creationParams: _buildArgs(),
            creationParamsCodec: const StandardMessageCodec(),
            hitTestBehavior: widget.enabled
                ? PlatformViewHitTestBehavior.opaque
                : PlatformViewHitTestBehavior.transparent,
            onPlatformViewCreated: (int id) {
              final MethodChannel channel = MethodChannel('${_viewType}_$id');
              _channel = channel;
              channel.setMethodCallHandler((MethodCall call) async {
                if (call.method == 'onSelected' && call.arguments is int) {
                  final int index = call.arguments as int;
                  if (index >= 0 && index < widget.items.length) {
                    widget.items[index].onTap();
                  }
                }
              });
            },
          ),
        ),
      ],
    );
  }

  static final Map<int, String> _sfSymbolByCodePoint = <int, String>{
    Icons.send.codePoint: 'arrow.right.circle',
    Icons.share.codePoint: 'square.and.arrow.up',
    Icons.delete.codePoint: 'trash',
    Icons.refresh.codePoint: 'arrow.clockwise',
    Icons.download.codePoint: 'arrow.down.circle',
    Icons.open_in_browser.codePoint: 'safari',
    Icons.copy.codePoint: 'doc.on.doc',
    Icons.edit.codePoint: 'pencil',
    Icons.add.codePoint: 'plus',
    Icons.info.codePoint: 'info.circle',
    Icons.info_outline.codePoint: 'info.circle',
    Icons.search.codePoint: 'magnifyingglass',
    Icons.sort.codePoint: 'arrow.up.arrow.down',
    Icons.favorite.codePoint: 'heart',
    Icons.favorite_border.codePoint: 'heart',
    Icons.bookmark.codePoint: 'bookmark',
    Icons.bookmark_border.codePoint: 'bookmark',
    Icons.check.codePoint: 'checkmark',
    Icons.settings.codePoint: 'gearshape',
    Icons.translate.codePoint: 'translate',
    Icons.folder.codePoint: 'folder',
    Icons.block.codePoint: 'nosign',
  };

  static String? _symbolForWidget(Widget? iconWidget) {
    if (iconWidget is! Icon || iconWidget.icon == null) {
      return null;
    }
    return _sfSymbolByCodePoint[iconWidget.icon!.codePoint];
  }
}

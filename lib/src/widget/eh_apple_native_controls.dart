import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';

/// Resolves an SF Symbol name for common Cupertino or Material [IconData]
/// glyphs so native UIKit buttons/menus match Flutter icon choices cleanly.
String? sfSymbolForIconData(IconData? icon) {
  if (icon == null) {
    return null;
  }
  final String? family = icon.fontFamily;
  if (family == 'CupertinoIcons') {
    return _cupertinoCodePointSymbols[icon.codePoint];
  }
  if (family == 'MaterialIcons') {
    return _materialCodePointSymbols[icon.codePoint];
  }
  return _cupertinoCodePointSymbols[icon.codePoint] ??
      _materialCodePointSymbols[icon.codePoint];
}

final Map<int, String> _cupertinoCodePointSymbols = <int, String>{
  CupertinoIcons.back.codePoint: 'chevron.backward',
  CupertinoIcons.chevron_back.codePoint: 'chevron.backward',
  CupertinoIcons.chevron_left.codePoint: 'chevron.backward',
  CupertinoIcons.forward.codePoint: 'chevron.forward',
  CupertinoIcons.chevron_forward.codePoint: 'chevron.forward',
  CupertinoIcons.chevron_right.codePoint: 'chevron.forward',
  CupertinoIcons.chevron_up.codePoint: 'chevron.up',
  CupertinoIcons.chevron_down.codePoint: 'chevron.down',
  CupertinoIcons.bars.codePoint: 'line.3.horizontal',
  CupertinoIcons.ellipsis.codePoint: 'ellipsis',
  CupertinoIcons.ellipsis_circle.codePoint: 'ellipsis.circle',
  CupertinoIcons.clear.codePoint: 'xmark',
  CupertinoIcons.xmark.codePoint: 'xmark',
  CupertinoIcons.xmark_circle.codePoint: 'xmark.circle',
  CupertinoIcons.check_mark.codePoint: 'checkmark',
  CupertinoIcons.checkmark_alt.codePoint: 'checkmark',
  CupertinoIcons.add.codePoint: 'plus',
  CupertinoIcons.minus.codePoint: 'minus',
  CupertinoIcons.delete.codePoint: 'trash',
  CupertinoIcons.trash.codePoint: 'trash',
  CupertinoIcons.pencil.codePoint: 'pencil',
  CupertinoIcons.refresh.codePoint: 'arrow.clockwise',
  CupertinoIcons.search.codePoint: 'magnifyingglass',
  CupertinoIcons.settings.codePoint: 'gearshape',
  CupertinoIcons.gear.codePoint: 'gearshape',
  CupertinoIcons.home.codePoint: 'house',
  CupertinoIcons.arrow_down_circle.codePoint: 'arrow.down.circle',
  CupertinoIcons.cloud_download.codePoint: 'icloud.and.arrow.down',
  CupertinoIcons.cloud_upload.codePoint: 'icloud.and.arrow.up',
  CupertinoIcons.share.codePoint: 'square.and.arrow.up',
  CupertinoIcons.doc_on_doc.codePoint: 'doc.on.doc',
  CupertinoIcons.heart.codePoint: 'heart',
  CupertinoIcons.heart_fill.codePoint: 'heart.fill',
  CupertinoIcons.star.codePoint: 'star',
  CupertinoIcons.star_fill.codePoint: 'star.fill',
  CupertinoIcons.bookmark.codePoint: 'bookmark',
  CupertinoIcons.bookmark_fill.codePoint: 'bookmark.fill',
  CupertinoIcons.info.codePoint: 'info.circle',
  CupertinoIcons.question_circle.codePoint: 'questionmark.circle',
  CupertinoIcons.slider_horizontal_3.codePoint: 'slider.horizontal.3',
  CupertinoIcons.arrow_up_arrow_down.codePoint: 'arrow.up.arrow.down',
  CupertinoIcons.play_fill.codePoint: 'play.fill',
  CupertinoIcons.pause_fill.codePoint: 'pause.fill',
  CupertinoIcons.folder.codePoint: 'folder',
  CupertinoIcons.photo.codePoint: 'photo',
  CupertinoIcons.eye.codePoint: 'eye',
  CupertinoIcons.eye_slash.codePoint: 'eye.slash',
  CupertinoIcons.qrcode.codePoint: 'qrcode',
  CupertinoIcons.wifi.codePoint: 'wifi',
  CupertinoIcons.clock.codePoint: 'clock',
  CupertinoIcons.square_grid_2x2.codePoint: 'square.grid.2x2',
  CupertinoIcons.list_bullet.codePoint: 'list.bullet',
  CupertinoIcons.book.codePoint: 'book',
  CupertinoIcons.link.codePoint: 'link',
  CupertinoIcons.tag.codePoint: 'tag',
  CupertinoIcons.arrow_up.codePoint: 'arrow.up',
  CupertinoIcons.arrow_down.codePoint: 'arrow.down',
  CupertinoIcons.arrow_down_to_line.codePoint: 'arrow.down.to.line',
  CupertinoIcons.flame.codePoint: 'flame',
  CupertinoIcons.chart_bar.codePoint: 'chart.bar',
  CupertinoIcons.wand_stars.codePoint: 'wand.and.stars',
};

final Map<int, String> _materialCodePointSymbols = <int, String>{
  Icons.arrow_back.codePoint: 'chevron.backward',
  Icons.arrow_back_ios.codePoint: 'chevron.backward',
  Icons.arrow_back_ios_new.codePoint: 'chevron.backward',
  Icons.arrow_forward.codePoint: 'chevron.forward',
  Icons.arrow_forward_ios.codePoint: 'chevron.forward',
  Icons.chevron_left.codePoint: 'chevron.backward',
  Icons.chevron_right.codePoint: 'chevron.forward',
  Icons.keyboard_arrow_up.codePoint: 'chevron.up',
  Icons.keyboard_arrow_down.codePoint: 'chevron.down',
  Icons.expand_more.codePoint: 'chevron.down',
  Icons.expand_less.codePoint: 'chevron.up',
  Icons.menu.codePoint: 'line.3.horizontal',
  Icons.more_horiz.codePoint: 'ellipsis',
  Icons.more_vert.codePoint: 'ellipsis',
  Icons.close.codePoint: 'xmark',
  Icons.clear.codePoint: 'xmark',
  Icons.cancel_outlined.codePoint: 'xmark.circle',
  Icons.check.codePoint: 'checkmark',
  Icons.done.codePoint: 'checkmark',
  Icons.check_circle_outline.codePoint: 'checkmark.circle',
  Icons.add.codePoint: 'plus',
  Icons.add_circle_outline.codePoint: 'plus.circle',
  Icons.remove.codePoint: 'minus',
  Icons.delete.codePoint: 'trash',
  Icons.delete_outline.codePoint: 'trash',
  Icons.edit.codePoint: 'pencil',
  Icons.edit_outlined.codePoint: 'pencil',
  Icons.refresh.codePoint: 'arrow.clockwise',
  Icons.sync.codePoint: 'arrow.triangle.2.circlepath',
  Icons.search.codePoint: 'magnifyingglass',
  Icons.settings.codePoint: 'gearshape',
  Icons.settings_outlined.codePoint: 'gearshape',
  Icons.home.codePoint: 'house',
  Icons.home_outlined.codePoint: 'house',
  Icons.download.codePoint: 'arrow.down.circle',
  Icons.file_download.codePoint: 'arrow.down.circle',
  Icons.cloud_download.codePoint: 'icloud.and.arrow.down',
  Icons.cloud_upload.codePoint: 'icloud.and.arrow.up',
  Icons.upload.codePoint: 'arrow.up.circle',
  Icons.share.codePoint: 'square.and.arrow.up',
  Icons.ios_share.codePoint: 'square.and.arrow.up',
  Icons.copy.codePoint: 'doc.on.doc',
  Icons.content_copy.codePoint: 'doc.on.doc',
  Icons.favorite.codePoint: 'heart.fill',
  Icons.favorite_border.codePoint: 'heart',
  Icons.star.codePoint: 'star.fill',
  Icons.star_border.codePoint: 'star',
  Icons.star_outline.codePoint: 'star',
  Icons.bookmark.codePoint: 'bookmark.fill',
  Icons.bookmark_border.codePoint: 'bookmark',
  Icons.info.codePoint: 'info.circle',
  Icons.info_outline.codePoint: 'info.circle',
  Icons.help.codePoint: 'questionmark.circle',
  Icons.help_outline.codePoint: 'questionmark.circle',
  Icons.filter_alt.codePoint: 'line.3.horizontal.decrease.circle',
  Icons.filter_alt_outlined.codePoint: 'line.3.horizontal.decrease.circle',
  Icons.filter_list.codePoint: 'line.3.horizontal.decrease',
  Icons.tune.codePoint: 'slider.horizontal.3',
  Icons.sort.codePoint: 'arrow.up.arrow.down',
  Icons.swap_vert.codePoint: 'arrow.up.arrow.down',
  Icons.open_in_new.codePoint: 'arrow.up.right.square',
  Icons.open_in_browser.codePoint: 'safari',
  Icons.play_arrow.codePoint: 'play.fill',
  Icons.pause.codePoint: 'pause.fill',
  Icons.skip_next.codePoint: 'forward.end.fill',
  Icons.skip_previous.codePoint: 'backward.end.fill',
  Icons.folder.codePoint: 'folder',
  Icons.folder_outlined.codePoint: 'folder',
  Icons.image.codePoint: 'photo',
  Icons.photo.codePoint: 'photo',
  Icons.visibility.codePoint: 'eye',
  Icons.visibility_off.codePoint: 'eye.slash',
  Icons.qr_code.codePoint: 'qrcode',
  Icons.qr_code_2.codePoint: 'qrcode',
  Icons.qr_code_scanner.codePoint: 'qrcode.viewfinder',
  Icons.wifi.codePoint: 'wifi',
  Icons.translate.codePoint: 'translate',
  Icons.history.codePoint: 'clock',
  Icons.schedule.codePoint: 'clock',
  Icons.grid_view.codePoint: 'square.grid.2x2',
  Icons.view_list.codePoint: 'list.bullet',
  Icons.list.codePoint: 'list.bullet',
  Icons.menu_book.codePoint: 'book',
  Icons.pageview.codePoint: 'doc.text.magnifyingglass',
  Icons.save.codePoint: 'square.and.arrow.down',
  Icons.save_alt.codePoint: 'square.and.arrow.down',
  Icons.link.codePoint: 'link',
  Icons.label_outline.codePoint: 'tag',
  Icons.local_offer_outlined.codePoint: 'tag',
  Icons.arrow_upward.codePoint: 'arrow.up',
  Icons.arrow_downward.codePoint: 'arrow.down',
  Icons.vertical_align_top.codePoint: 'arrow.up.to.line',
  Icons.fullscreen.codePoint: 'arrow.up.left.and.arrow.down.right',
  Icons.fullscreen_exit.codePoint: 'arrow.down.right.and.arrow.up.left',
  Icons.door_front_door_outlined.codePoint: 'sidebar.right',
  Icons.comment_outlined.codePoint: 'bubble.left',
  Icons.thumb_up_outlined.codePoint: 'hand.thumbsup',
  Icons.archive.codePoint: 'archivebox',
  Icons.play_circle_outline.codePoint: 'play.circle',
  Icons.pause_circle_outline.codePoint: 'pause.circle',
  Icons.auto_awesome.codePoint: 'sparkles',
  Icons.lock_open.codePoint: 'lock.open',
  Icons.paste.codePoint: 'doc.on.clipboard',
  Icons.timeline.codePoint: 'timeline.selection',
  Icons.view_list_outlined.codePoint: 'list.bullet',
};

/// Real UIKit [UISwitch] embedded via a Flutter PlatformView on iOS.
class EHAppleNativeSwitch extends StatefulWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Color? tintColor;
  final bool interactive;

  const EHAppleNativeSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.tintColor,
    this.interactive = true,
  });

  @override
  State<EHAppleNativeSwitch> createState() => _EHAppleNativeSwitchState();
}

class _EHAppleNativeSwitchState extends State<EHAppleNativeSwitch> {
  static const String _viewType = 'jhentai/apple_native_switch';
  MethodChannel? _channel;
  late String _lastThemeModeKey = AppleNativeShellService.instance.themeModeKey;

  Map<String, Object?> _creationParams() => <String, Object?>{
        'value': widget.value,
        'enabled': widget.onChanged != null,
        'themeMode': AppleNativeShellService.instance.themeModeKey,
        'tintArgb': widget.tintColor?.toARGB32(),
      };

  void _syncIfThemeChanged() {
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncIfThemeChanged();
  }

  @override
  void didUpdateWidget(covariant EHAppleNativeSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (oldWidget.value != widget.value ||
        oldWidget.onChanged != widget.onChanged ||
        oldWidget.tintColor != widget.tintColor ||
        nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  void _onPlatformViewCreated(int viewId) {
    final MethodChannel channel = MethodChannel('${_viewType}_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onChanged' && call.arguments is bool) {
        widget.onChanged?.call(call.arguments as bool);
      }
      return null;
    });
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget switchView = SizedBox(
      width: 52,
      height: 34,
      child: UiKitView(
        viewType: _viewType,
        creationParams: _creationParams(),
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      ),
    );
    if (!widget.interactive) {
      switchView = IgnorePointer(child: switchView);
    }
    return Semantics(
      toggled: widget.value,
      enabled: widget.onChanged != null,
      child: switchView,
    );
  }
}

/// Real UIKit [UISlider] embedded via a Flutter PlatformView on iOS.
class EHAppleNativeSlider extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final Color? tintColor;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;

  const EHAppleNativeSlider({
    super.key,
    required this.value,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.tintColor,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
  });

  @override
  State<EHAppleNativeSlider> createState() => _EHAppleNativeSliderState();
}

class _EHAppleNativeSliderState extends State<EHAppleNativeSlider> {
  static const String _viewType = 'jhentai/apple_native_slider';
  MethodChannel? _channel;
  late String _lastThemeModeKey = AppleNativeShellService.instance.themeModeKey;

  Map<String, Object?> _creationParams() => <String, Object?>{
        'value': widget.value,
        'min': widget.min,
        'max': widget.max,
        'divisions': widget.divisions ?? 0,
        'enabled': widget.onChanged != null,
        'themeMode': AppleNativeShellService.instance.themeModeKey,
        'tintArgb': widget.tintColor?.toARGB32(),
      };

  void _syncIfThemeChanged() {
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncIfThemeChanged();
  }

  @override
  void didUpdateWidget(covariant EHAppleNativeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (oldWidget.value != widget.value ||
        oldWidget.min != widget.min ||
        oldWidget.max != widget.max ||
        oldWidget.divisions != widget.divisions ||
        oldWidget.onChanged != widget.onChanged ||
        oldWidget.tintColor != widget.tintColor ||
        nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  void _onPlatformViewCreated(int viewId) {
    final MethodChannel channel = MethodChannel('${_viewType}_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((MethodCall call) async {
      final Object? arg = call.arguments;
      if (arg is! num) {
        return null;
      }
      final double value = arg.toDouble();
      switch (call.method) {
        case 'onChangeStart':
          widget.onChangeStart?.call(value);
          break;
        case 'onChanged':
          widget.onChanged?.call(value);
          break;
        case 'onChangeEnd':
          widget.onChangeEnd?.call(value);
          break;
      }
      return null;
    });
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
      child: UiKitView(
        viewType: _viewType,
        creationParams: _creationParams(),
        creationParamsCodec: const StandardMessageCodec(),
        onPlatformViewCreated: _onPlatformViewCreated,
      ),
    );
  }
}

/// Visual role mapped onto UIKit `UIButton.Configuration` in [EHAppleNativeButton].
enum EHAppleNativeButtonKind {
  text,
  elevated,
  filled,
  tonal,
  outlined,
  icon,
}

/// Real UIKit [UIButton] (`UIButton.Configuration`) embedded via a Flutter
/// PlatformView on iOS. Uses an invisible layout proxy for exact sizing when
/// explicit dimensions are omitted so dialogs/toolbars/rows never clip.
class EHAppleNativeButton extends StatefulWidget {
  final EHAppleNativeButtonKind kind;
  final String? title;
  final IconData? icon;
  final double iconSize;
  final bool compact;
  final Color? tintColor;
  final Color? foregroundColor;
  final double? width;
  final double? height;
  final Widget? sizeProxy;
  final VoidCallback? onPressed;

  const EHAppleNativeButton({
    super.key,
    required this.kind,
    this.title,
    this.icon,
    this.iconSize = 18.0,
    this.compact = false,
    this.tintColor,
    this.foregroundColor,
    this.width,
    this.height,
    this.sizeProxy,
    required this.onPressed,
  });

  @override
  State<EHAppleNativeButton> createState() => _EHAppleNativeButtonState();
}

class _EHAppleNativeButtonState extends State<EHAppleNativeButton> {
  static const String _viewType = 'jhentai/apple_native_button';
  MethodChannel? _channel;
  late String _lastThemeModeKey = AppleNativeShellService.instance.themeModeKey;

  Map<String, Object?> _creationParams() => <String, Object?>{
        'kind': widget.kind.name,
        'title': widget.title,
        'symbol': sfSymbolForIconData(widget.icon),
        'iconSize': widget.iconSize,
        'compact': widget.compact,
        'enabled': widget.onPressed != null,
        'themeMode': AppleNativeShellService.instance.themeModeKey,
        'tintArgb': widget.tintColor?.toARGB32(),
        'foregroundArgb': widget.foregroundColor?.toARGB32(),
      };

  void _syncIfThemeChanged() {
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncIfThemeChanged();
  }

  @override
  void didUpdateWidget(covariant EHAppleNativeButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String nextTheme = AppleNativeShellService.instance.themeModeKey;
    if (oldWidget.kind != widget.kind ||
        oldWidget.title != widget.title ||
        oldWidget.icon != widget.icon ||
        oldWidget.iconSize != widget.iconSize ||
        oldWidget.compact != widget.compact ||
        oldWidget.onPressed != widget.onPressed ||
        oldWidget.tintColor != widget.tintColor ||
        oldWidget.foregroundColor != widget.foregroundColor ||
        nextTheme != _lastThemeModeKey) {
      _lastThemeModeKey = nextTheme;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  void _onPlatformViewCreated(int viewId) {
    final MethodChannel channel = MethodChannel('${_viewType}_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'pressed') {
        widget.onPressed?.call();
      }
      return null;
    });
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget nativeView = UiKitView(
      viewType: _viewType,
      creationParams: _creationParams(),
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );

    final Widget body;
    if (widget.width != null && widget.height != null) {
      body = SizedBox(
        width: widget.width,
        height: widget.height,
        child: nativeView,
      );
    } else if (widget.sizeProxy != null) {
      body = Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Visibility(
            visible: false,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: IgnorePointer(child: widget.sizeProxy!),
          ),
          Positioned.fill(child: nativeView),
        ],
      );
    } else {
      final double minHeight = widget.kind == EHAppleNativeButtonKind.icon ? 40 : 40;
      final double minWidth = widget.kind == EHAppleNativeButtonKind.icon ? 40 : 68;
      body = ConstrainedBox(
        constraints: BoxConstraints(minWidth: minWidth, minHeight: minHeight),
        child: nativeView,
      );
    }

    return Semantics(
      button: true,
      enabled: widget.onPressed != null,
      label: widget.title,
      child: body,
    );
  }
}

/// Entry descriptor for a native UIKit [UIMenu] item.
class EHAppleNativeMenuEntry {
  final int index;
  final String title;
  final IconData? icon;
  final bool selected;
  final bool destructive;
  final bool enabled;

  const EHAppleNativeMenuEntry({
    required this.index,
    required this.title,
    this.icon,
    this.selected = false,
    this.destructive = false,
    this.enabled = true,
  });

  Map<String, Object?> toMap() => <String, Object?>{
        'index': index,
        'title': title,
        'symbol': sfSymbolForIconData(icon),
        'selected': selected,
        'destructive': destructive,
        'enabled': enabled,
      };
}

/// Transparent native UIKit [UIButton] overlay presenting a real system [UIMenu]
/// while preserving the exact Flutter anchor/button layout underneath.
class EHAppleNativeMenuOverlay extends StatefulWidget {
  final Widget child;
  final List<EHAppleNativeMenuEntry> items;
  final ValueChanged<int> onSelected;
  final bool enabled;

  const EHAppleNativeMenuOverlay({
    super.key,
    required this.child,
    required this.items,
    required this.onSelected,
    this.enabled = true,
  });

  @override
  State<EHAppleNativeMenuOverlay> createState() =>
      _EHAppleNativeMenuOverlayState();
}

class _EHAppleNativeMenuOverlayState extends State<EHAppleNativeMenuOverlay> {
  static const String _viewType = 'jhentai/apple_native_menu_button';
  MethodChannel? _channel;

  String get _itemsSignature =>
      '${widget.enabled}|${AppleNativeShellService.instance.themeModeKey}|'
      '${widget.items.map((EHAppleNativeMenuEntry e) => '${e.index}:${e.title}:${e.selected}:${e.destructive}:${e.enabled}:${e.icon?.codePoint}').join(';')}';

  late String _lastSignature = _itemsSignature;

  Map<String, Object?> _creationParams() => <String, Object?>{
        'enabled': widget.enabled,
        'themeMode': AppleNativeShellService.instance.themeModeKey,
        'items': widget.items
            .map((EHAppleNativeMenuEntry e) => e.toMap())
            .toList(growable: false),
      };

  @override
  void didUpdateWidget(covariant EHAppleNativeMenuOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final String sig = _itemsSignature;
    if (sig != _lastSignature) {
      _lastSignature = sig;
      _channel?.invokeMethod('update', _creationParams());
    }
  }

  void _onPlatformViewCreated(int viewId) {
    final MethodChannel channel = MethodChannel('${_viewType}_$viewId');
    _channel = channel;
    channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'selected' && call.arguments is int) {
        widget.onSelected(call.arguments as int);
      }
      return null;
    });
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        widget.child,
        Positioned.fill(
          child: UiKitView(
            viewType: _viewType,
            creationParams: _creationParams(),
            creationParamsCodec: const StandardMessageCodec(),
            onPlatformViewCreated: _onPlatformViewCreated,
          ),
        ),
      ],
    );
  }
}

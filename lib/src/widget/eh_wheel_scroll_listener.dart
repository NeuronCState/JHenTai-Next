import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';

import '../setting/read_setting.dart';

bool get readerZoomModifierPressed =>
    HardwareKeyboard.instance.isControlPressed ||
    HardwareKeyboard.instance.isMetaPressed;

class EHWheelListener extends StatefulWidget {
  final Widget child;
  final ValueChanged<PointerScrollEvent>? onPointerScroll;
  final ValueChanged<bool>? onInstantSwipe;
  final PhotoViewController? controller;

  const EHWheelListener({
    super.key,
    required this.child,
    this.onPointerScroll,
    this.onInstantSwipe,
    this.controller,
  });

  @override
  State<EHWheelListener> createState() => _EHWheelListenerState();
}

class _EHWheelListenerState extends State<EHWheelListener> {
  late bool _zoomModifier = readerZoomModifierPressed;
  int? _swipePointer;
  Offset? _swipeStart;
  final Set<int> _touches = {};

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleModifier);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleModifier);
    super.dispose();
  }

  bool _handleModifier(KeyEvent event) {
    final pressed = readerZoomModifierPressed;
    if (_zoomModifier != pressed) {
      setState(() => _zoomModifier = pressed);
    }
    return false;
  }

  void _onSignal(PointerSignalEvent event) {
    if (widget.controller != null &&
        (event is PointerScaleEvent ||
            (event is PointerScrollEvent && readerZoomModifierPressed))) {
      GestureBinding.instance.pointerSignalResolver.register(event, (_) {
        final factor =
            event is PointerScaleEvent
                ? event.scale
                : math.exp(
                  -(event as PointerScrollEvent).scrollDelta.dy * 0.003,
                );
        _zoom(factor, event.localPosition);
      });
    } else if (event is PointerScrollEvent && !readerZoomModifierPressed) {
      widget.onPointerScroll?.call(event);
    }
  }

  void _zoom(double factor, Offset focalPoint) {
    if (!factor.isFinite || factor <= 0) return;
    final controller = widget.controller!;
    final previous = controller.scale ?? 1;
    final next = (previous * factor).clamp(1.0, readSetting.readerMaxZoom);
    final viewport = context.size!;
    final center = viewport.center(Offset.zero);
    final position =
        controller.position +
        (focalPoint - center - controller.position) * (1 - next / previous);
    final maxX = viewport.width * (next - 1) / 2;
    final maxY = viewport.height * (next - 1) / 2;
    controller.updateMultiple(
      scale: next,
      position: Offset(
        position.dx.clamp(-maxX, maxX),
        position.dy.clamp(-maxY, maxY),
      ),
    );
  }

  void _startSwipe(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    _touches.add(event.pointer);
    if (_touches.length == 1 && (widget.controller?.scale ?? 1) <= 1.01) {
      _swipePointer = event.pointer;
      _swipeStart = event.localPosition;
    } else {
      _swipePointer = null;
    }
  }

  void _finishSwipe(PointerEvent event) {
    _touches.remove(event.pointer);
    if (event.pointer != _swipePointer) return;
    _swipePointer = null;
    if (event is! PointerUpEvent || (widget.controller?.scale ?? 1) > 1.01)
      return;
    final delta = event.localPosition - _swipeStart!;
    if (delta.dx.abs() > 45 && delta.dx.abs() > delta.dy.abs() * 1.5) {
      widget.onInstantSwipe?.call(delta.dx < 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: _onSignal,
      onPointerDown: widget.onInstantSwipe == null ? null : _startSwipe,
      onPointerUp: widget.onInstantSwipe == null ? null : _finishSwipe,
      onPointerCancel: widget.onInstantSwipe == null ? null : _finishSwipe,
      child: AbsorbPointer(
        absorbing: widget.controller != null && _zoomModifier,
        child: widget.child,
      ),
    );
  }
}

/// PhotoView handles touch and desktop PointerPanZoom gestures through its
/// scale recognizer. The wheel listener handles discrete scale/wheel signals.
class EHReaderZoom extends StatefulWidget {
  final Widget child;
  final PhotoViewController? controller;
  final ScaleStateCycle? scaleStateCycle;
  final ValueChanged<PointerScrollEvent>? onPointerScroll;
  final ValueChanged<bool>? onInstantSwipe;

  const EHReaderZoom({
    super.key,
    required this.child,
    this.controller,
    this.scaleStateCycle,
    this.onPointerScroll,
    this.onInstantSwipe,
  });

  @override
  State<EHReaderZoom> createState() => _EHReaderZoomState();
}

class _EHReaderZoomState extends State<EHReaderZoom> {
  late final PhotoViewController _controller =
      widget.controller ?? PhotoViewController();

  @override
  void dispose() {
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return EHWheelListener(
      controller: _controller,
      onPointerScroll: widget.onPointerScroll,
      onInstantSwipe: widget.onInstantSwipe,
      child: PhotoView.customChild(
        controller: _controller,
        backgroundDecoration: const BoxDecoration(color: Colors.transparent),
        initialScale: 1.0,
        minScale: 1.0,
        maxScale: readSetting.readerMaxZoom,
        scaleStateCycle:
            readSetting.enableDoubleTapToScaleUp.value
                ? widget.scaleStateCycle
                : null,
        enableTapDragZoom: readSetting.enableTapDragToScaleUp.value,
        child: widget.child,
      ),
    );
  }
}

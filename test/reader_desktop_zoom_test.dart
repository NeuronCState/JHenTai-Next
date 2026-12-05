import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/widget/eh_wheel_scroll_listener.dart';
import 'package:photo_view/photo_view.dart';

void main() {
  testWidgets(
    'scale signals and modified wheel zoom without scrolling the page',
    (tester) async {
      final controller = PhotoViewController();
      addTearDown(controller.dispose);
      int unmodifiedScrolls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: EHReaderZoom(
            controller: controller,
            onPointerScroll: (_) => unmodifiedScrolls++,
            child: const ColoredBox(color: Colors.blue),
          ),
        ),
      );
      final center = tester.getCenter(find.byType(EHReaderZoom));

      await tester.sendEventToBinding(
        PointerScaleEvent(position: center, scale: 1.4),
      );
      await tester.pump();
      expect(controller.scale, closeTo(1.4, 0.02));

      for (final modifier in [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        final original = controller.scale!;
        await tester.sendKeyDownEvent(modifier);
        await tester.pump();
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: center,
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pump();
        expect(controller.scale, greaterThan(original));
        await tester.sendKeyUpEvent(modifier);
        await tester.pump();
      }
      await tester.sendEventToBinding(
        PointerScrollEvent(position: center, scrollDelta: const Offset(0, -20)),
      );
      expect(unmodifiedScrolls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'trackpad pan-zoom pinches a PhotoView with a list or page axis',
    (tester) async {
      final controller = PhotoViewController();
      addTearDown(controller.dispose);
      for (final axis in Axis.values) {
        controller.reset();
        await tester.pumpWidget(
          MaterialApp(
            home: PhotoViewGestureDetectorScope(
              axis: axis,
              child: EHReaderZoom(
                key: ValueKey(axis),
                controller: controller,
                child: const ColoredBox(color: Colors.blue),
              ),
            ),
          ),
        );
        final center = tester.getCenter(find.byType(EHReaderZoom));
        const pointer = 12;
        await tester.sendEventToBinding(
          PointerPanZoomStartEvent(pointer: pointer, position: center),
        );
        await tester.sendEventToBinding(
          PointerPanZoomUpdateEvent(
            pointer: pointer,
            position: center,
            scale: 1.3,
          ),
        );
        await tester.sendEventToBinding(
          PointerPanZoomUpdateEvent(
            pointer: pointer,
            position: center,
            scale: 1.6,
          ),
        );
        await tester.sendEventToBinding(
          PointerPanZoomEndEvent(pointer: pointer, position: center),
        );
        await tester.pumpAndSettle();
        expect(controller.scale, greaterThan(1.05), reason: 'axis $axis');
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('edge-to-edge wheel zoom keeps pan within the new scale bounds', (tester) async {
    final controller = PhotoViewController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      home: EHWheelListener(controller: controller, child: const ColoredBox(color: Colors.blue)),
    ));
    final viewport = tester.getRect(find.byType(EHWheelListener));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.sendEventToBinding(PointerScrollEvent(
      position: viewport.topLeft + const Offset(1, 1),
      scrollDelta: const Offset(0, -250),
    ));
    await tester.pump();
    final zoomedIn = controller.scale!;
    expect(zoomedIn, greaterThan(1.5));

    await tester.sendEventToBinding(PointerScrollEvent(
      position: viewport.bottomRight - const Offset(1, 1),
      scrollDelta: const Offset(0, 170),
    ));
    await tester.pump();
    final zoomedOut = controller.scale!;
    expect(zoomedOut, allOf(greaterThan(1), lessThan(zoomedIn)));
    expect(controller.position.dx, closeTo(viewport.width * (zoomedOut - 1) / 2, 0.001));
    expect(controller.position.dy, closeTo(viewport.height * (zoomedOut - 1) / 2, 0.001));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

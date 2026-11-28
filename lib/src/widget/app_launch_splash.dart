import 'package:flutter/material.dart';

/// First frame shown while the life-circle beans finish initializing, so the
/// app never sits on a blank native window. iOS/Android theme their native
/// launch surfaces separately, but macOS has no native launch screen, so this
/// Flutter-drawn splash keeps the JHenTai wordmark centered on every platform.
///
/// The background follows the system brightness (white in light / black in
/// dark) and the wordmark inverts against it. It is a deliberately plain
/// [MaterialApp] — none of the GetX/app services are available before the
/// beans initialize, so this must not depend on them.
class AppLaunchSplash extends StatefulWidget {
  const AppLaunchSplash({super.key, this.initialization, this.child});

  /// When supplied, the splash hands off to [child] after initialization.
  /// Leaving it null keeps this widget useful as a standalone splash in tests.
  final Future<void>? initialization;
  final Widget? child;

  @override
  State<AppLaunchSplash> createState() => _AppLaunchSplashState();
}

class _AppLaunchSplashState extends State<AppLaunchSplash>
    with TickerProviderStateMixin {
  late final AnimationController _controller;
  late final AnimationController _handoffController;
  bool _showApp = false;
  bool _handoffCompleted = false;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
    _handoffController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 650),
    )..addStatusListener((AnimationStatus status) {
        if (status == AnimationStatus.completed && mounted) {
          _controller.stop();
          setState(() => _handoffCompleted = true);
        }
      });
    widget.initialization?.then((_) {
      if (mounted) {
        setState(() => _showApp = true);
        _handoffController.forward();
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _handoffController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Brightness brightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final bool dark = brightness == Brightness.dark;
    final Widget splash = _buildSplashWordmark(dark);

    if (widget.child == null || !_showApp) {
      return _buildSplashApp(dark, splash);
    }

    // Keep widget.child outside any outer MaterialApp once the app is ready so
    // GetMaterialApp owns the root Navigator and Overlay (otherwise Get.dialog
    // pushes onto the splash Navigator where Get.back / backRoute can't pop it,
    // and overlays bypass LiquidGlassWidgets.wrap).
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child!,
          if (!_handoffCompleted)
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _handoffController,
                builder: (context, child) {
                  final double t = Curves.easeOutCubic.transform(
                    _handoffController.value,
                  );
                  return Opacity(
                    opacity: (1.0 - t).clamp(0.0, 1.0),
                    child: child,
                  );
                },
                child: _buildSplashApp(dark, splash),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSplashApp(bool dark, Widget splash) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        scaffoldBackgroundColor: dark ? Colors.black : Colors.white,
      ),
      home: Scaffold(body: splash),
    );
  }

  Widget _buildSplashWordmark(bool dark) {
    return Center(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final double value = Curves.easeInOut.transform(_controller.value);
          return Opacity(
            opacity: 0.78 + value * 0.22,
            child: Transform.scale(scale: 0.97 + value * 0.03, child: child),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              'JHenTai-Next',
              style: TextStyle(
                color: dark ? Colors.white : Colors.black,
                fontSize: 42,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.5,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

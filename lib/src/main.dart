import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:jhentai/src/routes/getx_router_observer.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/pages/home_page.dart';
import 'package:jhentai/src/service/app_update_service.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/built_in_blocked_user_service.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/service/frame_rate_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/perf_monitor_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/smart_cache_service.dart';
import 'package:jhentai/src/service/storage_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/volume_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:jhentai/src/setting/my_tags_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/widget/app_launch_splash.dart';
import 'package:jhentai/src/widget/app_manager.dart';

import 'config/theme_config.dart';
import 'network/archive_bot_request.dart';
import 'service/inference_service.dart';
import 'service/image_inpainting_service.dart';
import 'service/lan_device_trust_service.dart';
import 'service/lan_sharing_runtime.dart';
import 'service/lan_unified_state_service.dart';
import 'service/account_pool/account_pool_service.dart';
import 'service/cached_gallery_service.dart';
import 'service/image_route_service.dart';
import 'service/proxy_core/proxy_subscription_service.dart';

List<JHLifeCircleBean> lifeCircleBeans = [
  ehRequest,
  jhRequest,
  archiveBotRequest,
  appUpdateService,
  appReleaseCheckService,
  galleryDownloadService,
  archiveDownloadService,
  localGalleryService,
  cloudConfigService,
  frameRateService,
  historyService,
  isolateService,
  localBlockRuleService,
  localConfigService,
  readProgressService,
  log,
  pathService,
  perfMonitorService,
  quickSearchService,
  scheduleService,
  searchHistoryService,
  smartCacheService,
  storageService,
  superResolutionService,
  imageTranslationService,
  imageInpaintingService,
  lanDeviceTrustService,
  lanUnifiedStateService,
  lanSharingRuntime,
  cachedGalleryService,
  imageRouteService,
  proxySubscriptionService,
  accountPoolService,
  inferenceService,
  tagTranslationService,
  tagSearchOrderOptimizationService,
  volumeService,
  windowService,
  advancedSetting,
  downloadSetting,
  archiveBotSetting,
  ehSetting,
  favoriteSetting,
  mouseSetting,
  myTagsSetting,
  networkSetting,
  performanceSetting,
  preferenceSetting,
  readSetting,
  securitySetting,
  siteSetting,
  styleSetting,
  superResolutionSetting,
  imageTranslationSetting,
  inferenceSetting,
  fishAudioSetting,
  userSetting,
  keyboardShortcutSetting,
  builtInBlockedUserService,
];

bool _flutterUiResourcesInitialized = false;
bool _afterBeanReadyDispatched = false;

void _dispatchAfterBeanReadyOnce() {
  if (_afterBeanReadyDispatched) {
    return;
  }
  _afterBeanReadyDispatched = true;
  for (JHLifeCircleBean bean in lifeCircleBeans) {
    bean.afterBeanReady();
  }
  nativeBridgeService.markEngineReady();
}

Future<void> _initializeFlutterUiResourcesOnce() async {
  if (_flutterUiResourcesInitialized) {
    return;
  }
  // Pre-warm the liquid-glass shaders once before the first frame.
  // Never let shader warm-up failure block mounting the Flutter widget tree.
  try {
    await LiquidGlassWidgets.initialize(
      warmUpImpellerPipeline: !GetPlatform.isMacOS,
    );
  } catch (e, stack) {
    log.warning('LiquidGlassWidgets.initialize failed', e, true);
    log.trace(stack);
  }

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
      statusBarColor: Colors.transparent,
    ),
  );
  _flutterUiResourcesInitialized = true;
}

void _mountFlutterApp(
  Future<void> initialization, {
  bool skipSplash = false,
}) {
  final Widget wrappedApp = LiquidGlassWidgets.wrap(
    child: const MyApp(),
    theme: _buildGlassTheme(),
    adaptiveQuality: true,
    adaptiveConfig: GetPlatform.isMacOS
        ? const GlassAdaptiveScopeConfig(maxQuality: GlassQuality.standard)
        : null,
    brightnessResolver: Theme.maybeBrightnessOf,
  );
  runApp(
    skipSplash
        ? wrappedApp
        : AppLaunchSplash(
            initialization: initialization,
            child: wrappedApp,
          ),
  );
  nativeBridgeService.markFlutterUiMounted();
  if (skipSplash) {
    WidgetsBinding.instance.scheduleForcedFrame();
  }
}

void main(List<String> args) async {
  launchArguments = args;

  if (GetPlatform.isDesktop && runWebViewTitleBarWidget(args)) {
    return;
  }

  WidgetsFlutterBinding.ensureInitialized();

  final bool startInNativeMode = args.contains(kNativeUiLaunchArg);
  lifeCircleBeans = topologicalSort(lifeCircleBeans);
  late final Future<void> initialization;

  nativeBridgeService.initialize(
    nativeMode: startInNativeMode,
    flutterUiMounted: !startInNativeMode,
    prepareFlutterWindowCallback: windowService.initializeFlutterWindow,
    mountFlutterUiCallback: () async {
      await _initializeFlutterUiResourcesOnce();
      _mountFlutterApp(initialization, skipSplash: true);
    },
  );

  if (startInNativeMode) {
    initialization = _initBeansInParallel(lifeCircleBeans);
    await initialization;
    _dispatchAfterBeanReadyOnce();
    return;
  }

  await _initializeFlutterUiResourcesOnce();

  // Keep the Flutter splash mounted while the life-circle beans initialize.
  // AppLaunchSplash then animates the handoff to the real app instead of
  // replacing the whole widget tree abruptly with a second runApp call.
  initialization = _initBeansInParallel(lifeCircleBeans);
  _mountFlutterApp(initialization);
}

/// iOS 26 liquid-glass theme mapped to JHenTai's Apple palette: neutral white
/// glass instead of the package's cool-blue tint, a stronger refractive index
/// for the light bending, and restrained specular edges (lower
/// lightIntensity / ambientStrength) so buttons don't glow harshly.
GlassThemeData _buildGlassTheme() {
  // Phones are high-DPI (about 3x): the shader scales the edge specular by DPR, so the
  // same settings render a much more prominent edge on phones than on desktop.
  // Tone it down there while keeping the desktop look that reads well.
  final bool isMobile = GetPlatform.isMobile;
  return GlassThemeData(
    light: GlassThemeVariant(
      settings: GlassThemeSettings(
        // Visible light fill so the button reads against the background.
        glassColor: Color.fromRGBO(255, 255, 255, isMobile ? 0.15 : 0.28),
        refractiveIndex: 1.8,
        // No full-perimeter rim (fresnel 0). A vertical light makes the
        // shader's mainLight + oppositeLight lobes land on the top AND bottom
        // edges → two clear highlights, dim sides. High-DPI phones get a softer,
        // dimmer lobe so the highlight reads as a faint hint, not a white ring.
        fresnelStrength: 0,
        lightAngle: 1.5708,
        lightIntensity: isMobile ? 0.24 : 0.6,
        ambientStrength: 0,
        specularSharpness: isMobile ? GlassSpecularSharpness.soft : GlassSpecularSharpness.sharp,
      ),
      // Kill the GlassGlow halo ring entirely — the full edge glow users saw
      // came from the glowOpacity=1 halo (glowRadius 20), not the fresnel.
      glowColors: GlassGlowColors(glowOpacity: 0),
    ),
    dark: GlassThemeVariant(
      settings: GlassThemeSettings(
        glassColor: Color.fromRGBO(255, 255, 255, isMobile ? 0.08 : 0.18),
        refractiveIndex: 1.8,
        fresnelStrength: 0,
        lightAngle: 1.5708,
        lightIntensity: isMobile ? 0.20 : 0.55,
        ambientStrength: 0,
        specularSharpness: isMobile ? GlassSpecularSharpness.soft : GlassSpecularSharpness.sharp,
      ),
      glowColors: GlassGlowColors(glowOpacity: 0),
    ),
  );
}

/// Initializes beans in dependency waves: beans whose declared
/// [JHLifeCircleBean.initDependencies] are all initialized run concurrently in
/// the same wave, while cross-wave ordering is preserved exactly as expressed
/// by the dependency graph (identical semantics to the previous serial loop).
Future<void> _initBeansInParallel(List<JHLifeCircleBean> sortedBeans) async {
  final Set<JHLifeCircleBean> remaining = sortedBeans.toSet();
  final Set<JHLifeCircleBean> initialized = <JHLifeCircleBean>{};

  while (remaining.isNotEmpty) {
    final List<JHLifeCircleBean> wave =
        remaining.where((bean) => bean.initDependencies.every(initialized.contains)).toList();

    // topologicalSort visits every dependency before its dependents, so a
    // ready wave always exists unless the graph has a cycle (which the sort
    // already rejects). Guard anyway to never deadlock on a graph mutation.
    if (wave.isEmpty) {
      for (final JHLifeCircleBean bean in remaining) {
        await bean.initBean();
        initialized.add(bean);
      }
      break;
    }

    remaining.removeAll(wave);
    await Future.wait(wave.map((bean) => bean.initBean()));
    initialized.addAll(wave);
  }
}

class MyApp extends StatelessWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    Widget app = GetMaterialApp(
      title: 'JHenTai-Next',
      themeMode: styleSetting.themeMode.value,
      theme: ThemeConfig.theme(
        styleSetting.lightThemeColor.value,
        Brightness.light,
      ),
      darkTheme: ThemeConfig.theme(
        styleSetting.darkThemeColor.value,
        Brightness.dark,
      ),

      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [
        Locale('en', 'US'),
        Locale('zh', 'CN'),
        Locale('zh', 'TW'),
        Locale('ko', 'KR'),
        Locale('pt', 'BR'),
        Locale('ru', 'RU'),
      ],
      locale: preferenceSetting.locale.value,
      fallbackLocale: const Locale('en', 'US'),
      translations: LocaleText(),

      getPages: Routes.pages,
      initialRoute: securitySetting.enablePasswordAuth.isTrue || securitySetting.enableBiometricAuth.isTrue
          ? Routes.lock
          : Routes.home,
      navigatorObservers: [
        GetXRouterObserver(),
        FullScreenPageObserver(),
        AppleNativeShellService.instance.rootRouteObserver,
      ],
      builder: (context, child) => ThemeConfig.wrapWithAppleCupertinoTheme(
        context,
        AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            systemNavigationBarIconBrightness:
                Theme.of(context).brightness == Brightness.dark ? Brightness.light : Brightness.dark,
          ),
          child: AppManager(child: child!),
        ),
      ),

      /// enable swipe back feature
      popGesture: preferenceSetting.enableSwipeBackGesture.isTrue,
      onReady: _dispatchAfterBeanReadyOnce,
    );

    /// https://github.com/flutter/flutter/issues/182444
    if (Platform.isWindows) {
      app = ExcludeSemantics(child: app);
    }
    return app;
  }
}

List<JHLifeCircleBean> topologicalSort(List<JHLifeCircleBean> lifeCircleBeans) {
  // Maps to store the visiting state and result order
  final visiting = <JHLifeCircleBean, bool>{};
  final visited = <JHLifeCircleBean, bool>{};
  final result = <JHLifeCircleBean>[];

  // Helper function for DFS
  void visit(JHLifeCircleBean node) {
    if (visited.containsKey(node)) {
      return;
    }
    if (visiting[node] == true) {
      throw Exception('Circular dependency detected');
    }
    visiting[node] = true;
    for (final dependency in node.initDependencies) {
      visit(dependency);
    }
    visiting[node] = false;
    visited[node] = true;
    result.add(node);
  }

  // Visit all nodes
  for (final node in lifeCircleBeans) {
    visit(node);
  }

  return result.toList();
}

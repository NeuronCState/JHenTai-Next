import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/cookie_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:path/path.dart' as p;
import 'package:webview_flutter/webview_flutter.dart';

/// Isolated WebView login + Cookie paste page for adding a worker account to
/// [AccountPoolService] without touching the primary account's cookies/session.
class AccountPoolWebviewLoginPage extends StatefulWidget {
  const AccountPoolWebviewLoginPage({super.key});

  @override
  State<AccountPoolWebviewLoginPage> createState() =>
      _AccountPoolWebviewLoginPageState();
}

class _AccountPoolWebviewLoginPageState
    extends State<AccountPoolWebviewLoginPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Mobile embedded WebView state (Android / iOS).
  WebViewController? _mobileController;
  bool _mobileWebViewReady = false;
  bool _mobileWebViewLoading = true;

  // Desktop WebView window state (macOS / Windows / Linux).
  Webview? _desktopWebview;
  Directory? _desktopIsolatedDir;
  bool _desktopWindowOpen = false;

  // Shared submission guard.
  bool _submitting = false;
  String? _statusMessage;

  // Cookie paste fallback fields.
  final TextEditingController _memberIdController = TextEditingController();
  final TextEditingController _passHashController = TextEditingController();
  final TextEditingController _igneousController = TextEditingController();
  final TextEditingController _skController = TextEditingController();

  bool get _isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    if (!_isDesktop) {
      unawaited(_initMobileWebView());
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _memberIdController.dispose();
    _passHashController.dispose();
    _igneousController.dispose();
    _skController.dispose();
    if (_desktopWebview != null) {
      try {
        _desktopWebview!.close();
      } catch (_) {}
      _desktopWebview = null;
    }
    unawaited(_cleanupDesktopIsolatedDir());
    super.dispose();
  }

  Future<void> _initMobileWebView() async {
    try {
      await WebViewCookieManager().clearCookies();
    } catch (e) {
      log.warning('Failed to clear mobile webview cookies before pool login: $e');
    }

    final WebViewController controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (String url) {
            if (mounted) {
              setState(() => _mobileWebViewLoading = true);
            }
            unawaited(_tryExtractMobileCookies(url));
          },
          onPageFinished: (String url) {
            if (mounted) {
              setState(() => _mobileWebViewLoading = false);
            }
            unawaited(_tryExtractMobileCookies(url));
          },
          onWebResourceError: (_) {
            if (mounted) {
              setState(() => _mobileWebViewLoading = false);
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(EHConsts.ELogin));

    if (!mounted) {
      return;
    }
    setState(() {
      _mobileController = controller;
      _mobileWebViewReady = true;
    });
  }

  Future<void> _resetMobileWebView() async {
    if (_submitting) {
      return;
    }
    setState(() {
      _mobileWebViewReady = false;
      _mobileWebViewLoading = true;
      _statusMessage = null;
    });
    await _initMobileWebView();
  }

  Future<void> _tryExtractMobileCookies(String url) async {
    if (_submitting || _mobileController == null) {
      return;
    }
    if (!_isEhHost(url)) {
      return;
    }
    try {
      final Object raw = await _mobileController!.runJavaScriptReturningResult(
        'document.cookie',
      );
      final String cookieString = _normalizeJsString(raw.toString());
      final Map<String, String>? captured = _extractPoolCookies(cookieString);
      if (captured == null) {
        return;
      }
      await _submitCapturedCookies(captured, clearMobileWebView: true);
    } catch (_) {
      // Page may still be transitioning; ignore transient JS evaluation errors.
    }
  }

  Future<void> _launchDesktopWebView() async {
    if (_submitting || _desktopWindowOpen) {
      return;
    }
    if (accountPoolService.totalCount >= AccountPoolService.maxTotalAccounts) {
      toast('accountPoolFullHint'.tr);
      return;
    }
    if (!await WebviewWindow.isWebviewAvailable()) {
      toast('webLoginIsDisabled'.tr);
      return;
    }

    await _cleanupDesktopIsolatedDir();
    final Directory isolatedDir = Directory(
      p.join(
        pathService.tempDir.path,
        'account_pool_login_${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await isolatedDir.create(recursive: true);
    _desktopIsolatedDir = isolatedDir;

    // Clear WebView storage before opening so the new login starts fresh
    // without inheriting any prior WebView session (primary Dio cookies live
    // in EHCookieManager's PersistCookieJar and are never touched).
    try {
      await WebviewWindow.clearAll(userDataFolderWindows: isolatedDir.path);
    } catch (e) {
      log.warning('Failed to clear desktop webview state before pool login: $e');
    }

    final Webview webview = await WebviewWindow.create(
      configuration: CreateConfiguration(
        windowWidth: 900,
        windowHeight: 680,
        title: 'accountPoolWebViewLogin'.tr,
        titleBarTopPadding: Platform.isMacOS ? 24 : 0,
        userDataFolderWindows: isolatedDir.path,
      ),
    );

    _desktopWebview = webview;
    if (mounted) {
      setState(() {
        _desktopWindowOpen = true;
        _statusMessage = 'accountPoolWebViewWaiting'.tr;
      });
    }

    void checkCookies([String? url]) {
      unawaited(_tryExtractDesktopCookies(webview, url));
    }

    webview.addOnUrlRequestCallback(checkCookies);
    webview.isNavigating.addListener(() {
      if (!webview.isNavigating.value) {
        checkCookies();
      }
    });
    webview.onClose.whenComplete(() {
      if (_desktopWebview == webview) {
        _desktopWebview = null;
      }
      unawaited(_cleanupDesktopIsolatedDir(clearWebviewStore: true));
      if (mounted) {
        setState(() {
          _desktopWindowOpen = false;
          if (!_submitting) {
            _statusMessage = null;
          }
        });
      }
    });

    webview.launch(EHConsts.ELogin);
  }

  Future<void> _tryExtractDesktopCookies(Webview webview, String? url) async {
    if (_submitting) {
      return;
    }
    try {
      final String? rawHref =
          url ?? await webview.evaluateJavaScript('window.location.href');
      final String href = _normalizeJsString(rawHref ?? '');
      if (href.isNotEmpty && !_isEhHost(href)) {
        return;
      }
      final String? rawCookie = await webview.evaluateJavaScript(
        'document.cookie',
      );
      if (rawCookie == null) {
        return;
      }
      final String cookieString = _normalizeJsString(rawCookie);
      final Map<String, String>? captured = _extractPoolCookies(cookieString);
      if (captured == null) {
        return;
      }
      try {
        webview.close();
      } catch (_) {}
      await _submitCapturedCookies(captured, clearDesktopWebView: true);
    } catch (_) {
      // Window may be navigating or closing.
    }
  }

  Future<void> _cleanupDesktopIsolatedDir({
    bool clearWebviewStore = false,
  }) async {
    final Directory? dir = _desktopIsolatedDir;
    _desktopIsolatedDir = null;
    if (clearWebviewStore) {
      try {
        await WebviewWindow.clearAll(
          userDataFolderWindows: dir?.path ?? 'webview_window_WebView2',
        );
      } catch (_) {}
    }
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  bool _isEhHost(String url) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null) {
      return false;
    }
    final String host = uri.host.toLowerCase();
    return host == 'e-hentai.org' ||
        host.endsWith('.e-hentai.org') ||
        host == 'exhentai.org' ||
        host.endsWith('.exhentai.org');
  }

  String _normalizeJsString(String raw) {
    final String trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed == 'null' || trimmed == 'undefined') {
      return '';
    }
    try {
      final Object? decoded = jsonDecode(trimmed);
      if (decoded is String) {
        return decoded;
      }
    } catch (_) {}
    return trimmed.replaceAll('"', '');
  }

  /// Extracts `ipb_member_id`, `ipb_pass_hash`, and optional `igneous` / `sk`
  /// from a `document.cookie` string. Returns null if not yet logged in.
  Map<String, String>? _extractPoolCookies(String cookieString) {
    if (!CookieUtil.validateCookiesString(cookieString)) {
      return null;
    }
    final List<Cookie> parsed = AccountPoolParsers.parseCookiesInput(
      cookieString,
    );
    final Map<String, String> result = <String, String>{};
    for (final Cookie cookie in parsed) {
      switch (cookie.name) {
        case 'ipb_member_id':
        case 'ipb_pass_hash':
        case 'igneous':
        case 'sk':
          if (cookie.value.isNotEmpty) {
            result[cookie.name] = cookie.value;
          }
      }
    }
    final String? memberId = result['ipb_member_id'];
    final String? passHash = result['ipb_pass_hash'];
    if (memberId == null ||
        memberId == '0' ||
        int.tryParse(memberId) == null ||
        passHash == null ||
        passHash.isEmpty ||
        passHash == '0') {
      return null;
    }
    if (result['igneous'] == 'mystery' || result['igneous'] == 'deleted') {
      result.remove('igneous');
    }
    return result;
  }

  Future<void> _submitCapturedCookies(
    Map<String, String> cookies, {
    bool clearMobileWebView = false,
    bool clearDesktopWebView = false,
  }) async {
    if (_submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _statusMessage = 'accountPoolVerifying'.tr;
    });

    try {
      if (clearMobileWebView) {
        try {
          await WebViewCookieManager().clearCookies();
        } catch (_) {}
      }
      if (clearDesktopWebView) {
        await _cleanupDesktopIsolatedDir(clearWebviewStore: true);
      }

      final AccountPoolSlot slot = await accountPoolService.addAccountByCookies(
        cookies,
      );
      log.info(
        'Added pool account slot #${slot.slotNumber} (memberId=${slot.ipbMemberId})',
      );
      toast(
        'accountPoolAddSuccess'.trParams(<String, String>{
          'slot': '#${slot.slotNumber}',
        }),
      );
      if (mounted) {
        backRoute(currentRoute: Routes.accountPoolWebviewLogin);
      }
    } on AccountPoolException catch (e) {
      log.warning('Add pool account rejected: ${e.code}');
      snack('accountPoolAddFailed'.tr, _localizePoolError(e));
      if (mounted) {
        setState(() {
          _submitting = false;
          _statusMessage = null;
        });
      }
    } catch (e) {
      log.error('Add pool account failed', e.toString());
      snack('accountPoolAddFailed'.tr, e.toString());
      if (mounted) {
        setState(() {
          _submitting = false;
          _statusMessage = null;
        });
      }
    }
  }

  String _localizePoolError(AccountPoolException e) {
    switch (e.code) {
      case 'pool_full':
        return 'accountPoolFullHint'.tr;
      case 'duplicate_account':
        return 'accountPoolDuplicateHint'.tr;
      case 'invalid_cookies':
        return 'invalidCookie'.tr;
      default:
        return e.message;
    }
  }

  Future<void> _pasteFromClipboard() async {
    final String? raw = (await Clipboard.getData('text/plain'))?.text;
    if (raw == null || raw.trim().isEmpty) {
      return;
    }
    final Match? memberMatch = RegExp(
      r'ipb_member_id[=:]\s?(\w+)',
    ).firstMatch(raw);
    final Match? hashMatch = RegExp(
      r'ipb_pass_hash[=:]\s?(\w+)',
    ).firstMatch(raw);
    final Match? igneousMatch = RegExp(
      r'igneous[=:]\s?(\w+)',
    ).firstMatch(raw);
    final Match? skMatch = RegExp(r'(?:^|[;\s,])sk[=:]\s?(\w+)').firstMatch(raw);

    if (memberMatch != null) {
      _memberIdController.text = memberMatch.group(1)!;
    }
    if (hashMatch != null) {
      _passHashController.text = hashMatch.group(1)!;
    }
    if (igneousMatch != null) {
      _igneousController.text = igneousMatch.group(1)!;
    }
    if (skMatch != null) {
      _skController.text = skMatch.group(1)!;
    }
    if (memberMatch != null || hashMatch != null) {
      toast('clipboardCookieDetected'.tr);
    }
  }

  Future<void> _submitPastedCookies() async {
    final String memberId = _memberIdController.text.trim();
    final String passHash = _passHashController.text.trim();
    final String igneous = _igneousController.text.trim();
    final String sk = _skController.text.trim();

    if (memberId.isEmpty || passHash.isEmpty) {
      toast('cookieIsBlack'.tr);
      return;
    }
    Get.focusScope?.unfocus();

    final Map<String, String> cookies = <String, String>{
      'ipb_member_id': memberId,
      'ipb_pass_hash': passHash,
      if (igneous.isNotEmpty &&
          igneous != 'null' &&
          igneous != 'mystery' &&
          igneous != 'deleted')
        'igneous': igneous,
      if (sk.isNotEmpty && sk != 'null') 'sk': sk,
    };
    await _submitCapturedCookies(cookies);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        title: Text('accountPoolAddTitle'.tr),
        leading: ThemeConfig.isApple
            ? EHAppleIconButton(
                icon: const Icon(CupertinoIcons.back),
                onPressed: () =>
                    backRoute(currentRoute: Routes.accountPoolWebviewLogin),
              )
            : null,
        actions: [
          if (!_isDesktop && _tabController.index == 0)
            EHAppleIconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'reload'.tr,
              onPressed: _submitting ? null : _resetMobileWebView,
            ),
        ],
        bottom: TabBar(
          controller: _tabController,
          onTap: (_) => setState(() {}),
          tabs: [
            Tab(text: 'accountPoolWebViewTab'.tr),
            Tab(text: 'accountPoolCookieTab'.tr),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildWebViewTab(context),
          _buildCookieTab(context),
        ],
      ),
    );
  }

  Widget _buildWebViewTab(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    if (_submitting) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_statusMessage ?? 'accountPoolVerifying'.tr),
          ],
        ),
      );
    }

    if (!_isDesktop) {
      return Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            color: theme.colorScheme.surfaceContainerHighest,
            child: Text(
              'accountPoolIsolatedHint'.tr,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          if (_mobileWebViewLoading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _mobileWebViewReady && _mobileController != null
                ? WebViewWidget(controller: _mobileController!)
                : const Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }

    // Desktop (macOS / Windows / Linux): launch isolated desktop_webview_window.
    return ListenableBuilder(
      listenable: accountPoolService,
      builder: (BuildContext context, _) {
        final bool isFull =
            accountPoolService.totalCount >=
            AccountPoolService.maxTotalAccounts;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.public,
                    size: 56,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'accountPoolWebViewLogin'.tr,
                    style: theme.textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'accountPoolIsolatedHint'.tr,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'accountPoolSlotCount'.trParams(<String, String>{
                      'current': '${accountPoolService.totalCount}',
                      'max': '${AccountPoolService.maxTotalAccounts}',
                    }),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: EHAppleFilledButton(
                      onPressed:
                          (isFull || _desktopWindowOpen)
                              ? null
                              : _launchDesktopWebView,
                      child: Text(
                        _desktopWindowOpen
                            ? 'accountPoolWebViewWaiting'.tr
                            : 'launchWebLogin'.tr,
                      ),
                    ),
                  ),
                  if (isFull) ...[
                    const SizedBox(height: 12),
                    Text(
                      'accountPoolFullHint'.tr,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCookieTab(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return ListenableBuilder(
      listenable: accountPoolService,
      builder: (BuildContext context, _) {
        final bool isFull =
            accountPoolService.totalCount >=
            AccountPoolService.maxTotalAccounts;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'accountPoolCookieHint'.tr,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 16),
                  EHAppleTextField(
                    controller: _memberIdController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'ipb_member_id *',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  EHAppleTextField(
                    controller: _passHashController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'ipb_pass_hash *',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  EHAppleTextField(
                    controller: _igneousController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'igneousHint'.tr,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  EHAppleTextField(
                    controller: _skController,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: 'accountPoolSkHint'.tr,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: EHAppleTextButton(
                          onPressed: _submitting ? null : _pasteFromClipboard,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.paste, size: 18),
                              const SizedBox(width: 6),
                              Text('parse'.tr),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 2,
                        child: EHAppleFilledButton(
                          onPressed:
                              (isFull || _submitting)
                                  ? null
                                  : _submitPastedCookies,
                          child:
                              _submitting
                                  ? const SizedBox.square(
                                    dimension: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                  : Text('accountPoolAddSubmit'.tr),
                        ),
                      ),
                    ],
                  ),
                  if (isFull) ...[
                    const SizedBox(height: 12),
                    Text(
                      'accountPoolFullHint'.tr,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

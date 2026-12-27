import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/consts/jh_consts.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/service/app_release_update/app_release_download.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/app_release_update/release_asset_matcher.dart';
import 'package:jhentai/src/utils/byte_util.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher_string.dart';

import 'app_release_page_logic.dart';
import 'app_release_page_state.dart';

/// In-app update page: shows the newest stable release with its notes and a
/// download button for the current platform's package. iOS only offers the
/// jump to the GitHub release page.
class AppReleasePage extends StatelessWidget {
  final AppReleasePageLogic logic = Get.put<AppReleasePageLogic>(
    AppReleasePageLogic(),
  );
  final AppReleasePageState state = Get.find<AppReleasePageLogic>().state;

  AppReleasePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        title: Text('appRelease'.tr),
        actions: [
          EHAppleIconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => logic.refreshCheck(force: true),
          ),
        ],
      ),
      body: GetBuilder<AppReleasePageLogic>(
        builder:
            (_) => LoadingStateIndicator(
              loadingState: state.loadingState,
              loadingWidgetBuilder:
                  () => Center(child: Text('checkingUpdate'.tr)),
              errorTapCallback: () => logic.refreshCheck(force: true),
              errorWidgetBuilder:
                  () => _CheckErrorView(
                    onRetry: () => logic.refreshCheck(force: true),
                  ),
              successWidgetBuilder: () => _buildSuccessBody(context),
            ),
      ),
    );
  }

  Widget _buildSuccessBody(BuildContext context) {
    final GithubRelease? release = state.release;
    if (release == null) {
      return ListView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          _buildChannelPicker(context),
          const SizedBox(height: 32),
          Center(
            child: Text(
              'alreadyLatestVersion'.tr,
              style: const TextStyle(fontSize: 16),
            ),
          ),
          const SizedBox(height: 24),
          _buildFeedbackEntry(context),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      children: [
        _buildChannelPicker(context),
        const SizedBox(height: 12),
        if (state.checkError != null) _buildOfflineBanner(context),
        if (!state.hasUpdate) _buildAlreadyLatestBanner(context),
        _buildVersionHeader(context, release),
        _buildActions(context),
        const Divider(height: 32),
        Text(
          'releaseNotes'.tr,
          style: Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        _ReleaseNotesBody(markdown: release.body),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildChannelPicker(BuildContext context) {
    return Obx(
      () => Row(
        children: [
          Text(
            'updateChannel'.tr,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).hintColor,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SegmentedButton<AppReleaseChannel>(
              segments: [
                ButtonSegment<AppReleaseChannel>(
                  value: AppReleaseChannel.stable,
                  label: Text('stableChannel'.tr),
                ),
                ButtonSegment<AppReleaseChannel>(
                  value: AppReleaseChannel.prerelease,
                  label: Text('prereleaseChannel'.tr),
                ),
              ],
              selected: <AppReleaseChannel>{state.selectedChannel.value},
              onSelectionChanged: (Set<AppReleaseChannel> selection) {
                if (selection.isNotEmpty) {
                  logic.selectChannel(selection.first);
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOfflineBanner(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Card(
      color: colors.errorContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.cloud_off, size: 18, color: colors.onErrorContainer),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'cachedReleaseHint'.tr,
                style: TextStyle(color: colors.onErrorContainer),
              ),
            ),
            TextButton(
              onPressed: () => logic.refreshCheck(force: true),
              child: Text('reload'.tr),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAlreadyLatestBanner(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(Icons.check_circle, color: Colors.green.shade400, size: 20),
          const SizedBox(width: 8),
          Text(
            'alreadyLatestVersion'.tr,
            style: TextStyle(
              color: Colors.green.shade400,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVersionHeader(BuildContext context, GithubRelease release) {
    final String? publishedDate = _formatPublishedDate(release.publishedAt);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(release.title, style: Theme.of(context).textTheme.titleLarge),
        Row(
          children: [
            Text(
              release.tagName,
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
            if (publishedDate != null)
              Text(
                '  ·  $publishedDate',
                style: TextStyle(color: Theme.of(context).hintColor),
              ),
          ],
        ).marginOnly(top: 2),
        Text(
          '${'CurrentVersion'.tr}: ${state.currentVersion}',
          style: TextStyle(color: Theme.of(context).hintColor),
        ).marginOnly(top: 6),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    final bool onIOS = currentAppReleasePlatform() == AppReleasePlatform.iOS;

    return Obx(() {
      final GithubReleaseAsset? asset = state.matchedAsset.value;
      final bool hasAnyAsset =
          state.fullAsset.value != null || state.liteAsset.value != null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!onIOS && hasAnyAsset) _buildEditionPicker(context).marginOnly(top: 10),
          if (!onIOS && state.hasUpdate) ...[
            if (asset == null)
              Text('noAssetForCurrentPlatform'.tr).marginOnly(top: 8)
            else
              _buildDownloadArea(context, asset),
          ] else if (!onIOS && asset != null) ...[
            // Already up to date: keep download available as a secondary action.
            if (state.downloadPhase.value != AppReleaseDownloadPhase.idle)
              _buildDownloadArea(context, asset)
            else
              OutlinedButton.icon(
                onPressed: logic.startDownload,
                icon: const Icon(Icons.download, size: 18),
                label: Text(
                  asset.sizeBytes > 0
                      ? '${'downloadCurrentRelease'.tr} (${byte2String(asset.sizeBytes.toDouble())})'
                      : 'downloadCurrentRelease'.tr,
                ),
              ).marginOnly(top: 8),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _buildGitHubEntry(context),
              _buildFeedbackEntry(context),
            ],
          ).marginOnly(top: 12),
        ],
      );
    });
  }

  Widget _buildEditionPicker(BuildContext context) {
    final GithubReleaseAsset? full = state.fullAsset.value;
    final GithubReleaseAsset? lite = state.liteAsset.value;
    String labelFor(String base, GithubReleaseAsset? asset) =>
        asset != null && asset.sizeBytes > 0
            ? '$base (${byte2String(asset.sizeBytes.toDouble())})'
            : base;
    return SegmentedButton<AppReleaseEdition>(
      segments: [
        ButtonSegment<AppReleaseEdition>(
          value: AppReleaseEdition.full,
          label: Text(labelFor('editionFull'.tr, full)),
          enabled: full != null,
        ),
        ButtonSegment<AppReleaseEdition>(
          value: AppReleaseEdition.lite,
          label: Text(labelFor('editionLite'.tr, lite)),
          enabled: lite != null,
        ),
      ],
      selected: <AppReleaseEdition>{state.selectedEdition.value},
      onSelectionChanged: (Set<AppReleaseEdition> selection) {
        if (selection.isNotEmpty) {
          logic.selectEdition(selection.first);
        }
      },
    );
  }

  Widget _buildFeedbackEntry(BuildContext context) {
    return OutlinedButton.icon(
      onPressed:
          () => launchUrlString(
            appReleaseCheckService.buildFeedbackUrl(
              releaseTag: state.release?.tagName,
            ),
            mode: LaunchMode.externalApplication,
          ),
      icon: const Icon(Icons.bug_report_outlined, size: 18),
      label: Text('feedbackIssue'.tr),
    );
  }

  Widget _buildDownloadArea(BuildContext context, GithubReleaseAsset asset) {
    return Obx(() {
      final AppReleaseDownloadPhase phase = state.downloadPhase.value;
      switch (phase) {
        case AppReleaseDownloadPhase.running:
        case AppReleaseDownloadPhase.paused:
          return _buildProgress(context, phase);
        case AppReleaseDownloadPhase.completed:
          return _buildCompleted(context);
        case AppReleaseDownloadPhase.failed:
          return _buildFailed(context);
        case AppReleaseDownloadPhase.idle:
          return _buildDownloadButton(context, asset);
      }
    });
  }

  Widget _buildDownloadButton(BuildContext context, GithubReleaseAsset asset) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FilledButton.icon(
          onPressed: logic.startDownload,
          icon: const Icon(Icons.download),
          label: Text(
            asset.sizeBytes > 0
                ? '${'downloadUpdate'.tr} (${byte2String(asset.sizeBytes.toDouble())})'
                : 'downloadUpdate'.tr,
          ),
        ).marginOnly(top: 8),
        TextButton(
          onPressed: logic.dismissCurrentRelease,
          child: Text(
            'dismiss'.tr,
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        ),
      ],
    );
  }

  Widget _buildProgress(BuildContext context, AppReleaseDownloadPhase phase) {
    final int total = state.totalBytes.value;
    final int received = state.receivedBytes.value;
    final double? fraction =
        total > 0 ? (received / total).clamp(0.0, 1.0) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(value: fraction).marginOnly(top: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                total > 0
                    ? '${byte2String(received.toDouble())} / ${byte2String(total.toDouble())}'
                        '  ·  ${byte2String(state.bytesPerSecond.value)}/s'
                    : byte2String(received.toDouble()),
                style: TextStyle(color: Theme.of(context).hintColor),
              ),
            ),
            EHAppleIconButton(
              icon: Icon(
                phase == AppReleaseDownloadPhase.running
                    ? Icons.pause
                    : Icons.play_arrow,
              ),
              onPressed:
                  phase == AppReleaseDownloadPhase.running
                      ? logic.pauseDownload
                      : logic.resumeDownload,
            ),
            EHAppleIconButton(
              icon: const Icon(Icons.close),
              onPressed: logic.cancelDownload,
            ),
          ],
        ).marginOnly(top: 6),
      ],
    );
  }

  Widget _buildCompleted(BuildContext context) {
    final String? filePath = logic.downloadedFilePath();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.check_circle, color: Colors.green.shade400, size: 20),
            Text('updateDownloadCompleted'.tr).marginOnly(left: 6),
          ],
        ).marginOnly(top: 8),
        if (filePath != null)
          Text(
            Platform.isAndroid
                ? '${'savedPath'.tr}: ${readableDownloadPath(filePath)}'
                : p.basename(filePath),
            style: TextStyle(color: Theme.of(context).hintColor, fontSize: 12),
          ).marginOnly(top: 2),
        if (!Platform.isAndroid && filePath != null)
          OutlinedButton.icon(
            onPressed: () => openContainingFolder(filePath),
            icon: const Icon(Icons.folder_open),
            label: Text('openContainingFolder'.tr),
          ).marginOnly(top: 8),
        TextButton(
          onPressed: logic.deleteDownloadedPackage,
          child: Text(
            'reDownload'.tr,
            style: TextStyle(color: Theme.of(context).hintColor),
          ),
        ),
      ],
    );
  }

  Widget _buildFailed(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'downloadFailed'.tr +
              (state.downloadError.value == null
                  ? ''
                  : ': ${state.downloadError.value}'),
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ).marginOnly(top: 8),
        OutlinedButton.icon(
          onPressed: logic.startDownload,
          icon: const Icon(Icons.refresh),
          label: Text('reload'.tr),
        ).marginOnly(top: 8),
      ],
    );
  }

  Widget _buildGitHubEntry(BuildContext context) {
    final String url = state.release?.htmlUrl ?? '';
    return OutlinedButton.icon(
      onPressed:
          () => launchUrlString(
            url.isNotEmpty ? url : JHConsts.releasesUrl,
            mode: LaunchMode.externalApplication,
          ),
      icon: const Icon(Icons.open_in_new, size: 18),
      label: Text('openReleasesPage'.tr),
    );
  }

  static String? _formatPublishedDate(String? isoTime) {
    if (isoTime == null || isoTime.isEmpty) {
      return null;
    }
    final DateTime? time = DateTime.tryParse(isoTime);
    if (time == null) {
      return null;
    }
    return DateFormat('yyyy-MM-dd').format(time);
  }
}

class _CheckErrorView extends StatelessWidget {
  const _CheckErrorView({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onRetry,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.refresh,
            size: 30,
            color: UIConfig.loadingStateIndicatorButtonColor(context),
          ),
          Text('checkUpdateFailed'.tr).marginOnly(top: 8),
        ],
      ),
    );
  }
}

/// A deliberately small markdown renderer for GitHub release notes: headings,
/// bullet / numbered lists, fenced code, quotes, rules, bold, inline code and
/// links. Anything more exotic degrades to plain text.
class _ReleaseNotesBody extends StatelessWidget {
  const _ReleaseNotesBody({required this.markdown});

  final String markdown;

  static final RegExp _inline = RegExp(
    r'!\[([^\]]*)\]\(([^)]+)\)|\*\*(.+?)\*\*|`([^`]+)`|\[([^\]]+)\]\(([^)]+)\)',
  );

  @override
  Widget build(BuildContext context) {
    final List<Widget> blocks = <Widget>[];
    final List<String> codeLines = <String>[];
    bool inCodeFence = false;

    for (final String line in markdown.split('\n')) {
      if (line.trimLeft().startsWith('```')) {
        if (inCodeFence) {
          blocks.add(_codeBlock(codeLines.join('\n'), context));
          codeLines.clear();
        }
        inCodeFence = !inCodeFence;
        continue;
      }
      if (inCodeFence) {
        codeLines.add(line);
        continue;
      }
      blocks.add(_block(line, context));
    }
    if (codeLines.isNotEmpty) {
      blocks.add(_codeBlock(codeLines.join('\n'), context));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: blocks,
    );
  }

  Widget _block(String line, BuildContext context) {
    final String trimmed = line.trim();

    if (trimmed.isEmpty) {
      return const SizedBox(height: 8);
    }
    final RegExpMatch? heading = RegExp(
      r'^(#{1,6})\s+(.*)$',
    ).firstMatch(trimmed);
    if (heading != null) {
      final int level = heading.group(1)!.length.clamp(1, 4);
      final double size = <double>[20, 18, 16, 15][level - 1];
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          heading.group(2)!,
          style: TextStyle(fontSize: size, fontWeight: FontWeight.bold),
        ),
      );
    }
    if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
      return const Divider(height: 16);
    }
    final RegExpMatch? quote = RegExp(r'^>\s?(.*)$').firstMatch(trimmed);
    if (quote != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 3, color: Theme.of(context).colorScheme.primary),
            Expanded(
              child: _inlineText(quote.group(1)!, context).marginOnly(left: 8),
            ),
          ],
        ),
      );
    }
    final RegExpMatch? bullet = RegExp(r'^(\s*)[-*+]\s+(.*)$').firstMatch(line);
    if (bullet != null) {
      final int indent = (bullet.group(1)!.length ~/ 2).clamp(0, 4);
      return Padding(
        padding: EdgeInsets.only(left: 12.0 + indent * 16, top: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('•  '),
            Expanded(child: _inlineText(bullet.group(2)!, context)),
          ],
        ),
      );
    }
    final RegExpMatch? ordered = RegExp(
      r'^(\s*)(\d+)[.)]\s+(.*)$',
    ).firstMatch(line);
    if (ordered != null) {
      final int indent = (ordered.group(1)!.length ~/ 2).clamp(0, 4);
      return Padding(
        padding: EdgeInsets.only(left: 12.0 + indent * 16, top: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${ordered.group(2)!}.  '),
            Expanded(child: _inlineText(ordered.group(3)!, context)),
          ],
        ),
      );
    }
    return _inlineText(trimmed, context).marginOnly(top: 2);
  }

  Widget _codeBlock(String code, BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: SelectableText(
        code,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5),
      ),
    );
  }

  /// Builds a selectable paragraph with bold / inline-code / link spans.
  Widget _inlineText(String text, BuildContext context) {
    final TextStyle base = DefaultTextStyle.of(context).style;
    final TextStyle codeStyle = base.copyWith(
      fontFamily: 'monospace',
      color: Theme.of(context).colorScheme.secondary,
    );
    final TextStyle linkStyle = base.copyWith(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );

    final List<InlineSpan> spans = <InlineSpan>[];
    int cursor = 0;
    for (final RegExpMatch match in _inline.allMatches(text)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      if (match.group(1) != null) {
        // Images degrade to a link with their alt text.
        spans.add(
          TextSpan(
            text: match.group(1)!.isEmpty ? '[image]' : match.group(1)!,
            style: linkStyle,
            recognizer: _openLink(match.group(2)!),
          ),
        );
      } else if (match.group(3) != null) {
        spans.add(
          TextSpan(
            text: match.group(3)!,
            style: base.copyWith(fontWeight: FontWeight.bold),
          ),
        );
      } else if (match.group(4) != null) {
        spans.add(TextSpan(text: match.group(4)!, style: codeStyle));
      } else if (match.group(5) != null) {
        spans.add(
          TextSpan(
            text: match.group(5)!,
            style: linkStyle,
            recognizer: _openLink(match.group(6)!),
          ),
        );
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return SelectableText.rich(TextSpan(style: base, children: spans));
  }

  static GestureRecognizer _openLink(String url) {
    return TapGestureRecognizer()
      ..onTap =
          () => launchUrlString(url, mode: LaunchMode.externalApplication);
  }
}

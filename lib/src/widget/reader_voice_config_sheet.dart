import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_whisper_asr_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:jhentai/src/widget/eh_glass_dialog.dart';
import 'package:jhentai/src/widget/lite_edition_placeholder.dart';
import 'package:jhentai/src/widget/onnx_model_tile.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:path/path.dart' as p;

/// In-reader quick configuration sheet/drawer for Fish Audio 3/2 voice
/// inference, floating ball visibility, playback behavior, and sampling params.
class ReaderVoiceConfigSheet extends StatefulWidget {
  const ReaderVoiceConfigSheet({
    super.key,
    this.onOpenAdvancedSettings,
    this.onClose,
    this.isMobileOverride,
  });

  final VoidCallback? onOpenAdvancedSettings;
  final VoidCallback? onClose;
  final bool? isMobileOverride;

  @override
  State<ReaderVoiceConfigSheet> createState() => _ReaderVoiceConfigSheetState();
}

class _ReaderVoiceConfigSheetState extends State<ReaderVoiceConfigSheet> {
  static const List<int> _debounceOptions = <int>[0, 300, 600, 1000];

  late final bool _isMobile;

  @override
  void initState() {
    super.initState();
    _isMobile =
        widget.isMobileOverride ?? (GetPlatform.isAndroid || GetPlatform.isIOS);
  }

  bool _isTranscribing = false;

  @override
  Widget build(BuildContext context) {
    final Widget body = SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    'readerVoiceSettings'.tr,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                EHAppleIconButton(
                  tooltip: 'fishAudioSetting'.tr,
                  onPressed: () {
                    if (widget.onOpenAdvancedSettings != null) {
                      widget.onOpenAdvancedSettings!();
                    } else {
                      Navigator.of(context).pop();
                      toRoute(Routes.fishAudio);
                    }
                  },
                  icon: const Icon(Icons.settings_outlined),
                ),
                EHAppleIconButton(
                  onPressed:
                      widget.onClose ?? () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (isLiteEdition)
            const LiteEditionPlaceholder()
          else
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                child: Obx(() {
                  final String? modelId = fishAudioSetting.selectedModelId.value;
                  final FishAudioModelDescriptor? model =
                      modelId == null
                          ? null
                          : FishAudioModelCatalog.find(modelId);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (_isMobile && !lanDeviceTrustService.hasConnectedDevice)
                        _buildMobileGateBanner(context),
                      _sectionTitle(context, 'readerVoiceSectionPlayback'.tr),
                      EHAppleSwitchListTile(
                        key: const ValueKey('reader-voice-floating-ball-toggle'),
                        title: Text('readerVoiceFloatingBall'.tr),
                        subtitle: Text('readerVoiceFloatingBallHint'.tr),
                        value: fishAudioSetting.enableVoiceFloatingBall.value,
                        onChanged: fishAudioSetting.saveEnableVoiceFloatingBall,
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoiceAutoSpeak'.tr),
                        subtitle: Text('readerVoiceAutoSpeakHint'.tr),
                        value: fishAudioSetting.autoSpeakOnPageTurn.value,
                        onChanged: fishAudioSetting.saveAutoSpeakOnPageTurn,
                      ),
                      _dropdownRow(
                        'readerVoiceDebounce'.tr,
                        EHCodexStyleDropdown<int>(
                          value:
                              _debounceOptions.contains(
                                    fishAudioSetting.pageTurnDebounceMs.value,
                                  )
                                  ? fishAudioSetting.pageTurnDebounceMs.value
                                  : 300,
                          onChanged: (int? value) {
                            if (value != null) {
                              fishAudioSetting.savePageTurnDebounceMs(value);
                            }
                          },
                          items:
                              _debounceOptions
                                  .map(
                                    (int ms) => DropdownMenuItem<int>(
                                      value: ms,
                                      child: Text('${ms}ms'),
                                    ),
                                  )
                                  .toList(),
                        ),
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoicePrefetchNext'.tr),
                        subtitle: Text('readerVoicePrefetchNextHint'.tr),
                        value: fishAudioSetting.prefetchNextPage.value,
                        onChanged: fishAudioSetting.savePrefetchNextPage,
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoiceInterruptOnTurn'.tr),
                        value: fishAudioSetting.interruptOnPageTurn.value,
                        onChanged: fishAudioSetting.saveInterruptOnPageTurn,
                      ),
                      _sliderRow(
                        context,
                        label: 'readerVoiceSpeed'.tr,
                        valueLabel:
                            '${fishAudioSetting.speechSpeed.value.toStringAsFixed(2)}x',
                        value: fishAudioSetting.speechSpeed.value.clamp(
                          0.75,
                          1.5,
                        ),
                        min: 0.75,
                        max: 1.5,
                        divisions: 15,
                        onChanged: fishAudioSetting.saveSpeechSpeed,
                      ),
                      _sliderRow(
                        context,
                        label: 'readerVoiceVolume'.tr,
                        valueLabel:
                            '${(fishAudioSetting.speechVolume.value * 100).round()}%',
                        value: fishAudioSetting.speechVolume.value,
                        min: 0.0,
                        max: 1.0,
                        divisions: 20,
                        onChanged: fishAudioSetting.saveSpeechVolume,
                      ),
                      const SizedBox(height: 8),
                      _sectionTitle(context, 'readerVoiceSectionContent'.tr),
                      _dropdownRow(
                        'readerVoiceTextSource'.tr,
                        EHCodexStyleDropdown<FishAudioTextSource>(
                          // vlmScript has no implementation and behaves as
                          // translatedFirst.
                          value: fishAudioSetting.textSource.value ==
                                  FishAudioTextSource.vlmScript
                              ? FishAudioTextSource.translatedFirst
                              : fishAudioSetting.textSource.value,
                          onChanged: (FishAudioTextSource? value) {
                            if (value != null) {
                              fishAudioSetting.saveTextSource(value);
                            }
                          },
                          items: <DropdownMenuItem<FishAudioTextSource>>[
                            DropdownMenuItem(
                              value: FishAudioTextSource.translatedFirst,
                              child: Text('readerVoiceSourceTranslated'.tr),
                            ),
                            DropdownMenuItem(
                              value: FishAudioTextSource.ocrOriginal,
                              child: Text('readerVoiceSourceOcr'.tr),
                            ),
                          ],
                        ),
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoiceSkipSfx'.tr),
                        subtitle: Text('readerVoiceSkipSfxHint'.tr),
                        value: fishAudioSetting.skipOnomatopoeia.value,
                        onChanged: fishAudioSetting.saveSkipOnomatopoeia,
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoiceAudioCache'.tr),
                        value: fishAudioSetting.enableAudioCache.value,
                        onChanged: fishAudioSetting.saveEnableAudioCache,
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.cleaning_services_outlined),
                        title: Text('readerVoiceClearCache'.tr),
                        onTap: () async {
                          final bool? confirmed = await Get.dialog<bool>(
                            EHDialog(
                              title: '${'readerVoiceClearCache'.tr}?',
                              content: 'readerVoiceClearCacheHint'.tr,
                            ),
                          );
                          if (confirmed != true) {
                            return;
                          }
                          final int count =
                              await fishAudioSpeechService.clearCache();
                          toast(
                            'readerVoiceCacheCleared'.trParams(<String, String>{
                              'count': count.toString(),
                            }),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _sectionTitle(context, 'readerVoiceSectionModel'.tr),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.record_voice_over),
                        title: Text('fishAudioActiveModel'.tr),
                        subtitle: Text(
                          model?.displayName ?? 'fishAudioNoActiveModel'.tr,
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () {
                          if (widget.onOpenAdvancedSettings != null) {
                            widget.onOpenAdvancedSettings!();
                          } else {
                            Navigator.of(context).pop();
                            toRoute(Routes.fishAudio);
                          }
                        },
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.audio_file_outlined),
                        title: Text('readerVoiceReferenceAudio'.tr),
                        subtitle: Text(
                          fishAudioSetting.referenceAudioPath.value != null
                              ? p.basename(
                                fishAudioSetting.referenceAudioPath.value!,
                              )
                              : 'readerVoiceReferenceAudioNone'.tr,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (fishAudioSetting.referenceAudioPath.value != null)
                              IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed:
                                    () => fishAudioSetting.saveReferenceAudioPath(
                                      null,
                                    ),
                              ),
                            TextButton(
                              onPressed: _pickReferenceAudio,
                              child: Text('readerVoicePickFile'.tr),
                            ),
                          ],
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.subtitles_outlined),
                        title: Text('readerVoiceReferenceText'.tr),
                        subtitle: Text(
                          fishAudioSetting.referenceAudioText.value.isNotEmpty
                              ? fishAudioSetting.referenceAudioText.value
                              : 'readerVoiceReferenceTextHint'.tr,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            if (fishAudioSetting.referenceAudioPath.value != null)
                              TextButton(
                                onPressed:
                                    _isTranscribing ? null : _autoTranscribeRef,
                                child:
                                    _isTranscribing
                                        ? const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                        : Text('readerVoiceAutoTranscribe'.tr),
                              ),
                            const Icon(Icons.edit_outlined, size: 18),
                          ],
                        ),
                        onTap: () => _editReferenceText(context),
                      ),
                      if (fishAudioSetting.referenceAudioPath.value != null &&
                          Get.isRegistered<OnnxModelStore>())
                        const OnnxModelTile(
                          manifestId: OnnxModelStore.asrWhisperTinyManifestId,
                          title: 'Whisper Tiny (42 MB)',
                        ),
                      _dropdownRow(
                        'readerVoiceEmotionStyle'.tr,
                        EHCodexStyleDropdown<FishAudioEmotionStyle>(
                          value: fishAudioSetting.emotionStyle.value,
                          onChanged: (FishAudioEmotionStyle? value) {
                            if (value != null) {
                              fishAudioSetting.saveEmotionStyle(value);
                            }
                          },
                          items: <DropdownMenuItem<FishAudioEmotionStyle>>[
                            DropdownMenuItem(
                              value: FishAudioEmotionStyle.off,
                              child: Text('readerVoiceEmotionOff'.tr),
                            ),
                            DropdownMenuItem(
                              value: FishAudioEmotionStyle.natural,
                              child: Text('readerVoiceEmotionNatural'.tr),
                            ),
                            DropdownMenuItem(
                              value: FishAudioEmotionStyle.dramatic,
                              child: Text('readerVoiceEmotionDramatic'.tr),
                            ),
                          ],
                        ),
                      ),
                      EHAppleSwitchListTile(
                        title: Text('readerVoiceStreaming'.tr),
                        subtitle: Text('readerVoiceStreamingHint'.tr),
                        value: fishAudioSetting.enableStreaming.value,
                        onChanged: fishAudioSetting.saveEnableStreaming,
                      ),
                      const SizedBox(height: 8),
                      Theme(
                        data: Theme.of(
                          context,
                        ).copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          key: const ValueKey('reader-voice-advanced-section'),
                          initiallyExpanded: false,
                          tilePadding: EdgeInsets.zero,
                          leading: const Icon(Icons.tune),
                          title: Text('readerVoiceSectionAdvanced'.tr),
                          children: <Widget>[
                            _sliderRow(
                              context,
                              label: 'Temperature',
                              valueLabel: fishAudioSetting.temperature.value
                                  .toStringAsFixed(2),
                              value: fishAudioSetting.temperature.value.clamp(
                                0.1,
                                1.5,
                              ),
                              min: 0.1,
                              max: 1.5,
                              divisions: 28,
                              onChanged: fishAudioSetting.saveTemperature,
                            ),
                            _sliderRow(
                              context,
                              label: 'Top-P',
                              valueLabel: fishAudioSetting.topP.value
                                  .toStringAsFixed(2),
                              value: fishAudioSetting.topP.value.clamp(0.1, 1.0),
                              min: 0.1,
                              max: 1.0,
                              divisions: 18,
                              onChanged: fishAudioSetting.saveTopP,
                            ),
                            _sliderRow(
                              context,
                              label: 'Repetition Penalty',
                              valueLabel: fishAudioSetting.repetitionPenalty.value
                                  .toStringAsFixed(2),
                              value: fishAudioSetting.repetitionPenalty.value
                                  .clamp(0.8, 1.6),
                              min: 0.8,
                              max: 1.6,
                              divisions: 16,
                              onChanged: fishAudioSetting.saveRepetitionPenalty,
                            ),
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Seed'),
                              subtitle: Text(
                                fishAudioSetting.seed.value?.toString() ??
                                    'readerVoiceSeedRandom'.tr,
                              ),
                              trailing: const Icon(Icons.edit_outlined, size: 18),
                              onTap: () => _editSeed(context),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                }),
              ),
            ),
        ],
      ),
    );

    if (ThemeConfig.isApple) {
      return Material(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.9),
        child: GlassCard(
          useOwnLayer: true,
          padding: EdgeInsets.zero,
          child: body,
        ),
      );
    }
    return Material(color: Theme.of(context).colorScheme.surface, child: body);
  }

  Widget _buildMobileGateBanner(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.phonelink_off,
                  size: 18,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'fishAudioMobileHostRequired'.tr,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'fishAudioMobileHostRequiredHint'.tr,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                toRoute(Routes.lanSharing);
              },
              icon: const Icon(Icons.lan_outlined, size: 16),
              label: Text('fishAudioConnectHost'.tr),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 4),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _dropdownRow(String label, Widget dropdown) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: <Widget>[
          Expanded(child: Text(label, style: const TextStyle(fontSize: 15))),
          dropdown,
        ],
      ),
    );
  }

  Widget _sliderRow(
    BuildContext context, {
    required String label,
    required String valueLabel,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required Future<void> Function(double) onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(label, style: const TextStyle(fontSize: 14)),
            Text(valueLabel, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Future<void> _pickReferenceAudio() async {
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.audio,
      );
      final String? pickedPath = result?.files.single.path;
      if (pickedPath != null &&
          pickedPath.isNotEmpty &&
          await File(pickedPath).exists()) {
        String savedPath = pickedPath;
        String? resolvedForAsr = pickedPath;
        try {
          final String? prevResolved =
              fishAudioSetting.resolveReferenceAudioPath();
          final Directory refDir = Directory(
            p.join(pathService.jhDataDir.path, 'voice_refs'),
          );
          await refDir.create(recursive: true);
          final String fileName =
              'ref_${DateTime.now().millisecondsSinceEpoch}_${p.basename(pickedPath)}';
          final String destPath = p.join(refDir.path, fileName);
          await File(pickedPath).copy(destPath);
          if (prevResolved != null &&
              prevResolved != destPath &&
              p.isWithin(refDir.path, prevResolved)) {
            final File prevFile = File(prevResolved);
            if (await prevFile.exists()) {
              await prevFile.delete();
            }
          }
          savedPath = p.join('voice_refs', fileName);
          resolvedForAsr = destPath;
        } on Object {
          savedPath = pickedPath;
          resolvedForAsr = pickedPath;
        }
        fishAudioSetting.referenceAudioMissing.value = false;
        await fishAudioSetting.saveReferenceAudioPath(savedPath);
        // Picking a file must not start a 42 MB download on its own.
        if (fishAudioSetting.referenceAudioText.value.trim().isEmpty &&
            OnnxModelStore.instance.isManifestDownloaded(
              OnnxModelStore.asrWhisperTinyManifestId,
            )) {
          await _autoTranscribeRef(audioPath: resolvedForAsr);
        }
      }
    } on Object catch (error) {
      toast(error.toString());
    }
  }

  Future<void> _autoTranscribeRef({String? audioPath}) async {
    final String? target =
        audioPath ?? fishAudioSetting.resolveReferenceAudioPath();
    if (target == null || target.isEmpty || _isTranscribing) {
      return;
    }
    setState(() => _isTranscribing = true);
    try {
      final ({String text, String language, int elapsedMs}) res =
          await onnxWhisperAsrService.transcribeFile(
            target,
            autoDownload: true,
          );
      if (res.text.isNotEmpty) {
        await fishAudioSetting.saveReferenceAudioText(res.text);
        toast(
          'readerVoiceTranscribed'.trParams(<String, String>{
            'language': res.language,
            'seconds': (res.elapsedMs / 1000).toStringAsFixed(1),
          }),
        );
      } else {
        toast('readerVoiceNoSpeech'.tr);
      }
    } on Object catch (error) {
      toast(
        'readerVoiceTranscribeFailed'.trParams(<String, String>{
          'error': '$error',
        }),
      );
    } finally {
      if (mounted) {
        setState(() => _isTranscribing = false);
      }
    }
  }

  Future<void> _editReferenceText(BuildContext context) async {
    final TextEditingController controller = TextEditingController(
      text: fishAudioSetting.referenceAudioText.value,
    );
    final String? updated = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        if (ThemeConfig.isApple) {
          return EHGlassDialog(
            settings: UIConfig.glassDialogSettings(dialogContext),
            title: 'readerVoiceReferenceText'.tr,
            content: EHAppleTextField(
              controller: controller,
              maxLines: 3,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'readerVoiceReferenceTextHint'.tr,
              ),
            ),
            actions: <GlassDialogAction>[
              GlassDialogAction(
                label: 'cancel'.tr,
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
              GlassDialogAction(
                label: 'OK'.tr,
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
              ),
            ],
          );
        }
        return AlertDialog(
            title: Text('readerVoiceReferenceText'.tr),
            content: TextField(
              controller: controller,
              maxLines: 3,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'readerVoiceReferenceTextHint'.tr,
              ),
            ),
            actions: <Widget>[
              EHAppleTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('cancel'.tr),
              ),
              EHAppleFilledButton(
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
                child: Text('OK'.tr),
              ),
            ],
          );
      },
    );
    controller.dispose();
    if (updated != null) {
      await fishAudioSetting.saveReferenceAudioText(updated.trim());
    }
  }

  Future<void> _editSeed(BuildContext context) async {
    final TextEditingController controller = TextEditingController(
      text: fishAudioSetting.seed.value?.toString() ?? '',
    );
    final String? updated = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) {
        if (ThemeConfig.isApple) {
          return EHGlassDialog(
            settings: UIConfig.glassDialogSettings(dialogContext),
            title: 'Seed',
            content: EHAppleTextField(
              controller: controller,
              keyboardType: TextInputType.number,
              autofocus: true,
              decoration: InputDecoration(hintText: 'readerVoiceSeedRandom'.tr),
            ),
            actions: <GlassDialogAction>[
              GlassDialogAction(
                label: 'cancel'.tr,
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
              GlassDialogAction(
                label: 'OK'.tr,
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
              ),
            ],
          );
        }
        return AlertDialog(
            title: const Text('Seed'),
            content: TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              autofocus: true,
              decoration: InputDecoration(
                hintText: 'readerVoiceSeedRandom'.tr,
              ),
            ),
            actions: <Widget>[
              EHAppleTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('cancel'.tr),
              ),
              EHAppleFilledButton(
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
                child: Text('OK'.tr),
              ),
            ],
          );
      },
    );
    controller.dispose();
    if (updated == null) {
      return;
    }
    final String trimmed = updated.trim();
    if (trimmed.isEmpty) {
      await fishAudioSetting.saveSeed(null);
      return;
    }
    final int? parsed = int.tryParse(trimmed);
    if (parsed != null) {
      await fishAudioSetting.saveSeed(parsed);
    }
  }
}

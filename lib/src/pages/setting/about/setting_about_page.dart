import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/update_dialog.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingAboutPage extends StatefulWidget {
  const SettingAboutPage({Key? key}) : super(key: key);

  @override
  _SettingAboutPageState createState() => _SettingAboutPageState();
}

class _SettingAboutPageState extends State<SettingAboutPage> {
  String appName = '';
  String packageName = '';
  String version = '';
  String buildNumber = '';
  bool _checkingUpdate = false;
  String author = 'NeuronCState (Based on JHenTai by 酱天小禽兽 / JTMonster)';
  String telegram = 'https://t.me/+PindoE9yvIpmOWI9';
  String gitRepo = 'https://github.com/NeuronCState/JHenTai-Next';
  String helpPage = 'https://github.com/NeuronCState/JHenTai-Next#readme';

  @override
  void initState() {
    PackageInfo.fromPlatform().then((packageInfo) {
      setState(() {
        appName = packageInfo.appName;
        packageName = packageInfo.packageName;
        version = packageInfo.version;
        buildNumber = packageInfo.buildNumber;
      });
    });
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: const Text('JHenTai-Next')),
      body: EHAppleSettingsListView(
        groups: [
          EHAppleSettingsGroup(
            children: [
              ListTile(
                  title: Text('version'.tr),
                  subtitle: Text(version.isEmpty
                      ? '1.0.0'
                      : version +
                          (buildNumber.isEmpty ? '' : '+$buildNumber'))),
              ListTile(
                title: Text('checkUpdate'.tr),
                subtitle: Text(
                  _checkingUpdate ? 'checkingUpdate'.tr : version.isEmpty ? '' : 'v$version',
                ),
                trailing: _checkingUpdate
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.system_update_alt),
                onTap: _checkingUpdate ? null : _handleCheckUpdate,
              ),
              ListTile(
                  title: Text('author'.tr), subtitle: SelectableText(author)),
              ListTile(
                title: const Text('Github'),
                subtitle: SelectableText(gitRepo),
                onTap: () => launchUrlString(gitRepo,
                    mode: LaunchMode.externalApplication),
              ),
              ListTile(
                title: const Text('Telegram(Chinese Mainly)'),
                subtitle: Text('telegramHint'.tr + '\n' + telegram),
                onTap: () => launchUrlString(telegram,
                    mode: LaunchMode.externalApplication),
              ),
              ListTile(
                title: Text('Q&A'.tr),
                subtitle: SelectableText(helpPage),
                onTap: () => launchUrlString(helpPage,
                    mode: LaunchMode.externalApplication),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _handleCheckUpdate() async {
    setState(() => _checkingUpdate = true);
    try {
      final AppUpdateCheckResult result =
          await scheduleService.checkUpdate(ignoreDismiss: true);
      if (!mounted) {
        return;
      }
      if (result.error != null) {
        toast('checkUpdateFailed'.tr);
      } else if (result.hasUpdate && result.latestVersion != null) {
        Get.dialog(
          UpdateDialog(
            currentVersion: result.currentVersion,
            latestVersion: result.latestVersion!,
          ),
        );
      } else {
        toast('alreadyLatestVersion'.tr);
      }
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }
}

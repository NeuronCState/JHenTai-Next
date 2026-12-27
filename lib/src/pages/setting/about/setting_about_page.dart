import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/utils/route_util.dart';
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
              Obx(() {
                final String? availableTag =
                    appReleaseCheckService.availableUpdate.value?.tagName;
                final ColorScheme colors = Theme.of(context).colorScheme;
                return ListTile(
                  title: Text('checkUpdate'.tr),
                  subtitle: Text(
                    availableTag != null
                        ? '${'newVersionAvailable'.tr}: $availableTag'
                        : version.isEmpty
                        ? ''
                        : 'v$version',
                    style:
                        availableTag != null
                            ? TextStyle(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            )
                            : null,
                  ),
                  trailing:
                      availableTag != null
                          ? TextButton(
                            onPressed: () => toRoute(Routes.appRelease),
                            child: Text('viewUpdate'.tr),
                          )
                          : const Icon(Icons.system_update_alt),
                  onTap: () => toRoute(Routes.appRelease),
                );
              }),
              ListTile(
                title: Text('feedbackIssue'.tr),
                subtitle: const SelectableText(
                  'https://github.com/NeuronCState/JHenTai-Next/issues',
                ),
                trailing: const Icon(Icons.bug_report_outlined),
                onTap:
                    () => launchUrlString(
                      appReleaseCheckService.buildFeedbackUrl(),
                      mode: LaunchMode.externalApplication,
                    ),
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
}

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/utils/app_icons.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import '../../../routes/routes.dart';
import '../../../utils/route_util.dart';
import '../../../network/eh_request.dart';
import '../../../widget/eh_apple_settings_list_view.dart';
import '../../../widget/eh_alert_dialog.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingAccountPage extends StatelessWidget {
  const SettingAccountPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('accountSetting'.tr)),
      body: Obx(
        () => EHAppleSettingsListView(
          padding: const EdgeInsets.only(top: 12),
          showMaterialSections: true,
          groups: [
            EHAppleSettingsGroup(
              title: 'account'.tr,
              children: [
                if (!userSetting.hasLoggedIn()) _buildLogin(),
                if (userSetting.hasLoggedIn()) ...[
                  _buildLogout(context),
                  _buildCookiePage(),
                ],
              ],
            ),
            if (userSetting.hasLoggedIn())
              EHAppleSettingsGroup(
                title: 'settingSecPoints'.tr,
                children: [_buildDailyClaim()],
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLogin() {
    return ListTile(
      title: Text('login'.tr),
      trailing: EHAppleIconButton(
          onPressed: () => toRoute(Routes.login),
          icon: Icon(AppIcons.chevronRight)),
      onTap: () => toRoute(Routes.login),
    );
  }

  Widget _buildLogout(BuildContext context) {
    return ListTile(
      title: Text(
          '${'youHaveLoggedInAs'.tr}${userSetting.nickName.value ?? userSetting.userName.value!}'),
      onTap: () async {
        bool? result = await Get.dialog(EHDialog(title: '${'logout'.tr} ?'));
        if (result == true) {
          await ehRequest.requestLogout();
        }
      },
      trailing: EHAppleIconButton(
        icon: const Icon(Icons.logout),
        color: UIConfig.alertColor(context),
        onPressed: () async {
          bool? result = await Get.dialog(EHDialog(title: '${'logout'.tr} ?'));
          if (result == true) {
            await ehRequest.requestLogout();
          }
        },
      ),
    );
  }

  Widget _buildDailyClaim() {
    final String? reward = preferenceSetting.lastDawnReward.value;
    return EHAppleSwitchListTile(
      title: Text('showDawnInfo'.tr),
      subtitle: Text(reward ?? 'dailyClaimHint'.tr),
      value: preferenceSetting.showDawnInfo.value,
      onChanged: (bool value) async {
        await preferenceSetting.saveShowDawnInfo(value);
        if (value) {
          await scheduleService.checkEHEvent();
        }
      },
    );
  }

  Widget _buildCookiePage() {
    return ListTile(
      title: Text('showCookie'.tr),
      trailing: Icon(AppIcons.chevronRight),
      onTap: () => toRoute(Routes.cookie),
    );
  }
}

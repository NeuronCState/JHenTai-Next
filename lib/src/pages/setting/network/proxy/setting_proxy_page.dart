import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';

import '../../../../service/proxy_core/proxy_subscription_service.dart';
import '../../../../setting/network_setting.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingProxyPage extends StatefulWidget {
  const SettingProxyPage({Key? key}) : super(key: key);

  @override
  State<SettingProxyPage> createState() => _SettingProxyPageState();
}

class _SettingProxyPageState extends State<SettingProxyPage> {
  JProxyType proxyType = networkSetting.proxyType.value;
  String proxyAddress = networkSetting.proxyAddress.value;
  String? proxyUsername = networkSetting.proxyUsername.value;
  String? proxyPassword = networkSetting.proxyPassword.value;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        title: Text('proxySetting'.tr),
        actions: [
          Obx(
            () =>
                _isManual
                    ? EHAppleIconButton(
                      icon: const Icon(Icons.save),
                      onPressed: () {
                        networkSetting.saveProxy(
                          proxyType,
                          proxyAddress,
                          proxyUsername,
                          proxyPassword,
                        );
                        toast('success'.tr);
                      },
                    )
                    : const SizedBox.shrink(),
          ),
        ],
      ),
      body: Obx(
        () => EHAppleSettingsListView(
          groups: [
            EHAppleSettingsGroup(
              children: [
                _buildProxyType(),
                if (networkSetting.proxyType.value == JProxyType.system)
                  ListTile(subtitle: Text('systemProxyAutomaticHint'.tr)),
                if (_isManual) ...[
                  _buildProxyAddress(),
                  _buildProxyUsername(),
                  _buildProxyPassword(),
                ],
                if (ProxySubscriptionService.isSupported)
                  ListTile(subtitle: Text('proxySettingHint'.tr)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  bool get _isManual =>
      networkSetting.proxyType.value != JProxyType.system &&
      networkSetting.proxyType.value != JProxyType.direct;

  Widget _buildProxyType() {
    return ListTile(
      title: Text('proxyType'.tr),
      trailing: Obx(
        () => EHCodexStyleDropdown<JProxyType>(
          value: networkSetting.proxyType.value,
          alignment: Alignment.center,
          items: [
            DropdownMenuItem(
              child: Text('systemProxy'.tr),
              value: JProxyType.system,
            ),
            DropdownMenuItem(
              child: Text('httpProxy'.tr),
              value: JProxyType.http,
            ),
            DropdownMenuItem(
              child: Text('socks5Proxy'.tr),
              value: JProxyType.socks5,
            ),
            DropdownMenuItem(
              child: Text('socks4Proxy'.tr),
              value: JProxyType.socks4,
            ),
            DropdownMenuItem(
              child: Text('directProxy'.tr),
              value: JProxyType.direct,
            ),
          ],
          onChanged: (JProxyType? value) {
            proxyType = value!;
            networkSetting.saveProxy(
              proxyType,
              proxyAddress,
              proxyUsername,
              proxyPassword,
            );
          },
        ),
      ),
    );
  }

  Widget _buildProxyAddress() {
    return ListTile(
      title: Text('address'.tr),
      trailing: SizedBox(
        width: 150,
        child: EHAppleTextField(
          controller: TextEditingController(
            text: networkSetting.proxyAddress.value,
          ),
          decoration: const InputDecoration(
            isDense: true,
            labelStyle: TextStyle(fontSize: 12),
          ),
          textAlign: TextAlign.center,
          onChanged: (String value) => proxyAddress = value,
          enabled:
              networkSetting.proxyType.value != JProxyType.system &&
              networkSetting.proxyType.value != JProxyType.direct,
        ),
      ),
      enabled:
          networkSetting.proxyType.value != JProxyType.system &&
          networkSetting.proxyType.value != JProxyType.direct,
    );
  }

  Widget _buildProxyUsername() {
    return ListTile(
      title: Text('userName'.tr),
      trailing: SizedBox(
        width: 150,
        child: EHAppleTextField(
          controller: TextEditingController(
            text: networkSetting.proxyUsername.value,
          ),
          decoration: const InputDecoration(
            isDense: true,
            labelStyle: TextStyle(fontSize: 12),
          ),
          textAlign: TextAlign.center,
          onChanged: (String value) => proxyUsername = value,
          enabled:
              networkSetting.proxyType.value != JProxyType.system &&
              networkSetting.proxyType.value != JProxyType.direct,
        ),
      ),
      enabled:
          networkSetting.proxyType.value != JProxyType.system &&
          networkSetting.proxyType.value != JProxyType.direct,
    );
  }

  Widget _buildProxyPassword() {
    return ListTile(
      title: Text('password'.tr),
      trailing: SizedBox(
        width: 150,
        child: EHAppleTextField(
          controller: TextEditingController(
            text: networkSetting.proxyPassword.value,
          ),
          decoration: const InputDecoration(
            isDense: true,
            labelStyle: TextStyle(fontSize: 12),
          ),
          textAlign: TextAlign.center,
          onChanged: (String value) => proxyPassword = value,
          obscureText: true,
          enabled:
              networkSetting.proxyType.value != JProxyType.system &&
              networkSetting.proxyType.value != JProxyType.direct,
        ),
      ),
      enabled:
          networkSetting.proxyType.value != JProxyType.system &&
          networkSetting.proxyType.value != JProxyType.direct,
    );
  }
}

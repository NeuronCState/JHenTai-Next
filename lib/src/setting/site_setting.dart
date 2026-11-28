import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:retry/retry.dart';

import '../exception/eh_site_exception.dart';
import '../model/profile.dart';
import '../service/jh_service.dart';
import '../service/log.dart';
import 'eh_setting.dart';

SiteSetting siteSetting = SiteSetting();

class SiteSetting with JHLifeCircleBeanWithConfigStorage implements JHLifeCircleBean {
  static RxBool preferJapaneseTitle = true.obs;

  static Rx<FrontPageDisplayType> frontPageDisplayType = FrontPageDisplayType.compact.obs;

  static RxBool isLargeThumbnail = false.obs;
  static RxInt thumbnailRows = 4.obs;
  static RxInt thumbnailsCountPerPage = 40.obs;

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..addAll([userSetting, ehSetting]);

  @override
  ConfigEnum get configEnum => ConfigEnum.siteSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    preferJapaneseTitle.value = map['preferJapaneseTitle'] ?? true;
    final int? displayTypeIndex = (map['frontPageDisplayType'] as num?)?.toInt();
    if (displayTypeIndex != null &&
        displayTypeIndex >= 0 &&
        displayTypeIndex < FrontPageDisplayType.values.length) {
      frontPageDisplayType.value = FrontPageDisplayType.values[displayTypeIndex];
    }
    isLargeThumbnail.value = map['isLargeThumbnail'] ?? isLargeThumbnail.value;
    thumbnailRows.value = map['thumbnailRows'] ?? thumbnailRows.value;
    thumbnailsCountPerPage.value =
        map['thumbnailsCountPerPage'] ?? thumbnailsCountPerPage.value;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'preferJapaneseTitle': preferJapaneseTitle.value,
      'frontPageDisplayType': frontPageDisplayType.value.index,
      'isLargeThumbnail': isLargeThumbnail.value,
      'thumbnailRows': thumbnailRows.value,
      'thumbnailsCountPerPage': thumbnailsCountPerPage.value,
    });
  }

  @override
  Future<void> doInitBean() async {
    /// listen to login and logout
    ever(userSetting.ipbMemberId, (v) {
      if (userSetting.hasLoggedIn()) {
        fetchDataFromEH();
      } else {
        preferJapaneseTitle.value = true;
        frontPageDisplayType.value = FrontPageDisplayType.compact;
        isLargeThumbnail.value = false;
        thumbnailRows.value = 4;
        thumbnailsCountPerPage.value = 40;
        super.clearBeanConfig();
      }
    });

    ever(ehSetting.site, (_) {
      fetchDataFromEH();
    });
  }

  @override
  void doAfterBeanReady() {
    fetchDataFromEH();
  }

  Future<void> fetchDataFromEH() async {
    if (!userSetting.hasLoggedIn()) {
      return;
    }

    String site = ehSetting.site.value;
    log.info('Fetch site setting from $site');

    ({
      bool preferJapaneseTitle,
      List<Profile> profiles,
      FrontPageDisplayType frontPageDisplayType,
      bool isLargeThumbnail,
      int thumbnailRows,
    }) settings;
    try {
      settings = await retry(
        () => ehRequest.requestSettingPage(EHSpiderParser.settingPage2SiteSetting),
        retryIf: (e) => e is DioException,
        maxAttempts: 3,
      );
    } on DioException catch (e) {
      log.error('Fetch site setting from $site fail', e.errorMsg);
      return;
    } on EHSiteException catch (e) {
      log.error('Fetch site setting from $site fail', e.message);
      return;
    }

    log.info('Fetch site setting from $site success');

    preferJapaneseTitle.value = settings.preferJapaneseTitle;
    frontPageDisplayType.value = settings.frontPageDisplayType;
    isLargeThumbnail.value = settings.isLargeThumbnail;
    thumbnailRows.value = settings.thumbnailRows;
    thumbnailsCountPerPage.value = thumbnailRows.value * (isLargeThumbnail.value ? 5 : 10);
    await saveBeanConfig();
  }
}

enum FrontPageDisplayType {
  minimal,
  minimalPlus,
  compact,
  extended,
  thumbnail,
}

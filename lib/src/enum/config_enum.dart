enum ConfigEnum {
  /// app update
  firstOpenInited('firstOpenInited'),
  renameDownloadMetadata('renameDownloadMetadata'),
  migrateGalleryHistory('migrateGalleryHistory'),
  migrateStorageConfig('migrateStorageConfig'),
  renameGallerysPageLogicKey('renameGallerysPageLogicKey'),
  tapZoneGuideShown('tapZoneGuideShown'),
  lanFirstRunPromptShown('lanFirstRunPromptShown'),
  appReleaseCheckState('appReleaseCheckState'),

  /// settings
  favoriteSetting('favoriteSetting'),
  advancedSetting('advancedSetting'),
  downloadSetting('downloadSetting'),
  EHSetting('EHSetting'),
  mouseSetting('mouseSetting'),
  networkSetting('networkSetting'),
  performanceSetting('performanceSetting'),
  preferenceSetting('preferenceSetting'),
  readSetting('readSetting'),
  securitySetting('securitySetting'),
  siteSetting('siteSetting'),
  styleSetting('styleSetting'),
  superResolutionSetting('SuperResolutionSetting'),
  imageTranslationSetting('ImageTranslationSetting'),
  inferenceSetting('inferenceSetting'),
  fishAudioSetting('fishAudioSetting'),
  userSetting('userSetting'),
  archiveBotSetting('archiveBotSetting'),
  keyboardShortcutSetting('keyboardShortcutSetting'),
  downloadSearchPageType('downloadSearchPageType'),
  windowFullScreen('windowFullScreen'),
  windowMaximize('windowMaximize'),
  windowWidth('windowWidth'),
  windowHeight('windowHeight'),
  leftColumnWidthRatio('leftColumnWidthRatio'),
  frameRateMode('frameRateMode'),

  /// config
  ehCookie('eh_cookies'),
  lanUnifiedState('lanUnifiedState'),
  searchConfig('searchConfig'),
  dismissVersion('dismissVersion'),
  readIndexRecord('readIndexRecord'),
  readerContinuousTranslation('readerContinuousTranslation'),
  readerActionPosition('readerActionPosition'),
  quickSearch('quickSearch'),
  oldGalleryHistory('history'),
  searchHistory('searchHistory'),
  myTagsSetting('MyTagsSetting'),
  builtInBlockedUser('builtInBlockedUser'),

  /// page config
  downloadPageBodyType('downloadPageGalleryType'),
  cachedGallerySectionHeight('cachedGallerySectionHeight'),
  displayArchiveGroups('displayArchiveGroups'),
  displayGalleryGroups('displayGalleryGroups'),
  enableSearchHistoryTranslation('enableSearchHistoryTranslation'),
  tagTranslationServiceLoadingState('TagTranslationServiceLoadingState'),
  tagTranslationServiceTimestamp('TagTranslationServiceTimestamp'),
  tagSearchOrderOptimizationServiceVersion('TagTranslationServiceVersion'),
  tagSearchOrderOptimizationServiceLoadingState(
    'TagSearchOrderOptimizationServiceLoadingState',
  ),
  displayBlockingRulesGroup('displayBlockingRulesGroup'),

  /// cache
  isSpreadPage('isSpreadPage'),
  galleryImageHash('galleryImageHash');

  final String key;

  const ConfigEnum(this.key);

  static ConfigEnum from(String key) {
    return ConfigEnum.values.firstWhere((element) => element.key == key);
  }
}

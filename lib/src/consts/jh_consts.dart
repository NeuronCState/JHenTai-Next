class JHConsts {
  static const String serverAddress = 'https://jhentai.top';
  static const String releaseRepository = 'NeuronCState/JHenTai-Next';
  static const String releasesUrl = 'https://github.com/$releaseRepository/releases';
  static const String latestReleaseApi = 'https://api.github.com/repos/$releaseRepository/releases/latest';
  static const String releasesApi = 'https://api.github.com/repos/$releaseRepository/releases';
  static const String issuesUrl = 'https://github.com/$releaseRepository/issues';
  static const String newIssueUrl = 'https://github.com/$releaseRepository/issues/new';

  static const String APP_ID_HEADER = "X-App-Id";
  static const String TIMESTAMP_HEADER = "X-Timestamp";
  static const String NONCE_HEADER = "X-Nonce";
  static const String SIGNATURE_HEADER = "X-Signature";

  static const String APP_ID = "jhentai";
}

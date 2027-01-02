import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'strings_ar.dart';
import 'strings_cjk.dart';
import 'strings_en_eu.dart';

class LanguageOption {
  const LanguageOption({
    required this.code,
    required this.label,
  });

  final String? code;
  final String label;
}

class AppLocalizations {
  AppLocalizations(this.locale) : _strings = _resolveTable(locale);

  final Locale locale;
  final Map<String, String> _strings;

  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
    Locale('ko'),
    Locale('es'),
    Locale('fr'),
    Locale('de'),
    Locale('pt'),
    Locale('ru'),
    Locale('ar'),
  ];

  static const List<LanguageOption> languageOptions = <LanguageOption>[
    LanguageOption(code: null, label: ''),
    LanguageOption(code: 'zh', label: '简体中文'),
    LanguageOption(code: 'zh_Hant', label: '繁體中文'),
    LanguageOption(code: 'en', label: 'English'),
    LanguageOption(code: 'ja', label: '日本語'),
    LanguageOption(code: 'ko', label: '한국어'),
    LanguageOption(code: 'es', label: 'Español'),
    LanguageOption(code: 'fr', label: 'Français'),
    LanguageOption(code: 'de', label: 'Deutsch'),
    LanguageOption(code: 'pt', label: 'Português'),
    LanguageOption(code: 'ru', label: 'Русский'),
    LanguageOption(code: 'ar', label: 'العربية'),
  ];

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  static const Map<String, Map<String, String>> allTables = {
    'en': kStringsEn,
    'zh': kStringsZh,
    'zh_Hant': kStringsZhHant,
    'ja': kStringsJa,
    'ko': kStringsKo,
    'es': kStringsEs,
    'fr': kStringsFr,
    'de': kStringsDe,
    'pt': kStringsPt,
    'ru': kStringsRu,
    'ar': kStringsAr,
  };

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations) ??
        forLocale(const Locale('en'));
  }

  static AppLocalizations forLocale(Locale locale) {
    return AppLocalizations(locale);
  }

  static String codeForLocale(Locale locale) {
    final lang = locale.languageCode.toLowerCase();
    if (lang == 'zh') {
      final script = locale.scriptCode?.toLowerCase();
      final country = locale.countryCode?.toUpperCase();
      if (script == 'hant' ||
          country == 'TW' ||
          country == 'HK' ||
          country == 'MO') {
        return 'zh_Hant';
      }
      return 'zh';
    }
    return allTables.containsKey(lang) ? lang : 'en';
  }

  static Locale? localeFromCode(String? code) {
    if (code == null || code.trim().isEmpty) return null;
    final normalized = code.trim();
    if (normalized == 'zh_Hant' || normalized == 'zh-Hant') {
      return const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
    }
    if (allTables.containsKey(normalized)) {
      return Locale(normalized);
    }
    return null;
  }

  static Map<String, String> _resolveTable(Locale locale) {
    final code = codeForLocale(locale);
    return allTables[code] ?? kStringsEn;
  }

  static String nativeLanguageLabel(String? code, AppLocalizations l10n) {
    if (code == null || code.isEmpty) return l10n.languageSystem;
    for (final opt in languageOptions) {
      if (opt.code == code && opt.label.isNotEmpty) return opt.label;
    }
    return code;
  }

  String _t(String key, [Map<String, String>? args]) {
    var text = _strings[key] ?? kStringsEn[key] ?? key;
    if (args != null) {
      args.forEach((k, v) {
        text = text.replaceAll('{$k}', v);
      });
    }
    return text;
  }

  // General
  String get cancel => _t('cancel');
  String get save => _t('save');
  String get close => _t('close');
  String get apply => _t('apply');
  String get clear => _t('clear');
  String get copy => _t('copy');
  String get open => _t('open');
  String get install => _t('install');
  String get folder => _t('folder');
  String get reject => _t('reject');
  String get accept => _t('accept');
  String get add => _t('add');
  String get change => _t('change');
  String get edit => _t('edit');
  String get share => _t('share');
  String get preview => _t('preview');

  // Sources & platforms
  String get sourceSameSubnet => _t('sourceSameSubnet');
  String get sourceCrossSubnet => _t('sourceCrossSubnet');
  String get sourceManual => _t('sourceManual');
  String get sourceInbound => _t('sourceInbound');
  String get unknownDevice => _t('unknownDevice');

  // Device list header & cards
  String get scanDevices => _t('scanDevices');
  String get stopScanning => _t('stopScanning');
  String get directConnectIp => _t('directConnectIp');
  String get settings => _t('settings');
  String get noLanIpDetected => _t('noLanIpDetected');
  String get copyLocalAddress => _t('copyLocalAddress');
  String get localAddressCopied => _t('localAddressCopied');
  String get noOtherDevicesFound => _t('noOtherDevicesFound');
  String autoScanHint(String subnets) => _t('autoScanHint', {'subnets': subnets});
  String get emptyDevicesHint => _t('emptyDevicesHint');
  String get configureSubnets => _t('configureSubnets');
  String pendingSend(String summary) => _t('pendingSend', {'summary': summary});
  String get tapDeviceToSend => _t('tapDeviceToSend');
  String get firewallNotAllowed => _t('firewallNotAllowed');
  String get firewallPublicWarning => _t('firewallPublicWarning');
  String get firewallGeneralWarning => _t('firewallGeneralWarning');
  String get allowOneClick => _t('allowOneClick');
  String get dismissHint => _t('dismissHint');
  String useSystemName(String name) => _t('useSystemName', {'name': name});

  // Self nickname dialog
  String get editNicknameTitle => _t('editNicknameTitle');
  String get displayNicknameLabel => _t('displayNicknameLabel');
  String get displayNicknameHint => _t('displayNicknameHint');
  String get randomOneTooltip => _t('randomOneTooltip');
  String get randomNickname => _t('randomNickname');
  String get nicknameUpdated => _t('nicknameUpdated');

  // Local-only peer rename & context menu
  String get renameLocal => _t('renameLocal');
  String get renameLocalTitle => _t('renameLocalTitle');
  String get renameLocalHint => _t('renameLocalHint');
  String get renameLocalDescription => _t('renameLocalDescription');
  String originalNamePrefix(String name) =>
      _t('originalNamePrefix', {'name': name});
  String get restoreOriginalName => _t('restoreOriginalName');
  String get localAliasUpdated => _t('localAliasUpdated');
  String get localAliasCleared => _t('localAliasCleared');
  String get pinDevice => _t('pinDevice');
  String get unpinDevice => _t('unpinDevice');
  String get reconnectDevice => _t('reconnectDevice');
  String get whitelistAutoAccept => _t('whitelistAutoAccept');
  String get clearChatHistory => _t('clearChatHistory');
  String get removeFromList => _t('removeFromList');
  String get moreActions => _t('moreActions');

  // Chat pane
  String get backToDevices => _t('backToDevices');
  String get deviceRemoved => _t('deviceRemoved');
  String get chatTitle => _t('chatTitle');
  String get statusCrossSubnetConnected => _t('statusCrossSubnetConnected');
  String get statusInboundConnected => _t('statusInboundConnected');
  String get statusOnlineDirect => _t('statusOnlineDirect');
  String get statusDiscoveredPending => _t('statusDiscoveredPending');
  String get statusOffline => _t('statusOffline');
  String get preparingFiles => _t('preparingFiles');
  String get composerPlaceholder => _t('composerPlaceholder');
  String get composerPlaceholderMobile => _t('composerPlaceholderMobile');
  String get composerPlaceholderMismatch => _t('composerPlaceholderMismatch');
  String get paste => _t('paste');
  String get emptyChatTitle => _t('emptyChatTitle');
  String get emptyChatSubtitle => _t('emptyChatSubtitle');
  String get selectDeviceTitle => _t('selectDeviceTitle');
  String get selectDeviceSubtitle => _t('selectDeviceSubtitle');
  String get clipboardEmpty => _t('clipboardEmpty');
  String get droppedFilesSelectPeer => _t('droppedFilesSelectPeer');
  String get droppedFilesUnsupported => _t('droppedFilesUnsupported');
  String get pendingShareReceived => _t('pendingShareReceived');
  String get pastedSelectPeer => _t('pastedSelectPeer');

  // TLS dialog
  String get tlsSecurityTitle => _t('tlsSecurityTitle');
  String get tlsWarningTooltip => _t('tlsWarningTooltip');
  String get tlsInfoTooltip => _t('tlsInfoTooltip');
  String tlsDevicePrefix(String name, String ip, int port) =>
      _t('tlsDevicePrefix', {'name': name, 'ip': ip, 'port': '$port'});
  String get tlsMismatchWarning => _t('tlsMismatchWarning');
  String get tlsProtocolInfo => _t('tlsProtocolInfo');
  String get tlsPeerFingerprintLabel => _t('tlsPeerFingerprintLabel');
  String get tlsWaitingHandshake => _t('tlsWaitingHandshake');
  String get tlsCheckHint => _t('tlsCheckHint');
  String get copyFingerprint => _t('copyFingerprint');
  String get fingerprintCopied => _t('fingerprintCopied');
  String get trustNewCertificate => _t('trustNewCertificate');
  String get certificateTrustedToast => _t('certificateTrustedToast');
  String get certificateChangedSendWarning =>
      _t('certificateChangedSendWarning');

  // Chat dialogs & bubbles
  String get clearChatTitle => _t('clearChatTitle');
  String clearChatContent(String name) =>
      _t('clearChatContent', {'name': name});
  String get textCopied => _t('textCopied');
  String get fileNameCopied => _t('fileNameCopied');
  String get filePathCopied => _t('filePathCopied');
  String get imageCopied => _t('imageCopied');
  String get imageCopyFailed => _t('imageCopyFailed');
  String get fileCopied => _t('fileCopied');
  String get fileCopyFailed => _t('fileCopyFailed');
  String get copyImage => _t('copyImage');
  String get copyFile => _t('copyFile');
  String get copyFileName => _t('copyFileName');
  String get copyFilePath => _t('copyFilePath');
  String openLinkFailed(String error) =>
      _t('openLinkFailed', {'error': error});
  String openFileFailed(String error) =>
      _t('openFileFailed', {'error': error});
  String get apkPermissionHint => _t('apkPermissionHint');
  String get unknownFile => _t('unknownFile');
  String get statusPendingAcceptOut => _t('statusPendingAcceptOut');
  String get statusPendingAcceptIn => _t('statusPendingAcceptIn');
  String statusTransferring(int pct) =>
      _t('statusTransferring', {'pct': '$pct'});
  String get statusSent => _t('statusSent');
  String get statusSaved => _t('statusSaved');
  String get statusRejected => _t('statusRejected');
  String get statusCancelled => _t('statusCancelled');
  String get statusFailed => _t('statusFailed');
  String pathPrefix(String path) => _t('pathPrefix', {'path': path});
  String get fileTag => _t('fileTag');
  String nFilesSummary(int count, String name) =>
      _t('nFilesSummary', {'count': '$count', 'name': name});

  // Incoming request dialog
  String get incomingFileRequestTitle => _t('incomingFileRequestTitle');
  String get incomingUnpairedFileTitle => _t('incomingUnpairedFileTitle');
  String get incomingUnpairedMsgTitle => _t('incomingUnpairedMsgTitle');
  String get incomingFileInfo => _t('incomingFileInfo');
  String get incomingMsgContent => _t('incomingMsgContent');
  String incomingRemaining(int count) =>
      _t('incomingRemaining', {'count': '$count'});
  String get acceptOnce => _t('acceptOnce');
  String get allowOnce => _t('allowOnce');
  String get whitelistAndAccept => _t('whitelistAndAccept');
  String get whitelistAndAllow => _t('whitelistAndAllow');

  // Direct connect
  String get directConnectDesc => _t('directConnectDesc');
  String get targetIpLabel => _t('targetIpLabel');
  String directConnectInvalid(int port) =>
      _t('directConnectInvalid', {'port': '$port'});
  String directConnectDefaultPort(int port) =>
      _t('directConnectDefaultPort', {'port': '$port'});
  String get connect => _t('connect');
  String get connecting => _t('connecting');

  // Settings
  String get settingNickname => _t('settingNickname');
  String get settingTheme => _t('settingTheme');
  String get settingThemeSubtitle => _t('settingThemeSubtitle');
  String get themeSystem => _t('themeSystem');
  String get themeLight => _t('themeLight');
  String get themeDark => _t('themeDark');
  String get settingLanguage => _t('settingLanguage');
  String get languageSystem => _t('languageSystem');
  String get settingReceiveMode => _t('settingReceiveMode');
  String get receiveWhitelistLabel => _t('receiveWhitelistLabel');
  String get receiveWhitelistDesc => _t('receiveWhitelistDesc');
  String get receiveAutoLabel => _t('receiveAutoLabel');
  String get receiveAutoDesc => _t('receiveAutoDesc');
  String whitelistedDevicesCount(int count) =>
      _t('whitelistedDevicesCount', {'count': '$count'});
  String get settingSaveLocation => _t('settingSaveLocation');
  String get androidDownloadsPath => _t('androidDownloadsPath');
  String get settingCrossSubnet => _t('settingCrossSubnet');
  String subnetConfigured(int count) =>
      _t('subnetConfigured', {'count': '$count'});
  String get subnetAutoAdjacent => _t('subnetAutoAdjacent');
  String get subnetLocalOnly => _t('subnetLocalOnly');
  String get subnetAutoPrefix => _t('subnetAutoPrefix');
  String get sendToMenuTitle => _t('sendToMenuTitle');
  String get sendToMenuSubtitle => _t('sendToMenuSubtitle');
  String get firewallTitle => _t('firewallTitle');
  String get firewallUnknownSubtitle => _t('firewallUnknownSubtitle');
  String get firewallAllowedSubtitle => _t('firewallAllowedSubtitle');
  String get firewallPublicSubtitle => _t('firewallPublicSubtitle');
  String get firewallBlockedSubtitle => _t('firewallBlockedSubtitle');
  String get recheckFirewall => _t('recheckFirewall');
  String get advancedSettingsTitle => _t('advancedSettingsTitle');
  String get advancedSettingsSubtitle => _t('advancedSettingsSubtitle');
  String get listeningPort => _t('listeningPort');
  String get portRangeError => _t('portRangeError');
  String portHelper(int port) => _t('portHelper', {'port': '$port'});
  String get portApplied => _t('portApplied');
  String get tlsEncryptionTitle => _t('tlsEncryptionTitle');
  String get tlsEncryptionDesc => _t('tlsEncryptionDesc');
  String get initializing => _t('initializing');
  String get regenerate => _t('regenerate');
  String get regenerateCertTitle => _t('regenerateCertTitle');
  String get regenerateCertContent => _t('regenerateCertContent');
  String clearTrustedCount(int count) =>
      _t('clearTrustedCount', {'count': '$count'});
  String get copyFirewallCmd => _t('copyFirewallCmd');
  String get firewallCmdCopied => _t('firewallCmdCopied');
  String get recentLogs => _t('recentLogs');
  String get copyLogs => _t('copyLogs');
  String get logsCopied => _t('logsCopied');
  String get certFingerprintCopied => _t('certFingerprintCopied');
  String get certRegeneratedToast => _t('certRegeneratedToast');
  String get trustedClearedToast => _t('trustedClearedToast');
  String get sendToEnabledToast => _t('sendToEnabledToast');
  String get sendToDisabledToast => _t('sendToDisabledToast');
  String sendToFailedToast(String error) =>
      _t('sendToFailedToast', {'error': error});
  String get firewallAllowedToast => _t('firewallAllowedToast');
  String get firewallCancelledToast => _t('firewallCancelledToast');
  String get firewallFailedToast => _t('firewallFailedToast');
  String get saveDirUpdatedToast => _t('saveDirUpdatedToast');
  String pickDirFailedToast(String error) =>
      _t('pickDirFailedToast', {'error': error});
  String pickFileFailedToast(String error) =>
      _t('pickFileFailedToast', {'error': error});
  String get networkNotStarted => _t('networkNotStarted');
  String get tlsInitFailed => _t('tlsInitFailed');
  String reconnectedToast(String name) =>
      _t('reconnectedToast', {'name': name});
  String reconnectFailedToast(String name) =>
      _t('reconnectFailedToast', {'name': name});
  String shareFailedToast(String error) =>
      _t('shareFailedToast', {'error': error});

  // Footer & update
  String get checkForUpdates => _t('checkForUpdates');
  String get checkingUpdates => _t('checkingUpdates');
  String upToDate(String version) => _t('upToDate', {'version': version});
  String updateAvailableTitle(String version) =>
      _t('updateAvailableTitle', {'version': version});
  String updateAvailableBody(String current, String latest) =>
      _t('updateAvailableBody', {'current': current, 'latest': latest});
  String updateCheckFailed(String error) =>
      _t('updateCheckFailed', {'error': error});
  String get goToDownload => _t('goToDownload');
  String get copyrightLine => _t('copyrightLine');
  String get githubRepoLabel => _t('githubRepoLabel');

  // Radar
  String get radarTitle => _t('radarTitle');
  String get refreshInterfaces => _t('refreshInterfaces');
  String get localInterfacesTitle => _t('localInterfacesTitle');
  String get noIpv4Interfaces => _t('noIpv4Interfaces');
  String get autoScanAdjacentTitle => _t('autoScanAdjacentTitle');
  String autoScanAdjacentSubtitle(String subnets) =>
      _t('autoScanAdjacentSubtitle', {'subnets': subnets});
  String get autoScanAdjacentDefault => _t('autoScanAdjacentDefault');
  String get customSubnetsTitle => _t('customSubnetsTitle');
  String get customSubnetsDesc => _t('customSubnetsDesc');
  String get customSubnetHint => _t('customSubnetHint');
  String get addedRules => _t('addedRules');
  String get startScan => _t('startScan');
  String get stopScan => _t('stopScan');
  String discoveredDevicesCount(int count) =>
      _t('discoveredDevicesCount', {'count': '$count'});
  String get enterChat => _t('enterChat');
  String get listSeparator => _t('listSeparator');
  String get resend => _t('resend');
  String get recall => _t('recall');
  String get recalledBySelf => _t('recalledBySelf');
  String get recalledByPeer => _t('recalledByPeer');
  String get recalledPreview => _t('recalledPreview');
  String get recallExpired => _t('recallExpired');
  String get recallFailedOffline => _t('recallFailedOffline');
  String get sourceFileMissing => _t('sourceFileMissing');
  String get attachFiles => _t('attachFiles');
  String get send => _t('send');
  String get composerPlaceholderWithFiles => _t('composerPlaceholderWithFiles');
  String get composerPlaceholderWithFilesMobile =>
      _t('composerPlaceholderWithFilesMobile');
  String stagedFilesSummary(int count, String size) =>
      _t('stagedFilesSummary', {'count': '$count', 'size': size});
  String get removeAttachment => _t('removeAttachment');
  String get openSourceNotice => _t('openSourceNotice');
  String notifSendingTitle(String name) =>
      _t('notifSendingTitle', {'name': name});
  String notifReceivingTitle(String name) =>
      _t('notifReceivingTitle', {'name': name});
  String notifTransferCompletedTitle(String name) =>
      _t('notifTransferCompletedTitle', {'name': name});
  String notifTransferFailedTitle(String name) =>
      _t('notifTransferFailedTitle', {'name': name});
  String notifSentBody(String file) => _t('notifSentBody', {'file': file});
  String notifSavedBody(String file) => _t('notifSavedBody', {'file': file});
  String notifNewMessageTitle(String name) =>
      _t('notifNewMessageTitle', {'name': name});
  String get notifTrustAndAcceptShort => _t('notifTrustAndAcceptShort');
  String get notifTrustAndAllowShort => _t('notifTrustAndAllowShort');
  String get notifAcceptShort => _t('notifAcceptShort');
  String get notifAllowShort => _t('notifAllowShort');
  String get notifCancelTransfer => _t('notifCancelTransfer');
  String get statusWaitingOnline => _t('statusWaitingOnline');
  String get statusWaitingOnlineFile => _t('statusWaitingOnlineFile');
  String get offlineComposeHint => _t('offlineComposeHint');
  String waitingOnlineBanner(int count) =>
      _t('waitingOnlineBanner', {'count': '$count'});
  String waitingOnlineBadge(int count) =>
      _t('waitingOnlineBadge', {'count': '$count'});
  String get cancelSend => _t('cancelSend');
  String get cancelAllWaiting => _t('cancelAllWaiting');
  String queuedUntilOnlineToast(String name) =>
      _t('queuedUntilOnlineToast', {'name': name});
  String get chatViewAllMessages => _t('chatViewAllMessages');
  String get chatViewMessageGroups => _t('chatViewMessageGroups');
  String get newMessageGroup => _t('newMessageGroup');
  String get createMessageGroupTitle => _t('createMessageGroupTitle');
  String get messageGroupNameHint => _t('messageGroupNameHint');
  String get messageGroupNameEmptyError => _t('messageGroupNameEmptyError');
  String get create => _t('create');
  String get noMessageGroupsTitle => _t('noMessageGroupsTitle');
  String get noMessageGroupsSubtitle => _t('noMessageGroupsSubtitle');
  String get backToMessageGroups => _t('backToMessageGroups');
  String currentMessageGroupLabel(String name) =>
      _t('currentMessageGroupLabel', {'name': name});
  String groupMessageCount(int count) =>
      _t('groupMessageCount', {'count': '$count'});
  String get groupNoMessagesYet => _t('groupNoMessagesYet');
  String get renameMessageGroupLocal => _t('renameMessageGroupLocal');
  String get messageGroupLocalRenameHint => _t('messageGroupLocalRenameHint');
  String get messageGroupRenamedToast => _t('messageGroupRenamedToast');
  String get deleteMessageGroup => _t('deleteMessageGroup');
  String deleteMessageGroupConfirmTitle(String name) =>
      _t('deleteMessageGroupConfirmTitle', {'name': name});
  String deleteMessageGroupConfirmBody(int count) =>
      _t('deleteMessageGroupConfirmBody', {'count': '$count'});
  String messageGroupDeletedToast(String name) =>
      _t('messageGroupDeletedToast', {'name': name});
  String composerPlaceholderInGroup(String name) =>
      _t('composerPlaceholderInGroup', {'name': name});
  String incomingGroupLabel(String name) =>
      _t('incomingGroupLabel', {'name': name});
  String loadOlderMessages(int count) =>
      _t('loadOlderMessages', {'count': '$count'});
  String get emptyGroupChatTitle => _t('emptyGroupChatTitle');
  String get emptyGroupChatSubtitle => _t('emptyGroupChatSubtitle');
  String get settingMinimizeToTray => _t('settingMinimizeToTray');
  String get settingMinimizeToTraySubtitle =>
      _t('settingMinimizeToTraySubtitle');
  String get trayShowWindow => _t('trayShowWindow');
  String get trayQuit => _t('trayQuit');
  String get settingCache => _t('settingCache');
  String cacheSizeSummary(String size, int count) =>
      _t('cacheSizeSummary', {'size': size, 'count': '$count'});
  String get cacheEmptySummary => _t('cacheEmptySummary');
  String get clearCache => _t('clearCache');
  String get clearCacheTitle => _t('clearCacheTitle');
  String clearCacheConfirmBody(String size) =>
      _t('clearCacheConfirmBody', {'size': size});
  String cacheClearedToast(String size) =>
      _t('cacheClearedToast', {'size': size});
  String get cacheAlreadyEmpty => _t('cacheAlreadyEmpty');
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) {
    final lang = locale.languageCode.toLowerCase();
    return lang == 'zh' || AppLocalizations.allTables.containsKey(lang);
  }

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(
      AppLocalizations.forLocale(locale),
    );
  }

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

extension AppLocalizationsX on BuildContext {
  AppLocalizations get l10n => AppLocalizations.of(this);
}

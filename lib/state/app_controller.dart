import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/format_utils.dart';
import '../core/platform_bridge.dart';
import '../core/subnet_utils.dart';
import '../core/tls_certificate.dart';
import '../l10n/app_localizations.dart';
import '../models/app_settings.dart';
import '../models/cache_stats.dart';
import '../models/chat_message.dart';
import '../models/device.dart';
import '../models/message_group.dart';
import '../services/discovery_service.dart';
import '../services/storage_service.dart';
import '../services/transfer_engine.dart';
import '../services/update_service.dart';

enum ChatViewMode {
  allMessages,
  groups,
}

class IncomingRequest {
  const IncomingRequest({
    required this.id,
    required this.peerId,
    required this.peerAlias,
    required this.peerModel,
    required this.peerIp,
    required this.peerPort,
    required this.certFingerprint,
    required this.message,
    required this.isPeerWhitelisted,
  });

  final String id;
  final String peerId;
  final String peerAlias;
  final String peerModel;
  final String peerIp;
  final int peerPort;
  final String certFingerprint;
  final ChatMessage message;
  final bool isPeerWhitelisted;
}

class AppController extends ChangeNotifier {
  AppController({
    PlatformBridge? platformBridge,
    UpdateService? updateService,
    this._autoStartNetwork = true,
  })  : platformBridge = platformBridge ?? PlatformBridge(),
        updateService = updateService ?? const UpdateService(),
        debugAllowOfflineRecall = false {
    _storage = StorageService(this.platformBridge);
    _discovery = DiscoveryService(
      onPeerFound: _handlePeerDiscovered,
      onScanStateChanged: (state) {
        scanStateNotifier.value = state;
      },
    );
    _notificationActionSub =
        this.platformBridge.onNotificationAction.listen(_handleNotificationAction);
    _windowVisSub =
        this.platformBridge.onWindowVisibilityChanged.listen((visible) {
      setAppForeground(visible);
      if (visible) {
        unawaited(onAppResumed());
      }
    });
  }

  /// Creates a pre-populated controller without binding sockets for widget tests.
  AppController.forTesting({
    required AppSettings settings,
    required this._interfaces,
    required List<PeerDevice> peers,
    Map<String, List<ChatMessage>>? conversations,
    Map<String, List<MessageGroup>>? messageGroups,
    PlatformBridge? platformBridge,
    UpdateService? updateService,
    this._pendingShare,
    List<IncomingRequest>? pendingIncomingRequests,
    this._firewallStatus,
    this._windowsSendToEnabled = true,
    this._deviceModel = 'Windows PC',
    this._nativeDeviceName = 'HEIYEHK',
    this.debugAllowOfflineRecall = false,
    CacheStats? initialCacheStats,
    String localCertFingerprint =
        'A1B2C3D4E5F60718293A4B5C6D7E8F90A1B2C3D4E5F60718293A4B5C6D7E8F90',
  })  : platformBridge = platformBridge ?? PlatformBridge(),
        updateService = updateService ?? const UpdateService(),
        _autoStartNetwork = false,
        _initialized = true,
        _serverRunning = true,
        _settings = settings,
        _boundPort = settings.port,
        _saveDirectoryPath = 'C:\\Users\\Test\\Downloads\\ZYSend',
        _cacheStats = initialCacheStats ?? const CacheStats(),
        _tlsIdentity = TlsIdentity(
          certPem: '',
          keyPem: '',
          fingerprint: localCertFingerprint,
          expiresAt: DateTime(2036),
        ) {
    _storage = StorageService(this.platformBridge);
    _discovery = DiscoveryService(
      onPeerFound: (_) {},
      onScanStateChanged: (_) {},
    );
    _syncAppThemeLocale();
    for (final peer in peers) {
      _peers[peer.id] = peer;
    }
    _sortedPeersCache = null;
    if (messageGroups != null) {
      messageGroups.forEach((key, value) {
        _groupsByPeer[key] = List<MessageGroup>.from(value);
      });
    }
    if (conversations != null) {
      conversations.forEach((key, value) {
        _conversations[key] = List<ChatMessage>.from(value);
        for (final msg in value) {
          _ensureGroupForMessage(msg, persist: false);
        }
      });
    }
    if (pendingIncomingRequests != null) {
      _pendingIncomingRequests.addAll(pendingIncomingRequests);
    }
    if (peers.isNotEmpty) {
      _selectedPeerId = peers.first.id;
    }
    _notificationActionSub =
        this.platformBridge.onNotificationAction.listen(_handleNotificationAction);
    _windowVisSub =
        this.platformBridge.onWindowVisibilityChanged.listen((visible) {
      setAppForeground(visible);
      if (visible) {
        unawaited(onAppResumed());
      }
    });
  }

  static const String appVersion = '0.0.10';
  static const int defaultMessagePageSize = 30;

  final PlatformBridge platformBridge;
  final UpdateService updateService;
  final bool _autoStartNetwork;
  final bool debugAllowOfflineRecall;
  final Uuid _uuid = const Uuid();
  late final StorageService _storage;
  late final DiscoveryService _discovery;
  TransferEngine? _engine;
  StreamSubscription<List<String>>? _dropSub;
  StreamSubscription<PendingSharePayload>? _shareSub;
  StreamSubscription<NotificationActionEvent>? _notificationActionSub;
  StreamSubscription<bool>? _windowVisSub;
  TlsIdentity? _tlsIdentity;
  bool _isAppInForeground = true;
  String? _pendingOpenPeerId;
  final Set<String> _activeRequestNotifIds = {};
  final Set<String> _activeTransferNotifIds = {};
  final Set<String> _passiveNotifIds = {};
  final Map<String, int> _lastNotifProgressMs = {};
  final Map<String, int> _lastNotifProgressPct = {};
  int _lastTaskbarUpdateMs = 0;
  TaskbarProgressState _lastTaskbarState = TaskbarProgressState.none;
  int _lastTaskbarPct = -1;
  Timer? _taskbarErrorResetTimer;
  final Map<String, PickedLocalFile> _waitingFilePayloads = {};
  final Map<String, Future<void>> _flushingWaitingPeers = {};
  Timer? _waitingReconnectTimer;
  Map<String, String> _trustedFingerprints = {};
  String _deviceModel = '';
  String _nativeDeviceName = '';
  bool _isPreparingFiles = false;
  bool _windowsSendToEnabled = false;
  WindowsFirewallStatus? _firewallStatus;
  bool _firewallBannerDismissed = false;
  bool _isConfiguringFirewall = false;
  PendingSharePayload? _pendingShare;

  bool _initialized = false;
  bool _serverRunning = false;
  String? _startupError;
  String? _toastMessage;
  AppSettings _settings = const AppSettings(
    deviceId: 'initializing',
    alias: 'ZYSend',
  );
  int _boundPort = 53318;
  List<LocalInterfaceInfo> _interfaces = const <LocalInterfaceInfo>[];
  String _saveDirectoryPath = '';
  CacheStats _cacheStats = const CacheStats();
  bool _isClearingCache = false;
  Future<CacheStats>? _cacheScanInFlight;
  final Map<String, PeerDevice> _peers = {};
  final Map<String, List<ChatMessage>> _conversations = {};
  final Map<String, List<MessageGroup>> _groupsByPeer = {};
  final Map<String, ChatViewMode> _chatViewModeByPeer = {};
  final Map<String, String> _activeGroupIdByPeer = {};
  final Map<String, List<PickedLocalFile>> _stagedFiles = {};
  final Map<String, String> _draftTexts = {};
  final Map<String, int> _draftRevisions = {};
  final Set<String> _loadedConversations = {};
  final Set<String> _sessionApprovedPeerIds = {};
  final List<IncomingRequest> _pendingIncomingRequests = [];
  final List<String> _diagnosticLogs = [];
  String? _selectedPeerId;
  List<PeerDevice>? _sortedPeersCache;
  final Map<String, bool> _fileExistsCache = {};
  final ValueNotifier<ScanState> scanStateNotifier =
      ValueNotifier<ScanState>(const ScanState());
  final ValueNotifier<int> transferTickNotifier = ValueNotifier<int>(0);
  final ValueNotifier<({ThemeMode themeMode, Locale? locale})>
      appThemeLocaleNotifier =
      ValueNotifier<({ThemeMode themeMode, Locale? locale})>(
    (themeMode: ThemeMode.system, locale: null),
  );

  bool get initialized => _initialized;
  bool get serverRunning => _serverRunning;
  String? get startupError => _startupError;
  AppSettings get settings => _settings;
  int get boundPort => _boundPort;
  List<LocalInterfaceInfo> get interfaces => _interfaces;
  List<String> get localIps => _interfaces.map((e) => e.ip).toList();
  String get saveDirectoryPath => _saveDirectoryPath;
  CacheStats get cacheStats => _cacheStats;
  int get cacheSizeBytes => _cacheStats.sizeBytes;
  int get cacheFileCount => _cacheStats.fileCount;
  bool get isClearingCache => _isClearingCache;
  ScanState get scanState => scanStateNotifier.value;
  String? get selectedPeerId => _selectedPeerId;
  String? get toastMessage => _toastMessage;

  void _syncAppThemeLocale() {
    final next = (themeMode: _settings.themeMode, locale: resolvedLocale);
    if (appThemeLocaleNotifier.value != next) {
      appThemeLocaleNotifier.value = next;
    }
  }

  PeerDevice? peerById(String peerId) => _peers[peerId];

  ChatMessage? messageById(String peerId, String messageId) {
    final list = _conversations[peerId];
    if (list == null) return null;
    for (final msg in list) {
      if (msg.id == messageId) return msg;
    }
    return null;
  }

  bool cachedFileExists(String? path) {
    if (path == null || path.isEmpty) return false;
    return _fileExistsCache.putIfAbsent(path, () => File(path).existsSync());
  }

  void invalidateFileExists([String? path]) {
    if (path == null) {
      _fileExistsCache.clear();
    } else if (path.isNotEmpty) {
      _fileExistsCache.remove(path);
    }
  }
  String get localCertFingerprint => _tlsIdentity?.fingerprint ?? '';
  int get trustedPeerCount => _trustedFingerprints.length;
  String get deviceModel => _deviceModel;
  String get nativeDeviceName => _nativeDeviceName;
  bool get isPreparingFiles => _isPreparingFiles;
  bool get windowsSendToEnabled => _windowsSendToEnabled;
  WindowsFirewallStatus? get firewallStatus => _firewallStatus;
  bool get isConfiguringFirewall => _isConfiguringFirewall;
  bool get showFirewallWarningBanner =>
      platformBridge.isWindows &&
      _firewallStatus != null &&
      !_firewallStatus!.allowed &&
      !_firewallBannerDismissed;
  PendingSharePayload? get pendingShare => _pendingShare;
  IncomingRequest? get pendingIncomingRequest =>
      _pendingIncomingRequests.isEmpty ? null : _pendingIncomingRequests.first;
  int get pendingIncomingCount => _pendingIncomingRequests.length;
  List<String> get diagnosticLogs => List.unmodifiable(_diagnosticLogs);
  bool get isAppInForeground => _isAppInForeground;
  String? get pendingOpenPeerId => _pendingOpenPeerId;

  String? consumePendingOpenPeerId() {
    final value = _pendingOpenPeerId;
    _pendingOpenPeerId = null;
    return value;
  }

  void setAppForeground(bool inForeground) {
    if (_isAppInForeground == inForeground) return;
    _isAppInForeground = inForeground;
    if (inForeground) {
      for (final id in _passiveNotifIds.toList()) {
        unawaited(platformBridge.cancelNotification(id));
      }
      _passiveNotifIds.clear();
      for (final reqId in _activeRequestNotifIds.toList()) {
        unawaited(platformBridge.cancelNotification('req_$reqId'));
      }
      _activeRequestNotifIds.clear();
      if (_lastTaskbarState == TaskbarProgressState.error) {
        _syncTaskbarProgress();
      }
    } else {
      for (final req in _pendingIncomingRequests) {
        if (!_activeRequestNotifIds.contains(req.id)) {
          _notifyIncomingRequest(req);
        }
      }
    }
  }

  void _cancelIncomingRequestNotif(String requestId) {
    if (_activeRequestNotifIds.remove(requestId)) {
      unawaited(platformBridge.cancelNotification('req_$requestId'));
    }
  }

  bool _removePendingRequestsWhere(bool Function(IncomingRequest) test) {
    final toRemove = _pendingIncomingRequests.where(test).toList();
    if (toRemove.isEmpty) return false;
    for (final req in toRemove) {
      _cancelIncomingRequestNotif(req.id);
    }
    _pendingIncomingRequests.removeWhere(test);
    return true;
  }

  void _notifyIncomingRequest(IncomingRequest req) {
    if (_isAppInForeground) return;
    final isFile = req.message.isFileLike;
    final title = req.isPeerWhitelisted
        ? l10n.incomingFileRequestTitle
        : (isFile
            ? l10n.incomingUnpairedFileTitle
            : l10n.incomingUnpairedMsgTitle);
    final body = isFile
        ? '${req.peerAlias}: ${req.message.fileName ?? l10n.fileTag} (${formatBytes(req.message.fileSize ?? 0)})'
        : '${req.peerAlias}: ${(req.message.text ?? '').trim()}';
    final actions = <NotificationActionButton>[
      NotificationActionButton(
        id: 'accept',
        label: isFile ? l10n.notifAcceptShort : l10n.notifAllowShort,
      ),
      if (!req.isPeerWhitelisted)
        NotificationActionButton(
          id: 'trust',
          label: isFile
              ? l10n.notifTrustAndAcceptShort
              : l10n.notifTrustAndAllowShort,
        ),
      NotificationActionButton(
        id: 'reject',
        label: l10n.reject,
      ),
    ];
    _activeRequestNotifIds.add(req.id);
    unawaited(
      platformBridge.showNotification(
        SystemNotificationRequest(
          id: 'req_${req.id}',
          category: 'incoming_request',
          title: title,
          body: body,
          actions: actions,
          payload: {
            'requestId': req.id,
            'peerId': req.peerId,
            'messageId': req.message.id,
          },
        ),
      ),
    );
  }

  void _notifyTransferProgress(
    String peerId,
    ChatMessage msg, {
    bool force = false,
  }) {
    if (!msg.isFileLike || msg.status != MessageStatus.transferring) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final pct = (msg.fileSize != null && msg.fileSize! > 0)
        ? (msg.progress * 100).round().clamp(0, 100)
        : -1;
    _syncTaskbarProgress();

    if (platformBridge.isMacOS && _isAppInForeground) {
      return;
    }

    final isFirst = !_activeTransferNotifIds.contains(msg.id);
    final lastMs = _lastNotifProgressMs[msg.id] ?? 0;
    final lastPct = _lastNotifProgressPct[msg.id] ?? -2;
    final minIntervalMs = platformBridge.isMacOS ? 1000 : 500;
    final completedEdge = pct == 100 && lastPct != 100;
    if (!force && !isFirst && !completedEdge && nowMs - lastMs < minIntervalMs) {
      return;
    }

    _activeTransferNotifIds.add(msg.id);
    _lastNotifProgressMs[msg.id] = nowMs;
    _lastNotifProgressPct[msg.id] = pct;

    final peerName = _peers[peerId]?.displayName ?? l10n.unknownDevice;
    final title = msg.isOutgoing
        ? l10n.notifSendingTitle(peerName)
        : l10n.notifReceivingTitle(peerName);
    final body = msg.fileName ?? l10n.fileTag;
    final subText = pct >= 0
        ? (msg.speedBytesPerSec > 0
            ? '$pct% · ${formatSpeed(msg.speedBytesPerSec)}'
            : '$pct% · ${formatBytes(msg.transferredBytes)} / ${formatBytes(msg.fileSize ?? 0)}')
        : formatBytes(msg.transferredBytes);

    unawaited(
      platformBridge.showNotification(
        SystemNotificationRequest(
          id: 'xfer_${msg.id}',
          category: 'transfer_progress',
          title: title,
          body: body,
          subText: subText,
          progress: pct,
          ongoing: true,
          silent: true,
          actions: [
            NotificationActionButton(
              id: 'cancel',
              label: l10n.notifCancelTransfer,
            ),
          ],
          payload: {
            'peerId': peerId,
            'messageId': msg.id,
          },
        ),
      ),
    );
  }

  void _clearTransferProgressNotif(String messageId) {
    _lastNotifProgressMs.remove(messageId);
    _lastNotifProgressPct.remove(messageId);
    if (_activeTransferNotifIds.remove(messageId)) {
      unawaited(platformBridge.cancelNotification('xfer_$messageId'));
    }
  }

  void _notifyTransferTerminal(String peerId, ChatMessage msg) {
    _clearTransferProgressNotif(msg.id);
    _syncTaskbarProgress(failedJustNow: msg.status == MessageStatus.failed);
    if (_isAppInForeground) return;
    if (msg.status != MessageStatus.completed &&
        msg.status != MessageStatus.failed) {
      return;
    }
    final peerName = _peers[peerId]?.displayName ?? l10n.unknownDevice;
    final fileName = msg.fileName ?? l10n.fileTag;
    final completed = msg.status == MessageStatus.completed;
    final notifId = 'done_${msg.id}';
    _passiveNotifIds.add(notifId);
    unawaited(
      platformBridge.showNotification(
        SystemNotificationRequest(
          id: notifId,
          category: 'transfer_done',
          title: completed
              ? l10n.notifTransferCompletedTitle(peerName)
              : l10n.notifTransferFailedTitle(peerName),
          body: completed
              ? (msg.isOutgoing
                  ? l10n.notifSentBody(fileName)
                  : l10n.notifSavedBody(fileName))
              : '$fileName · ${msg.errorMessage ?? l10n.statusFailed}',
          payload: {
            'peerId': peerId,
            'messageId': msg.id,
          },
        ),
      ),
    );
  }

  void _notifyBackgroundChatMessage(ChatMessage msg) {
    if (_isAppInForeground) return;
    final peerName = _peers[msg.peerId]?.displayName ?? l10n.unknownDevice;
    final notifId = 'msg_${msg.peerId}';
    _passiveNotifIds.add(notifId);
    unawaited(
      platformBridge.showNotification(
        SystemNotificationRequest(
          id: notifId,
          category: 'chat_message',
          title: l10n.notifNewMessageTitle(peerName),
          body: (msg.text ?? '').trim(),
          payload: {
            'peerId': msg.peerId,
            'messageId': msg.id,
          },
        ),
      ),
    );
  }

  void _syncTaskbarProgress({bool failedJustNow = false}) {
    var activeCount = 0;
    var totalBytes = 0;
    var doneBytes = 0;
    for (final list in _conversations.values) {
      for (final msg in list) {
        if (msg.isFileLike && msg.status == MessageStatus.transferring) {
          activeCount++;
          final size = msg.fileSize ?? 0;
          if (size > 0) {
            totalBytes += size;
            doneBytes += msg.transferredBytes.clamp(0, size);
          }
        }
      }
    }

    if (activeCount > 0) {
      _taskbarErrorResetTimer?.cancel();
      _taskbarErrorResetTimer = null;
      final state = totalBytes > 0
          ? TaskbarProgressState.normal
          : TaskbarProgressState.indeterminate;
      final pct = totalBytes > 0
          ? ((doneBytes * 100) / totalBytes).round().clamp(0, 100)
          : 0;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (state == _lastTaskbarState &&
          (pct == _lastTaskbarPct || nowMs - _lastTaskbarUpdateMs < 250)) {
        return;
      }
      _lastTaskbarState = state;
      _lastTaskbarPct = pct;
      _lastTaskbarUpdateMs = nowMs;
      unawaited(
        platformBridge.updateTaskbarProgress(state: state, progress: pct),
      );
      return;
    }

    if (failedJustNow) {
      _taskbarErrorResetTimer?.cancel();
      _lastTaskbarState = TaskbarProgressState.error;
      _lastTaskbarPct = 100;
      unawaited(
        platformBridge.updateTaskbarProgress(
          state: TaskbarProgressState.error,
          progress: 100,
        ),
      );
      _taskbarErrorResetTimer = Timer(const Duration(seconds: 3), () {
        if (_lastTaskbarState == TaskbarProgressState.error) {
          _lastTaskbarState = TaskbarProgressState.none;
          _lastTaskbarPct = -1;
          unawaited(
            platformBridge.updateTaskbarProgress(
              state: TaskbarProgressState.none,
            ),
          );
        }
      });
      return;
    }

    if (_lastTaskbarState != TaskbarProgressState.none) {
      _taskbarErrorResetTimer?.cancel();
      _taskbarErrorResetTimer = null;
      _lastTaskbarState = TaskbarProgressState.none;
      _lastTaskbarPct = -1;
      unawaited(
        platformBridge.updateTaskbarProgress(state: TaskbarProgressState.none),
      );
    }
  }

  void _handleNotificationAction(NotificationActionEvent event) {
    final action = event.actionId;
    final requestId = event.payload['requestId'] ?? '';
    final peerId = event.payload['peerId'] ?? '';
    final messageId = event.payload['messageId'] ?? '';

    IncomingRequest? findRequest() {
      for (final req in _pendingIncomingRequests) {
        if ((requestId.isNotEmpty && req.id == requestId) ||
            (messageId.isNotEmpty && req.message.id == messageId)) {
          return req;
        }
      }
      return null;
    }

    switch (action) {
      case 'accept':
      case 'trust':
        final req = findRequest();
        if (req != null) {
          unawaited(
            approveIncomingRequest(
              req,
              addToWhitelist: action == 'trust',
            ),
          );
        }
        break;
      case 'reject':
        final req = findRequest();
        if (req != null) {
          rejectIncomingRequest(req);
        }
        break;
      case 'cancel':
        if (peerId.isNotEmpty && messageId.isNotEmpty) {
          final msg = messageById(peerId, messageId);
          if (msg != null && msg.status.isActiveTransfer) {
            cancelTransfer(msg);
          }
        }
        break;
      case 'open':
      default:
        if (peerId.isNotEmpty) {
          _pendingOpenPeerId = peerId;
          notifyListeners();
        }
        break;
    }
  }

  bool isPeerWhitelisted(String peerId) =>
      _settings.whitelistedPeerIds.contains(peerId);

  Locale? get resolvedLocale =>
      AppLocalizations.localeFromCode(_settings.localeCode);

  AppLocalizations get l10n => AppLocalizations.forLocale(
        resolvedLocale ?? WidgetsBinding.instance.platformDispatcher.locale,
      );

  Future<UpdateCheckResult> checkForUpdates() =>
      updateService.checkForUpdate(currentVersion: appVersion);

  void _log(String entry) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final line = '[${two(now.hour)}:${two(now.minute)}:${two(now.second)}] $entry';
    _diagnosticLogs.insert(0, line);
    if (_diagnosticLogs.length > 50) {
      _diagnosticLogs.removeRange(50, _diagnosticLogs.length);
    }
  }

  LocalDeviceInfo get localDeviceInfo => LocalDeviceInfo(
        id: _settings.deviceId,
        alias: _settings.alias,
        platform: DevicePlatform.current(),
        port: _boundPort,
        version: appVersion,
        localIps: localIps,
        certFingerprint: localCertFingerprint,
        deviceModel: _deviceModel,
      );

  PeerDevice? get selectedPeer =>
      _selectedPeerId == null ? null : _peers[_selectedPeerId];

  List<String> get suggestedAdjacentSubnets => inferAdjacentSubnets(localIps);

  List<PeerDevice> get sortedPeers {
    final cached = _sortedPeersCache;
    if (cached != null) return cached;
    final list = _peers.values.toList();
    list.sort((a, b) {
      if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      final aTime = a.lastMessageTime ?? a.lastSeen;
      final bTime = b.lastMessageTime ?? b.lastSeen;
      return bTime.compareTo(aTime);
    });
    final frozen = List<PeerDevice>.unmodifiable(list);
    _sortedPeersCache = frozen;
    return frozen;
  }

  void _syncDesktopTrayConfig() {
    if (!platformBridge.isDesktop) return;
    unawaited(
      platformBridge.configureTray(
        minimizeToTrayOnClose: _settings.minimizeToTrayOnClose,
        tooltip: 'ZYSend',
        showLabel: l10n.trayShowWindow,
        quitLabel: l10n.trayQuit,
      ),
    );
  }

  ChatViewMode chatViewModeFor(String peerId) =>
      _chatViewModeByPeer[peerId] ?? ChatViewMode.allMessages;

  String? activeGroupIdFor(String peerId) => _activeGroupIdByPeer[peerId];

  MessageGroup? messageGroupById(String peerId, String? groupId) {
    if (groupId == null || groupId.isEmpty) return null;
    final list = _groupsByPeer[peerId];
    if (list == null) return null;
    for (final group in list) {
      if (group.id == groupId) return group;
    }
    return null;
  }

  MessageGroup? activeGroupFor(String peerId) =>
      messageGroupById(peerId, _activeGroupIdByPeer[peerId]);

  String? groupDisplayNameFor(
    String peerId,
    String? groupId, {
    String? fallbackName,
  }) {
    final group = messageGroupById(peerId, groupId);
    if (group != null) return group.displayName;
    return sanitizeMessageGroupName(fallbackName);
  }

  List<MessageGroup> messageGroupsFor(String peerId) {
    final list = List<MessageGroup>.from(
      _groupsByPeer[peerId] ?? const <MessageGroup>[],
    );
    list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(list);
  }

  List<MessageGroupSummary> messageGroupSummariesFor(String peerId) {
    final groups = _groupsByPeer[peerId] ?? const <MessageGroup>[];
    if (groups.isEmpty) return const <MessageGroupSummary>[];
    final messages = _conversations[peerId] ?? const <ChatMessage>[];
    final counts = <String, int>{};
    final latestByGroup = <String, ChatMessage>{};
    for (final msg in messages) {
      final gid = msg.groupId;
      if (gid == null || gid.isEmpty) continue;
      counts[gid] = (counts[gid] ?? 0) + 1;
      latestByGroup[gid] = msg;
    }
    final summaries = groups.map((group) {
      final latest = latestByGroup[group.id];
      final lastActivity = latest != null &&
              latest.timestamp.isAfter(group.updatedAt)
          ? latest.timestamp
          : group.updatedAt;
      return MessageGroupSummary(
        group: group,
        messageCount: counts[group.id] ?? 0,
        latestMessage: latest,
        lastActivity: lastActivity,
      );
    }).toList();
    summaries.sort((a, b) => b.lastActivity.compareTo(a.lastActivity));
    return List.unmodifiable(summaries);
  }

  ({List<ChatMessage> items, int totalCount, bool hasMore}) pagedMessagesFor(
    String peerId, {
    String? groupId,
    required int limit,
  }) {
    final all = _conversations[peerId] ?? const <ChatMessage>[];
    final filtered = (groupId == null || groupId.isEmpty)
        ? all
        : all.where((m) => m.groupId == groupId).toList(growable: false);
    final total = filtered.length;
    if (total == 0) {
      return (items: const <ChatMessage>[], totalCount: 0, hasMore: false);
    }
    final safeLimit = limit < 1 ? 1 : limit;
    final count = total < safeLimit ? total : safeLimit;
    return (
      items: List.unmodifiable(filtered.sublist(total - count, total)),
      totalCount: total,
      hasMore: total > count,
    );
  }

  void setChatViewMode(String peerId, ChatViewMode mode) {
    final prevMode = chatViewModeFor(peerId);
    final hadActive = _activeGroupIdByPeer.remove(peerId) != null;
    _chatViewModeByPeer[peerId] = mode;
    if (prevMode != mode || hadActive) {
      notifyListeners();
    }
  }

  void enterMessageGroup(String peerId, String groupId) {
    if (messageGroupById(peerId, groupId) == null) return;
    _chatViewModeByPeer[peerId] = ChatViewMode.groups;
    _activeGroupIdByPeer[peerId] = groupId;
    notifyListeners();
  }

  void exitMessageGroup(String peerId) {
    _chatViewModeByPeer[peerId] = ChatViewMode.groups;
    _activeGroupIdByPeer.remove(peerId);
    notifyListeners();
  }

  MessageGroup? createMessageGroup(
    String peerId,
    String rawName, {
    bool autoEnter = true,
  }) {
    final cleanName = sanitizeMessageGroupName(rawName);
    if (cleanName == null) return null;
    final now = DateTime.now();
    final group = MessageGroup(
      id: _uuid.v4(),
      name: cleanName,
      createdAt: now,
      updatedAt: now,
    );
    final list = _groupsByPeer.putIfAbsent(peerId, () => <MessageGroup>[]);
    list.add(group);
    unawaited(_storage.saveMessageGroups(peerId, list));
    unawaited(_persistKnownPeers());
    if (autoEnter) {
      _chatViewModeByPeer[peerId] = ChatViewMode.groups;
      _activeGroupIdByPeer[peerId] = group.id;
    }
    notifyListeners();
    return group;
  }

  Future<bool> renameMessageGroupLocally(
    String peerId,
    String groupId,
    String rawNewName,
  ) async {
    final cleanName = sanitizeMessageGroupName(rawNewName);
    if (cleanName == null) return false;
    final list = _groupsByPeer[peerId];
    if (list == null) return false;
    final idx = list.indexWhere((g) => g.id == groupId);
    if (idx < 0) return false;
    final existing = list[idx];
    list[idx] = cleanName == existing.name
        ? existing.copyWith(clearLocalName: true)
        : existing.copyWith(localName: cleanName);
    notifyListeners();
    await _storage.saveMessageGroups(peerId, list);
    return true;
  }

  Future<void> deleteMessageGroup(String peerId, String groupId) async {
    final groups = _groupsByPeer[peerId];
    final groupIdx = groups?.indexWhere((g) => g.id == groupId) ?? -1;

    final list = _conversations[peerId];
    List<String?> removedPaths = const <String?>[];
    Future<void>? saveMessagesFuture;
    if (list != null) {
      final toDelete =
          list.where((m) => m.groupId == groupId).toList(growable: false);
      removedPaths = toDelete.map((m) => m.localPath).toList(growable: false);
      for (final msg in toDelete) {
        if (msg.status == MessageStatus.waitingOnline) {
          _waitingFilePayloads.remove(msg.id);
        } else if (msg.status.isActiveTransfer) {
          _engine?.cancelTransfer(msg);
          _clearTransferProgressNotif(msg.id);
        }
      }
      list.removeWhere((m) => m.groupId == groupId);
      saveMessagesFuture = _storage.saveMessages(peerId, list);
    }

    _removePendingRequestsWhere(
      (r) => r.peerId == peerId && r.message.groupId == groupId,
    );

    if (groups != null && groupIdx >= 0) {
      groups.removeAt(groupIdx);
      if (groups.isEmpty) {
        _groupsByPeer.remove(peerId);
        unawaited(_storage.deleteMessageGroups(peerId));
      } else {
        unawaited(_storage.saveMessageGroups(peerId, groups));
      }
    }

    if (_activeGroupIdByPeer[peerId] == groupId) {
      _activeGroupIdByPeer.remove(peerId);
    }

    _updatePeerPreviewFromTail(peerId);
    _syncWaitingReconnectTimer();
    _syncTaskbarProgress();
    unawaited(_persistKnownPeers());
    notifyListeners();
    if (saveMessagesFuture != null) {
      await saveMessagesFuture;
    }
    if (removedPaths.isNotEmpty) {
      unawaited(_deleteManagedFilesIfUnused(removedPaths));
    }
  }

  void _ensureGroupForMessage(ChatMessage msg, {bool persist = true}) {
    if (!msg.hasGroup) return;
    final gid = msg.groupId!;
    final list = _groupsByPeer.putIfAbsent(msg.peerId, () => <MessageGroup>[]);
    final idx = list.indexWhere((g) => g.id == gid);
    if (idx >= 0) {
      final existing = list[idx];
      if (msg.timestamp.isAfter(existing.updatedAt)) {
        list[idx] = existing.copyWith(updatedAt: msg.timestamp);
        if (persist) {
          unawaited(_storage.saveMessageGroups(msg.peerId, list));
        }
      }
      return;
    }
    final cleanName = sanitizeMessageGroupName(msg.groupName) ??
        (gid.length > 8 ? gid.substring(0, 8) : gid);
    list.add(
      MessageGroup(
        id: gid,
        name: cleanName,
        createdAt: msg.timestamp,
        updatedAt: msg.timestamp,
      ),
    );
    if (persist) {
      unawaited(_storage.saveMessageGroups(msg.peerId, list));
    }
  }

  ({String? groupId, String? groupName}) _resolveSendGroup(
    String peerId,
    String? explicitGroupId,
  ) {
    final gid = explicitGroupId ?? _activeGroupIdByPeer[peerId];
    if (gid == null || gid.isEmpty) {
      return (groupId: null, groupName: null);
    }
    final group = messageGroupById(peerId, gid);
    if (group == null) {
      return (groupId: null, groupName: null);
    }
    // Always transmit the shared group name, never the local-only display alias.
    return (groupId: group.id, groupName: group.name);
  }

  List<ChatMessage> messagesFor(String peerId) {
    return List.unmodifiable(_conversations[peerId] ?? const <ChatMessage>[]);
  }

  List<PickedLocalFile> stagedFilesFor(String peerId) {
    return List.unmodifiable(
      _stagedFiles[peerId] ?? const <PickedLocalFile>[],
    );
  }

  String draftTextFor(String peerId) => _draftTexts[peerId] ?? '';

  int draftRevisionFor(String peerId) => _draftRevisions[peerId] ?? 0;

  void setDraftText(String peerId, String text) {
    if (text.isEmpty) {
      _draftTexts.remove(peerId);
    } else {
      _draftTexts[peerId] = text;
    }
  }

  void _injectDraftText(String peerId, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final existing = _draftTexts[peerId] ?? '';
    _draftTexts[peerId] =
        existing.trim().isEmpty ? trimmed : '$existing\n$trimmed';
    _draftRevisions[peerId] = (_draftRevisions[peerId] ?? 0) + 1;
    notifyListeners();
  }

  void stageFiles(String peerId, List<PickedLocalFile> files) {
    if (files.isEmpty) return;
    final list = _stagedFiles.putIfAbsent(peerId, () => <PickedLocalFile>[]);
    String keyOf(String path) =>
        Platform.isWindows ? path.toLowerCase() : path;
    final existingKeys = list.map((f) => keyOf(f.path)).toSet();
    var added = false;
    for (final file in files) {
      if (existingKeys.add(keyOf(file.path))) {
        list.add(file);
        added = true;
      }
    }
    if (added) {
      notifyListeners();
      unawaited(refreshCacheStats());
    }
  }

  void removeStagedFile(String peerId, int index) {
    final list = _stagedFiles[peerId];
    if (list == null || index < 0 || index >= list.length) return;
    final removed = list.removeAt(index);
    if (list.isEmpty) {
      _stagedFiles.remove(peerId);
    }
    notifyListeners();
    unawaited(_deleteManagedFilesIfUnused([removed.path]));
  }

  void clearStagedFiles(String peerId) {
    final removed = _stagedFiles.remove(peerId);
    if (removed != null) {
      notifyListeners();
      unawaited(_deleteManagedFilesIfUnused(removed.map((f) => f.path)));
    }
  }

  void clearToast() {
    _toastMessage = null;
  }

  void _emitToast(String message) {
    _toastMessage = message;
    notifyListeners();
  }

  Future<void> init({
    List<String> initialSharedPaths = const <String>[],
  }) async {
    if (_initialized || !_autoStartNetwork) return;

    final nativeInfo = await platformBridge.getNativeDeviceInfo();
    _nativeDeviceName = nativeInfo.deviceName;
    _deviceModel = nativeInfo.deviceModel;
    final systemLocale = WidgetsBinding.instance.platformDispatcher.locale;
    _settings = await _storage.loadSettings(locale: systemLocale);
    _syncAppThemeLocale();
    _syncDesktopTrayConfig();
    _tlsIdentity = await _storage.loadOrCreateTlsIdentity(
      commonName: _settings.alias,
    );
    _trustedFingerprints = await _storage.loadTrustedFingerprints();
    _interfaces = await listLocalIpv4Interfaces();
    if (platformBridge.isWindows) {
      if (!_settings.windowsSendToInitialized) {
        try {
          _windowsSendToEnabled =
              await platformBridge.setWindowsSendToEnabled(true);
        } catch (_) {
          _windowsSendToEnabled =
              await platformBridge.isWindowsSendToEnabled();
        }
        _settings = _settings.copyWith(windowsSendToInitialized: true);
        await _storage.saveSettings(_settings);
      } else {
        _windowsSendToEnabled = await platformBridge.isWindowsSendToEnabled();
      }
    }

    final saveDir = await _resolveSaveDirectory();
    _saveDirectoryPath = saveDir.path;

    _cacheStats = await _storage.loadCacheStats();
    await _cleanupStartupCache();
    unawaited(refreshCacheStats());

    final pinned = await _storage.loadPinnedPeers();
    for (final peer in pinned) {
      _peers[peer.id] = peer;
    }
    _sortedPeersCache = null;

    _dropSub = platformBridge.onFilesDropped.listen((paths) {
      unawaited(_handleDroppedFiles(paths));
    });
    _shareSub = platformBridge.onIncomingShare.listen((payload) {
      _pendingShare = payload;
      notifyListeners();
    });

    await _startEngine(saveDir);
    if (platformBridge.isWindows) {
      await refreshWindowsFirewallStatus();
    }
    _initialized = true;
    notifyListeners();

    unawaited(platformBridge.requestNotificationPermission());
    final pendingNotif = await platformBridge.consumePendingNotificationAction();
    if (pendingNotif != null) {
      _handleNotificationAction(pendingNotif);
    }

    if (initialSharedPaths.isNotEmpty) {
      final files = await platformBridge.filesFromPaths(initialSharedPaths);
      if (files.isNotEmpty) {
        _pendingShare = PendingSharePayload(files: files);
        notifyListeners();
      }
    } else if (platformBridge.isAndroid) {
      final coldShare = await platformBridge.consumePendingShare();
      if (coldShare != null && !coldShare.isEmpty) {
        _pendingShare = coldShare;
        notifyListeners();
      }
    }

    if (_serverRunning) {
      await platformBridge.acquireMulticastLock();
      await _discovery.startMulticast(localDeviceInfo);
      unawaited(startScan());
    }
  }

  Future<Directory> _resolveSaveDirectory() async {
    final configured = _settings.saveDirectory;
    if (configured != null && configured.trim().isNotEmpty) {
      final dir = Directory(configured.trim());
      try {
        await dir.create(recursive: true);
        return dir;
      } catch (_) {
        // Fallback to platform default below.
      }
    }
    return platformBridge.getDefaultSaveDirectory();
  }

  Future<void> _startEngine(Directory saveDir) async {
    final previous = _engine;
    if (previous != null) {
      await previous.stop();
    }

    final identity = _tlsIdentity;
    if (identity == null) {
      _serverRunning = false;
      _startupError = l10n.tlsInitFailed;
      return;
    }

    final engine = TransferEngine(
      localInfo: localDeviceInfo,
      saveDirectory: saveDir,
      tlsIdentity: identity,
      onPersistToPublicDownloads:
          platformBridge.isAndroid
              ? platformBridge.persistReceivedFileToPublicDownloads
              : null,
      onPeerConnected: _handlePeerConnected,
      onPeerDisconnected: _handlePeerDisconnected,
      onPeerProfileUpdated: _handlePeerProfileUpdated,
      onIncomingMessage: _handleIncomingMessage,
      onMessageUpdated: _handleMessageUpdated,
      onMessageRecalled: (peerId, messageId) {
        unawaited(_handleRemoteMessageRecalled(peerId, messageId));
      },
      onIncomingOfferCancelled: _handleIncomingOfferCancelled,
    );
    _engine = engine;

    try {
      _boundPort = await engine.start(
        preferredPort: _settings.port,
        allowPortFallback: true,
      );
      _serverRunning = true;
      _startupError = null;
    } catch (e) {
      _serverRunning = false;
      _startupError = e.toString();
    }
  }

  Future<void> _handleDroppedFiles(List<String> paths) async {
    final peer = selectedPeer;
    if (peer == null) {
      _emitToast(l10n.droppedFilesSelectPeer);
      return;
    }
    final files = await platformBridge.filesFromPaths(paths);
    if (files.isEmpty) {
      _emitToast(l10n.droppedFilesUnsupported);
      return;
    }
    stageFiles(peer.id, files);
  }

  bool _verifyOrTrustPeerFingerprint(PeerDevice peer) {
    final fp = peer.certFingerprint.toUpperCase();
    if (fp.isEmpty) return true;
    final trusted = _trustedFingerprints[peer.id];
    if (trusted == null) {
      _trustedFingerprints[peer.id] = fp;
      unawaited(_storage.saveTrustedFingerprints(_trustedFingerprints));
      return true;
    }
    return trusted == fp;
  }

  Future<PeerDevice?> _connectPeer(
    PeerDevice peer, {
    String? expectedFingerprint,
    DiscoverySource? sourceHint,
  }) {
    final engine = _engine;
    if (engine == null) return Future<PeerDevice?>.value(null);
    return engine.connectToPeer(
      peer.ip,
      peer.port,
      expectedFingerprint: expectedFingerprint ??
          (peer.certFingerprint.isNotEmpty
              ? peer.certFingerprint
              : _trustedFingerprints[peer.id]),
      sourceHint: sourceHint ?? peer.discoverySource,
    );
  }

  void _handlePeerDiscovered(PeerDevice discovered) {
    final trustedOk = _verifyOrTrustPeerFingerprint(discovered);
    _upsertPeer(
      discovered.copyWith(certificateMismatch: !trustedOk),
      keepOnlineIfConnected: true,
    );
    if (!trustedOk) return;
    final engine = _engine;
    if (engine != null && !engine.isPeerConnected(discovered.id)) {
      unawaited(_connectPeer(discovered));
    }
  }

  void _handlePeerConnected(PeerDevice peer, {required bool isInbound}) {
    final trustedOk = _verifyOrTrustPeerFingerprint(peer);
    final existing = _peers[peer.id];
    final source = existing != null &&
            existing.discoverySource == DiscoverySource.manual
        ? DiscoverySource.manual
        : (isInbound && !isSameSlash24(peer.ip, localIps)
            ? DiscoverySource.inbound
            : peer.discoverySource);
    _upsertPeer(
      peer.copyWith(
        discoverySource: source,
        isConnected: trustedOk,
        isOnline: true,
        certificateMismatch: !trustedOk,
      ),
      keepOnlineIfConnected: true,
    );
    unawaited(_ensureConversationLoaded(peer.id));
    final stored = _peers[peer.id];
    if (stored != null && _shouldPersistPeer(stored)) {
      unawaited(_persistKnownPeers());
    }
    if (trustedOk) {
      unawaited(_flushWaitingOnlineMessages(peer.id));
    }
  }

  void _handlePeerProfileUpdated(PeerDevice updated) {
    final existing = _peers[updated.id];
    if (existing == null) return;
    final next = existing.copyWith(
      alias: updated.alias,
      deviceModel: updated.deviceModel.isNotEmpty
          ? updated.deviceModel
          : existing.deviceModel,
      lastSeen: DateTime.now(),
    );
    _peers[updated.id] = next;
    _sortedPeersCache = null;
    if (_shouldPersistPeer(next)) {
      unawaited(_persistKnownPeers());
    }
    notifyListeners();
  }

  void _handlePeerDisconnected(String peerId) {
    final existing = _peers[peerId];
    var changed = false;
    if (existing != null) {
      _peers[peerId] = existing.copyWith(
        isConnected: false,
        isOnline: false,
      );
      _sortedPeersCache = null;
      changed = true;
    }
    if (_removePendingRequestsWhere(
      (r) => r.peerId == peerId && r.message.isFileLike,
    )) {
      changed = true;
    }
    final list = _conversations[peerId];
    if (list != null) {
      final beforeMsgs = list.length;
      list.removeWhere(
        (m) =>
            !m.isOutgoing &&
            m.isFileLike &&
            m.status == MessageStatus.pendingAccept,
      );
      if (list.length != beforeMsgs) {
        _updatePeerPreviewFromTail(peerId);
        unawaited(_storage.saveMessages(peerId, list));
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  void _handleIncomingOfferCancelled(String peerId, String messageId) {
    final removedReq =
        _removePendingRequestsWhere((r) => r.message.id == messageId);
    var removedMsg = false;
    final list = _conversations[peerId];
    if (list != null) {
      final idx = list.indexWhere((m) => m.id == messageId);
      if (idx >= 0 && !list[idx].isOutgoing) {
        list.removeAt(idx);
        removedMsg = true;
        _updatePeerPreviewFromTail(peerId);
        unawaited(_storage.saveMessages(peerId, list));
      }
    }
    if (removedReq || removedMsg) {
      notifyListeners();
    }
  }

  @visibleForTesting
  void debugSimulatePeerDisconnected(String peerId) {
    _handlePeerDisconnected(peerId);
  }

  @visibleForTesting
  Future<void> debugSimulatePeerConnected(PeerDevice peer) async {
    _handlePeerConnected(peer, isInbound: false);
    await _flushWaitingOnlineMessages(peer.id);
  }

  @visibleForTesting
  void debugSimulateIncomingOfferCancelled(String peerId, String messageId) {
    _handleIncomingOfferCancelled(peerId, messageId);
  }

  @visibleForTesting
  void debugSimulateProgressUpdate(
    String peerId,
    String messageId, {
    required int transferredBytes,
    required double speedBytesPerSec,
  }) {
    _handleMessageUpdated(
      peerId,
      messageId,
      status: MessageStatus.transferring,
      transferredBytes: transferredBytes,
      speedBytesPerSec: speedBytesPerSec,
    );
  }

  @visibleForTesting
  void debugSimulateTransferStatus(
    String peerId,
    String messageId, {
    required MessageStatus status,
    int? transferredBytes,
    String? errorMessage,
  }) {
    _handleMessageUpdated(
      peerId,
      messageId,
      status: status,
      transferredBytes: transferredBytes,
      errorMessage: errorMessage,
    );
  }

  void _upsertPeer(PeerDevice peer, {bool keepOnlineIfConnected = false}) {
    final existing = _peers[peer.id];
    _sortedPeersCache = null;
    if (existing == null) {
      _peers[peer.id] = peer;
      notifyListeners();
      return;
    }
    final preserveSource =
        existing.discoverySource == DiscoverySource.manual ||
            existing.discoverySource == DiscoverySource.crossSubnet;
    _peers[peer.id] = existing.copyWith(
      alias: peer.alias,
      platform: peer.platform,
      ip: peer.ip,
      port: peer.port,
      certFingerprint: peer.certFingerprint.isNotEmpty
          ? peer.certFingerprint
          : existing.certFingerprint,
      deviceModel: peer.deviceModel.isNotEmpty
          ? peer.deviceModel
          : existing.deviceModel,
      certificateMismatch: peer.certificateMismatch,
      discoverySource: preserveSource &&
              peer.discoverySource == DiscoverySource.inbound
          ? existing.discoverySource
          : peer.discoverySource,
      isOnline: true,
      isConnected: keepOnlineIfConnected
          ? (peer.isConnected || existing.isConnected)
          : peer.isConnected,
      lastSeen: DateTime.now(),
    );
    notifyListeners();
  }

  Future<void> _ensureConversationLoaded(String peerId) async {
    if (_loadedConversations.contains(peerId)) return;
    _loadedConversations.add(peerId);
    final loadedGroups = await _storage.loadMessageGroups(peerId);
    if (loadedGroups.isNotEmpty) {
      final groupList =
          _groupsByPeer.putIfAbsent(peerId, () => <MessageGroup>[]);
      final existingGroupIds = groupList.map((g) => g.id).toSet();
      for (final g in loadedGroups) {
        if (existingGroupIds.add(g.id)) {
          groupList.add(g);
        }
      }
    }
    final loaded = await _storage.loadMessages(peerId);
    final current = _conversations[peerId];
    if (current == null || current.isEmpty) {
      _conversations[peerId] = List<ChatMessage>.from(loaded);
    } else {
      final existingIds = current.map((e) => e.id).toSet();
      final merged = [
        ...loaded.where((m) => !existingIds.contains(m.id)),
        ...current,
      ];
      _conversations[peerId] = merged;
    }
    final allMessages = _conversations[peerId];
    if (allMessages != null) {
      for (final msg in allMessages) {
        _ensureGroupForMessage(msg, persist: false);
      }
    }
    final peer = _peers[peerId];
    if (allMessages != null && allMessages.isNotEmpty && peer != null) {
      if (peer.lastMessageTime == null) {
        final latest = allMessages.last;
        _peers[peerId] = peer.copyWith(
          lastMessagePreview: latest.toPreviewText(),
          lastMessageTime: latest.timestamp,
        );
        _sortedPeersCache = null;
      }
      unawaited(_persistKnownPeers());
    }
    notifyListeners();
  }

  void _updatePeerPreviewFromTail(String peerId) {
    final peer = _peers[peerId];
    final list = _conversations[peerId];
    if (peer == null) return;
    _sortedPeersCache = null;
    if (list == null || list.isEmpty) {
      _peers[peerId] = peer.copyWith(clearPreview: true, unreadCount: 0);
      unawaited(_persistKnownPeers());
      return;
    }
    final latest = list.last;
    _peers[peerId] = peer.copyWith(
      lastMessagePreview:
          latest.isRecalled ? l10n.recalledPreview : latest.toPreviewText(),
      lastMessageTime: latest.timestamp,
    );
    unawaited(_persistKnownPeers());
  }

  bool _moveMessageToEnd(String peerId, String messageId) {
    final list = _conversations[peerId];
    if (list == null) return false;
    final idx = list.indexWhere((m) => m.id == messageId);
    if (idx < 0 || idx == list.length - 1) return false;
    final item = list.removeAt(idx);
    list.add(item);
    _updatePeerPreviewFromTail(peerId);
    unawaited(_storage.saveMessages(peerId, list));
    return true;
  }

  void _reinsertByTimestamp(String peerId, ChatMessage updated) {
    final list = _conversations.putIfAbsent(peerId, () => <ChatMessage>[]);
    list.removeWhere((m) => m.id == updated.id);
    var insertAt = list.length;
    for (var i = 0; i < list.length; i++) {
      if (list[i].timestamp.isAfter(updated.timestamp)) {
        insertAt = i;
        break;
      }
    }
    list.insert(insertAt, updated);
    _updatePeerPreviewFromTail(peerId);
    unawaited(_storage.saveMessages(peerId, list));
  }

  void _appendMessage(ChatMessage message) {
    final list = _conversations.putIfAbsent(
      message.peerId,
      () => <ChatMessage>[],
    );
    final idx = list.indexWhere((m) => m.id == message.id);
    if (idx < 0) {
      list.add(message);
    } else if (!message.isOutgoing &&
        (list[idx].status == MessageStatus.failed ||
            list[idx].status == MessageStatus.cancelled ||
            list[idx].status == MessageStatus.rejected)) {
      list.removeAt(idx);
      list.add(message);
    }
    _ensureGroupForMessage(message);

    final peer = _peers[message.peerId];
    if (peer != null) {
      final isViewing = _selectedPeerId == message.peerId;
      _peers[message.peerId] = peer.copyWith(
        lastMessagePreview: message.toPreviewText(),
        lastMessageTime: message.timestamp,
        unreadCount: (message.isOutgoing || isViewing) ? 0 : peer.unreadCount + 1,
      );
      _sortedPeersCache = null;
      unawaited(_persistKnownPeers());
    }

    unawaited(_storage.saveMessages(message.peerId, list));
    notifyListeners();
  }

  void _enqueueIncomingRequest(ChatMessage message) {
    if (_pendingIncomingRequests.any((r) => r.message.id == message.id)) {
      return;
    }
    final peer = _peers[message.peerId];
    final req = IncomingRequest(
      id: _uuid.v4(),
      peerId: message.peerId,
      peerAlias: peer?.displayName ?? l10n.unknownDevice,
      peerModel: peer?.deviceModel ?? '',
      peerIp: peer?.ip ?? '',
      peerPort: peer?.port ?? _boundPort,
      certFingerprint: peer?.certFingerprint ?? '',
      message: message,
      isPeerWhitelisted: isPeerWhitelisted(message.peerId),
    );
    _pendingIncomingRequests.add(req);
    _notifyIncomingRequest(req);
    notifyListeners();
  }

  @visibleForTesting
  void debugSimulateIncomingMessage(ChatMessage message) {
    _handleIncomingMessage(message);
  }

  void _handleIncomingMessage(ChatMessage message) {
    final peerId = message.peerId;
    final mode = _settings.receiveMode;
    final whitelisted = isPeerWhitelisted(peerId);

    if (message.isFileLike && message.status == MessageStatus.pendingAccept) {
      final shouldAutoAccept = mode == ReceiveMode.autoAccept || whitelisted;
      if (shouldAutoAccept) {
        _appendMessage(message);
        unawaited(acceptFile(message));
      } else {
        _enqueueIncomingRequest(message);
      }
      return;
    }

    if (message.type == MessageType.text) {
      final trusted = mode == ReceiveMode.autoAccept ||
          whitelisted ||
          _sessionApprovedPeerIds.contains(peerId);
      if (trusted) {
        _appendMessage(message);
        _notifyBackgroundChatMessage(message);
      } else {
        _enqueueIncomingRequest(message);
      }
      return;
    }

    _appendMessage(message);
  }

  Future<void> _autoAcceptPendingForPeer(String peerId) async {
    final queued = _pendingIncomingRequests
        .where((r) => r.peerId == peerId)
        .toList();
    if (queued.isNotEmpty) {
      _removePendingRequestsWhere((r) => r.peerId == peerId);
    }
    final acceptedFileIds = <String>{};
    for (final item in queued) {
      if (item.message.type == MessageType.text) {
        _appendMessage(item.message);
      } else if (item.message.isFileLike) {
        acceptedFileIds.add(item.message.id);
        await acceptFile(item.message);
      }
    }
    final list = _conversations[peerId];
    if (list != null) {
      final waitingFiles = list
          .where((m) =>
              !m.isOutgoing &&
              m.isFileLike &&
              m.status == MessageStatus.pendingAccept &&
              !acceptedFileIds.contains(m.id))
          .toList();
      for (final fileMsg in waitingFiles) {
        await acceptFile(fileMsg);
      }
    }
    notifyListeners();
  }

  Future<void> _autoAcceptMatchingPending() async {
    final mode = _settings.receiveMode;
    if (mode == ReceiveMode.autoAccept) {
      final peerIds = <String>{
        ..._pendingIncomingRequests.map((r) => r.peerId),
        ..._conversations.entries
            .where((e) => e.value.any((m) =>
                !m.isOutgoing &&
                m.isFileLike &&
                m.status == MessageStatus.pendingAccept))
            .map((e) => e.key),
      };
      for (final peerId in peerIds) {
        await _autoAcceptPendingForPeer(peerId);
      }
    } else if (mode == ReceiveMode.whitelist) {
      for (final peerId in List<String>.from(_settings.whitelistedPeerIds)) {
        await _autoAcceptPendingForPeer(peerId);
      }
    }
  }

  Future<void> setReceiveMode(ReceiveMode mode) async {
    if (_settings.receiveMode == mode) return;
    await updateSettings(_settings.copyWith(receiveMode: mode));
    await _autoAcceptMatchingPending();
    _log('Receive mode changed: ${mode.name}');
  }

  Future<void> setPeerWhitelisted(
    String peerId,
    bool whitelisted, {
    String? aliasHint,
  }) async {
    final ids = List<String>.from(_settings.whitelistedPeerIds);
    final names = Map<String, String>.from(_settings.whitelistedPeerNames);
    final peerAlias = (aliasHint ?? _peers[peerId]?.displayName ?? '').trim();
    String removedName = peerAlias;
    if (whitelisted) {
      if (!ids.contains(peerId)) ids.add(peerId);
      if (peerAlias.isNotEmpty) names[peerId] = peerAlias;
      _sessionApprovedPeerIds.add(peerId);
    } else {
      ids.remove(peerId);
      removedName = names.remove(peerId) ?? peerAlias;
    }
    await updateSettings(
      _settings.copyWith(
        whitelistedPeerIds: ids,
        whitelistedPeerNames: names,
      ),
    );
    if (whitelisted) {
      await _autoAcceptPendingForPeer(peerId);
    }
    unawaited(_persistKnownPeers());
    _log(
      whitelisted
          ? 'Whitelisted: ${peerAlias.isEmpty ? peerId : peerAlias}'
          : 'Removed from whitelist: ${removedName.isEmpty ? peerId : removedName}',
    );
  }

  Future<void> toggleWhitelistPeer(String peerId) async {
    await setPeerWhitelisted(peerId, !isPeerWhitelisted(peerId));
  }

  Future<void> approveIncomingRequest(
    IncomingRequest request, {
    bool addToWhitelist = false,
  }) async {
    _removePendingRequestsWhere((r) => r.id == request.id);
    _sessionApprovedPeerIds.add(request.peerId);
    if (request.message.type == MessageType.text) {
      _appendMessage(request.message);
    } else if (request.message.isFileLike) {
      await acceptFile(request.message);
    }
    if (addToWhitelist) {
      await setPeerWhitelisted(
        request.peerId,
        true,
        aliasHint: request.peerAlias,
      );
    } else if (request.message.type == MessageType.text) {
      final queuedTexts = _pendingIncomingRequests
          .where((r) =>
              r.peerId == request.peerId && r.message.type == MessageType.text)
          .toList();
      for (final item in queuedTexts) {
        _removePendingRequestsWhere((r) => r.id == item.id);
        _appendMessage(item.message);
      }
    }
    notifyListeners();
  }

  void rejectIncomingRequest(IncomingRequest request) {
    _removePendingRequestsWhere((r) => r.id == request.id);
    if (request.message.isFileLike) {
      rejectFile(request.message);
    }
    notifyListeners();
  }

  void _handleMessageUpdated(
    String peerId,
    String messageId, {
    MessageStatus? status,
    int? transferredBytes,
    double? speedBytesPerSec,
    String? localPath,
    String? contentUri,
    String? displayPath,
    String? errorMessage,
    bool clearError = false,
    bool clearLocalPath = false,
  }) {
    final list = _conversations[peerId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;

    final prev = list[idx];
    final next = prev.copyWith(
      status: status,
      transferredBytes: transferredBytes,
      speedBytesPerSec: speedBytesPerSec,
      localPath: localPath,
      contentUri: contentUri,
      displayPath: displayPath,
      errorMessage: errorMessage,
      clearError: clearError,
      clearLocalPath: clearLocalPath,
    );
    list[idx] = next;
    if (clearLocalPath) {
      invalidateFileExists(prev.localPath);
    } else if (localPath != null && localPath.isNotEmpty) {
      invalidateFileExists(localPath);
    }
    final movedForAccept = prev.isOutgoing &&
        prev.status == MessageStatus.pendingAccept &&
        status == MessageStatus.transferring;
    if (movedForAccept) {
      _moveMessageToEnd(peerId, messageId);
    }

    final isProgressOnly = prev.status == MessageStatus.transferring &&
        (status == null || status == MessageStatus.transferring) &&
        localPath == null &&
        !movedForAccept;
    if (isProgressOnly) {
      _notifyTransferProgress(peerId, next);
      transferTickNotifier.value++;
      return;
    }

    if (next.status == MessageStatus.transferring) {
      _notifyTransferProgress(
        peerId,
        next,
        force: prev.status != MessageStatus.transferring,
      );
    }

    final shouldPersist = status != null && status != MessageStatus.transferring;
    if (shouldPersist && !movedForAccept) {
      unawaited(_storage.saveMessages(peerId, list));
    }
    if (status == MessageStatus.cancelled ||
        status == MessageStatus.rejected ||
        status == MessageStatus.completed ||
        status == MessageStatus.failed) {
      _removePendingRequestsWhere((r) => r.message.id == messageId);
      if (next.isFileLike) {
        _notifyTransferTerminal(peerId, next);
        if (next.isOutgoing &&
            (status == MessageStatus.completed ||
                status == MessageStatus.rejected)) {
          unawaited(_cleanupOutgoingCacheOnTerminal(peerId, next));
        } else {
          unawaited(refreshCacheStats());
        }
      }
    }
    if (status == MessageStatus.failed &&
        errorMessage != null &&
        errorMessage.isNotEmpty) {
      _log('Transfer failed: $errorMessage');
    }
    notifyListeners();
  }

  Future<void> selectPeer(String? peerId) async {
    _selectedPeerId = peerId;
    if (peerId != null) {
      if (_passiveNotifIds.remove('msg_$peerId')) {
        unawaited(platformBridge.cancelNotification('msg_$peerId'));
      }
      final peer = _peers[peerId];
      if (peer != null && peer.unreadCount > 0) {
        _peers[peerId] = peer.copyWith(unreadCount: 0);
        _sortedPeersCache = null;
      }
      await _ensureConversationLoaded(peerId);
    }
    notifyListeners();
  }

  Future<void> refreshInterfaces() async {
    _interfaces = await listLocalIpv4Interfaces();
    _engine?.updateLocalInfo(localDeviceInfo);
    notifyListeners();
  }

  Future<void> onAppResumed() async {
    if (!_initialized || !_autoStartNetwork) return;
    invalidateFileExists();
    unawaited(refreshCacheStats());
    await refreshInterfaces();
    if (!_serverRunning) return;
    if (platformBridge.isWindows) {
      unawaited(refreshWindowsFirewallStatus());
    }
    await platformBridge.acquireMulticastLock();
    await _engine?.verifyConnectionsOnResume();
    _discovery.announce(localDeviceInfo);
    final engine = _engine;
    if (engine != null) {
      for (final peer in _peers.values.toList()) {
        if (peer.certificateMismatch || engine.isPeerConnected(peer.id)) {
          continue;
        }
        if (peer.isPinned || peer.isOnline) {
          unawaited(_connectPeer(peer));
        }
      }
    }
  }

  Future<bool> reconnectPeer(String peerId) async {
    final peer = _peers[peerId];
    final engine = _engine;
    if (peer == null || engine == null || peer.certificateMismatch) {
      return false;
    }
    final connected = await _connectPeer(peer);
    if (connected != null && !connected.certificateMismatch) {
      _upsertPeer(connected, keepOnlineIfConnected: true);
      _log('Connected ${connected.alias} (${connected.ip}:${connected.port})');
      return true;
    }
    final detail = engine.lastError;
    _log('Failed to connect ${peer.alias}: ${detail ?? 'unknown error'}');
    _emitToast(detail ?? l10n.reconnectFailedToast(peer.displayName));
    return false;
  }

  void setPendingShare(
    PendingSharePayload payload, {
    bool showToast = true,
  }) {
    if (payload.isEmpty) return;
    _pendingShare = payload;
    notifyListeners();
  }

  Future<void> handlePastePayload(
    PendingSharePayload payload, {
    PeerDevice? targetPeer,
  }) async {
    if (payload.isEmpty) return;
    if (targetPeer != null) {
      final freshPeer = _peers[targetPeer.id] ?? targetPeer;
      if (freshPeer.certificateMismatch) {
        _emitToast(l10n.certificateChangedSendWarning);
        return;
      }
      if (payload.files.isNotEmpty) {
        stageFiles(freshPeer.id, payload.files);
      }
      if (payload.text != null && payload.text!.trim().isNotEmpty) {
        _injectDraftText(freshPeer.id, payload.text!);
      }
      return;
    }
    setPendingShare(payload);
  }

  void stagePendingShareToPeer(PeerDevice peer) {
    final payload = _pendingShare;
    if (payload == null || payload.isEmpty) return;
    _pendingShare = null;
    if (payload.files.isNotEmpty) {
      stageFiles(peer.id, payload.files);
    }
    if (payload.text != null && payload.text!.trim().isNotEmpty) {
      _injectDraftText(peer.id, payload.text!);
    }
    notifyListeners();
  }

  void clearPendingShare() {
    final removed = _pendingShare;
    if (removed == null) return;
    _pendingShare = null;
    notifyListeners();
    if (removed.files.isNotEmpty) {
      unawaited(
        _deleteManagedFilesIfUnused(removed.files.map((f) => f.path)),
      );
    }
  }

  Future<void> setWindowsSendToEnabled(bool enabled) async {
    try {
      final result = await platformBridge.setWindowsSendToEnabled(enabled);
      _windowsSendToEnabled = result;
      notifyListeners();
    } catch (e) {
      _emitToast(l10n.sendToFailedToast('$e'));
    }
  }

  Future<void> refreshWindowsFirewallStatus() async {
    if (!platformBridge.isWindows) return;
    final status =
        await platformBridge.checkWindowsFirewallStatus(_boundPort);
    if (status == null) return;
    _firewallStatus = status;
    if (status.allowed) {
      _firewallBannerDismissed = false;
    }
    notifyListeners();
  }

  void dismissFirewallBanner() {
    if (_firewallBannerDismissed) return;
    _firewallBannerDismissed = true;
    notifyListeners();
  }

  Future<bool> allowWindowsFirewall() async {
    if (!platformBridge.isWindows || _isConfiguringFirewall) return false;
    _isConfiguringFirewall = true;
    notifyListeners();
    try {
      final res =
          await platformBridge.requestAllowWindowsFirewall(_boundPort);
      if (res.status != null) {
        _firewallStatus = res.status;
      } else {
        await refreshWindowsFirewallStatus();
      }
      if (res.ok || (_firewallStatus?.allowed ?? false)) {
        _firewallBannerDismissed = false;
        _log('Windows Firewall allowed (port $_boundPort)');
        _emitToast(l10n.firewallAllowedToast);
        return true;
      }
      if (res.cancelled) {
        _emitToast(l10n.firewallCancelledToast);
        return false;
      }
      _log('Failed to configure Windows Firewall automatically');
      _emitToast(l10n.firewallFailedToast);
      return false;
    } finally {
      _isConfiguringFirewall = false;
      notifyListeners();
    }
  }

  Future<void> startScan() async {
    await refreshInterfaces();
    if (!_serverRunning) return;
    await _discovery.scanAll(
      localInfo: localDeviceInfo,
      knownPeers: _peers.values.toList(),
      customSubnets: _settings.customSubnets,
      includeAdjacentSubnets: _settings.autoScanAdjacentSubnets,
      interfaces: _interfaces,
    );
  }

  void cancelScan() {
    _discovery.cancelScan();
  }

  @visibleForTesting
  void debugSetScanState(ScanState state) {
    scanStateNotifier.value = state;
  }

  Future<PeerDevice> directConnect(String rawInput) async {
    final peer = await _discovery.probeDirect(rawInput, localDeviceInfo);
    _sessionApprovedPeerIds.add(peer.id);
    final trustedOk = _verifyOrTrustPeerFingerprint(peer);
    _upsertPeer(peer.copyWith(certificateMismatch: !trustedOk));
    if (trustedOk) {
      final connected =
          await _connectPeer(peer, sourceHint: DiscoverySource.manual);
      if (connected != null && !connected.certificateMismatch) {
        _upsertPeer(connected, keepOnlineIfConnected: true);
      }
    }
    await selectPeer(peer.id);
    return _peers[peer.id] ?? peer;
  }

  Future<void> trustChangedCertificate(String peerId) async {
    final peer = _peers[peerId];
    if (peer == null || peer.certFingerprint.isEmpty) return;
    _trustedFingerprints[peerId] = peer.certFingerprint.toUpperCase();
    await _storage.saveTrustedFingerprints(_trustedFingerprints);
    _peers[peerId] = peer.copyWith(certificateMismatch: false);
    _sortedPeersCache = null;
    notifyListeners();
    final connected = await _connectPeer(
      peer,
      expectedFingerprint: peer.certFingerprint,
    );
    if (connected != null && !connected.certificateMismatch) {
      _upsertPeer(connected, keepOnlineIfConnected: true);
      unawaited(_flushWaitingOnlineMessages(peerId));
    }
  }

  bool _isPeerOfflineForSend(PeerDevice peer) {
    return !peer.isOnline && !(_engine?.isPeerConnected(peer.id) ?? false);
  }

  int waitingOnlineCountFor(String peerId) {
    final list = _conversations[peerId];
    if (list == null) return 0;
    var count = 0;
    for (final msg in list) {
      if (msg.isOutgoing && msg.status == MessageStatus.waitingOnline) {
        count++;
      }
    }
    return count;
  }

  bool _hasAnyWaitingOnlineMessages() {
    for (final list in _conversations.values) {
      for (final msg in list) {
        if (msg.isOutgoing && msg.status == MessageStatus.waitingOnline) {
          return true;
        }
      }
    }
    return false;
  }

  void _syncWaitingReconnectTimer() {
    final shouldRun = _autoStartNetwork &&
        _serverRunning &&
        _hasAnyWaitingOnlineMessages();
    if (!shouldRun) {
      _waitingReconnectTimer?.cancel();
      _waitingReconnectTimer = null;
      return;
    }
    if (_waitingReconnectTimer != null) return;
    _waitingReconnectTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (!_hasAnyWaitingOnlineMessages()) {
          _waitingReconnectTimer?.cancel();
          _waitingReconnectTimer = null;
          return;
        }
        final engine = _engine;
        if (engine == null) return;
        for (final entry in _conversations.entries) {
          final hasWaiting = entry.value.any(
            (m) => m.isOutgoing && m.status == MessageStatus.waitingOnline,
          );
          if (!hasWaiting) continue;
          final peer = _peers[entry.key];
          if (peer == null ||
              peer.certificateMismatch ||
              engine.isPeerConnected(peer.id)) {
            continue;
          }
          unawaited(_connectPeer(peer));
        }
      },
    );
  }

  void cancelWaitingMessage(ChatMessage message) {
    if (!message.isOutgoing || message.status != MessageStatus.waitingOnline) {
      return;
    }
    _waitingFilePayloads.remove(message.id);
    _handleMessageUpdated(
      message.peerId,
      message.id,
      status: MessageStatus.cancelled,
      clearError: true,
    );
    _syncWaitingReconnectTimer();
  }

  void cancelAllWaitingForPeer(String peerId) {
    final list = _conversations[peerId];
    if (list == null) return;
    final waiting = list
        .where((m) => m.isOutgoing && m.status == MessageStatus.waitingOnline)
        .toList();
    if (waiting.isEmpty) return;
    for (final msg in waiting) {
      _waitingFilePayloads.remove(msg.id);
      _handleMessageUpdated(
        peerId,
        msg.id,
        status: MessageStatus.cancelled,
        clearError: true,
      );
    }
    _syncWaitingReconnectTimer();
  }

  Future<void> _flushWaitingOnlineMessages(String peerId) {
    final existing = _flushingWaitingPeers[peerId];
    if (existing != null) return existing;
    final future = _runFlushWaitingOnlineMessages(peerId);
    _flushingWaitingPeers[peerId] = future;
    future.whenComplete(() {
      if (identical(_flushingWaitingPeers[peerId], future)) {
        _flushingWaitingPeers.remove(peerId);
      }
      _syncWaitingReconnectTimer();
    });
    return future;
  }

  Future<void> _runFlushWaitingOnlineMessages(String peerId) async {
    final list = _conversations[peerId];
    if (list == null || list.isEmpty) return;
    final waitingIds = list
        .where((m) => m.isOutgoing && m.status == MessageStatus.waitingOnline)
        .map((m) => m.id)
        .toList();
    for (final id in waitingIds) {
      final current = messageById(peerId, id);
      if (current == null ||
          !current.isOutgoing ||
          current.status != MessageStatus.waitingOnline) {
        continue;
      }
      final peer = _peers[peerId];
      if (peer == null ||
          peer.certificateMismatch ||
          _isPeerOfflineForSend(peer)) {
        break;
      }
      final engine = _engine;
      if (current.type == MessageType.text) {
        final sending = current.copyWith(
          status: MessageStatus.sending,
          clearError: true,
        );
        _replaceMessageInPlace(peerId, sending);
        if (engine == null) {
          _handleMessageUpdated(
            peerId,
            sending.id,
            status: MessageStatus.failed,
            errorMessage: l10n.networkNotStarted,
          );
        } else {
          await engine.sendText(peer, sending);
        }
      } else if (current.isFileLike) {
        var picked = _waitingFilePayloads.remove(current.id);
        if (picked == null) {
          final localPath = current.localPath;
          if (localPath != null && localPath.isNotEmpty) {
            final f = File(localPath);
            if (await f.exists()) {
              final size = await f.length();
              final name =
                  current.fileName ?? localPath.split(RegExp(r'[\\/]')).last;
              picked = PickedLocalFile(
                path: localPath,
                name: name,
                size: size,
                mimeType: current.mimeType ?? 'application/octet-stream',
              );
            }
          }
        }
        if (picked == null || !await File(picked.path).exists()) {
          _handleMessageUpdated(
            peerId,
            current.id,
            status: MessageStatus.failed,
            errorMessage: l10n.sourceFileMissing,
          );
          continue;
        }
        final sending = current.copyWith(
          status: MessageStatus.sending,
          transferId: _uuid.v4(),
          downloadToken: _uuid.v4(),
          fileSize: picked.size,
          transferredBytes: 0,
          speedBytesPerSec: 0,
          clearError: true,
        );
        _replaceMessageInPlace(peerId, sending);
        if (engine == null) {
          _handleMessageUpdated(
            peerId,
            sending.id,
            status: MessageStatus.failed,
            errorMessage: l10n.networkNotStarted,
          );
        } else {
          await engine.sendFileMessage(peer, sending, picked);
        }
      }
    }
  }

  void _replaceMessageInPlace(String peerId, ChatMessage updated) {
    final list = _conversations[peerId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == updated.id);
    if (idx < 0) return;
    list[idx] = updated;
    notifyListeners();
  }

  Future<void> regenerateCertificate() async {
    final identity =
        await _storage.regenerateTlsIdentity(commonName: _settings.alias);
    _tlsIdentity = identity;
    _engine?.updateTlsIdentity(identity);
    if (_autoStartNetwork && _saveDirectoryPath.isNotEmpty) {
      await _startEngine(Directory(_saveDirectoryPath));
      if (_serverRunning) {
        await _discovery.startMulticast(localDeviceInfo);
      }
    }
    notifyListeners();
  }

  Future<void> clearTrustedFingerprints() async {
    _trustedFingerprints.clear();
    await _storage.saveTrustedFingerprints(_trustedFingerprints);
    notifyListeners();
  }

  Future<void> sendText(
    PeerDevice peer,
    String rawText, {
    String? groupId,
  }) async {
    final freshPeer = _peers[peer.id] ?? peer;
    if (freshPeer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final text = rawText.trim();
    if (text.isEmpty) return;
    _sessionApprovedPeerIds.add(freshPeer.id);

    final groupMeta = _resolveSendGroup(freshPeer.id, groupId);
    final offline = _isPeerOfflineForSend(freshPeer);
    final message = ChatMessage(
      id: _uuid.v4(),
      peerId: freshPeer.id,
      direction: MessageDirection.outgoing,
      type: MessageType.text,
      timestamp: DateTime.now(),
      status: offline ? MessageStatus.waitingOnline : MessageStatus.sending,
      text: text,
      groupId: groupMeta.groupId,
      groupName: groupMeta.groupName,
    );
    _appendMessage(message);

    if (offline) {
      _syncWaitingReconnectTimer();
      return;
    }

    final engine = _engine;
    if (engine == null) {
      _handleMessageUpdated(
        freshPeer.id,
        message.id,
        status: MessageStatus.failed,
        errorMessage: l10n.networkNotStarted,
      );
      return;
    }
    await engine.sendText(freshPeer, message);
  }

  Future<void> retryText(ChatMessage message) async {
    final peer = _peers[message.peerId];
    if (peer == null) return;
    if (peer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final offline = _isPeerOfflineForSend(peer);
    final updated = message.copyWith(
      timestamp: DateTime.now(),
      status: offline ? MessageStatus.waitingOnline : MessageStatus.sending,
      clearError: true,
    );
    _reinsertByTimestamp(message.peerId, updated);
    notifyListeners();

    if (offline) {
      _syncWaitingReconnectTimer();
      return;
    }

    final engine = _engine;
    if (engine == null) {
      _handleMessageUpdated(
        message.peerId,
        message.id,
        status: MessageStatus.failed,
        errorMessage: l10n.networkNotStarted,
      );
      return;
    }
    await engine.sendText(peer, updated);
  }

  Future<void> retryFile(ChatMessage message) async {
    final peer = _peers[message.peerId];
    if (peer == null) return;
    if (peer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final localPath = message.localPath;
    if (localPath == null || localPath.isEmpty) {
      _emitToast(l10n.sourceFileMissing);
      return;
    }
    final file = File(localPath);
    if (!await file.exists()) {
      _emitToast(l10n.sourceFileMissing);
      return;
    }
    final fileSize = await file.length();
    final fileName = message.fileName ?? localPath.split(RegExp(r'[\\/]')).last;
    final mimeType = message.mimeType ?? 'application/octet-stream';
    final picked = PickedLocalFile(
      path: localPath,
      name: fileName,
      size: fileSize,
      mimeType: mimeType,
    );
    final offline = _isPeerOfflineForSend(peer);
    final updated = message.copyWith(
      timestamp: DateTime.now(),
      status: offline ? MessageStatus.waitingOnline : MessageStatus.sending,
      transferId: _uuid.v4(),
      downloadToken: _uuid.v4(),
      fileSize: fileSize,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );
    _reinsertByTimestamp(message.peerId, updated);
    notifyListeners();

    if (offline) {
      _waitingFilePayloads[updated.id] = picked;
      _syncWaitingReconnectTimer();
      return;
    }

    final engine = _engine;
    if (engine == null) {
      _handleMessageUpdated(
        message.peerId,
        message.id,
        status: MessageStatus.failed,
        errorMessage: l10n.networkNotStarted,
      );
      return;
    }
    await engine.sendFileMessage(peer, updated, picked);
  }

  Future<bool> recallMessage(ChatMessage message) async {
    if (!message.canRecallAt(DateTime.now())) {
      _emitToast(l10n.recallExpired);
      return false;
    }
    final engine = _engine;
    if (engine == null) {
      if (debugAllowOfflineRecall) {
        await _applyMessageRecalled(message.peerId, message.id);
        return true;
      }
      _emitToast(l10n.networkNotStarted);
      return false;
    }
    final peer = _peers[message.peerId];
    if (peer == null) return false;
    final ok = await engine.recallMessage(peer, message);
    if (!ok) {
      _emitToast(l10n.recallFailedOffline);
      return false;
    }
    await _applyMessageRecalled(message.peerId, message.id);
    return true;
  }

  Future<void> _handleRemoteMessageRecalled(
    String peerId,
    String messageId,
  ) async {
    _removePendingRequestsWhere((r) => r.message.id == messageId);
    await _ensureConversationLoaded(peerId);
    final list = _conversations[peerId];
    if (list != null) {
      final idx = list.indexWhere((m) => m.id == messageId);
      if (idx >= 0) {
        final msg = list[idx];
        if (!msg.isOutgoing) {
          final contentUri = msg.contentUri;
          if (platformBridge.isAndroid &&
              contentUri != null &&
              contentUri.isNotEmpty) {
            await platformBridge.deletePublicFile(contentUri);
          }
          final path = msg.localPath;
          if (path != null && path.isNotEmpty) {
            final managedDirs = await platformBridge.getManagedCacheDirectories();
            final inSaveDir = _saveDirectoryPath.isNotEmpty &&
                _isPathWithinDir(path, Directory(_saveDirectoryPath));
            final inManaged =
                managedDirs.any((dir) => _isPathWithinDir(path, dir));
            if (inSaveDir || inManaged) {
              try {
                final f = File(path);
                if (await f.exists()) {
                  await f.delete();
                }
              } catch (_) {
                // Ignore cleanup failure if the file is open elsewhere.
              }
            }
          }
          unawaited(refreshCacheStats());
        }
      }
    }
    await _applyMessageRecalled(peerId, messageId);
  }

  Future<void> _applyMessageRecalled(String peerId, String messageId) async {
    _removePendingRequestsWhere((r) => r.message.id == messageId);
    _clearTransferProgressNotif(messageId);
    _syncTaskbarProgress();
    final list = _conversations[peerId];
    if (list == null) return;
    final idx = list.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;

    final prev = list[idx];
    if (prev.isRecalled) return;
    list[idx] = prev.copyWith(
      status: MessageStatus.recalled,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearText: true,
      clearFilePaths: true,
      clearError: true,
    );

    if (idx == list.length - 1) {
      final peer = _peers[peerId];
      if (peer != null) {
        _peers[peerId] = peer.copyWith(
          lastMessagePreview: l10n.recalledPreview,
        );
        _sortedPeersCache = null;
        unawaited(_persistKnownPeers());
      }
    }
    invalidateFileExists(prev.localPath);
    notifyListeners();
    await _storage.saveMessages(peerId, list);
    if (prev.isOutgoing && prev.localPath != null && prev.localPath!.isNotEmpty) {
      unawaited(_deleteManagedFilesIfUnused([prev.localPath]));
    }
  }

  ChatMessage _createOutgoingFileMessage(
    PeerDevice peer,
    PickedLocalFile file, {
    String? groupId,
    String? groupName,
  }) {
    final isImage =
        file.mimeType.startsWith('image/') || isImageFileName(file.name);
    return ChatMessage(
      id: _uuid.v4(),
      peerId: peer.id,
      direction: MessageDirection.outgoing,
      type: isImage ? MessageType.image : MessageType.file,
      timestamp: DateTime.now(),
      status: MessageStatus.sending,
      transferId: _uuid.v4(),
      fileName: file.name,
      fileSize: file.size,
      mimeType: file.mimeType,
      localPath: file.path,
      downloadToken: _uuid.v4(),
      groupId: groupId,
      groupName: groupName,
    );
  }

  Future<void> pickAndStageFiles(
    PeerDevice peer, {
    bool imagesOnly = false,
  }) async {
    _isPreparingFiles = true;
    notifyListeners();
    try {
      final picked = await platformBridge.pickFiles(imagesOnly: imagesOnly);
      if (picked.isEmpty) return;
      for (final f in picked) {
        invalidateFileExists(f.path);
      }
      stageFiles(peer.id, picked);
    } catch (e) {
      _emitToast(l10n.pickFileFailedToast('$e'));
    } finally {
      _isPreparingFiles = false;
      notifyListeners();
    }
  }

  Future<void> sendComposedMessage(
    PeerDevice peer, {
    String text = '',
    List<PickedLocalFile>? files,
    String? groupId,
  }) async {
    final freshPeer = _peers[peer.id] ?? peer;
    if (freshPeer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final filesToSend = files != null
        ? List<PickedLocalFile>.from(files)
        : List<PickedLocalFile>.from(
            _stagedFiles[peer.id] ?? const <PickedLocalFile>[],
          );
    final trimmed = text.trim();
    if (filesToSend.isEmpty && trimmed.isEmpty) return;

    _stagedFiles.remove(peer.id);
    _draftTexts.remove(peer.id);
    notifyListeners();

    _sessionApprovedPeerIds.add(freshPeer.id);
    if (filesToSend.isNotEmpty) {
      await sendPickedFiles(freshPeer, filesToSend, groupId: groupId);
    }
    if (trimmed.isNotEmpty) {
      await sendText(freshPeer, trimmed, groupId: groupId);
    }
  }

  Future<void> sendPickedFiles(
    PeerDevice peer,
    List<PickedLocalFile> files, {
    String? groupId,
  }) async {
    final freshPeer = _peers[peer.id] ?? peer;
    if (freshPeer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    _sessionApprovedPeerIds.add(freshPeer.id);
    final groupMeta = _resolveSendGroup(freshPeer.id, groupId);
    final offline = _isPeerOfflineForSend(freshPeer);
    final engine = _engine;
    final pendingOnline = <({ChatMessage message, PickedLocalFile file})>[];
    for (final file in files) {
      final base = engine?.createOutgoingFileMessage(
            freshPeer,
            file,
            groupId: groupMeta.groupId,
            groupName: groupMeta.groupName,
          ) ??
          _createOutgoingFileMessage(
            freshPeer,
            file,
            groupId: groupMeta.groupId,
            groupName: groupMeta.groupName,
          );
      final message = offline
          ? base.copyWith(status: MessageStatus.waitingOnline)
          : base;
      if (offline) {
        _waitingFilePayloads[message.id] = file;
      }
      _appendMessage(message);
      if (offline) continue;
      if (engine == null) {
        _handleMessageUpdated(
          freshPeer.id,
          message.id,
          status: MessageStatus.failed,
          errorMessage: l10n.networkNotStarted,
        );
      } else {
        pendingOnline.add((message: message, file: file));
      }
    }
    if (offline) {
      _syncWaitingReconnectTimer();
      return;
    }
    if (pendingOnline.isNotEmpty && engine != null) {
      const maxConcurrent = 3;
      final workerCount = pendingOnline.length < maxConcurrent
          ? pendingOnline.length
          : maxConcurrent;
      var nextIndex = 0;
      Future<void> runWorker() async {
        while (true) {
          final current = nextIndex++;
          if (current >= pendingOnline.length) return;
          final job = pendingOnline[current];
          await engine.sendFileMessage(freshPeer, job.message, job.file);
        }
      }

      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => runWorker()),
      );
    }
  }

  Future<void> acceptFile(ChatMessage message) async {
    final engine = _engine;
    if (engine != null && !engine.isPeerConnected(message.peerId)) {
      _handleIncomingOfferCancelled(message.peerId, message.id);
      return;
    }
    final list = _conversations[message.peerId];
    final idx = list?.indexWhere((m) => m.id == message.id) ?? -1;
    if (idx >= 0 && list![idx].status != MessageStatus.pendingAccept) {
      return;
    }
    _removePendingRequestsWhere((r) => r.message.id == message.id);
    if (idx < 0) {
      _appendMessage(message);
    } else if (_moveMessageToEnd(message.peerId, message.id)) {
      notifyListeners();
    }
    if (engine == null) return;
    await engine.acceptFile(message);
  }

  void rejectFile(ChatMessage message) {
    _engine?.rejectFile(message);
  }

  void cancelTransfer(ChatMessage message) {
    if (message.status == MessageStatus.waitingOnline) {
      cancelWaitingMessage(message);
      return;
    }
    _engine?.cancelTransfer(message);
  }

  bool _shouldPersistPeer(PeerDevice peer) {
    return peer.isPinned ||
        isPeerWhitelisted(peer.id) ||
        (peer.localAlias?.trim().isNotEmpty ?? false) ||
        peer.lastMessageTime != null ||
        (_conversations[peer.id]?.isNotEmpty ?? false) ||
        (_groupsByPeer[peer.id]?.isNotEmpty ?? false);
  }

  /// Sets or clears a local-only display remark for [peerId] without syncing remotely.
  Future<void> setPeerLocalAlias(String peerId, String? rawLocalAlias) async {
    final peer = _peers[peerId];
    if (peer == null) return;
    final trimmed = (rawLocalAlias ?? '').trim();
    final shouldClear = trimmed.isEmpty || trimmed == peer.alias;
    _peers[peerId] = shouldClear
        ? peer.copyWith(clearLocalAlias: true)
        : peer.copyWith(localAlias: trimmed);
    _sortedPeersCache = null;
    notifyListeners();
    await _persistKnownPeers();
  }

  Future<void> togglePinPeer(String peerId) async {
    final peer = _peers[peerId];
    if (peer == null) return;
    _peers[peerId] = peer.copyWith(isPinned: !peer.isPinned);
    _sortedPeersCache = null;
    notifyListeners();
    await _persistKnownPeers();
  }

  Future<void> removeOfflinePeer(String peerId) async {
    final removed = _peers.remove(peerId);
    if (removed == null) return;
    _sortedPeersCache = null;
    if (_selectedPeerId == peerId) {
      _selectedPeerId = null;
    }
    notifyListeners();
    await _persistKnownPeers();
  }

  Future<void> _persistKnownPeers() async {
    final persisted = _peers.values.where(_shouldPersistPeer).toList();
    await _storage.savePinnedPeers(persisted);
  }

  String _pathKey(String path) {
    final normalized = p.normalize(path);
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  bool _isPathWithinDir(String filePath, Directory dir) {
    return p.isWithin(_pathKey(dir.path), _pathKey(filePath));
  }

  bool _hasActiveTransfer() {
    for (final list in _conversations.values) {
      for (final msg in list) {
        if (msg.status == MessageStatus.transferring) return true;
      }
    }
    return false;
  }

  Future<Set<String>> _collectActiveProtectedPaths({
    bool includeStoredWaiting = true,
  }) async {
    final protected = <String>{};
    void addPath(String? raw) {
      if (raw != null && raw.isNotEmpty) {
        protected.add(_pathKey(raw));
      }
    }

    for (final list in _stagedFiles.values) {
      for (final f in list) {
        addPath(f.path);
      }
    }
    final pending = _pendingShare;
    if (pending != null) {
      for (final f in pending.files) {
        addPath(f.path);
      }
    }
    for (final f in _waitingFilePayloads.values) {
      addPath(f.path);
    }
    for (final list in _conversations.values) {
      for (final msg in list) {
        if (msg.status == MessageStatus.sending ||
            msg.status == MessageStatus.waitingOnline ||
            msg.status == MessageStatus.pendingAccept ||
            msg.status == MessageStatus.transferring) {
          addPath(msg.localPath);
        }
      }
    }
    if (includeStoredWaiting) {
      final storedWaiting = await _storage.loadReferencedLocalPaths(
        statuses: const {MessageStatus.waitingOnline},
      );
      for (final path in storedWaiting) {
        addPath(path);
      }
    }
    return protected;
  }

  Future<Set<String>> _collectAllReferencedPaths() async {
    final refs = await _collectActiveProtectedPaths(includeStoredWaiting: true);
    for (final list in _conversations.values) {
      for (final msg in list) {
        final raw = msg.localPath;
        if (raw != null && raw.isNotEmpty) {
          refs.add(_pathKey(raw));
        }
      }
    }
    return refs;
  }

  Future<({int bytes, int count})> _scanManagedCache() async {
    final dirs = await platformBridge.getManagedCacheDirectories();
    final seen = <String>{};
    var totalBytes = 0;
    var fileCount = 0;
    for (final dir in dirs) {
      if (!await dir.exists()) continue;
      try {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is! File) continue;
          final key = _pathKey(entity.path);
          if (!seen.add(key)) continue;
          try {
            final stat = await entity.stat();
            if (stat.type == FileSystemEntityType.file) {
              totalBytes += stat.size;
              fileCount++;
            }
          } catch (_) {
            // Skip files removed concurrently during scan.
          }
        }
      } catch (_) {
        // Skip unreadable cache directories.
      }
    }
    return (bytes: totalBytes, count: fileCount);
  }

  Future<CacheStats> refreshCacheStats() {
    if (!_autoStartNetwork && !platformBridge.hasDirOverride) {
      return Future<CacheStats>.value(_cacheStats);
    }
    final inFlight = _cacheScanInFlight;
    if (inFlight != null) return inFlight;
    final future = () async {
      final scan = await _scanManagedCache();
      final next = _cacheStats.copyWith(
        sizeBytes: scan.bytes,
        fileCount: scan.count,
        updatedAt: DateTime.now(),
      );
      _cacheStats = next;
      await _storage.saveCacheStats(next);
      notifyListeners();
      return next;
    }();
    _cacheScanInFlight = future;
    future.whenComplete(() {
      if (identical(_cacheScanInFlight, future)) {
        _cacheScanInFlight = null;
      }
    });
    return future;
  }

  Future<void> _deleteManagedFilesIfUnused(Iterable<String?> paths) async {
    if (!_autoStartNetwork && !platformBridge.hasDirOverride) return;
    final candidates = paths
        .whereType<String>()
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (candidates.isEmpty) return;

    final managedDirs = await platformBridge.getManagedCacheDirectories();
    final referenced = await _collectAllReferencedPaths();
    var deletedAny = false;
    for (final rawPath in candidates) {
      if (!managedDirs.any((dir) => _isPathWithinDir(rawPath, dir))) continue;
      if (referenced.contains(_pathKey(rawPath))) continue;
      try {
        final f = File(rawPath);
        if (await f.exists()) {
          await f.delete();
          deletedAny = true;
        }
      } catch (_) {
        // Ignore deletion failure for in-use files.
      }
      invalidateFileExists(rawPath);
    }
    if (deletedAny) {
      await refreshCacheStats();
    }
  }

  Future<void> _cleanupStartupCache() async {
    if (!_autoStartNetwork && !platformBridge.hasDirOverride) return;
    final managedDirs = await platformBridge.getManagedCacheDirectories();
    final protected = await _collectActiveProtectedPaths(
      includeStoredWaiting: true,
    );
    for (final dir in managedDirs) {
      if (!await dir.exists()) continue;
      final dirName = p.basename(dir.path).toLowerCase();
      if (dirName == 'install') {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } else if (dirName == 'received') {
        await for (final entity in dir.list(recursive: false, followLinks: false)) {
          if (entity is File && entity.path.toLowerCase().endsWith('.part')) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      } else if (dirName == 'outgoing') {
        await for (final entity in dir.list(recursive: true, followLinks: false)) {
          if (entity is File && !protected.contains(_pathKey(entity.path))) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    }
  }

  Future<void> _cleanupOutgoingCacheOnTerminal(
    String peerId,
    ChatMessage msg,
  ) async {
    if (!msg.isOutgoing || !msg.isFileLike) return;
    if (msg.status != MessageStatus.completed &&
        msg.status != MessageStatus.rejected) {
      return;
    }
    final path = msg.localPath;
    if (path == null || path.isEmpty) {
      await refreshCacheStats();
      return;
    }
    final outgoingDir = await platformBridge.getOutgoingCacheDirectory();
    if (outgoingDir == null || !_isPathWithinDir(path, outgoingDir)) {
      await refreshCacheStats();
      return;
    }
    final targetKey = _pathKey(path);
    final protected = await _collectActiveProtectedPaths(
      includeStoredWaiting: true,
    );
    if (protected.contains(targetKey)) {
      await refreshCacheStats();
      return;
    }
    for (final list in _conversations.values) {
      for (final other in list) {
        if (other.id == msg.id) continue;
        final otherPath = other.localPath;
        if (otherPath != null && _pathKey(otherPath) == targetKey) {
          await refreshCacheStats();
          return;
        }
      }
    }

    String? thumbPath;
    if (msg.status == MessageStatus.completed && msg.type == MessageType.image) {
      thumbPath = await platformBridge.createImageThumbnail(path);
    }
    try {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {
      // Keep running even if file is transiently locked.
    }
    invalidateFileExists(path);
    if (thumbPath != null && thumbPath.isNotEmpty) {
      invalidateFileExists(thumbPath);
    }

    final list = _conversations[peerId];
    if (list != null) {
      final idx = list.indexWhere((m) => m.id == msg.id);
      if (idx >= 0) {
        final current = list[idx];
        if (current.localPath == path) {
          list[idx] = thumbPath != null && thumbPath.isNotEmpty
              ? current.copyWith(localPath: thumbPath)
              : current.copyWith(clearLocalPath: true);
          await _storage.saveMessages(peerId, list);
          notifyListeners();
        }
      }
    }
    await refreshCacheStats();
  }

  Future<int> clearCache() async {
    if (_isClearingCache) return 0;
    if (!_autoStartNetwork && !platformBridge.hasDirOverride) return 0;

    _isClearingCache = true;
    notifyListeners();
    var freedBytes = 0;
    try {
      final dirs = await platformBridge.getManagedCacheDirectories();
      final protected = await _collectActiveProtectedPaths(
        includeStoredWaiting: true,
      );
      final hasActive = _hasActiveTransfer();
      final seen = <String>{};

      for (final root in dirs) {
        if (!await root.exists()) continue;
        final subDirs = <Directory>[];
        try {
          await for (final entity
              in root.list(recursive: true, followLinks: false)) {
            if (entity is Directory) {
              subDirs.add(entity);
              continue;
            }
            if (entity is! File) continue;
            final key = _pathKey(entity.path);
            if (!seen.add(key)) continue;
            if (protected.contains(key)) continue;
            if (hasActive && entity.path.toLowerCase().endsWith('.part')) {
              continue;
            }
            try {
              final stat = await entity.stat();
              if (stat.type != FileSystemEntityType.file) continue;
              await entity.delete();
              freedBytes += stat.size;
            } catch (_) {
              // Skip files that cannot be removed right now.
            }
          }
        } catch (_) {
          // Skip unreadable cache directories.
        }
        subDirs.sort((a, b) => b.path.length.compareTo(a.path.length));
        for (final sub in subDirs) {
          try {
            if (await sub.list(followLinks: false).isEmpty) {
              await sub.delete();
            }
          } catch (_) {}
        }
      }

      invalidateFileExists();
      final remaining = await _scanManagedCache();
      final now = DateTime.now();
      _cacheStats = CacheStats(
        sizeBytes: remaining.bytes,
        fileCount: remaining.count,
        updatedAt: now,
        lastClearedAt: now,
        lastClearedBytes: freedBytes,
      );
      await _storage.saveCacheStats(_cacheStats);
      _emitToast(
        freedBytes > 0
            ? l10n.cacheClearedToast(formatBytes(freedBytes))
            : l10n.cacheAlreadyEmpty,
      );
      return freedBytes;
    } finally {
      _isClearingCache = false;
      notifyListeners();
    }
  }

  Future<void> clearChatHistory(String peerId) async {
    final existingMessages = List<ChatMessage>.from(
      _conversations[peerId] ?? const <ChatMessage>[],
    );
    final removedPaths =
        existingMessages.map((m) => m.localPath).toList(growable: false);
    for (final msg in existingMessages) {
      if (msg.status == MessageStatus.waitingOnline) {
        _waitingFilePayloads.remove(msg.id);
      } else if (msg.status.isActiveTransfer) {
        _engine?.cancelTransfer(msg);
        _clearTransferProgressNotif(msg.id);
      }
    }
    _conversations[peerId] = [];
    _groupsByPeer.remove(peerId);
    _activeGroupIdByPeer.remove(peerId);
    _chatViewModeByPeer.remove(peerId);
    final peer = _peers[peerId];
    if (peer != null) {
      _peers[peerId] = peer.copyWith(clearPreview: true, unreadCount: 0);
      _sortedPeersCache = null;
      await _persistKnownPeers();
    }
    _syncWaitingReconnectTimer();
    _syncTaskbarProgress();
    await _storage.deleteMessages(peerId);
    await _storage.deleteMessageGroups(peerId);
    if (removedPaths.isNotEmpty) {
      unawaited(_deleteManagedFilesIfUnused(removedPaths));
    }
    notifyListeners();
  }

  Future<void> addCustomSubnet(String raw) async {
    final normalized = normalizeSubnetRule(raw);
    if (normalized == null || normalized.isEmpty) return;
    if (_settings.customSubnets.contains(normalized)) return;
    final next = [..._settings.customSubnets, normalized];
    await updateSettings(_settings.copyWith(customSubnets: next));
  }

  Future<void> removeCustomSubnet(String rule) async {
    final next = _settings.customSubnets.where((e) => e != rule).toList();
    await updateSettings(_settings.copyWith(customSubnets: next));
  }

  Future<void> togglePresetSubnet(String cidr) async {
    if (_settings.customSubnets.contains(cidr)) {
      await removeCustomSubnet(cidr);
    } else {
      await addCustomSubnet(cidr);
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    final portChanged = next.port != _settings.port;
    final saveDirChanged = next.saveDirectory != _settings.saveDirectory;
    final aliasChanged = next.alias != _settings.alias;
    final trayChanged =
        next.minimizeToTrayOnClose != _settings.minimizeToTrayOnClose ||
            next.localeCode != _settings.localeCode;
    _settings = next;
    _syncAppThemeLocale();
    if (trayChanged) {
      _syncDesktopTrayConfig();
    }
    notifyListeners();
    await _storage.saveSettings(next);

    if (saveDirChanged) {
      final dir = await _resolveSaveDirectory();
      _saveDirectoryPath = dir.path;
      _engine?.updateSaveDirectory(dir);
    }

    if (_autoStartNetwork && portChanged) {
      final dir = Directory(_saveDirectoryPath);
      await _startEngine(dir);
      if (platformBridge.isWindows) {
        unawaited(refreshWindowsFirewallStatus());
      }
      if (_serverRunning) {
        await _discovery.startMulticast(localDeviceInfo);
      }
      notifyListeners();
    } else {
      _engine?.updateLocalInfo(localDeviceInfo);
      if (aliasChanged) {
        _engine?.broadcastLocalProfileUpdate();
      }
      _discovery.announce(localDeviceInfo);
      if (saveDirChanged) {
        notifyListeners();
      }
    }
  }

  Future<void> chooseSaveDirectory() async {
    try {
      final picked = await platformBridge.pickSaveDirectory();
      if (picked == null || picked.isEmpty) return;
      await updateSettings(_settings.copyWith(saveDirectory: picked));
    } catch (e) {
      _emitToast(l10n.pickDirFailedToast('$e'));
    }
  }

  @override
  void dispose() {
    _dropSub?.cancel();
    _shareSub?.cancel();
    _notificationActionSub?.cancel();
    _windowVisSub?.cancel();
    _taskbarErrorResetTimer?.cancel();
    _waitingReconnectTimer?.cancel();
    _waitingFilePayloads.clear();
    for (final reqId in _activeRequestNotifIds) {
      unawaited(platformBridge.cancelNotification('req_$reqId'));
    }
    for (final msgId in _activeTransferNotifIds) {
      unawaited(platformBridge.cancelNotification('xfer_$msgId'));
    }
    for (final notifId in _passiveNotifIds) {
      unawaited(platformBridge.cancelNotification(notifId));
    }
    unawaited(
      platformBridge.updateTaskbarProgress(state: TaskbarProgressState.none),
    );
    scanStateNotifier.dispose();
    transferTickNotifier.dispose();
    appThemeLocaleNotifier.dispose();
    unawaited(_discovery.dispose());
    unawaited(_engine?.stop());
    unawaited(platformBridge.releaseMulticastLock());
    platformBridge.dispose();
    super.dispose();
  }
}

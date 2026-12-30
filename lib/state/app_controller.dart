import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../core/format_utils.dart';
import '../core/platform_bridge.dart';
import '../core/subnet_utils.dart';
import '../core/tls_certificate.dart';
import '../l10n/app_localizations.dart';
import '../models/app_settings.dart';
import '../models/chat_message.dart';
import '../models/device.dart';
import '../services/discovery_service.dart';
import '../services/storage_service.dart';
import '../services/transfer_engine.dart';
import '../services/update_service.dart';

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
        _scanState = state;
        notifyListeners();
      },
    );
  }

  /// Creates a pre-populated controller without binding sockets for widget tests.
  AppController.forTesting({
    required AppSettings settings,
    required this._interfaces,
    required List<PeerDevice> peers,
    Map<String, List<ChatMessage>>? conversations,
    PlatformBridge? platformBridge,
    UpdateService? updateService,
    this._pendingShare,
    List<IncomingRequest>? pendingIncomingRequests,
    this._firewallStatus,
    this._windowsSendToEnabled = true,
    this._deviceModel = 'Windows PC',
    this._nativeDeviceName = 'HEIYEHK',
    this.debugAllowOfflineRecall = false,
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
    for (final peer in peers) {
      _peers[peer.id] = peer;
    }
    if (conversations != null) {
      conversations.forEach((key, value) {
        _conversations[key] = List<ChatMessage>.from(value);
      });
    }
    if (pendingIncomingRequests != null) {
      _pendingIncomingRequests.addAll(pendingIncomingRequests);
    }
    if (peers.isNotEmpty) {
      _selectedPeerId = peers.first.id;
    }
  }

  static const String appVersion = '0.0.3';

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
  TlsIdentity? _tlsIdentity;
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
  final Map<String, PeerDevice> _peers = {};
  final Map<String, List<ChatMessage>> _conversations = {};
  final Map<String, List<PickedLocalFile>> _stagedFiles = {};
  final Map<String, String> _draftTexts = {};
  final Map<String, int> _draftRevisions = {};
  final Set<String> _loadedConversations = {};
  final Set<String> _sessionApprovedPeerIds = {};
  final List<IncomingRequest> _pendingIncomingRequests = [];
  final List<String> _diagnosticLogs = [];
  String? _selectedPeerId;
  ScanState _scanState = const ScanState();

  bool get initialized => _initialized;
  bool get serverRunning => _serverRunning;
  String? get startupError => _startupError;
  AppSettings get settings => _settings;
  int get boundPort => _boundPort;
  List<LocalInterfaceInfo> get interfaces => _interfaces;
  List<String> get localIps => _interfaces.map((e) => e.ip).toList();
  String get saveDirectoryPath => _saveDirectoryPath;
  ScanState get scanState => _scanState;
  String? get selectedPeerId => _selectedPeerId;
  String? get toastMessage => _toastMessage;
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

  bool isPeerWhitelisted(String peerId) =>
      _settings.whitelistedPeerIds.contains(peerId);

  bool isPeerWhitelistAutoAcceptActive(String peerId) =>
      isPeerWhitelisted(peerId) && _settings.receiveMode != ReceiveMode.ask;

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
    final list = _peers.values.toList();
    list.sort((a, b) {
      if (a.isOnline != b.isOnline) return a.isOnline ? -1 : 1;
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      final aTime = a.lastMessageTime ?? a.lastSeen;
      final bTime = b.lastMessageTime ?? b.lastSeen;
      return bTime.compareTo(aTime);
    });
    return list;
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
    }
  }

  void removeStagedFile(String peerId, int index) {
    final list = _stagedFiles[peerId];
    if (list == null || index < 0 || index >= list.length) return;
    list.removeAt(index);
    if (list.isEmpty) {
      _stagedFiles.remove(peerId);
    }
    notifyListeners();
  }

  void clearStagedFiles(String peerId) {
    if (_stagedFiles.remove(peerId) != null) {
      notifyListeners();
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

    final pinned = await _storage.loadPinnedPeers();
    for (final peer in pinned) {
      _peers[peer.id] = peer;
    }

    _dropSub = platformBridge.onFilesDropped.listen((paths) {
      unawaited(_handleDroppedFiles(paths));
    });
    _shareSub = platformBridge.onIncomingShare.listen((payload) {
      _pendingShare = payload;
      _emitToast(l10n.pendingShareReceived);
      notifyListeners();
    });

    await _startEngine(saveDir);
    if (platformBridge.isWindows) {
      await refreshWindowsFirewallStatus();
    }
    _initialized = true;
    notifyListeners();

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

  void _handlePeerDiscovered(PeerDevice discovered) {
    final trustedOk = _verifyOrTrustPeerFingerprint(discovered);
    _upsertPeer(
      discovered.copyWith(certificateMismatch: !trustedOk),
      keepOnlineIfConnected: true,
    );
    if (!trustedOk) return;
    final engine = _engine;
    if (engine != null && !engine.isPeerConnected(discovered.id)) {
      unawaited(
        engine.connectToPeer(
          discovered.ip,
          discovered.port,
          expectedFingerprint: discovered.certFingerprint.isNotEmpty
              ? discovered.certFingerprint
              : _trustedFingerprints[discovered.id],
          sourceHint: discovered.discoverySource,
        ),
      );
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
      changed = true;
    }
    final beforeReqs = _pendingIncomingRequests.length;
    _pendingIncomingRequests.removeWhere(
      (r) => r.peerId == peerId && r.message.isFileLike,
    );
    if (_pendingIncomingRequests.length != beforeReqs) {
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
        _pendingIncomingRequests.any((r) => r.message.id == messageId);
    if (removedReq) {
      _pendingIncomingRequests.removeWhere((r) => r.message.id == messageId);
    }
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
  void debugSimulateIncomingOfferCancelled(String peerId, String messageId) {
    _handleIncomingOfferCancelled(peerId, messageId);
  }

  void _upsertPeer(PeerDevice peer, {bool keepOnlineIfConnected = false}) {
    final existing = _peers[peer.id];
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
    final peer = _peers[peerId];
    if (allMessages != null && allMessages.isNotEmpty && peer != null) {
      if (peer.lastMessageTime == null) {
        final latest = allMessages.last;
        _peers[peerId] = peer.copyWith(
          lastMessagePreview: latest.toPreviewText(),
          lastMessageTime: latest.timestamp,
        );
      }
      unawaited(_persistKnownPeers());
    }
    notifyListeners();
  }

  void _updatePeerPreviewFromTail(String peerId) {
    final peer = _peers[peerId];
    final list = _conversations[peerId];
    if (peer == null) return;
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

    final peer = _peers[message.peerId];
    if (peer != null) {
      final isViewing = _selectedPeerId == message.peerId;
      _peers[message.peerId] = peer.copyWith(
        lastMessagePreview: message.toPreviewText(),
        lastMessageTime: message.timestamp,
        unreadCount: (message.isOutgoing || isViewing) ? 0 : peer.unreadCount + 1,
      );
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
    _pendingIncomingRequests.add(
      IncomingRequest(
        id: _uuid.v4(),
        peerId: message.peerId,
        peerAlias: peer?.displayName ?? l10n.unknownDevice,
        peerModel: peer?.deviceModel ?? '',
        peerIp: peer?.ip ?? '',
        peerPort: peer?.port ?? _boundPort,
        certFingerprint: peer?.certFingerprint ?? '',
        message: message,
        isPeerWhitelisted: isPeerWhitelistAutoAcceptActive(message.peerId),
      ),
    );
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
      final shouldAutoAccept = mode == ReceiveMode.autoAccept ||
          (mode == ReceiveMode.whitelist && whitelisted);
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
          (mode == ReceiveMode.whitelist && whitelisted) ||
          _sessionApprovedPeerIds.contains(peerId);
      if (trusted) {
        _appendMessage(message);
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
      _pendingIncomingRequests.removeWhere((r) => r.peerId == peerId);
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
    var nextMode = _settings.receiveMode;
    if (whitelisted) {
      if (!ids.contains(peerId)) ids.add(peerId);
      if (peerAlias.isNotEmpty) names[peerId] = peerAlias;
      _sessionApprovedPeerIds.add(peerId);
      if (nextMode == ReceiveMode.ask) {
        nextMode = ReceiveMode.whitelist;
      }
    } else {
      ids.remove(peerId);
      removedName = names.remove(peerId) ?? peerAlias;
    }
    await updateSettings(
      _settings.copyWith(
        receiveMode: nextMode,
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
    await setPeerWhitelisted(
      peerId,
      !isPeerWhitelistAutoAcceptActive(peerId),
    );
  }

  Future<void> approveIncomingRequest(
    IncomingRequest request, {
    bool addToWhitelist = false,
  }) async {
    _pendingIncomingRequests.removeWhere((r) => r.id == request.id);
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
        _pendingIncomingRequests.removeWhere((r) => r.id == item.id);
        _appendMessage(item.message);
      }
    }
    notifyListeners();
  }

  void rejectIncomingRequest(IncomingRequest request) {
    _pendingIncomingRequests.removeWhere((r) => r.id == request.id);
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
    );
    list[idx] = next;
    final movedForAccept = prev.isOutgoing &&
        prev.status == MessageStatus.pendingAccept &&
        status == MessageStatus.transferring;
    if (movedForAccept) {
      _moveMessageToEnd(peerId, messageId);
    }

    final shouldPersist = status != null && status != MessageStatus.transferring;
    if (shouldPersist && !movedForAccept) {
      unawaited(_storage.saveMessages(peerId, list));
    }
    if (status == MessageStatus.cancelled ||
        status == MessageStatus.rejected ||
        status == MessageStatus.completed ||
        status == MessageStatus.failed) {
      _pendingIncomingRequests.removeWhere((r) => r.message.id == messageId);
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
      final peer = _peers[peerId];
      if (peer != null && peer.unreadCount > 0) {
        _peers[peerId] = peer.copyWith(unreadCount: 0);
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
          unawaited(
            engine.connectToPeer(
              peer.ip,
              peer.port,
              expectedFingerprint: peer.certFingerprint.isNotEmpty
                  ? peer.certFingerprint
                  : _trustedFingerprints[peer.id],
              sourceHint: peer.discoverySource,
            ),
          );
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
    final connected = await engine.connectToPeer(
      peer.ip,
      peer.port,
      expectedFingerprint: peer.certFingerprint.isNotEmpty
          ? peer.certFingerprint
          : _trustedFingerprints[peer.id],
      sourceHint: peer.discoverySource,
    );
    if (connected != null && !connected.certificateMismatch) {
      _upsertPeer(connected, keepOnlineIfConnected: true);
      final name = _peers[peerId]?.displayName ?? connected.alias;
      _log('Connected ${connected.alias} (${connected.ip}:${connected.port})');
      _emitToast(l10n.reconnectedToast(name));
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
    if (showToast) {
      _emitToast(l10n.pastedSelectPeer);
    } else {
      notifyListeners();
    }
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
    if (_pendingShare == null) return;
    _pendingShare = null;
    notifyListeners();
  }

  Future<void> sendPendingShareToPeer(PeerDevice peer) async {
    final payload = _pendingShare;
    if (payload == null || payload.isEmpty) return;
    _pendingShare = null;
    notifyListeners();
    final freshPeer = _peers[peer.id] ?? peer;
    if (payload.text != null && payload.text!.trim().isNotEmpty) {
      await sendText(freshPeer, payload.text!);
    }
    if (payload.files.isNotEmpty) {
      await sendPickedFiles(freshPeer, payload.files);
    }
  }

  Future<void> setWindowsSendToEnabled(bool enabled) async {
    try {
      final result = await platformBridge.setWindowsSendToEnabled(enabled);
      _windowsSendToEnabled = result;
      notifyListeners();
      _emitToast(
        result ? l10n.sendToEnabledToast : l10n.sendToDisabledToast,
      );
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
    _scanState = state;
    notifyListeners();
  }

  Future<PeerDevice> directConnect(String rawInput) async {
    final peer = await _discovery.probeDirect(rawInput, localDeviceInfo);
    _sessionApprovedPeerIds.add(peer.id);
    final trustedOk = _verifyOrTrustPeerFingerprint(peer);
    _upsertPeer(peer.copyWith(certificateMismatch: !trustedOk));
    if (trustedOk) {
      final engine = _engine;
      if (engine != null) {
        final connected = await engine.connectToPeer(
          peer.ip,
          peer.port,
          expectedFingerprint: peer.certFingerprint.isNotEmpty
              ? peer.certFingerprint
              : _trustedFingerprints[peer.id],
          sourceHint: DiscoverySource.manual,
        );
        if (connected != null && !connected.certificateMismatch) {
          _upsertPeer(connected, keepOnlineIfConnected: true);
        }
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
    notifyListeners();
    final engine = _engine;
    if (engine != null) {
      final connected = await engine.connectToPeer(
        peer.ip,
        peer.port,
        expectedFingerprint: peer.certFingerprint,
        sourceHint: peer.discoverySource,
      );
      if (connected != null && !connected.certificateMismatch) {
        _upsertPeer(connected, keepOnlineIfConnected: true);
      }
    }
    _emitToast(l10n.certificateTrustedToast);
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
    _emitToast(l10n.certRegeneratedToast);
  }

  Future<void> clearTrustedFingerprints() async {
    _trustedFingerprints.clear();
    await _storage.saveTrustedFingerprints(_trustedFingerprints);
    notifyListeners();
    _emitToast(l10n.trustedClearedToast);
  }

  Future<void> sendText(PeerDevice peer, String rawText) async {
    if (peer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final text = rawText.trim();
    if (text.isEmpty) return;
    _sessionApprovedPeerIds.add(peer.id);

    final message = ChatMessage(
      id: _uuid.v4(),
      peerId: peer.id,
      direction: MessageDirection.outgoing,
      type: MessageType.text,
      timestamp: DateTime.now(),
      status: MessageStatus.sending,
      text: text,
    );
    _appendMessage(message);

    final engine = _engine;
    if (engine == null) {
      _handleMessageUpdated(
        peer.id,
        message.id,
        status: MessageStatus.failed,
        errorMessage: l10n.networkNotStarted,
      );
      return;
    }
    await engine.sendText(peer, message);
  }

  Future<void> retryText(ChatMessage message) async {
    final peer = _peers[message.peerId];
    if (peer == null) return;
    if (peer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    final updated = message.copyWith(
      timestamp: DateTime.now(),
      status: MessageStatus.sending,
      clearError: true,
    );
    _reinsertByTimestamp(message.peerId, updated);
    notifyListeners();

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
    final updated = message.copyWith(
      timestamp: DateTime.now(),
      status: MessageStatus.sending,
      transferId: _uuid.v4(),
      downloadToken: _uuid.v4(),
      fileSize: fileSize,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );
    _reinsertByTimestamp(message.peerId, updated);
    notifyListeners();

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
    _pendingIncomingRequests.removeWhere((r) => r.message.id == messageId);
    await _ensureConversationLoaded(peerId);
    final list = _conversations[peerId];
    if (list != null) {
      final idx = list.indexWhere((m) => m.id == messageId);
      if (idx >= 0) {
        final msg = list[idx];
        final path = msg.localPath;
        if (!msg.isOutgoing &&
            path != null &&
            path.isNotEmpty &&
            _saveDirectoryPath.isNotEmpty &&
            path.toLowerCase().startsWith(_saveDirectoryPath.toLowerCase())) {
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
    }
    await _applyMessageRecalled(peerId, messageId);
  }

  Future<void> _applyMessageRecalled(String peerId, String messageId) async {
    _pendingIncomingRequests.removeWhere((r) => r.message.id == messageId);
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
        unawaited(_persistKnownPeers());
      }
    }
    notifyListeners();
    unawaited(_storage.saveMessages(peerId, list));
  }

  ChatMessage _createOutgoingFileMessage(
    PeerDevice peer,
    PickedLocalFile file,
  ) {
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
      stageFiles(peer.id, picked);
    } catch (e) {
      _emitToast(l10n.pickFileFailedToast('$e'));
    } finally {
      _isPreparingFiles = false;
      notifyListeners();
    }
  }

  Future<void> pickAndSendFiles(
    PeerDevice peer, {
    bool imagesOnly = false,
  }) async {
    await pickAndStageFiles(peer, imagesOnly: imagesOnly);
  }

  Future<void> sendComposedMessage(
    PeerDevice peer, {
    String text = '',
    List<PickedLocalFile>? files,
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
      await sendPickedFiles(freshPeer, filesToSend);
    }
    if (trimmed.isNotEmpty) {
      await sendText(freshPeer, trimmed);
    }
  }

  Future<void> sendPickedFiles(
    PeerDevice peer,
    List<PickedLocalFile> files,
  ) async {
    if (peer.certificateMismatch) {
      _emitToast(l10n.certificateChangedSendWarning);
      return;
    }
    _sessionApprovedPeerIds.add(peer.id);
    final engine = _engine;
    for (final file in files) {
      final message = engine?.createOutgoingFileMessage(peer, file) ??
          _createOutgoingFileMessage(peer, file);
      _appendMessage(message);
      if (engine == null) {
        _handleMessageUpdated(
          peer.id,
          message.id,
          status: MessageStatus.failed,
          errorMessage: l10n.networkNotStarted,
        );
      } else {
        await engine.sendFileMessage(peer, message, file);
      }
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
    _pendingIncomingRequests.removeWhere((r) => r.message.id == message.id);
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
    _engine?.cancelTransfer(message);
  }

  bool _shouldPersistPeer(PeerDevice peer) {
    return peer.isPinned ||
        isPeerWhitelisted(peer.id) ||
        (peer.localAlias?.trim().isNotEmpty ?? false) ||
        peer.lastMessageTime != null ||
        (_conversations[peer.id]?.isNotEmpty ?? false);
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
    notifyListeners();
    await _persistKnownPeers();
    _emitToast(
      shouldClear ? l10n.localAliasCleared : l10n.localAliasUpdated,
    );
  }

  Future<void> togglePinPeer(String peerId) async {
    final peer = _peers[peerId];
    if (peer == null) return;
    _peers[peerId] = peer.copyWith(isPinned: !peer.isPinned);
    notifyListeners();
    await _persistKnownPeers();
  }

  Future<void> removeOfflinePeer(String peerId) async {
    final removed = _peers.remove(peerId);
    if (removed == null) return;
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

  Future<void> clearChatHistory(String peerId) async {
    _conversations[peerId] = [];
    final peer = _peers[peerId];
    if (peer != null) {
      _peers[peerId] = peer.copyWith(clearPreview: true, unreadCount: 0);
      await _persistKnownPeers();
    }
    await _storage.deleteMessages(peerId);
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
    _settings = next;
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
    } else {
      _engine?.updateLocalInfo(localDeviceInfo);
      if (aliasChanged) {
        _engine?.broadcastLocalProfileUpdate();
      }
      _discovery.announce(localDeviceInfo);
    }
    notifyListeners();
  }

  Future<void> chooseSaveDirectory() async {
    try {
      final picked = await platformBridge.pickSaveDirectory();
      if (picked == null || picked.isEmpty) return;
      await updateSettings(_settings.copyWith(saveDirectory: picked));
      _emitToast(l10n.saveDirUpdatedToast);
    } catch (e) {
      _emitToast(l10n.pickDirFailedToast('$e'));
    }
  }

  @override
  void dispose() {
    _dropSub?.cancel();
    _shareSub?.cancel();
    unawaited(_discovery.dispose());
    unawaited(_engine?.stop());
    unawaited(platformBridge.releaseMulticastLock());
    platformBridge.dispose();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/format_utils.dart';
import '../core/platform_bridge.dart';
import '../core/subnet_utils.dart';
import '../core/tls_certificate.dart';
import '../models/chat_message.dart';
import '../models/device.dart';

typedef PersistPublicDownloadFn = Future<SavedPublicFile?> Function(
  String sourcePath,
  String fileName,
  String mimeType,
);

class _PeerConnection {
  _PeerConnection({
    required this.peerId,
    required this.socket,
    required this.isOutbound,
    required this.remoteIp,
    required this.remotePort,
    required this.peerInfo,
    required this.peerCertFingerprint,
  });

  final String peerId;
  final WebSocket socket;
  final bool isOutbound;
  String remoteIp;
  int remotePort;
  LocalDeviceInfo peerInfo;
  String peerCertFingerprint;
  Timer? heartbeatTimer;
  bool superseded = false;

  void sendJson(Map<String, dynamic> payload) {
    if (socket.readyState == WebSocket.open) {
      socket.add(jsonEncode(payload));
    }
  }

  Future<void> close({String? reason}) async {
    heartbeatTimer?.cancel();
    heartbeatTimer = null;
    try {
      await socket.close(WebSocketStatus.normalClosure, reason);
    } catch (_) {
      // Socket may already be closed.
    }
  }
}

class _OutgoingOffer {
  _OutgoingOffer({
    required this.transferId,
    required this.messageId,
    required this.peerId,
    required this.filePath,
    required this.fileName,
    required this.fileSize,
    required this.mimeType,
    required this.downloadToken,
  });

  final String transferId;
  final String messageId;
  final String peerId;
  final String filePath;
  final String fileName;
  final int fileSize;
  final String mimeType;
  final String downloadToken;
  HttpClient? activeUploadClient;
  bool acceptedOrTerminal = false;
  bool wsFallbackTried = false;
  bool cancelled = false;
  bool completed = false;
}

class _IncomingTransfer {
  _IncomingTransfer({
    required this.transferId,
    required this.messageId,
    required this.peerId,
    required this.fileName,
    required this.fileSize,
    required this.mimeType,
    required this.downloadToken,
  });

  final String transferId;
  final String messageId;
  final String peerId;
  final String fileName;
  final int fileSize;
  final String mimeType;
  final String downloadToken;
  String? pushToken;
  HttpClient? activeDownloadClient;
  File? partFile;
  bool wsFallbackTried = false;
  File? wsFinalTarget;
  IOSink? wsSink;
  int wsReceivedBytes = 0;
  int wsStartMs = 0;
  int wsLastEmitMs = 0;
  Future<void> wsQueue = Future<void>.value();
  bool cancelled = false;
  bool completed = false;
  bool started = false;
  Timer? pushStartTimer;
}

/// Duplex HTTPS/WSS server and client engine.
///
/// Reuses a single pinned WebSocket per peer so asymmetric (double-NAT) setups
/// can still chat and exchange files bidirectionally: outbound peers pull via
/// `GET /api/v1/files/download/...`, while inbound peers ask the sender to push
/// via `POST /api/v1/files/upload/...`.
class TransferEngine {
  TransferEngine({
    required this._localInfo,
    required this._saveDirectory,
    required this._tlsIdentity,
    this._onPersistToPublicDownloads,
    this.onPeerConnected,
    this.onPeerDisconnected,
    this.onPeerProfileUpdated,
    this.onIncomingMessage,
    this.onMessageUpdated,
    this.onMessageRecalled,
    this.onIncomingOfferCancelled,
  });

  final Uuid _uuid = const Uuid();
  LocalDeviceInfo _localInfo;
  Directory _saveDirectory;
  TlsIdentity _tlsIdentity;
  final PersistPublicDownloadFn? _onPersistToPublicDownloads;

  void Function(PeerDevice peer, {required bool isInbound})? onPeerConnected;
  void Function(String peerId)? onPeerDisconnected;
  void Function(PeerDevice peer)? onPeerProfileUpdated;
  void Function(ChatMessage message)? onIncomingMessage;
  void Function(String peerId, String messageId)? onMessageRecalled;
  void Function(String peerId, String messageId)? onIncomingOfferCancelled;
  void Function(
    String peerId,
    String messageId, {
    MessageStatus? status,
    int? transferredBytes,
    double? speedBytesPerSec,
    String? localPath,
    String? contentUri,
    String? displayPath,
    String? errorMessage,
    bool clearError,
  })? onMessageUpdated;

  HttpServer? _server;
  final Map<String, _PeerConnection> _connections = {};
  final Map<String, Future<void>> _connecting = {};
  final Map<String, Completer<bool>> _pendingPings = {};
  final Map<String, Completer<bool>> _pendingTextAcks = {};
  final Map<String, Completer<bool>> _pendingFileOfferAcks = {};
  final Map<String, Completer<bool>> _pendingRecallAcks = {};
  final Map<String, Completer<bool>> _pendingWsChunkAcks = {};
  final Map<String, _OutgoingOffer> _outgoingOffers = {};
  final Map<String, _IncomingTransfer> _incomingTransfers = {};
  String? _lastError;

  @visibleForTesting
  bool debugForceWsFileFallback = false;

  static const int _wsFileChunkSize = 48 * 1024;
  static const int _wsAckInterval = 8;

  LocalDeviceInfo get localInfo => _localInfo;
  Directory get saveDirectory => _saveDirectory;
  int get boundPort => _server?.port ?? _localInfo.port;
  bool get isRunning => _server != null;
  String? get lastError => _lastError;

  String _describeError(Object error, String ip, int port) {
    if (error is TimeoutException) {
      return '连接 $ip:$port 超时，请确认对方在线且端口未被防火墙拦截';
    }
    if (error is HandshakeException || error is TlsException) {
      return '与 $ip:$port 建立 TLS 握手失败：$error';
    }
    if (error is SocketException) {
      final msg = error.message;
      if (msg.toLowerCase().contains('refused') ||
          error.osError?.errorCode == 10061) {
        return '$ip:$port 拒绝连接，请确认对方已打开 ZYSend 且端口一致';
      }
      return '网络错误（$ip:$port）：$msg';
    }
    return '连接 $ip:$port 失败：$error';
  }

  void _cleanupPeerWaiters(String peerId) {
    final ping = _pendingPings.remove(peerId);
    if (ping != null && !ping.isCompleted) ping.complete(false);
    for (final offer in _outgoingOffers.values) {
      if (offer.peerId == peerId) {
        final ack = _pendingWsChunkAcks.remove(offer.transferId);
        if (ack != null && !ack.isCompleted) ack.complete(false);
      }
    }
  }

  /// Fails pending/in-flight transfers for [peerId] when the connection drops.
  void _failPendingTransfersForPeer(String peerId) {
    final staleOffers = _outgoingOffers.values
        .where((o) => o.peerId == peerId && !o.completed && !o.cancelled)
        .toList();
    for (final offer in staleOffers) {
      _outgoingOffers.remove(offer.transferId);
      offer.cancelled = true;
      offer.acceptedOrTerminal = true;
      offer.activeUploadClient?.close(force: true);
      final ack = _pendingWsChunkAcks.remove(offer.transferId);
      if (ack != null && !ack.isCompleted) ack.complete(false);
      final offerAck = _pendingFileOfferAcks.remove(offer.transferId);
      if (offerAck != null && !offerAck.isCompleted) offerAck.complete(false);
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.failed,
        speedBytesPerSec: 0,
        errorMessage: '连接已断开，请重试',
      );
    }

    final staleIncoming = _incomingTransfers.values
        .where((i) => i.peerId == peerId && !i.completed && !i.cancelled)
        .toList();
    for (final incoming in staleIncoming) {
      _incomingTransfers.remove(incoming.transferId);
      incoming.cancelled = true;
      incoming.pushStartTimer?.cancel();
      incoming.pushStartTimer = null;
      incoming.activeDownloadClient?.close(force: true);
      incoming.wsQueue = incoming.wsQueue.then((_) async {
        final sink = incoming.wsSink;
        incoming.wsSink = null;
        if (sink != null) {
          try {
            await sink.close();
          } catch (_) {}
        }
        await _deleteIfExists(incoming.partFile);
      });
      if (!incoming.started && incoming.wsReceivedBytes == 0) {
        onIncomingOfferCancelled?.call(incoming.peerId, incoming.messageId);
      } else {
        onMessageUpdated?.call(
          incoming.peerId,
          incoming.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '连接已断开，请对方重新发送',
        );
      }
    }
  }

  void _cancelIncomingForRecall(String? transferId) {
    if (transferId == null || transferId.isEmpty) return;
    final incoming = _incomingTransfers.remove(transferId);
    if (incoming == null) return;
    incoming.cancelled = true;
    incoming.pushStartTimer?.cancel();
    incoming.pushStartTimer = null;
    incoming.activeDownloadClient?.close(force: true);
    incoming.wsQueue = incoming.wsQueue.then((_) async {
      final sink = incoming.wsSink;
      incoming.wsSink = null;
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      await _deleteIfExists(incoming.partFile);
    });
  }

  Future<bool> _checkSocketAlive(_PeerConnection conn) async {
    final prev = _pendingPings.remove(conn.peerId);
    if (prev != null && !prev.isCompleted) prev.complete(false);
    final completer = Completer<bool>();
    _pendingPings[conn.peerId] = completer;
    try {
      conn.sendJson({'type': 'ping'});
      return await completer.future.timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () {
          if (_pendingPings[conn.peerId] == completer) {
            _pendingPings.remove(conn.peerId);
          }
          return false;
        },
      );
    } catch (_) {
      if (_pendingPings[conn.peerId] == completer) {
        _pendingPings.remove(conn.peerId);
      }
      return false;
    }
  }

  bool isPeerConnected(String peerId) {
    final conn = _connections[peerId];
    return conn != null && conn.socket.readyState == WebSocket.open;
  }

  void updateLocalInfo(LocalDeviceInfo info) {
    _localInfo = LocalDeviceInfo(
      id: info.id,
      alias: info.alias,
      platform: info.platform,
      port: info.port,
      version: info.version,
      localIps: info.localIps,
      certFingerprint: _tlsIdentity.fingerprint,
      deviceModel: info.deviceModel,
    );
  }

  void broadcastLocalProfileUpdate() {
    for (final conn in _connections.values) {
      try {
        conn.sendJson({
          'type': 'profile_update',
          'device': _localInfo.toJson(),
        });
      } catch (_) {}
    }
  }

  Future<void> verifyConnectionsOnResume() async {
    final entries = _connections.entries.toList();
    for (final entry in entries) {
      final peerId = entry.key;
      final conn = entry.value;
      var alive = conn.socket.readyState == WebSocket.open;
      if (alive) {
        try {
          conn.sendJson({'type': 'ping'});
        } catch (_) {
          alive = false;
        }
      }
      if (!alive) {
        await _dropConnection(peerId, notify: true);
      }
    }
  }

  Future<void> _dropConnection(String peerId, {required bool notify}) async {
    _cleanupPeerWaiters(peerId);
    final conn = _connections.remove(peerId);
    if (conn == null) return;
    conn.superseded = true;
    await conn.close(reason: 'stale');
    if (notify) {
      _failPendingTransfersForPeer(peerId);
      onPeerDisconnected?.call(peerId);
    }
  }

  /// Drops an active socket (for testing dead-socket auto-reconnect).
  @visibleForTesting
  Future<void> debugForceCloseConnection(String peerId) async {
    final conn = _connections.remove(peerId);
    if (conn == null) return;
    conn.superseded = true;
    await conn.close(reason: 'debug_drop');
  }

  void updateTlsIdentity(TlsIdentity identity) {
    _tlsIdentity = identity;
    updateLocalInfo(_localInfo);
  }

  void updateSaveDirectory(Directory dir) {
    _saveDirectory = dir;
  }

  Future<int> start({
    required int preferredPort,
    bool allowPortFallback = true,
  }) async {
    await stop();
    await _saveDirectory.create(recursive: true);

    final securityContext = _tlsIdentity.toSecurityContext();
    HttpServer? server;
    if (preferredPort == 0) {
      server = await HttpServer.bindSecure(
        InternetAddress.anyIPv4,
        0,
        securityContext,
        shared: true,
      );
    } else {
      final maxAttempts = allowPortFallback ? 11 : 1;
      Object? lastError;
      for (var i = 0; i < maxAttempts; i++) {
        final candidate = preferredPort + i;
        if (candidate > 65535) break;
        try {
          server = await HttpServer.bindSecure(
            InternetAddress.anyIPv4,
            candidate,
            securityContext,
            shared: true,
          );
          break;
        } catch (e) {
          lastError = e;
        }
      }
      if (server == null) {
        throw StateError('无法监听端口 $preferredPort：$lastError');
      }
    }

    _server = server;
    _localInfo = LocalDeviceInfo(
      id: _localInfo.id,
      alias: _localInfo.alias,
      platform: _localInfo.platform,
      port: server.port,
      version: _localInfo.version,
      localIps: _localInfo.localIps,
      certFingerprint: _tlsIdentity.fingerprint,
      deviceModel: _localInfo.deviceModel,
    );

    server.listen(
      (request) {
        unawaited(_handleHttpRequest(request));
      },
      onError: (_) {},
    );

    return server.port;
  }

  Future<void> stop() async {
    for (final completer in _pendingPings.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingPings.clear();

    for (final completer in _pendingTextAcks.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingTextAcks.clear();

    for (final completer in _pendingFileOfferAcks.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingFileOfferAcks.clear();

    for (final completer in _pendingWsChunkAcks.values) {
      if (!completer.isCompleted) completer.complete(false);
    }
    _pendingWsChunkAcks.clear();

    for (final offer in _outgoingOffers.values) {
      if (!offer.completed && !offer.cancelled) {
        try {
          _connections[offer.peerId]?.sendJson({
            'type': 'file_cancel',
            'transferId': offer.transferId,
            'messageId': offer.messageId,
            'reason': 'offer_expired',
          });
        } catch (_) {}
      }
      offer.cancelled = true;
      offer.activeUploadClient?.close(force: true);
    }
    _outgoingOffers.clear();

    for (final transfer in _incomingTransfers.values) {
      transfer.cancelled = true;
      transfer.pushStartTimer?.cancel();
      transfer.pushStartTimer = null;
      transfer.activeDownloadClient?.close(force: true);
      final sink = transfer.wsSink;
      transfer.wsSink = null;
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      await _deleteIfExists(transfer.partFile);
    }
    _incomingTransfers.clear();

    final conns = _connections.values.toList();
    _connections.clear();
    for (final conn in conns) {
      conn.superseded = true;
      await conn.close(reason: 'shutdown');
    }

    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close(force: true);
    }
  }

  String _normalizeIp(String raw) {
    if (raw.startsWith('::ffff:')) {
      return raw.substring(7);
    }
    return raw;
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;

    try {
      if (method == 'GET' && path == '/api/v1/info') {
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(_localInfo.toJson()));
        await request.response.close();
        return;
      }

      if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(request)) {
        final remoteIp =
            _normalizeIp(request.connectionInfo?.remoteAddress.address ?? '');
        final ws = await WebSocketTransformer.upgrade(request);
        _attachSocketListener(ws, isOutbound: false, remoteIp: remoteIp);
        return;
      }

      if (method == 'POST' && path == '/api/v1/text') {
        await _handleHttpTextFallback(request);
        return;
      }

      if (method == 'POST' && path == '/api/v1/recall') {
        await _handleHttpRecallFallback(request);
        return;
      }

      if (method == 'GET' && path.startsWith('/api/v1/files/download/')) {
        final transferId = path.substring('/api/v1/files/download/'.length);
        await _handleFileDownload(request, transferId);
        return;
      }

      if (method == 'POST' && path.startsWith('/api/v1/files/upload/')) {
        final transferId = path.substring('/api/v1/files/upload/'.length);
        await _handleFileUpload(request, transferId);
        return;
      }

      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Not Found');
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {
        // Response already closed.
      }
    }
  }

  Future<void> _handleHttpTextFallback(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('Invalid payload');
      await request.response.close();
      return;
    }

    final remoteIp =
        _normalizeIp(request.connectionInfo?.remoteAddress.address ?? '');
    final senderMap = decoded['sender'];
    String peerId = (decoded['senderId'] as String?) ?? '';
    if (senderMap is Map<String, dynamic>) {
      final info = LocalDeviceInfo.fromJson(senderMap);
      if (info.id.isNotEmpty) {
        peerId = info.id;
        final cross = !isSameSlash24(remoteIp, _localInfo.localIps);
        onPeerConnected?.call(
          PeerDevice(
            id: info.id,
            alias: info.alias,
            platform: info.platform,
            ip: remoteIp,
            port: info.port,
            discoverySource:
                cross ? DiscoverySource.inbound : DiscoverySource.multicast,
            isOnline: true,
            isConnected: isPeerConnected(info.id),
            isPinned: false,
            lastSeen: DateTime.now(),
            certFingerprint: info.certFingerprint,
            deviceModel: info.deviceModel,
          ),
          isInbound: true,
        );
      }
    }

    final msgId = (decoded['messageId'] as String?) ?? _uuid.v4();
    final text = (decoded['text'] as String?) ?? '';
    final tsMs = (decoded['timestampMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;

    if (peerId.isNotEmpty && text.isNotEmpty) {
      onIncomingMessage?.call(
        ChatMessage(
          id: msgId,
          peerId: peerId,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
          status: MessageStatus.delivered,
          text: text,
        ),
      );
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'status': 'delivered'}));
    await request.response.close();
  }

  Future<void> _handleHttpRecallFallback(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('Invalid payload');
      await request.response.close();
      return;
    }

    final peerId = (decoded['senderId'] as String?) ?? '';
    final msgId = (decoded['messageId'] as String?) ?? '';
    final transferId = decoded['transferId'] as String?;
    _cancelIncomingForRecall(transferId);
    if (peerId.isNotEmpty && msgId.isNotEmpty) {
      onMessageRecalled?.call(peerId, msgId);
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'status': 'recalled'}));
    await request.response.close();
  }

  Future<void> _handleFileDownload(
    HttpRequest request,
    String transferId,
  ) async {
    final token = request.uri.queryParameters['token'] ?? '';
    final offer = _outgoingOffers[transferId];
    if (offer == null || offer.downloadToken != token || offer.cancelled) {
      request.response
        ..statusCode = HttpStatus.forbidden
        ..write('Invalid or expired transfer token');
      await request.response.close();
      return;
    }

    final file = File(offer.filePath);
    if (!await file.exists()) {
      offer.cancelled = true;
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.failed,
        errorMessage: '源文件不存在或已被移动',
      );
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Source file missing');
      await request.response.close();
      return;
    }

    offer.acceptedOrTerminal = true;
    final actualSize = await file.length();
    request.response
      ..statusCode = HttpStatus.ok
      ..bufferOutput = false
      ..headers.set(HttpHeaders.contentTypeHeader, offer.mimeType)
      ..headers.set(
        'content-disposition',
        "attachment; filename=\"${Uri.encodeComponent(offer.fileName)}\"",
      )
      ..contentLength = actualSize;

    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final startMs = DateTime.now().millisecondsSinceEpoch;
    var sent = 0;
    var lastEmitMs = startMs;

    try {
      await for (final chunk in file.openRead()) {
        if (offer.cancelled) {
          throw const HttpException('Transfer cancelled');
        }
        request.response.add(chunk);
        await request.response.flush();
        sent += chunk.length;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastEmitMs >= 150) {
          final elapsedSec = ((nowMs - startMs) / 1000).clamp(0.001, 1e9);
          onMessageUpdated?.call(
            offer.peerId,
            offer.messageId,
            status: MessageStatus.transferring,
            transferredBytes: sent,
            speedBytesPerSec: sent / elapsedSec,
          );
          lastEmitMs = nowMs;
        }
      }
      await request.response.close();
      offer.completed = true;
      _outgoingOffers.remove(transferId);
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.completed,
        transferredBytes: actualSize,
        speedBytesPerSec: 0,
        clearError: true,
      );
    } catch (e) {
      _outgoingOffers.remove(transferId);
      if (!offer.cancelled) {
        onMessageUpdated?.call(
          offer.peerId,
          offer.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '发送中断：$e',
        );
      }
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _handleFileUpload(
    HttpRequest request,
    String transferId,
  ) async {
    final token = request.uri.queryParameters['token'] ?? '';
    final incoming = _incomingTransfers[transferId];
    if (incoming == null ||
        incoming.pushToken == null ||
        incoming.pushToken != token ||
        incoming.cancelled) {
      request.response
        ..statusCode = HttpStatus.forbidden
        ..write('Invalid or expired upload token');
      await request.response.close();
      return;
    }

    incoming.started = true;
    incoming.pushStartTimer?.cancel();
    incoming.pushStartTimer = null;

    await _saveDirectory.create(recursive: true);
    final finalTarget = await uniqueFilePath(_saveDirectory, incoming.fileName);
    final partFile = File('${finalTarget.path}.part');
    incoming.partFile = partFile;

    onMessageUpdated?.call(
      incoming.peerId,
      incoming.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final sink = partFile.openWrite();
    final startMs = DateTime.now().millisecondsSinceEpoch;
    var received = 0;
    var lastEmitMs = startMs;

    try {
      await for (final chunk in request) {
        if (incoming.cancelled) {
          throw const HttpException('Transfer cancelled');
        }
        sink.add(chunk);
        received += chunk.length;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastEmitMs >= 150) {
          final elapsedSec = ((nowMs - startMs) / 1000).clamp(0.001, 1e9);
          final speed = received / elapsedSec;
          onMessageUpdated?.call(
            incoming.peerId,
            incoming.messageId,
            status: MessageStatus.transferring,
            transferredBytes: received,
            speedBytesPerSec: speed,
          );
          _connections[incoming.peerId]?.sendJson({
            'type': 'file_progress',
            'transferId': transferId,
            'messageId': incoming.messageId,
            'transferredBytes': received,
            'speedBytesPerSec': speed,
          });
          lastEmitMs = nowMs;
        }
      }
      await sink.flush();
      await sink.close();

      await partFile.rename(finalTarget.path);
      final savedPublic = await _persistIfNeeded(
        finalTarget.path,
        p.basename(finalTarget.path),
        incoming.mimeType,
      );

      incoming.completed = true;
      _incomingTransfers.remove(transferId);

      onMessageUpdated?.call(
        incoming.peerId,
        incoming.messageId,
        status: MessageStatus.completed,
        transferredBytes: received,
        speedBytesPerSec: 0,
        localPath: finalTarget.path,
        contentUri: savedPublic?.contentUri,
        displayPath: savedPublic?.displayPath ?? finalTarget.path,
        clearError: true,
      );

      _connections[incoming.peerId]?.sendJson({
        'type': 'file_complete',
        'transferId': transferId,
        'messageId': incoming.messageId,
        'transferredBytes': received,
      });

      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'status': 'completed', 'bytes': received}));
      await request.response.close();
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      if (incoming.cancelled || incoming.wsFallbackTried || received > 0) {
        _incomingTransfers.remove(transferId);
      }
      if (!incoming.cancelled && (received > 0 || incoming.wsFallbackTried)) {
        onMessageUpdated?.call(
          incoming.peerId,
          incoming.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '接收中断：$e',
        );
      }
      try {
        request.response
          ..statusCode = HttpStatus.internalServerError
          ..write('Upload failed: $e');
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<SavedPublicFile?> _persistIfNeeded(
    String sourcePath,
    String fileName,
    String mimeType,
  ) async {
    final fn = _onPersistToPublicDownloads;
    if (fn == null) return null;
    try {
      return await fn(sourcePath, fileName, mimeType);
    } catch (_) {
      return null;
    }
  }

  Future<PeerDevice?> connectToPeer(
    String ip,
    int port, {
    String? expectedFingerprint,
    Duration timeout = const Duration(seconds: 3),
    DiscoverySource sourceHint = DiscoverySource.manual,
  }) async {
    final normalizedIp = _normalizeIp(ip);
    final key = '$normalizedIp:$port';
    if (_connecting.containsKey(key)) {
      await _connecting[key];
      for (final conn in _connections.values) {
        if (conn.remoteIp == normalizedIp && conn.remotePort == port) {
          return _peerFromInfo(
            conn.peerInfo,
            remoteIp: normalizedIp,
            remotePort: port,
            source: sourceHint,
            isConnected: true,
            certFingerprint: conn.peerCertFingerprint,
          );
        }
      }
      return null;
    }

    final completer = Completer<void>();
    _connecting[key] = completer.future;
    String? seenFingerprint;
    final client = createPinnedHttpClient(
      expectedFingerprint: expectedFingerprint,
      onCertificateSeen: (fp) => seenFingerprint = fp,
      connectionTimeout: timeout,
    );

    try {
      final ws = await WebSocket.connect(
        'wss://$normalizedIp:$port/ws',
        customClient: client,
      ).timeout(timeout);
      final helloCompleter = Completer<PeerDevice?>();
      _attachSocketListener(
        ws,
        isOutbound: true,
        remoteIp: normalizedIp,
        remotePortHint: port,
        observedCertFingerprint: seenFingerprint,
        sourceHint: sourceHint,
        onHelloAck: (peer) {
          if (!helloCompleter.isCompleted) helloCompleter.complete(peer);
        },
      );
      ws.add(jsonEncode({
        'type': 'hello',
        'device': _localInfo.toJson(),
      }));

      final peer = await helloCompleter.future.timeout(
        timeout,
        onTimeout: () => null,
      );
      if (peer == null) {
        _lastError = '与 $normalizedIp:$port 握手超时';
        await ws.close();
        return null;
      }
      if (peer.certificateMismatch) {
        _lastError = '设备 $normalizedIp:$port TLS 证书指纹校验不匹配';
      } else {
        _lastError = null;
      }
      return peer;
    } catch (e) {
      _lastError = _describeError(e, normalizedIp, port);
      return null;
    } finally {
      client.close(force: false);
      _connecting.remove(key);
      if (!completer.isCompleted) completer.complete();
    }
  }

  PeerDevice _peerFromInfo(
    LocalDeviceInfo info, {
    required String remoteIp,
    required int remotePort,
    required DiscoverySource source,
    required bool isConnected,
    required String certFingerprint,
  }) {
    return PeerDevice(
      id: info.id,
      alias: info.alias,
      platform: info.platform,
      ip: remoteIp,
      port: remotePort,
      discoverySource: source,
      isOnline: true,
      isConnected: isConnected,
      isPinned: false,
      lastSeen: DateTime.now(),
      certFingerprint: certFingerprint,
      deviceModel: info.deviceModel,
    );
  }

  void _attachSocketListener(
    WebSocket ws, {
    required bool isOutbound,
    required String remoteIp,
    int? remotePortHint,
    String? observedCertFingerprint,
    DiscoverySource sourceHint = DiscoverySource.inbound,
    void Function(PeerDevice peer)? onHelloAck,
  }) {
    _PeerConnection? boundConn;

    ws.listen(
      (rawData) {
        if (rawData is! String) return;
        Map<String, dynamic> data;
        try {
          final decoded = jsonDecode(rawData);
          if (decoded is! Map<String, dynamic>) return;
          data = decoded;
        } catch (_) {
          return;
        }

        final type = data['type'] as String?;
        if (type == 'hello' || type == 'hello_ack') {
          final deviceMap = data['device'];
          if (deviceMap is! Map<String, dynamic>) return;
          final info = LocalDeviceInfo.fromJson(deviceMap);
          if (info.id.isEmpty || info.id == _localInfo.id) {
            unawaited(ws.close(WebSocketStatus.normalClosure, 'self'));
            return;
          }

          // Reject outbound connections whose claimed fingerprint disagrees
          // with the actual TLS certificate presented in the WSS handshake.
          if (isOutbound &&
              observedCertFingerprint != null &&
              info.certFingerprint.isNotEmpty &&
              info.certFingerprint != observedCertFingerprint) {
            unawaited(
              ws.close(WebSocketStatus.policyViolation, 'cert_mismatch'),
            );
            onHelloAck?.call(
              _peerFromInfo(
                info,
                remoteIp: remoteIp,
                remotePort: remotePortHint ?? info.port,
                source: sourceHint,
                isConnected: false,
                certFingerprint: observedCertFingerprint,
              ).copyWith(certificateMismatch: true),
            );
            return;
          }

          final effectiveFingerprint = isOutbound
              ? (observedCertFingerprint ?? info.certFingerprint)
              : info.certFingerprint;
          final effectivePort = remotePortHint ?? info.port;
          final existing = _connections[info.id];
          if (existing != null &&
              existing.socket != ws &&
              existing.socket.readyState == WebSocket.open) {
            final iAmSmaller = _localInfo.id.compareTo(info.id) < 0;
            // Deterministic tie-breaking: keep smaller ID's outbound socket.
            final keepExisting =
                (iAmSmaller && existing.isOutbound && !isOutbound) ||
                    (!iAmSmaller && !existing.isOutbound && isOutbound);
            if (keepExisting) {
              unawaited(ws.close(WebSocketStatus.normalClosure, 'superseded'));
              if (type == 'hello_ack') {
                onHelloAck?.call(
                  _peerFromInfo(
                    info,
                    remoteIp: remoteIp,
                    remotePort: effectivePort,
                    source: sourceHint,
                    isConnected: true,
                    certFingerprint: effectiveFingerprint,
                  ),
                );
              }
              return;
            }
            existing.superseded = true;
            unawaited(existing.close(reason: 'superseded'));
          }

          boundConn = _PeerConnection(
            peerId: info.id,
            socket: ws,
            isOutbound: isOutbound,
            remoteIp: remoteIp,
            remotePort: effectivePort,
            peerInfo: info,
            peerCertFingerprint: effectiveFingerprint,
          );
          _connections[info.id] = boundConn!;
          boundConn!.heartbeatTimer = Timer.periodic(
            const Duration(seconds: 20),
            (_) {
              try {
                boundConn?.sendJson({'type': 'ping'});
              } catch (_) {}
            },
          );

          if (type == 'hello') {
            boundConn!.sendJson({
              'type': 'hello_ack',
              'device': _localInfo.toJson(),
            });
          }

          final effectiveSource =
              isOutbound ? sourceHint : DiscoverySource.inbound;
          final peer = _peerFromInfo(
            info,
            remoteIp: remoteIp,
            remotePort: effectivePort,
            source: effectiveSource,
            isConnected: true,
            certFingerprint: effectiveFingerprint,
          );
          onPeerConnected?.call(peer, isInbound: !isOutbound);
          if (type == 'hello_ack') {
            onHelloAck?.call(peer);
          }
          return;
        }

        final conn = boundConn;
        if (conn == null) return;
        _handleWsFrame(conn, type, data);
      },
      onDone: () {
        final conn = boundConn;
        if (conn == null) return;
        conn.heartbeatTimer?.cancel();
        if (conn.superseded || ws.closeReason == 'superseded') return;
        if (_connections[conn.peerId] == conn) {
          _cleanupPeerWaiters(conn.peerId);
          _connections.remove(conn.peerId);
          _failPendingTransfersForPeer(conn.peerId);
          onPeerDisconnected?.call(conn.peerId);
        }
      },
      onError: (_) {
        final conn = boundConn;
        if (conn == null) return;
        conn.heartbeatTimer?.cancel();
        if (conn.superseded) return;
        if (_connections[conn.peerId] == conn) {
          _cleanupPeerWaiters(conn.peerId);
          _connections.remove(conn.peerId);
          _failPendingTransfersForPeer(conn.peerId);
          onPeerDisconnected?.call(conn.peerId);
        }
      },
      cancelOnError: true,
    );
  }

  void _handleWsFrame(
    _PeerConnection conn,
    String? type,
    Map<String, dynamic> data,
  ) {
    switch (type) {
      case 'ping':
        conn.sendJson({'type': 'pong'});
        return;

      case 'pong':
        final ping = _pendingPings.remove(conn.peerId);
        if (ping != null && !ping.isCompleted) ping.complete(true);
        return;

      case 'profile_update':
        final deviceMap = data['device'];
        if (deviceMap is! Map<String, dynamic>) return;
        final info = LocalDeviceInfo.fromJson(deviceMap);
        if (info.id != conn.peerId) return;
        conn.peerInfo = info;
        onPeerProfileUpdated?.call(
          _peerFromInfo(
            info,
            remoteIp: conn.remoteIp,
            remotePort: conn.remotePort,
            source: conn.isOutbound
                ? DiscoverySource.manual
                : DiscoverySource.inbound,
            isConnected: true,
            certFingerprint: conn.peerCertFingerprint,
          ),
        );
        return;

      case 'text':
        final msgId = (data['messageId'] as String?) ?? _uuid.v4();
        final text = (data['text'] as String?) ?? '';
        final tsMs = (data['timestampMs'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch;
        if (text.isNotEmpty) {
          onIncomingMessage?.call(
            ChatMessage(
              id: msgId,
              peerId: conn.peerId,
              direction: MessageDirection.incoming,
              type: MessageType.text,
              timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
              status: MessageStatus.delivered,
              text: text,
            ),
          );
        }
        conn.sendJson({'type': 'text_ack', 'messageId': msgId});
        return;

      case 'text_ack':
        final msgId = data['messageId'] as String?;
        if (msgId != null) {
          final completer = _pendingTextAcks.remove(msgId);
          if (completer != null && !completer.isCompleted) {
            completer.complete(true);
          }
          onMessageUpdated?.call(
            conn.peerId,
            msgId,
            status: MessageStatus.delivered,
            clearError: true,
          );
        }
        return;

      case 'recall':
        final msgId = (data['messageId'] as String?) ?? '';
        final transferId = data['transferId'] as String?;
        _cancelIncomingForRecall(transferId);
        if (msgId.isNotEmpty) {
          onMessageRecalled?.call(conn.peerId, msgId);
        }
        conn.sendJson({'type': 'recall_ack', 'messageId': msgId});
        return;

      case 'recall_ack':
        final msgId = data['messageId'] as String?;
        if (msgId != null) {
          final completer = _pendingRecallAcks.remove(msgId);
          if (completer != null && !completer.isCompleted) {
            completer.complete(true);
          }
        }
        return;

      case 'file_offer':
        final msgId = (data['messageId'] as String?) ?? _uuid.v4();
        final transferId = (data['transferId'] as String?) ?? _uuid.v4();
        final fileName = sanitizeFileName(
          (data['fileName'] as String?) ?? 'file',
        );
        final fileSize = (data['fileSize'] as num?)?.toInt() ?? 0;
        final mimeType =
            (data['mimeType'] as String?) ?? guessMimeType(fileName);
        final downloadToken = (data['downloadToken'] as String?) ?? '';
        final tsMs = (data['timestampMs'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch;
        final isImage = mimeType.startsWith('image/') ||
            isImageFileName(fileName);

        onIncomingMessage?.call(
          ChatMessage(
            id: msgId,
            peerId: conn.peerId,
            direction: MessageDirection.incoming,
            type: isImage ? MessageType.image : MessageType.file,
            timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
            status: MessageStatus.pendingAccept,
            transferId: transferId,
            fileName: fileName,
            fileSize: fileSize,
            mimeType: mimeType,
            downloadToken: downloadToken,
          ),
        );
        conn.sendJson({
          'type': 'file_offer_ack',
          'transferId': transferId,
          'messageId': msgId,
        });
        return;

      case 'file_offer_ack':
        final transferId = data['transferId'] as String?;
        if (transferId != null) {
          final completer = _pendingFileOfferAcks.remove(transferId);
          if (completer != null && !completer.isCompleted) {
            completer.complete(true);
          }
        }
        return;

      case 'file_accept':
        final transferId = data['transferId'] as String?;
        final msgId = data['messageId'] as String?;
        final mode = (data['mode'] as String?) ?? 'pull';
        if (transferId == null) return;
        final offer = _outgoingOffers[transferId];
        if (offer == null || offer.cancelled) {
          conn.sendJson({
            'type': 'file_cancel',
            'transferId': transferId,
            'messageId': msgId ?? '',
            'reason': 'offer_expired',
          });
          return;
        }
        offer.acceptedOrTerminal = true;
        if (mode == 'push') {
          final pushToken = (data['pushToken'] as String?) ?? '';
          unawaited(_uploadPushFile(conn, offer, pushToken));
        } else if (mode == 'ws_stream') {
          offer.wsFallbackTried = true;
          unawaited(_streamFileOverWebSocket(conn, offer));
        } else {
          onMessageUpdated?.call(
            offer.peerId,
            offer.messageId,
            status: MessageStatus.transferring,
            clearError: true,
          );
        }
        return;

      case 'file_ws_start':
        final transferId = data['transferId'] as String?;
        if (transferId == null) return;
        final incoming = _incomingTransfers[transferId];
        if (incoming == null || incoming.cancelled) return;
        incoming.started = true;
        incoming.pushStartTimer?.cancel();
        incoming.pushStartTimer = null;
        incoming.wsFallbackTried = true;
        incoming.wsQueue = incoming.wsQueue.then((_) async {
          if (incoming.cancelled || incoming.completed) return;
          try {
            await _saveDirectory.create(recursive: true);
            final finalTarget =
                await uniqueFilePath(_saveDirectory, incoming.fileName);
            final partFile = File('${finalTarget.path}.part');
            incoming.wsFinalTarget = finalTarget;
            incoming.partFile = partFile;
            incoming.wsSink = partFile.openWrite();
            incoming.wsReceivedBytes = 0;
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            incoming.wsStartMs = nowMs;
            incoming.wsLastEmitMs = nowMs;
            onMessageUpdated?.call(
              incoming.peerId,
              incoming.messageId,
              status: MessageStatus.transferring,
              transferredBytes: 0,
              speedBytesPerSec: 0,
              clearError: true,
            );
          } catch (e) {
            await _failIncomingWsTransfer(conn, incoming, '接收初始化失败：$e');
          }
        });
        return;

      case 'file_ws_chunk':
        final transferId = data['transferId'] as String?;
        final b64 = data['data'] as String?;
        final seq = (data['seq'] as num?)?.toInt() ?? 0;
        final needAck = data['needAck'] == true;
        if (transferId == null || b64 == null) return;
        final incoming = _incomingTransfers[transferId];
        if (incoming == null || incoming.cancelled) return;
        incoming.wsQueue = incoming.wsQueue.then((_) async {
          if (incoming.cancelled || incoming.completed) return;
          final sink = incoming.wsSink;
          if (sink == null) return;
          try {
            final bytes = base64Decode(b64);
            sink.add(bytes);
            incoming.wsReceivedBytes += bytes.length;
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            if (nowMs - incoming.wsLastEmitMs >= 150) {
              final elapsedSec =
                  ((nowMs - incoming.wsStartMs) / 1000).clamp(0.001, 1e9);
              final speed = incoming.wsReceivedBytes / elapsedSec;
              onMessageUpdated?.call(
                incoming.peerId,
                incoming.messageId,
                status: MessageStatus.transferring,
                transferredBytes: incoming.wsReceivedBytes,
                speedBytesPerSec: speed,
              );
              conn.sendJson({
                'type': 'file_progress',
                'transferId': transferId,
                'messageId': incoming.messageId,
                'transferredBytes': incoming.wsReceivedBytes,
                'speedBytesPerSec': speed,
              });
              incoming.wsLastEmitMs = nowMs;
            }
            if (needAck) {
              await sink.flush();
              conn.sendJson({
                'type': 'file_ws_ack',
                'transferId': transferId,
                'seq': seq,
              });
            }
          } catch (e) {
            await _failIncomingWsTransfer(conn, incoming, '接收数据失败：$e');
          }
        });
        return;

      case 'file_ws_end':
        final transferId = data['transferId'] as String?;
        if (transferId == null) return;
        final incoming = _incomingTransfers[transferId];
        if (incoming == null || incoming.cancelled) return;
        incoming.wsQueue = incoming.wsQueue.then((_) async {
          if (incoming.cancelled || incoming.completed) return;
          final sink = incoming.wsSink;
          incoming.wsSink = null;
          final partFile = incoming.partFile;
          final finalTarget = incoming.wsFinalTarget;
          if (sink == null || partFile == null || finalTarget == null) {
            await _failIncomingWsTransfer(conn, incoming, '接收文件未正确初始化');
            return;
          }
          try {
            await sink.flush();
            await sink.close();
            await partFile.rename(finalTarget.path);
            final savedPublic = await _persistIfNeeded(
              finalTarget.path,
              p.basename(finalTarget.path),
              incoming.mimeType,
            );
            incoming.completed = true;
            _incomingTransfers.remove(transferId);
            onMessageUpdated?.call(
              incoming.peerId,
              incoming.messageId,
              status: MessageStatus.completed,
              transferredBytes: incoming.wsReceivedBytes,
              speedBytesPerSec: 0,
              localPath: finalTarget.path,
              contentUri: savedPublic?.contentUri,
              displayPath: savedPublic?.displayPath ?? finalTarget.path,
              clearError: true,
            );
            conn.sendJson({
              'type': 'file_ws_ack',
              'transferId': transferId,
              'seq': -1,
            });
            conn.sendJson({
              'type': 'file_complete',
              'transferId': transferId,
              'messageId': incoming.messageId,
              'transferredBytes': incoming.wsReceivedBytes,
            });
          } catch (e) {
            await _failIncomingWsTransfer(conn, incoming, '保存文件失败：$e');
          }
        });
        return;

      case 'file_ws_ack':
        final transferId = data['transferId'] as String?;
        if (transferId != null) {
          final ack = _pendingWsChunkAcks.remove(transferId);
          if (ack != null && !ack.isCompleted) ack.complete(true);
        }
        return;

      case 'file_ws_error':
        final transferId = data['transferId'] as String?;
        final errMsg = (data['error'] as String?) ?? '对方发送中断';
        if (transferId != null) {
          final incoming = _incomingTransfers.remove(transferId);
          if (incoming != null) {
            incoming.cancelled = true;
            incoming.pushStartTimer?.cancel();
            incoming.pushStartTimer = null;
            incoming.wsQueue = incoming.wsQueue.then((_) async {
              final sink = incoming.wsSink;
              incoming.wsSink = null;
              if (sink != null) {
                try {
                  await sink.close();
                } catch (_) {}
              }
              await _deleteIfExists(incoming.partFile);
              onMessageUpdated?.call(
                incoming.peerId,
                incoming.messageId,
                status: MessageStatus.failed,
                speedBytesPerSec: 0,
                errorMessage: errMsg,
              );
            });
          }
        }
        return;

      case 'file_reject':
        final transferId = data['transferId'] as String?;
        final msgId = data['messageId'] as String?;
        if (transferId != null) {
          final offer = _outgoingOffers.remove(transferId);
          if (offer != null) {
            offer.acceptedOrTerminal = true;
            offer.cancelled = true;
            offer.activeUploadClient?.close(force: true);
            final ack = _pendingWsChunkAcks.remove(transferId);
            if (ack != null && !ack.isCompleted) ack.complete(false);
            onMessageUpdated?.call(
              offer.peerId,
              offer.messageId,
              status: MessageStatus.rejected,
              speedBytesPerSec: 0,
            );
            return;
          }
        }
        if (msgId != null) {
          onMessageUpdated?.call(
            conn.peerId,
            msgId,
            status: MessageStatus.rejected,
            speedBytesPerSec: 0,
          );
        }
        return;

      case 'file_cancel':
        final transferId = data['transferId'] as String?;
        final msgId = data['messageId'] as String?;
        final reason = data['reason'] as String?;
        if (transferId != null) {
          final offer = _outgoingOffers.remove(transferId);
          if (offer != null) {
            offer.acceptedOrTerminal = true;
            offer.cancelled = true;
            offer.activeUploadClient?.close(force: true);
            final ack = _pendingWsChunkAcks.remove(transferId);
            if (ack != null && !ack.isCompleted) ack.complete(false);
            onMessageUpdated?.call(
              offer.peerId,
              offer.messageId,
              status: MessageStatus.cancelled,
              speedBytesPerSec: 0,
            );
            return;
          }
          final incoming = _incomingTransfers.remove(transferId);
          if (incoming != null) {
            incoming.cancelled = true;
            incoming.pushStartTimer?.cancel();
            incoming.pushStartTimer = null;
            incoming.activeDownloadClient?.close(force: true);
            incoming.wsQueue = incoming.wsQueue.then((_) async {
              final sink = incoming.wsSink;
              incoming.wsSink = null;
              if (sink != null) {
                try {
                  await sink.close();
                } catch (_) {}
              }
              await _deleteIfExists(incoming.partFile);
            });
            final unstarted = reason == 'offer_expired' ||
                (!incoming.started && incoming.wsReceivedBytes == 0);
            if (unstarted) {
              onIncomingOfferCancelled?.call(
                incoming.peerId,
                incoming.messageId,
              );
            } else {
              onMessageUpdated?.call(
                incoming.peerId,
                incoming.messageId,
                status: MessageStatus.cancelled,
                speedBytesPerSec: 0,
              );
            }
            return;
          }
        }
        if (msgId != null && msgId.isNotEmpty) {
          if (reason == 'offer_expired') {
            onIncomingOfferCancelled?.call(conn.peerId, msgId);
          } else {
            onMessageUpdated?.call(
              conn.peerId,
              msgId,
              status: MessageStatus.cancelled,
              speedBytesPerSec: 0,
            );
          }
        }
        return;

      case 'file_progress':
        final msgId = data['messageId'] as String?;
        final bytes = (data['transferredBytes'] as num?)?.toInt() ?? 0;
        final speed = (data['speedBytesPerSec'] as num?)?.toDouble() ?? 0;
        if (msgId != null) {
          onMessageUpdated?.call(
            conn.peerId,
            msgId,
            status: MessageStatus.transferring,
            transferredBytes: bytes,
            speedBytesPerSec: speed,
          );
        }
        return;

      case 'file_complete':
        final transferId = data['transferId'] as String?;
        final msgId = data['messageId'] as String?;
        final bytes = (data['transferredBytes'] as num?)?.toInt();
        if (transferId != null) {
          final offer = _outgoingOffers.remove(transferId);
          if (offer != null) {
            offer.acceptedOrTerminal = true;
            offer.completed = true;
          }
          final ack = _pendingWsChunkAcks.remove(transferId);
          if (ack != null && !ack.isCompleted) ack.complete(true);
        }
        if (msgId != null) {
          onMessageUpdated?.call(
            conn.peerId,
            msgId,
            status: MessageStatus.completed,
            transferredBytes: bytes,
            speedBytesPerSec: 0,
            clearError: true,
          );
        }
        return;
    }
  }

  Future<bool> _trySendTextOnSocket(
    _PeerConnection conn,
    ChatMessage message,
  ) async {
    final completer = Completer<bool>();
    _pendingTextAcks[message.id] = completer;
    try {
      conn.sendJson({
        'type': 'text',
        'messageId': message.id,
        'senderId': _localInfo.id,
        'text': message.text ?? '',
        'timestampMs': message.timestamp.millisecondsSinceEpoch,
      });
      return await completer.future.timeout(
        const Duration(milliseconds: 5000),
        onTimeout: () {
          _pendingTextAcks.remove(message.id);
          return false;
        },
      );
    } catch (_) {
      _pendingTextAcks.remove(message.id);
      return false;
    }
  }

  Future<bool> sendText(PeerDevice peer, ChatMessage message) async {
    final text = message.text ?? '';
    if (text.isEmpty) return false;

    final existing = _connections[peer.id];
    if (existing != null && existing.socket.readyState == WebSocket.open) {
      if (await _trySendTextOnSocket(existing, message)) {
        _lastError = null;
        return true;
      }
      // Stale/half-open socket: drop it and try reconnecting cleanly.
      await _dropConnection(peer.id, notify: false);
    }

    await connectToPeer(
      peer.ip,
      peer.port,
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      sourceHint: peer.discoverySource,
    );
    final fresh = _connections[peer.id];
    if (fresh != null && fresh.socket.readyState == WebSocket.open) {
      if (await _trySendTextOnSocket(fresh, message)) {
        _lastError = null;
        return true;
      }
    }

    // Stateless HTTPS fallback if outbound TCP is reachable.
    final ok = await _sendHttpTextFallback(peer, message);
    if (ok) {
      _lastError = null;
    }
    onMessageUpdated?.call(
      peer.id,
      message.id,
      status: ok ? MessageStatus.delivered : MessageStatus.failed,
      errorMessage:
          ok ? null : (_lastError ?? '消息未送达：对方可能离线或防火墙拦截了端口'),
      clearError: ok,
    );
    return ok;
  }

  Future<bool> _sendHttpTextFallback(
    PeerDevice peer,
    ChatMessage message,
  ) async {
    final client = createPinnedHttpClient(
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      connectionTimeout: const Duration(seconds: 4),
    );
    try {
      final uri = Uri.parse('https://${peer.ip}:${peer.port}/api/v1/text');
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 4));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'messageId': message.id,
        'senderId': _localInfo.id,
        'sender': _localInfo.toJson(),
        'text': message.text ?? '',
        'timestampMs': message.timestamp.millisecondsSinceEpoch,
      }));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      await resp.drain<void>();
      return resp.statusCode == HttpStatus.ok;
    } catch (e) {
      _lastError = _describeError(e, peer.ip, peer.port);
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _trySendFileOfferOnSocket(
    _PeerConnection conn,
    _OutgoingOffer offer,
    DateTime timestamp,
  ) async {
    final completer = Completer<bool>();
    _pendingFileOfferAcks[offer.transferId] = completer;
    try {
      conn.sendJson({
        'type': 'file_offer',
        'messageId': offer.messageId,
        'transferId': offer.transferId,
        'fileName': offer.fileName,
        'fileSize': offer.fileSize,
        'mimeType': offer.mimeType,
        'downloadToken': offer.downloadToken,
        'timestampMs': timestamp.millisecondsSinceEpoch,
      });
      return await completer.future.timeout(
        const Duration(milliseconds: 3500),
        onTimeout: () {
          _pendingFileOfferAcks.remove(offer.transferId);
          return false;
        },
      );
    } catch (_) {
      _pendingFileOfferAcks.remove(offer.transferId);
      return false;
    }
  }

  ChatMessage createOutgoingFileMessage(PeerDevice peer, PickedLocalFile file) {
    final messageId = _uuid.v4();
    final transferId = _uuid.v4();
    final downloadToken = _uuid.v4();
    final isImage =
        file.mimeType.startsWith('image/') || isImageFileName(file.name);
    return ChatMessage(
      id: messageId,
      peerId: peer.id,
      direction: MessageDirection.outgoing,
      type: isImage ? MessageType.image : MessageType.file,
      timestamp: DateTime.now(),
      status: MessageStatus.sending,
      transferId: transferId,
      fileName: file.name,
      fileSize: file.size,
      mimeType: file.mimeType,
      localPath: file.path,
      downloadToken: downloadToken,
    );
  }

  Future<bool> sendFileMessage(
    PeerDevice peer,
    ChatMessage message,
    PickedLocalFile file,
  ) async {
    final transferId = message.transferId ?? _uuid.v4();
    final downloadToken = message.downloadToken ?? _uuid.v4();
    final offer = _OutgoingOffer(
      transferId: transferId,
      messageId: message.id,
      peerId: peer.id,
      filePath: file.path,
      fileName: file.name,
      fileSize: file.size,
      mimeType: file.mimeType,
      downloadToken: downloadToken,
    );
    _outgoingOffers[transferId] = offer;

    void markDelivered() {
      _lastError = null;
      if (!offer.acceptedOrTerminal && !offer.cancelled && !offer.completed) {
        onMessageUpdated?.call(
          peer.id,
          message.id,
          status: MessageStatus.pendingAccept,
          clearError: true,
        );
      }
    }

    final existing = _connections[peer.id];
    if (existing != null && existing.socket.readyState == WebSocket.open) {
      if (await _trySendFileOfferOnSocket(existing, offer, message.timestamp)) {
        markDelivered();
        return true;
      }
      // If peer is alive (e.g. older build without file_offer_ack), keep socket.
      if (await _checkSocketAlive(existing)) {
        markDelivered();
        return true;
      }
      // Half-open socket (common after Android file picker pause): reconnect.
      await _dropConnection(peer.id, notify: false);
    }

    await connectToPeer(
      peer.ip,
      peer.port,
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      sourceHint: peer.discoverySource,
    );
    final fresh = _connections[peer.id];
    if (fresh != null && fresh.socket.readyState == WebSocket.open) {
      if (await _trySendFileOfferOnSocket(fresh, offer, message.timestamp)) {
        markDelivered();
        return true;
      }
      if (await _checkSocketAlive(fresh)) {
        markDelivered();
        return true;
      }
    }

    _outgoingOffers.remove(transferId);
    onMessageUpdated?.call(
      peer.id,
      message.id,
      status: MessageStatus.failed,
      errorMessage: _lastError ?? '对方暂不可达，请确认设备在线或检查防火墙',
    );
    return false;
  }

  Future<ChatMessage> sendFile(PeerDevice peer, PickedLocalFile file) async {
    final message = createOutgoingFileMessage(peer, file);
    final ok = await sendFileMessage(peer, message, file);
    if (ok) {
      return message.copyWith(status: MessageStatus.pendingAccept);
    }
    return message.copyWith(
      status: MessageStatus.failed,
      errorMessage: _lastError ?? '对方暂不可达，请确认设备在线或检查防火墙',
    );
  }

  Future<void> acceptFile(ChatMessage message) async {
    final transferId = message.transferId;
    if (transferId == null || transferId.isEmpty) return;

    final conn = _connections[message.peerId];
    if (conn == null || conn.socket.readyState != WebSocket.open) {
      onIncomingOfferCancelled?.call(message.peerId, message.id);
      return;
    }

    final incoming = _IncomingTransfer(
      transferId: transferId,
      messageId: message.id,
      peerId: message.peerId,
      fileName: message.fileName ?? 'file',
      fileSize: message.fileSize ?? 0,
      mimeType: message.mimeType ?? 'application/octet-stream',
      downloadToken: message.downloadToken ?? '',
    );
    _incomingTransfers[transferId] = incoming;

    onMessageUpdated?.call(
      message.peerId,
      message.id,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    if (conn.isOutbound) {
      // We initiated the TCP/WS connection, so we can pull directly via HTTP GET.
      conn.sendJson({
        'type': 'file_accept',
        'transferId': transferId,
        'messageId': message.id,
        'mode': 'pull',
      });
      unawaited(_downloadPullFile(conn, incoming));
    } else {
      // Sender initiated the connection (e.g., sender behind double-NAT).
      // Ask sender to push via HTTP POST to our reachable HTTP server!
      final pushToken = _uuid.v4();
      incoming.pushToken = pushToken;
      incoming.pushStartTimer = Timer(const Duration(seconds: 6), () {
        if (incoming.started || incoming.cancelled || incoming.completed) {
          return;
        }
        _incomingTransfers.remove(transferId);
        incoming.cancelled = true;
        onIncomingOfferCancelled?.call(incoming.peerId, incoming.messageId);
        unawaited(_checkSocketAlive(conn).then((alive) {
          if (!alive) {
            return _dropConnection(conn.peerId, notify: true);
          }
          return null;
        }));
      });
      conn.sendJson({
        'type': 'file_accept',
        'transferId': transferId,
        'messageId': message.id,
        'mode': 'push',
        'pushToken': pushToken,
      });
    }
  }

  Future<void> _downloadPullFile(
    _PeerConnection conn,
    _IncomingTransfer incoming,
  ) async {
    await _saveDirectory.create(recursive: true);
    final finalTarget = await uniqueFilePath(_saveDirectory, incoming.fileName);
    final partFile = File('${finalTarget.path}.part');
    incoming.partFile = partFile;

    final client = createPinnedHttpClient(
      expectedFingerprint: conn.peerCertFingerprint.isNotEmpty
          ? conn.peerCertFingerprint
          : null,
      connectionTimeout: const Duration(seconds: 10),
    );
    incoming.activeDownloadClient = client;

    IOSink? sink;
    final startMs = DateTime.now().millisecondsSinceEpoch;
    var received = 0;
    var lastEmitMs = startMs;

    try {
      if (debugForceWsFileFallback) {
        throw const HttpException('debug_force_ws_fallback');
      }
      final uri = Uri(
        scheme: 'https',
        host: conn.remoteIp,
        port: conn.remotePort,
        path: '/api/v1/files/download/${incoming.transferId}',
        queryParameters: {'token': incoming.downloadToken},
      );
      final req = await client.getUrl(uri);
      final resp = await req.close();
      if (resp.statusCode == HttpStatus.forbidden) {
        await resp.drain<void>();
        await _deleteIfExists(partFile);
        _incomingTransfers.remove(incoming.transferId);
        incoming.cancelled = true;
        onIncomingOfferCancelled?.call(incoming.peerId, incoming.messageId);
        return;
      }
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${resp.statusCode}');
      }
      incoming.started = true;

      sink = partFile.openWrite();
      await for (final chunk in resp) {
        if (incoming.cancelled) {
          throw const HttpException('Transfer cancelled');
        }
        sink.add(chunk);
        received += chunk.length;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastEmitMs >= 150) {
          final elapsedSec = ((nowMs - startMs) / 1000).clamp(0.001, 1e9);
          final speed = received / elapsedSec;
          onMessageUpdated?.call(
            incoming.peerId,
            incoming.messageId,
            status: MessageStatus.transferring,
            transferredBytes: received,
            speedBytesPerSec: speed,
          );
          conn.sendJson({
            'type': 'file_progress',
            'transferId': incoming.transferId,
            'messageId': incoming.messageId,
            'transferredBytes': received,
            'speedBytesPerSec': speed,
          });
          lastEmitMs = nowMs;
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      await partFile.rename(finalTarget.path);
      final savedPublic = await _persistIfNeeded(
        finalTarget.path,
        p.basename(finalTarget.path),
        incoming.mimeType,
      );

      incoming.completed = true;
      _incomingTransfers.remove(incoming.transferId);

      onMessageUpdated?.call(
        incoming.peerId,
        incoming.messageId,
        status: MessageStatus.completed,
        transferredBytes: received,
        speedBytesPerSec: 0,
        localPath: finalTarget.path,
        contentUri: savedPublic?.contentUri,
        displayPath: savedPublic?.displayPath ?? finalTarget.path,
        clearError: true,
      );

      conn.sendJson({
        'type': 'file_complete',
        'transferId': incoming.transferId,
        'messageId': incoming.messageId,
        'transferredBytes': received,
      });
    } catch (e) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      await _deleteIfExists(partFile);
      if (received == 0 &&
          !incoming.cancelled &&
          !incoming.wsFallbackTried &&
          conn.socket.readyState == WebSocket.open) {
        incoming.wsFallbackTried = true;
        conn.sendJson({
          'type': 'file_accept',
          'transferId': incoming.transferId,
          'messageId': incoming.messageId,
          'mode': 'ws_stream',
        });
        return;
      }
      _incomingTransfers.remove(incoming.transferId);
      if (!incoming.cancelled) {
        onMessageUpdated?.call(
          incoming.peerId,
          incoming.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '下载失败：$e',
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _uploadPushFile(
    _PeerConnection conn,
    _OutgoingOffer offer,
    String pushToken,
  ) async {
    offer.acceptedOrTerminal = true;
    final file = File(offer.filePath);
    if (!await file.exists()) {
      _outgoingOffers.remove(offer.transferId);
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.failed,
        errorMessage: '源文件不存在或已被移动',
      );
      return;
    }

    final actualSize = await file.length();
    final client = createPinnedHttpClient(
      expectedFingerprint: conn.peerCertFingerprint.isNotEmpty
          ? conn.peerCertFingerprint
          : null,
      connectionTimeout: const Duration(seconds: 10),
    );
    offer.activeUploadClient = client;

    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final startMs = DateTime.now().millisecondsSinceEpoch;
    var sent = 0;
    var lastEmitMs = startMs;

    try {
      if (debugForceWsFileFallback) {
        throw const HttpException('debug_force_ws_fallback');
      }
      final uri = Uri(
        scheme: 'https',
        host: conn.remoteIp,
        port: conn.remotePort,
        path: '/api/v1/files/upload/${offer.transferId}',
        queryParameters: {'token': pushToken},
      );
      final req = await client.postUrl(uri);
      req.bufferOutput = false;
      req.contentLength = actualSize;
      req.headers.set(HttpHeaders.contentTypeHeader, offer.mimeType);

      final trackedStream = file.openRead().map((chunk) {
        if (offer.cancelled) {
          throw const HttpException('Transfer cancelled');
        }
        sent += chunk.length;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastEmitMs >= 150) {
          final elapsedSec = ((nowMs - startMs) / 1000).clamp(0.001, 1e9);
          onMessageUpdated?.call(
            offer.peerId,
            offer.messageId,
            status: MessageStatus.transferring,
            transferredBytes: sent,
            speedBytesPerSec: sent / elapsedSec,
          );
          lastEmitMs = nowMs;
        }
        return chunk;
      });

      await req.addStream(trackedStream);
      final resp = await req.close();
      await resp.drain<void>();
      if (resp.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${resp.statusCode}');
      }

      offer.completed = true;
      _outgoingOffers.remove(offer.transferId);
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.completed,
        transferredBytes: actualSize,
        speedBytesPerSec: 0,
        clearError: true,
      );
    } catch (e) {
      if (!offer.cancelled &&
          !offer.completed &&
          !offer.wsFallbackTried &&
          conn.socket.readyState == WebSocket.open) {
        offer.wsFallbackTried = true;
        client.close(force: true);
        await _streamFileOverWebSocket(conn, offer);
        return;
      }
      _outgoingOffers.remove(offer.transferId);
      if (!offer.cancelled) {
        onMessageUpdated?.call(
          offer.peerId,
          offer.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '上传失败：$e',
        );
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _waitForWsAck(String transferId) {
    final prev = _pendingWsChunkAcks.remove(transferId);
    if (prev != null && !prev.isCompleted) prev.complete(false);
    final completer = Completer<bool>();
    _pendingWsChunkAcks[transferId] = completer;
    return completer.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        if (_pendingWsChunkAcks[transferId] == completer) {
          _pendingWsChunkAcks.remove(transferId);
        }
        return false;
      },
    );
  }

  Future<void> _streamFileOverWebSocket(
    _PeerConnection conn,
    _OutgoingOffer offer,
  ) async {
    final file = File(offer.filePath);
    if (!await file.exists()) {
      _outgoingOffers.remove(offer.transferId);
      onMessageUpdated?.call(
        offer.peerId,
        offer.messageId,
        status: MessageStatus.failed,
        errorMessage: '源文件不存在或已被移动',
      );
      return;
    }

    final actualSize = await file.length();
    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final startMs = DateTime.now().millisecondsSinceEpoch;
    var lastEmitMs = startMs;
    var sent = 0;
    var seq = 0;

    try {
      conn.sendJson({
        'type': 'file_ws_start',
        'transferId': offer.transferId,
        'messageId': offer.messageId,
        'fileSize': actualSize,
      });

      await for (final chunk in file.openRead()) {
        var offset = 0;
        while (offset < chunk.length) {
          if (offer.cancelled || conn.socket.readyState != WebSocket.open) {
            throw const HttpException('Transfer cancelled or disconnected');
          }
          final end = (offset + _wsFileChunkSize <= chunk.length)
              ? offset + _wsFileChunkSize
              : chunk.length;
          final slice = chunk.sublist(offset, end);
          offset = end;
          seq++;
          final needAck = (seq % _wsAckInterval == 0);
          final ackFuture = needAck ? _waitForWsAck(offer.transferId) : null;
          conn.sendJson({
            'type': 'file_ws_chunk',
            'transferId': offer.transferId,
            'seq': seq,
            'data': base64Encode(slice),
            'needAck': needAck,
          });
          sent += slice.length;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          if (nowMs - lastEmitMs >= 150) {
            final elapsedSec = ((nowMs - startMs) / 1000).clamp(0.001, 1e9);
            onMessageUpdated?.call(
              offer.peerId,
              offer.messageId,
              status: MessageStatus.transferring,
              transferredBytes: sent,
              speedBytesPerSec: sent / elapsedSec,
            );
            lastEmitMs = nowMs;
          }
          if (ackFuture != null && !await ackFuture) {
            throw const HttpException('接收确认超时');
          }
        }
      }

      if (offer.cancelled || conn.socket.readyState != WebSocket.open) {
        throw const HttpException('Transfer cancelled or disconnected');
      }
      final finalAckFuture = _waitForWsAck(offer.transferId);
      conn.sendJson({
        'type': 'file_ws_end',
        'transferId': offer.transferId,
        'messageId': offer.messageId,
        'transferredBytes': sent,
      });
      await finalAckFuture;

      if (!offer.cancelled && !offer.completed) {
        offer.completed = true;
        _outgoingOffers.remove(offer.transferId);
        onMessageUpdated?.call(
          offer.peerId,
          offer.messageId,
          status: MessageStatus.completed,
          transferredBytes: actualSize,
          speedBytesPerSec: 0,
          clearError: true,
        );
      }
    } catch (e) {
      _pendingWsChunkAcks.remove(offer.transferId);
      _outgoingOffers.remove(offer.transferId);
      if (conn.socket.readyState == WebSocket.open) {
        try {
          conn.sendJson({
            'type': 'file_ws_error',
            'transferId': offer.transferId,
            'error': '发送中断：$e',
          });
        } catch (_) {}
      }
      if (!offer.cancelled && !offer.completed) {
        onMessageUpdated?.call(
          offer.peerId,
          offer.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '发送失败：$e',
        );
      }
    }
  }

  Future<void> _failIncomingWsTransfer(
    _PeerConnection conn,
    _IncomingTransfer incoming,
    String errorMessage,
  ) async {
    incoming.cancelled = true;
    incoming.pushStartTimer?.cancel();
    incoming.pushStartTimer = null;
    final sink = incoming.wsSink;
    incoming.wsSink = null;
    if (sink != null) {
      try {
        await sink.close();
      } catch (_) {}
    }
    await _deleteIfExists(incoming.partFile);
    _incomingTransfers.remove(incoming.transferId);
    onMessageUpdated?.call(
      incoming.peerId,
      incoming.messageId,
      status: MessageStatus.failed,
      speedBytesPerSec: 0,
      errorMessage: errorMessage,
    );
    if (conn.socket.readyState == WebSocket.open) {
      try {
        conn.sendJson({
          'type': 'file_cancel',
          'transferId': incoming.transferId,
          'messageId': incoming.messageId,
        });
      } catch (_) {}
    }
  }

  void rejectFile(ChatMessage message) {
    final transferId = message.transferId;
    if (transferId != null) {
      final incoming = _incomingTransfers.remove(transferId);
      incoming?.pushStartTimer?.cancel();
      incoming?.pushStartTimer = null;
    }
    _connections[message.peerId]?.sendJson({
      'type': 'file_reject',
      'transferId': transferId,
      'messageId': message.id,
    });
    onMessageUpdated?.call(
      message.peerId,
      message.id,
      status: MessageStatus.rejected,
      speedBytesPerSec: 0,
    );
  }

  void cancelTransfer(ChatMessage message) {
    final transferId = message.transferId;
    if (transferId != null) {
      final ack = _pendingWsChunkAcks.remove(transferId);
      if (ack != null && !ack.isCompleted) ack.complete(false);
      final offer = _outgoingOffers.remove(transferId);
      if (offer != null) {
        offer.acceptedOrTerminal = true;
        offer.cancelled = true;
        offer.activeUploadClient?.close(force: true);
      }
      final incoming = _incomingTransfers.remove(transferId);
      if (incoming != null) {
        incoming.cancelled = true;
        incoming.pushStartTimer?.cancel();
        incoming.pushStartTimer = null;
        incoming.activeDownloadClient?.close(force: true);
        incoming.wsQueue = incoming.wsQueue.then((_) async {
          final sink = incoming.wsSink;
          incoming.wsSink = null;
          if (sink != null) {
            try {
              await sink.close();
            } catch (_) {}
          }
          await _deleteIfExists(incoming.partFile);
        });
      }
    }
    _connections[message.peerId]?.sendJson({
      'type': 'file_cancel',
      'transferId': transferId,
      'messageId': message.id,
    });
    onMessageUpdated?.call(
      message.peerId,
      message.id,
      status: MessageStatus.cancelled,
      speedBytesPerSec: 0,
    );
  }

  Future<bool> _trySendRecallOnSocket(
    _PeerConnection conn,
    ChatMessage message,
  ) async {
    final completer = Completer<bool>();
    _pendingRecallAcks[message.id] = completer;
    try {
      conn.sendJson({
        'type': 'recall',
        'messageId': message.id,
        'transferId': message.transferId ?? '',
        'senderId': _localInfo.id,
      });
      return await completer.future.timeout(
        const Duration(milliseconds: 3500),
        onTimeout: () {
          _pendingRecallAcks.remove(message.id);
          return false;
        },
      );
    } catch (_) {
      _pendingRecallAcks.remove(message.id);
      return false;
    }
  }

  Future<bool> recallMessage(PeerDevice peer, ChatMessage message) async {
    final transferId = message.transferId;
    if (transferId != null && transferId.isNotEmpty) {
      final ack = _pendingWsChunkAcks.remove(transferId);
      if (ack != null && !ack.isCompleted) ack.complete(false);
      final offer = _outgoingOffers.remove(transferId);
      if (offer != null) {
        offer.acceptedOrTerminal = true;
        offer.cancelled = true;
        offer.activeUploadClient?.close(force: true);
      }
    }

    final existing = _connections[peer.id];
    if (existing != null && existing.socket.readyState == WebSocket.open) {
      if (await _trySendRecallOnSocket(existing, message)) {
        return true;
      }
      if (await _checkSocketAlive(existing)) {
        return true;
      }
      await _dropConnection(peer.id, notify: false);
    }

    await connectToPeer(
      peer.ip,
      peer.port,
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      sourceHint: peer.discoverySource,
    );
    final fresh = _connections[peer.id];
    if (fresh != null && fresh.socket.readyState == WebSocket.open) {
      if (await _trySendRecallOnSocket(fresh, message)) {
        return true;
      }
      if (await _checkSocketAlive(fresh)) {
        return true;
      }
    }

    return _sendHttpRecallFallback(peer, message);
  }

  Future<bool> _sendHttpRecallFallback(
    PeerDevice peer,
    ChatMessage message,
  ) async {
    final client = createPinnedHttpClient(
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      connectionTimeout: const Duration(seconds: 4),
    );
    try {
      final uri = Uri.parse('https://${peer.ip}:${peer.port}/api/v1/recall');
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 4));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'senderId': _localInfo.id,
        'messageId': message.id,
        'transferId': message.transferId ?? '',
      }));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      await resp.drain<void>();
      return resp.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _deleteIfExists(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

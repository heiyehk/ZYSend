import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/format_utils.dart';
import '../core/platform_bridge.dart';
import '../core/subnet_utils.dart';
import '../core/tls_certificate.dart';
import '../models/chat_message.dart';
import '../models/device.dart';
import '../models/message_group.dart';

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
    this.capabilities = const <String>{},
  });

  final String peerId;
  final WebSocket socket;
  final bool isOutbound;
  String remoteIp;
  int remotePort;
  LocalDeviceInfo peerInfo;
  String peerCertFingerprint;
  final Set<String> capabilities;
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
    this.groupId,
    this.groupName,
  });

  final String transferId;
  final String messageId;
  final String peerId;
  final String filePath;
  final String fileName;
  final int fileSize;
  final String mimeType;
  final String downloadToken;
  final String? groupId;
  final String? groupName;
  final List<VoidCallback> activeCancels = [];
  bool acceptedOrTerminal = false;
  bool rangeStarted = false;
  bool wsFallbackTried = false;
  bool cancelled = false;
  bool completed = false;
}

enum _RangeOutcome {
  completed,
  expired,
  fallbackToSingle,
  fallbackToWs,
  failed,
}

class _PooledHttpClient {
  _PooledHttpClient(this.client, this.fingerprint);

  final HttpClient client;
  final String fingerprint;
}

class _WsWindowState {
  int ackedSeq = 0;
  Completer<bool>? waiter;

  void advance(int seq) {
    if (seq > ackedSeq) {
      ackedSeq = seq;
    }
    final w = waiter;
    if (w != null && !w.isCompleted) {
      waiter = null;
      w.complete(true);
    }
  }

  void fail() {
    final w = waiter;
    if (w != null && !w.isCompleted) {
      waiter = null;
      w.complete(false);
    }
  }
}

class _BufferedFileWriter {
  _BufferedFileWriter._(this._raf, int bufferSize)
      : _buffer = Uint8List(bufferSize);

  static Future<_BufferedFileWriter> open(
    File file, {
    int bufferSize = 512 * 1024,
  }) async {
    final raf = await file.open(mode: FileMode.write);
    return _BufferedFileWriter._(raf, bufferSize);
  }

  final RandomAccessFile _raf;
  final Uint8List _buffer;
  int _offset = 0;
  bool _closed = false;

  Future<void> write(List<int> data) async {
    if (_closed || data.isEmpty) return;
    if (_offset == 0 && data.length >= _buffer.length) {
      await _raf.writeFrom(data);
      return;
    }
    var srcOffset = 0;
    while (srcOffset < data.length) {
      final space = _buffer.length - _offset;
      final remaining = data.length - srcOffset;
      final toCopy = remaining < space ? remaining : space;
      _buffer.setRange(_offset, _offset + toCopy, data, srcOffset);
      _offset += toCopy;
      srcOffset += toCopy;
      if (_offset == _buffer.length) {
        await _raf.writeFrom(_buffer);
        _offset = 0;
      }
    }
  }

  Future<void> flush() async {
    if (_closed) return;
    if (_offset > 0) {
      await _raf.writeFrom(_buffer, 0, _offset);
      _offset = 0;
    }
    await _raf.flush();
  }

  Future<void> close({bool flushToDisk = true}) async {
    if (_closed) return;
    _closed = true;
    try {
      if (flushToDisk) {
        if (_offset > 0) {
          await _raf.writeFrom(_buffer, 0, _offset);
          _offset = 0;
        }
        await _raf.flush();
      }
    } finally {
      await _raf.close();
    }
  }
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
  final List<VoidCallback> activeCancels = [];
  File? partFile;
  bool wsFallbackTried = false;
  int? wsStreamId;
  File? wsFinalTarget;
  _BufferedFileWriter? wsWriter;
  int wsReceivedBytes = 0;
  int wsStartMs = 0;
  int wsLastEmitMs = 0;
  Future<void> wsQueue = Future<void>.value();
  bool cancelled = false;
  bool completed = false;
  bool started = false;
  Timer? pushStartTimer;
}

class _ProgressReporter {
  _ProgressReporter({
    required this.peerId,
    required this.messageId,
    required this.onEmit,
    this.transferId,
    this.conn,
  }) : _startMs = DateTime.now().millisecondsSinceEpoch {
    _lastEmitMs = _startMs;
  }

  final String peerId;
  final String messageId;
  final String? transferId;
  final _PeerConnection? conn;
  final void Function(
    String peerId,
    String messageId, {
    MessageStatus? status,
    int? transferredBytes,
    double? speedBytesPerSec,
  })? onEmit;

  final int _startMs;
  late int _lastEmitMs;
  int bytes = 0;

  void add(int delta) {
    bytes += delta;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastEmitMs < 150) return;
    _lastEmitMs = nowMs;
    final speed = bytes / ((nowMs - _startMs) / 1000).clamp(0.001, 1e9);
    onEmit?.call(
      peerId,
      messageId,
      status: MessageStatus.transferring,
      transferredBytes: bytes,
      speedBytesPerSec: speed,
    );
    if (transferId != null) {
      conn?.sendJson({
        'type': 'file_progress',
        'transferId': transferId,
        'messageId': messageId,
        'transferredBytes': bytes,
        'speedBytesPerSec': speed,
      });
    }
  }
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
    bool clearLocalPath,
  })? onMessageUpdated;

  HttpServer? _server;
  final Map<String, _PeerConnection> _connections = {};
  final Map<String, Future<void>> _connecting = {};
  final Map<String, Completer<bool>> _pendingPings = {};
  final Map<String, Completer<bool>> _pendingTextAcks = {};
  final Map<String, Completer<bool>> _pendingFileOfferAcks = {};
  final Map<String, Completer<bool>> _pendingRecallAcks = {};
  final Map<String, Completer<bool>> _pendingWsChunkAcks = {};
  final Map<String, _WsWindowState> _wsWindowStates = {};
  final Map<String, _IncomingTransfer> _wsBinaryStreams = {};
  final Map<String, _PooledHttpClient> _peerHttpClients = {};
  final Map<String, _OutgoingOffer> _outgoingOffers = {};
  final Map<String, _IncomingTransfer> _incomingTransfers = {};
  int _nextWsStreamId = 0;
  String? _lastError;

  @visibleForTesting
  bool debugForceWsFileFallback = false;

  @visibleForTesting
  int debugParallelRangeMinSize = _parallelRangeDefaultMinSize;

  @visibleForTesting
  int? debugAbortRangeAfterBytes;

  @visibleForTesting
  bool debugDisableCapabilities = false;

  static const List<String> _localCapabilities = [
    'range_download',
    'ws_binary_v2',
  ];
  static const int _fileIoChunkSize = 512 * 1024;
  static const int _parallelRangeDefaultMinSize = 16 * 1024 * 1024;
  static const int _parallelRangeMaxStreams = 4;

  static const int _wsFileChunkSize = 48 * 1024;
  static const int _wsAckInterval = 8;

  static const int _wsBinaryMagic0 = 0x5A; // 'Z'
  static const int _wsBinaryMagic1 = 0x59; // 'Y'
  static const int _wsBinaryVersion = 0x01;
  static const int _wsBinaryHeaderBytes = 12;
  static const int _wsBinaryChunkSize = 256 * 1024;
  static const int _wsWindowBytes = 4 * 1024 * 1024;
  static const int _wsBinaryAckEveryChunks = 4;

  List<String> get _advertisedCapabilities =>
      debugDisableCapabilities ? const <String>[] : _localCapabilities;

  HttpClient _acquirePeerHttpClient(
    String peerId,
    String fingerprint, {
    Duration connectionTimeout = const Duration(seconds: 10),
  }) {
    final normalizedFp = fingerprint.toUpperCase();
    final existing = _peerHttpClients[peerId];
    if (existing != null && existing.fingerprint == normalizedFp) {
      return existing.client;
    }
    if (existing != null) {
      try {
        existing.client.close(force: true);
      } catch (_) {}
    }
    final client = createPinnedHttpClient(
      expectedFingerprint: normalizedFp.isNotEmpty ? normalizedFp : null,
      connectionTimeout: connectionTimeout,
      maxConnectionsPerHost: 6,
    );
    _peerHttpClients[peerId] = _PooledHttpClient(client, normalizedFp);
    return client;
  }

  void _evictPeerHttpClient(String peerId) {
    final pooled = _peerHttpClients.remove(peerId);
    if (pooled != null) {
      try {
        pooled.client.close(force: true);
      } catch (_) {}
    }
  }

  void _runCancelCallbacks(List<VoidCallback> callbacks) {
    if (callbacks.isEmpty) return;
    final snapshot = List<VoidCallback>.of(callbacks);
    callbacks.clear();
    for (final cb in snapshot) {
      try {
        cb();
      } catch (_) {}
    }
  }

  bool _isRetryableHttpError(Object error) {
    if (error is HttpException) {
      final msg = error.message;
      if (msg == 'Transfer cancelled' ||
          msg == 'debug_abort_range' ||
          msg == 'debug_force_ws_fallback' ||
          msg == 'Range overflow' ||
          msg.startsWith('HTTP ') ||
          msg.startsWith('Range incomplete')) {
        return false;
      }
      return true;
    }
    return error is SocketException || error is HandshakeException;
  }

  Future<void> _discardResponse(HttpClientResponse resp) async {
    try {
      final sub = resp.listen((_) {}, onError: (_) {});
      await sub.cancel();
    } catch (_) {}
  }

  Future<void> _consumeResponseStream(
    HttpClientResponse resp,
    List<VoidCallback> cancelRegistry, {
    List<VoidCallback>? extraCancelRegistry,
    required FutureOr<void> Function(List<int> chunk) onChunk,
    required bool Function() isCancelled,
  }) async {
    if (isCancelled()) {
      unawaited(_discardResponse(resp));
      throw const HttpException('Transfer cancelled');
    }
    final done = Completer<void>();
    var closed = false;
    late StreamSubscription<List<int>> sub;

    void fail(Object error, StackTrace stackTrace) {
      if (closed) return;
      closed = true;
      unawaited(sub.cancel().catchError((_) {}));
      if (!done.isCompleted) {
        done.completeError(error, stackTrace);
      }
    }

    void cancelAction() {
      fail(const HttpException('Transfer cancelled'), StackTrace.current);
    }

    sub = resp.listen(
      (chunk) {
        if (closed) return;
        if (isCancelled()) {
          cancelAction();
          return;
        }
        try {
          final result = onChunk(chunk);
          if (result is Future<void>) {
            sub.pause();
            result.then(
              (_) {
                if (!closed) sub.resume();
              },
              onError: fail,
            );
          }
        } catch (e, st) {
          fail(e, st);
        }
      },
      onError: fail,
      onDone: () {
        closed = true;
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );

    cancelRegistry.add(cancelAction);
    extraCancelRegistry?.add(cancelAction);
    try {
      await done.future;
    } finally {
      cancelRegistry.remove(cancelAction);
      extraCancelRegistry?.remove(cancelAction);
    }
  }

  void _notifySenderTransferFailed(
    _PeerConnection? conn,
    _IncomingTransfer incoming,
    Object error,
  ) {
    if (conn != null && conn.socket.readyState == WebSocket.open) {
      conn.sendJson({
        'type': 'file_cancel',
        'transferId': incoming.transferId,
        'messageId': incoming.messageId,
        'reason': 'transfer_failed',
        'error': '对方接收失败：$error',
      });
    }
  }

  Stream<Uint8List> _openChunkedFileStream(
    File file, {
    int start = 0,
    int? end,
    int chunkSize = _fileIoChunkSize,
    bool Function()? isCancelled,
  }) async* {
    final raf = await file.open(mode: FileMode.read);
    try {
      if (start > 0) {
        await raf.setPosition(start);
      }
      int? remaining = end != null ? math.max(0, end - start) : null;
      while (remaining == null || remaining > 0) {
        if (isCancelled?.call() == true) {
          throw const HttpException('Transfer cancelled');
        }
        final toRead = remaining == null ? chunkSize : math.min(chunkSize, remaining);
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;
        if (remaining != null) {
          remaining -= chunk.length;
        }
        yield chunk;
      }
    } finally {
      await raf.close();
    }
  }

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
        _wsWindowStates.remove(offer.transferId)?.fail();
      }
    }
    _wsBinaryStreams.removeWhere((_, transfer) => transfer.peerId == peerId);
    _evictPeerHttpClient(peerId);
  }

  void _disposeOutgoing(_OutgoingOffer offer) {
    offer.cancelled = true;
    offer.acceptedOrTerminal = true;
    _runCancelCallbacks(offer.activeCancels);
    final ack = _pendingWsChunkAcks.remove(offer.transferId);
    if (ack != null && !ack.isCompleted) ack.complete(false);
    _wsWindowStates.remove(offer.transferId)?.fail();
    final offerAck = _pendingFileOfferAcks.remove(offer.transferId);
    if (offerAck != null && !offerAck.isCompleted) offerAck.complete(false);
  }

  Future<void> _closeIncomingSinkAndPart(
    _IncomingTransfer incoming, {
    bool flushToDisk = false,
  }) async {
    final streamId = incoming.wsStreamId;
    if (streamId != null) {
      incoming.wsStreamId = null;
      _wsBinaryStreams.remove('${incoming.peerId}:$streamId');
    }
    final writer = incoming.wsWriter;
    incoming.wsWriter = null;
    if (writer != null) {
      try {
        await writer.close(flushToDisk: flushToDisk);
      } catch (_) {}
    }
    await _deleteIfExists(incoming.partFile);
  }

  void _disposeIncoming(
    _IncomingTransfer incoming, {
    bool queueCleanup = true,
  }) {
    incoming.cancelled = true;
    incoming.pushStartTimer?.cancel();
    incoming.pushStartTimer = null;
    final streamId = incoming.wsStreamId;
    if (streamId != null) {
      incoming.wsStreamId = null;
      _wsBinaryStreams.remove('${incoming.peerId}:$streamId');
    }
    _runCancelCallbacks(incoming.activeCancels);
    if (queueCleanup) {
      incoming.wsQueue =
          incoming.wsQueue.then((_) => _closeIncomingSinkAndPart(incoming));
    }
  }

  /// Fails pending/in-flight transfers for [peerId] when the connection drops.
  void _failPendingTransfersForPeer(String peerId) {
    final staleOffers = _outgoingOffers.values
        .where((o) => o.peerId == peerId && !o.completed && !o.cancelled)
        .toList();
    for (final offer in staleOffers) {
      _outgoingOffers.remove(offer.transferId);
      _disposeOutgoing(offer);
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
      _disposeIncoming(incoming);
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
    if (incoming != null) _disposeIncoming(incoming);
  }

  Future<bool> _checkSocketAlive(_PeerConnection conn) async {
    final existing = _pendingPings[conn.peerId];
    if (existing != null && !existing.isCompleted) {
      return existing.future;
    }
    final completer = Completer<bool>();
    _pendingPings[conn.peerId] = completer;
    try {
      conn.sendJson({'type': 'ping'});
      return await completer.future.timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () {
          if (identical(_pendingPings[conn.peerId], completer)) {
            _pendingPings.remove(conn.peerId);
          }
          if (!completer.isCompleted) completer.complete(false);
          return false;
        },
      );
    } catch (_) {
      if (identical(_pendingPings[conn.peerId], completer)) {
        _pendingPings.remove(conn.peerId);
      }
      if (!completer.isCompleted) completer.complete(false);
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
        await _dropConnection(peerId, notify: true, onlyIf: conn);
      }
    }
  }

  Future<void> _dropConnection(
    String peerId, {
    required bool notify,
    _PeerConnection? onlyIf,
  }) async {
    final current = _connections[peerId];
    if (current == null) return;
    if (onlyIf != null && !identical(current, onlyIf)) return;
    _cleanupPeerWaiters(peerId);
    _connections.remove(peerId);
    current.superseded = true;
    await current.close(reason: 'stale');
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
    final pooled = _peerHttpClients.values.toList();
    _peerHttpClients.clear();
    for (final entry in pooled) {
      try {
        entry.client.close(force: true);
      } catch (_) {}
    }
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

    for (final state in _wsWindowStates.values) {
      state.fail();
    }
    _wsWindowStates.clear();
    _wsBinaryStreams.clear();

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
      _runCancelCallbacks(offer.activeCancels);
    }
    _outgoingOffers.clear();

    for (final transfer in _incomingTransfers.values) {
      transfer.cancelled = true;
      transfer.pushStartTimer?.cancel();
      transfer.pushStartTimer = null;
      _runCancelCallbacks(transfer.activeCancels);
      await transfer.wsQueue.catchError((_) {});
      final writer = transfer.wsWriter;
      transfer.wsWriter = null;
      if (writer != null) {
        try {
          await writer.close(flushToDisk: false);
        } catch (_) {}
      }
      await _deleteIfExists(transfer.partFile);
    }
    _incomingTransfers.clear();

    final pooled = _peerHttpClients.values.toList();
    _peerHttpClients.clear();
    for (final entry in pooled) {
      try {
        entry.client.close(force: true);
      } catch (_) {}
    }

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
      final groupMeta = _parseGroupMeta(decoded);
      onIncomingMessage?.call(
        ChatMessage(
          id: msgId,
          peerId: peerId,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
          status: MessageStatus.delivered,
          text: text,
          groupId: groupMeta.groupId,
          groupName: groupMeta.groupName,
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
    request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    request.response.headers.set(HttpHeaders.contentTypeHeader, offer.mimeType);
    request.response.headers.set(
      'content-disposition',
      "attachment; filename=\"${Uri.encodeComponent(offer.fileName)}\"",
    );

    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
    int rangeStart = 0;
    int rangeEnd = actualSize > 0 ? actualSize - 1 : -1;
    var isPartial = false;

    if (rangeHeader != null && actualSize > 0) {
      final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rangeHeader.trim());
      if (match != null) {
        final parsedStart = int.tryParse(match.group(1)!);
        final endGroup = match.group(2)!;
        final parsedEnd =
            endGroup.isEmpty ? actualSize - 1 : int.tryParse(endGroup);
        if (parsedStart == null ||
            parsedEnd == null ||
            parsedStart < 0 ||
            parsedStart >= actualSize ||
            parsedEnd < parsedStart) {
          request.response
            ..statusCode = HttpStatus.requestedRangeNotSatisfiable
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$actualSize');
          await request.response.close();
          return;
        }
        rangeStart = parsedStart;
        rangeEnd = math.min(parsedEnd, actualSize - 1);
        isPartial = true;
      }
    }

    if (isPartial) {
      final length = rangeEnd - rangeStart + 1;
      request.response
        ..statusCode = HttpStatus.partialContent
        ..bufferOutput = false
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $rangeStart-$rangeEnd/$actualSize',
        )
        ..contentLength = length;
      if (!offer.rangeStarted) {
        offer.rangeStarted = true;
        onMessageUpdated?.call(
          offer.peerId,
          offer.messageId,
          status: MessageStatus.transferring,
          transferredBytes: 0,
          speedBytesPerSec: 0,
          clearError: true,
        );
      }
      try {
        final stream = _openChunkedFileStream(
          file,
          start: rangeStart,
          end: rangeEnd + 1,
          isCancelled: () => offer.cancelled,
        );
        await request.response.addStream(stream);
        await request.response.close();
      } catch (e) {
        // Always close the response so cancelled Range streams don't linger.
      } finally {
        try {
          await request.response.close();
        } catch (_) {}
      }
      return;
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..bufferOutput = false
      ..contentLength = actualSize;

    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final reporter = _ProgressReporter(
      peerId: offer.peerId,
      messageId: offer.messageId,
      onEmit: onMessageUpdated,
    );

    try {
      final trackedStream = _openChunkedFileStream(
        file,
        isCancelled: () => offer.cancelled,
      ).map((chunk) {
        reporter.add(chunk.length);
        return chunk;
      });
      await request.response.addStream(trackedStream);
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

    final writer = await _BufferedFileWriter.open(
      partFile,
      bufferSize: _fileIoChunkSize,
    );
    final reporter = _ProgressReporter(
      peerId: incoming.peerId,
      messageId: incoming.messageId,
      transferId: transferId,
      conn: _connections[incoming.peerId],
      onEmit: onMessageUpdated,
    );

    try {
      await for (final chunk in request) {
        if (incoming.cancelled) {
          throw const HttpException('Transfer cancelled');
        }
        await writer.write(chunk);
        reporter.add(chunk.length);
      }
      final received = reporter.bytes;
      await writer.close(flushToDisk: true);

      await partFile.rename(finalTarget.path);
      final savedPublic = await _persistIfNeeded(
        finalTarget.path,
        p.basename(finalTarget.path),
        incoming.mimeType,
      );

      final effectiveLocalPath = savedPublic?.sourceDeleted == true
          ? savedPublic?.localPath
          : finalTarget.path;
      final shouldClearLocalPath = savedPublic?.sourceDeleted == true &&
          (effectiveLocalPath == null || effectiveLocalPath.isEmpty);

      incoming.completed = true;
      _incomingTransfers.remove(transferId);

      onMessageUpdated?.call(
        incoming.peerId,
        incoming.messageId,
        status: MessageStatus.completed,
        transferredBytes: received,
        speedBytesPerSec: 0,
        localPath: effectiveLocalPath,
        contentUri: savedPublic?.contentUri,
        displayPath: savedPublic?.displayPath ?? finalTarget.path,
        clearError: true,
        clearLocalPath: shouldClearLocalPath,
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
      final received = reporter.bytes;
      try {
        await writer.close(flushToDisk: false);
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      if (incoming.cancelled || incoming.wsFallbackTried || received > 0) {
        _incomingTransfers.remove(transferId);
      }
      if (!incoming.cancelled && (received > 0 || incoming.wsFallbackTried)) {
        _notifySenderTransferFailed(_connections[incoming.peerId], incoming, e);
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
        'capabilities': _advertisedCapabilities,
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
        if (rawData is List<int>) {
          final conn = boundConn;
          if (conn != null && !conn.superseded) {
            _handleWsBinaryFrame(conn, rawData);
          }
          return;
        }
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

          final rawCaps = data['capabilities'];
          final peerCapabilities = rawCaps is List
              ? rawCaps.whereType<String>().toSet()
              : const <String>{};
          boundConn = _PeerConnection(
            peerId: info.id,
            socket: ws,
            isOutbound: isOutbound,
            remoteIp: remoteIp,
            remotePort: effectivePort,
            peerInfo: info,
            peerCertFingerprint: effectiveFingerprint,
            capabilities: peerCapabilities,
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
              'capabilities': _advertisedCapabilities,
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
        if (conn == null || conn.superseded) return;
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
          final groupMeta = _parseGroupMeta(data);
          onIncomingMessage?.call(
            ChatMessage(
              id: msgId,
              peerId: conn.peerId,
              direction: MessageDirection.incoming,
              type: MessageType.text,
              timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
              status: MessageStatus.delivered,
              text: text,
              groupId: groupMeta.groupId,
              groupName: groupMeta.groupName,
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
        final groupMeta = _parseGroupMeta(data);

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
            groupId: groupMeta.groupId,
            groupName: groupMeta.groupName,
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
        final isBinary = data['binary'] == true;
        final streamId = (data['streamId'] as num?)?.toInt();
        if (isBinary && streamId != null && streamId > 0) {
          incoming.wsStreamId = streamId;
          _wsBinaryStreams['${conn.peerId}:$streamId'] = incoming;
        }
        incoming.wsQueue = incoming.wsQueue.then((_) async {
          if (incoming.cancelled || incoming.completed) return;
          try {
            await _saveDirectory.create(recursive: true);
            final finalTarget =
                await uniqueFilePath(_saveDirectory, incoming.fileName);
            final partFile = File('${finalTarget.path}.part');
            incoming.wsFinalTarget = finalTarget;
            incoming.partFile = partFile;
            incoming.wsWriter = await _BufferedFileWriter.open(
              partFile,
              bufferSize: _fileIoChunkSize,
            );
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
          final writer = incoming.wsWriter;
          if (writer == null) return;
          try {
            final bytes = base64Decode(b64);
            await writer.write(bytes);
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
          final streamId = incoming.wsStreamId;
          if (streamId != null) {
            incoming.wsStreamId = null;
            _wsBinaryStreams.remove('${incoming.peerId}:$streamId');
          }
          final writer = incoming.wsWriter;
          incoming.wsWriter = null;
          final partFile = incoming.partFile;
          final finalTarget = incoming.wsFinalTarget;
          if (writer == null || partFile == null || finalTarget == null) {
            await _failIncomingWsTransfer(conn, incoming, '接收文件未正确初始化');
            return;
          }
          try {
            await writer.close(flushToDisk: true);
            await partFile.rename(finalTarget.path);
            final savedPublic = await _persistIfNeeded(
              finalTarget.path,
              p.basename(finalTarget.path),
              incoming.mimeType,
            );
            final effectiveLocalPath = savedPublic?.sourceDeleted == true
                ? savedPublic?.localPath
                : finalTarget.path;
            final shouldClearLocalPath = savedPublic?.sourceDeleted == true &&
                (effectiveLocalPath == null || effectiveLocalPath.isEmpty);
            incoming.completed = true;
            _incomingTransfers.remove(transferId);
            onMessageUpdated?.call(
              incoming.peerId,
              incoming.messageId,
              status: MessageStatus.completed,
              transferredBytes: incoming.wsReceivedBytes,
              speedBytesPerSec: 0,
              localPath: effectiveLocalPath,
              contentUri: savedPublic?.contentUri,
              displayPath: savedPublic?.displayPath ?? finalTarget.path,
              clearError: true,
              clearLocalPath: shouldClearLocalPath,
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
        final seq = (data['seq'] as num?)?.toInt();
        if (transferId != null) {
          if (seq != null && seq > 0) {
            final window = _wsWindowStates[transferId];
            if (window != null) {
              window.advance(seq);
              return;
            }
          }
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
            _disposeIncoming(incoming, queueCleanup: false);
            incoming.wsQueue = incoming.wsQueue.then((_) async {
              await _closeIncomingSinkAndPart(incoming);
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
            _disposeOutgoing(offer);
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
            _disposeOutgoing(offer);
            if (reason == 'transfer_failed') {
              onMessageUpdated?.call(
                offer.peerId,
                offer.messageId,
                status: MessageStatus.failed,
                speedBytesPerSec: 0,
                errorMessage: (data['error'] as String?) ?? '对方接收失败',
              );
            } else {
              onMessageUpdated?.call(
                offer.peerId,
                offer.messageId,
                status: MessageStatus.cancelled,
                speedBytesPerSec: 0,
              );
            }
            return;
          }
          final incoming = _incomingTransfers.remove(transferId);
          if (incoming != null) {
            _disposeIncoming(incoming);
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

  ({String? groupId, String? groupName}) _parseGroupMeta(
    Map<String, dynamic> data,
  ) {
    final rawId = (data['groupId'] as String?)?.trim();
    if (rawId == null || rawId.isEmpty) {
      return (groupId: null, groupName: null);
    }
    final cleanName = sanitizeMessageGroupName(data['groupName'] as String?) ??
        (rawId.length > 8 ? rawId.substring(0, 8) : rawId);
    return (groupId: rawId, groupName: cleanName);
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
        if (message.hasGroup) ...{
          'groupId': message.groupId,
          if (message.groupName != null && message.groupName!.isNotEmpty)
            'groupName': message.groupName,
        },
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

  Future<bool> _ensureConnectedAndTry(
    PeerDevice peer,
    Future<bool> Function(_PeerConnection conn) attempt, {
    bool acceptAliveSocket = false,
  }) async {
    Future<bool> tryConn(_PeerConnection conn) async {
      if (await attempt(conn)) return true;
      return acceptAliveSocket && await _checkSocketAlive(conn);
    }

    final existing = _connections[peer.id];
    if (existing != null && existing.socket.readyState == WebSocket.open) {
      if (await tryConn(existing)) return true;
      await _dropConnection(peer.id, notify: false, onlyIf: existing);
      final replacement = _connections[peer.id];
      if (replacement != null &&
          !identical(replacement, existing) &&
          replacement.socket.readyState == WebSocket.open) {
        if (await tryConn(replacement)) return true;
      }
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
      if (await tryConn(fresh)) return true;
    }
    return false;
  }

  Future<bool> _postPinnedJson(
    PeerDevice peer,
    String path,
    Map<String, dynamic> body, {
    bool recordError = false,
  }) async {
    final client = createPinnedHttpClient(
      expectedFingerprint:
          peer.certFingerprint.isNotEmpty ? peer.certFingerprint : null,
      connectionTimeout: const Duration(seconds: 4),
    );
    try {
      final uri = Uri.parse('https://${peer.ip}:${peer.port}$path');
      final req = await client.postUrl(uri).timeout(const Duration(seconds: 4));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
      final resp = await req.close().timeout(const Duration(seconds: 5));
      await resp.drain<void>();
      return resp.statusCode == HttpStatus.ok;
    } catch (e) {
      if (recordError) _lastError = _describeError(e, peer.ip, peer.port);
      return false;
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> sendText(PeerDevice peer, ChatMessage message) async {
    final text = message.text ?? '';
    if (text.isEmpty) return false;

    if (await _ensureConnectedAndTry(
      peer,
      (conn) => _trySendTextOnSocket(conn, message),
    )) {
      _lastError = null;
      return true;
    }

    // Stateless HTTPS fallback if outbound TCP is reachable.
    final ok = await _postPinnedJson(
      peer,
      '/api/v1/text',
      {
        'messageId': message.id,
        'senderId': _localInfo.id,
        'sender': _localInfo.toJson(),
        'text': message.text ?? '',
        'timestampMs': message.timestamp.millisecondsSinceEpoch,
        if (message.hasGroup) ...{
          'groupId': message.groupId,
          if (message.groupName != null && message.groupName!.isNotEmpty)
            'groupName': message.groupName,
        },
      },
      recordError: true,
    );
    if (ok) _lastError = null;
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
        if (offer.groupId != null && offer.groupId!.isNotEmpty) ...{
          'groupId': offer.groupId,
          if (offer.groupName != null && offer.groupName!.isNotEmpty)
            'groupName': offer.groupName,
        },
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

  ChatMessage createOutgoingFileMessage(
    PeerDevice peer,
    PickedLocalFile file, {
    String? groupId,
    String? groupName,
  }) {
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
      groupId: groupId,
      groupName: groupName,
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
      groupId: message.groupId,
      groupName: message.groupName,
    );
    _outgoingOffers[transferId] = offer;

    if (await _ensureConnectedAndTry(
      peer,
      (conn) => _trySendFileOfferOnSocket(conn, offer, message.timestamp),
      acceptAliveSocket: true,
    )) {
      _lastError = null;
      if (!offer.acceptedOrTerminal && !offer.cancelled && !offer.completed) {
        onMessageUpdated?.call(
          peer.id,
          message.id,
          status: MessageStatus.pendingAccept,
          clearError: true,
        );
      }
      return true;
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
            return _dropConnection(conn.peerId, notify: true, onlyIf: conn);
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

  void _handleWsBinaryFrame(_PeerConnection conn, List<int> raw) {
    if (raw.length < _wsBinaryHeaderBytes) return;
    final bytes = raw is Uint8List ? raw : Uint8List.fromList(raw);
    if (bytes[0] != _wsBinaryMagic0 ||
        bytes[1] != _wsBinaryMagic1 ||
        bytes[2] != _wsBinaryVersion) {
      return;
    }
    final flags = bytes[3];
    final header = ByteData.sublistView(bytes, 0, _wsBinaryHeaderBytes);
    final streamId = header.getUint32(4, Endian.big);
    final seq = header.getUint32(8, Endian.big);
    final incoming = _wsBinaryStreams['${conn.peerId}:$streamId'];
    if (incoming == null || incoming.cancelled || incoming.completed) return;
    final payload = Uint8List.sublistView(bytes, _wsBinaryHeaderBytes);
    final needAck = (flags & 0x01) != 0;

    incoming.wsQueue = incoming.wsQueue.then((_) async {
      if (incoming.cancelled || incoming.completed) return;
      final writer = incoming.wsWriter;
      if (writer == null) return;
      try {
        await writer.write(payload);
        incoming.wsReceivedBytes += payload.length;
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
            'transferId': incoming.transferId,
            'messageId': incoming.messageId,
            'transferredBytes': incoming.wsReceivedBytes,
            'speedBytesPerSec': speed,
          });
          incoming.wsLastEmitMs = nowMs;
        }
        if (needAck) {
          conn.sendJson({
            'type': 'file_ws_ack',
            'transferId': incoming.transferId,
            'seq': seq,
          });
        }
      } catch (e) {
        await _failIncomingWsTransfer(conn, incoming, '接收数据失败：$e');
      }
    });
  }

  Future<void> _downloadPullFile(
    _PeerConnection conn,
    _IncomingTransfer incoming,
  ) async {
    await _saveDirectory.create(recursive: true);
    final finalTarget = await uniqueFilePath(_saveDirectory, incoming.fileName);
    final partFile = File('${finalTarget.path}.part');
    incoming.partFile = partFile;

    final client = _acquirePeerHttpClient(
      conn.peerId,
      conn.peerCertFingerprint,
    );

    if (debugForceWsFileFallback) {
      await _deleteIfExists(partFile);
      if (!incoming.cancelled &&
          !incoming.wsFallbackTried &&
          conn.socket.readyState == WebSocket.open) {
        incoming.wsFallbackTried = true;
        conn.sendJson({
          'type': 'file_accept',
          'transferId': incoming.transferId,
          'messageId': incoming.messageId,
          'mode': 'ws_stream',
        });
      }
      return;
    }

    final useParallelRange =
        conn.capabilities.contains('range_download') &&
            incoming.fileSize >= debugParallelRangeMinSize &&
            incoming.fileSize >= 2;
    if (useParallelRange) {
      final outcome = await _downloadPullFileParallelRange(
        conn,
        incoming,
        client,
        finalTarget,
        partFile,
      );
      if (outcome != _RangeOutcome.fallbackToSingle) {
        return;
      }
    }

    await _downloadPullFileSingle(
      conn,
      incoming,
      client,
      finalTarget,
      partFile,
    );
  }

  Future<_RangeOutcome> _downloadPullFileParallelRange(
    _PeerConnection conn,
    _IncomingTransfer incoming,
    HttpClient client,
    File finalTarget,
    File partFile,
  ) async {
    final totalSize = incoming.fileSize;
    final desiredStreams =
        totalSize >= 64 * 1024 * 1024 ? _parallelRangeMaxStreams : 3;
    final streamCount = math.min(desiredStreams, totalSize);
    final segmentSize = (totalSize + streamCount - 1) ~/ streamCount;
    final uri = Uri(
      scheme: 'https',
      host: conn.remoteIp,
      port: conn.remotePort,
      path: '/api/v1/files/download/${incoming.transferId}',
      queryParameters: {'token': incoming.downloadToken},
    );

    final raf = await partFile.open(mode: FileMode.write);
    await raf.truncate(totalSize);

    final reporter = _ProgressReporter(
      peerId: incoming.peerId,
      messageId: incoming.messageId,
      transferId: incoming.transferId,
      conn: conn,
      onEmit: onMessageUpdated,
    );

    Future<void> writeChain = Future<void>.value();
    var aborted = false;
    var expiredOffer = false;
    var fallbackToSingle = false;
    Object? firstError;

    final workerCancels = <VoidCallback>[];
    void abortWorkers() {
      aborted = true;
      _runCancelCallbacks(workerCancels);
    }

    Future<void> enqueueWrite(int offset, Uint8List bytes) {
      final future = writeChain.then((_) async {
        if (aborted || incoming.cancelled) return;
        await raf.setPosition(offset);
        await raf.writeFrom(bytes);
      });
      writeChain = future.catchError((Object e) {
        firstError ??= e;
        abortWorkers();
      });
      return future;
    }

    Future<void> runWorker(int index) async {
      final start = index * segmentSize;
      if (start >= totalSize) return;
      final end = math.min(start + segmentSize - 1, totalSize - 1);
      final expectedEnd = end + 1;
      for (var attempt = 0; attempt < 2; attempt++) {
        HttpClientRequest? req;
        VoidCallback? abortReq;
        var pos = start;
        final scratch = Uint8List(_fileIoChunkSize);
        var bufLen = 0;
        try {
          req = await client.getUrl(uri);
          if (incoming.cancelled || aborted) {
            req.abort();
            return;
          }
          abortReq = () {
            try {
              req?.abort();
            } catch (_) {}
          };
          workerCancels.add(abortReq);
          incoming.activeCancels.add(abortReq);
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
          final resp = await req.close();
          workerCancels.remove(abortReq);
          incoming.activeCancels.remove(abortReq);
          abortReq = null;

          if (incoming.cancelled || aborted) {
            unawaited(_discardResponse(resp));
            return;
          }
          if (resp.statusCode == HttpStatus.forbidden) {
            unawaited(_discardResponse(resp));
            expiredOffer = true;
            abortWorkers();
            return;
          }
          if (resp.statusCode == HttpStatus.ok ||
              resp.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
            unawaited(_discardResponse(resp));
            fallbackToSingle = true;
            abortWorkers();
            return;
          }
          if (resp.statusCode != HttpStatus.partialContent) {
            unawaited(_discardResponse(resp));
            throw HttpException('HTTP ${resp.statusCode}');
          }

          final contentRange =
              resp.headers.value(HttpHeaders.contentRangeHeader)?.trim() ?? '';
          final rangeMatch =
              RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$').firstMatch(contentRange);
          final respStart =
              rangeMatch != null ? int.tryParse(rangeMatch.group(1)!) : null;
          final respEnd =
              rangeMatch != null ? int.tryParse(rangeMatch.group(2)!) : null;
          final respTotal =
              rangeMatch != null ? int.tryParse(rangeMatch.group(3)!) : null;
          if (respStart != start || respEnd != end || respTotal != totalSize) {
            unawaited(_discardResponse(resp));
            fallbackToSingle = true;
            abortWorkers();
            return;
          }
          incoming.started = true;

          Future<void> flushScratch() async {
            if (bufLen == 0) return;
            final slice =
                Uint8List.fromList(Uint8List.sublistView(scratch, 0, bufLen));
            final writeOffset = pos;
            pos += bufLen;
            bufLen = 0;
            await enqueueWrite(writeOffset, slice);
          }

          await _consumeResponseStream(
            resp,
            incoming.activeCancels,
            extraCancelRegistry: workerCancels,
            isCancelled: () => incoming.cancelled || aborted,
            onChunk: (chunk) async {
              if (debugAbortRangeAfterBytes != null &&
                  reporter.bytes >= debugAbortRangeAfterBytes!) {
                throw const HttpException('debug_abort_range');
              }
              var srcOff = 0;
              while (srcOff < chunk.length) {
                if (incoming.cancelled || aborted) {
                  throw const HttpException('Transfer cancelled');
                }
                final space = scratch.length - bufLen;
                final take = math.min(space, chunk.length - srcOff);
                if (pos + bufLen + take > expectedEnd) {
                  throw const HttpException('Range overflow');
                }
                scratch.setRange(bufLen, bufLen + take, chunk, srcOff);
                bufLen += take;
                srcOff += take;
                reporter.add(take);
                if (bufLen == scratch.length) {
                  await flushScratch();
                }
              }
            },
          );
          await flushScratch();
          if (pos != expectedEnd) {
            throw HttpException('Range incomplete: $pos != $expectedEnd');
          }
          return;
        } catch (e) {
          final canRetry = attempt == 0 &&
              pos == start &&
              bufLen == 0 &&
              !incoming.cancelled &&
              !aborted &&
              _isRetryableHttpError(e);
          if (canRetry) {
            continue;
          }
          if (!aborted && !incoming.cancelled) {
            firstError ??= e;
            abortWorkers();
          }
          return;
        } finally {
          if (abortReq != null) {
            workerCancels.remove(abortReq);
            incoming.activeCancels.remove(abortReq);
          }
        }
      }
    }

    try {
      await Future.wait(
        List<Future<void>>.generate(streamCount, runWorker),
      );
      await writeChain;

      if (expiredOffer) {
        await raf.close();
        await _deleteIfExists(partFile);
        _incomingTransfers.remove(incoming.transferId);
        incoming.cancelled = true;
        onIncomingOfferCancelled?.call(incoming.peerId, incoming.messageId);
        return _RangeOutcome.expired;
      }
      if (fallbackToSingle) {
        await raf.close();
        await _deleteIfExists(partFile);
        incoming.started = false;
        return _RangeOutcome.fallbackToSingle;
      }
      if (aborted || incoming.cancelled || firstError != null) {
        throw firstError ?? const HttpException('Transfer cancelled');
      }
      if (reporter.bytes != totalSize) {
        throw HttpException('Size mismatch: ${reporter.bytes} != $totalSize');
      }

      await raf.flush();
      await raf.close();

      await partFile.rename(finalTarget.path);
      final savedPublic = await _persistIfNeeded(
        finalTarget.path,
        p.basename(finalTarget.path),
        incoming.mimeType,
      );

      final effectiveLocalPath = savedPublic?.sourceDeleted == true
          ? savedPublic?.localPath
          : finalTarget.path;
      final shouldClearLocalPath = savedPublic?.sourceDeleted == true &&
          (effectiveLocalPath == null || effectiveLocalPath.isEmpty);

      incoming.completed = true;
      _incomingTransfers.remove(incoming.transferId);

      onMessageUpdated?.call(
        incoming.peerId,
        incoming.messageId,
        status: MessageStatus.completed,
        transferredBytes: totalSize,
        speedBytesPerSec: 0,
        localPath: effectiveLocalPath,
        contentUri: savedPublic?.contentUri,
        displayPath: savedPublic?.displayPath ?? finalTarget.path,
        clearError: true,
        clearLocalPath: shouldClearLocalPath,
      );

      conn.sendJson({
        'type': 'file_complete',
        'transferId': incoming.transferId,
        'messageId': incoming.messageId,
        'transferredBytes': totalSize,
      });
      return _RangeOutcome.completed;
    } catch (e) {
      try {
        await raf.close();
      } catch (_) {}
      await _deleteIfExists(partFile);
      if (reporter.bytes == 0 &&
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
        return _RangeOutcome.fallbackToWs;
      }
      _incomingTransfers.remove(incoming.transferId);
      if (!incoming.cancelled) {
        _notifySenderTransferFailed(conn, incoming, e);
        onMessageUpdated?.call(
          incoming.peerId,
          incoming.messageId,
          status: MessageStatus.failed,
          speedBytesPerSec: 0,
          errorMessage: '下载失败：$e',
        );
      }
      return _RangeOutcome.failed;
    }
  }

  Future<void> _downloadPullFileSingle(
    _PeerConnection conn,
    _IncomingTransfer incoming,
    HttpClient client,
    File finalTarget,
    File partFile,
  ) async {
    var activeClient = client;
    for (var attempt = 0; attempt < 2; attempt++) {
      _BufferedFileWriter? writer;
      HttpClientRequest? req;
      VoidCallback? abortReq;
      var received = 0;

      try {
        final uri = Uri(
          scheme: 'https',
          host: conn.remoteIp,
          port: conn.remotePort,
          path: '/api/v1/files/download/${incoming.transferId}',
          queryParameters: {'token': incoming.downloadToken},
        );
        req = await activeClient.getUrl(uri);
        if (incoming.cancelled) {
          req.abort();
          throw const HttpException('Transfer cancelled');
        }
        abortReq = () {
          try {
            req?.abort();
          } catch (_) {}
        };
        incoming.activeCancels.add(abortReq);
        final resp = await req.close();
        incoming.activeCancels.remove(abortReq);
        abortReq = null;

        if (incoming.cancelled) {
          unawaited(_discardResponse(resp));
          throw const HttpException('Transfer cancelled');
        }
        if (resp.statusCode == HttpStatus.forbidden) {
          unawaited(_discardResponse(resp));
          await _deleteIfExists(partFile);
          _incomingTransfers.remove(incoming.transferId);
          incoming.cancelled = true;
          onIncomingOfferCancelled?.call(incoming.peerId, incoming.messageId);
          return;
        }
        if (resp.statusCode != HttpStatus.ok) {
          unawaited(_discardResponse(resp));
          throw HttpException('HTTP ${resp.statusCode}');
        }
        incoming.started = true;

        writer = await _BufferedFileWriter.open(
          partFile,
          bufferSize: _fileIoChunkSize,
        );
        final localWriter = writer;
        final reporter = _ProgressReporter(
          peerId: incoming.peerId,
          messageId: incoming.messageId,
          transferId: incoming.transferId,
          conn: conn,
          onEmit: onMessageUpdated,
        );
        await _consumeResponseStream(
          resp,
          incoming.activeCancels,
          isCancelled: () => incoming.cancelled,
          onChunk: (chunk) async {
            await localWriter.write(chunk);
            reporter.add(chunk.length);
            received = reporter.bytes;
          },
        );
        received = reporter.bytes;

        await writer.close(flushToDisk: true);
        writer = null;

        await partFile.rename(finalTarget.path);
        final savedPublic = await _persistIfNeeded(
          finalTarget.path,
          p.basename(finalTarget.path),
          incoming.mimeType,
        );

        final effectiveLocalPath = savedPublic?.sourceDeleted == true
            ? savedPublic?.localPath
            : finalTarget.path;
        final shouldClearLocalPath = savedPublic?.sourceDeleted == true &&
            (effectiveLocalPath == null || effectiveLocalPath.isEmpty);

        incoming.completed = true;
        _incomingTransfers.remove(incoming.transferId);

        onMessageUpdated?.call(
          incoming.peerId,
          incoming.messageId,
          status: MessageStatus.completed,
          transferredBytes: received,
          speedBytesPerSec: 0,
          localPath: effectiveLocalPath,
          contentUri: savedPublic?.contentUri,
          displayPath: savedPublic?.displayPath ?? finalTarget.path,
          clearError: true,
          clearLocalPath: shouldClearLocalPath,
        );

        conn.sendJson({
          'type': 'file_complete',
          'transferId': incoming.transferId,
          'messageId': incoming.messageId,
          'transferredBytes': received,
        });
        return;
      } catch (e) {
        if (writer != null) {
          try {
            await writer.close(flushToDisk: false);
          } catch (_) {}
          writer = null;
        }
        await _deleteIfExists(partFile);
        final canRetry = attempt == 0 &&
            received == 0 &&
            !incoming.cancelled &&
            _isRetryableHttpError(e);
        if (canRetry) {
          incoming.started = false;
          _evictPeerHttpClient(conn.peerId);
          activeClient = _acquirePeerHttpClient(
            conn.peerId,
            conn.peerCertFingerprint,
          );
          continue;
        }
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
          _notifySenderTransferFailed(conn, incoming, e);
          onMessageUpdated?.call(
            incoming.peerId,
            incoming.messageId,
            status: MessageStatus.failed,
            speedBytesPerSec: 0,
            errorMessage: '下载失败：$e',
          );
        }
        return;
      } finally {
        if (abortReq != null) {
          incoming.activeCancels.remove(abortReq);
        }
      }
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
    var activeClient = _acquirePeerHttpClient(
      conn.peerId,
      conn.peerCertFingerprint,
    );

    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final reporter = _ProgressReporter(
      peerId: offer.peerId,
      messageId: offer.messageId,
      onEmit: onMessageUpdated,
    );

    for (var attempt = 0; attempt < 2; attempt++) {
      HttpClientRequest? req;
      VoidCallback? abortReq;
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
        req = await activeClient.postUrl(uri);
        if (offer.cancelled) {
          req.abort();
          throw const HttpException('Transfer cancelled');
        }
        abortReq = () {
          try {
            req?.abort();
          } catch (_) {}
        };
        offer.activeCancels.add(abortReq);
        req.bufferOutput = false;
        req.contentLength = actualSize;
        req.headers.set(HttpHeaders.contentTypeHeader, offer.mimeType);

        final trackedStream = _openChunkedFileStream(
          file,
          isCancelled: () => offer.cancelled,
        ).map((chunk) {
          reporter.add(chunk.length);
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
        return;
      } catch (e) {
        final canRetry = attempt == 0 &&
            !debugForceWsFileFallback &&
            reporter.bytes == 0 &&
            !offer.cancelled &&
            !offer.completed &&
            _isRetryableHttpError(e);
        if (canRetry) {
          _evictPeerHttpClient(conn.peerId);
          activeClient = _acquirePeerHttpClient(
            conn.peerId,
            conn.peerCertFingerprint,
          );
          continue;
        }
        if (!offer.cancelled &&
            !offer.completed &&
            !offer.wsFallbackTried &&
            conn.socket.readyState == WebSocket.open) {
          offer.wsFallbackTried = true;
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
        return;
      } finally {
        if (abortReq != null) {
          offer.activeCancels.remove(abortReq);
        }
      }
    }
  }

  Future<bool> _waitForWsWindow(
    String transferId,
    _WsWindowState window,
    int currentSeq,
  ) async {
    while ((currentSeq - window.ackedSeq) * _wsBinaryChunkSize >=
        _wsWindowBytes) {
      final completer = Completer<bool>();
      window.waiter = completer;
      final ok = await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          if (identical(window.waiter, completer)) {
            window.waiter = null;
          }
          return false;
        },
      );
      if (!ok) return false;
    }
    return true;
  }

  Future<bool> _waitForWsAck(String transferId) {
    final prev = _pendingWsChunkAcks.remove(transferId);
    if (prev != null && !prev.isCompleted) prev.complete(false);
    final completer = Completer<bool>();
    _pendingWsChunkAcks[transferId] = completer;
    return completer.future.timeout(
      const Duration(seconds: 15),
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
    final useBinary = conn.capabilities.contains('ws_binary_v2');
    onMessageUpdated?.call(
      offer.peerId,
      offer.messageId,
      status: MessageStatus.transferring,
      transferredBytes: 0,
      speedBytesPerSec: 0,
      clearError: true,
    );

    final reporter = _ProgressReporter(
      peerId: offer.peerId,
      messageId: offer.messageId,
      onEmit: onMessageUpdated,
    );
    var seq = 0;
    _WsWindowState? window;

    try {
      if (useBinary) {
        final streamId = ++_nextWsStreamId;
        window = _WsWindowState();
        _wsWindowStates[offer.transferId] = window;
        conn.sendJson({
          'type': 'file_ws_start',
          'transferId': offer.transferId,
          'messageId': offer.messageId,
          'fileSize': actualSize,
          'binary': true,
          'streamId': streamId,
        });

        await for (final chunk in _openChunkedFileStream(
          file,
          chunkSize: _wsBinaryChunkSize,
          isCancelled: () => offer.cancelled,
        )) {
          if (offer.cancelled || conn.socket.readyState != WebSocket.open) {
            throw const HttpException('Transfer cancelled or disconnected');
          }
          seq++;
          final needAck = (seq % _wsBinaryAckEveryChunks == 0);
          final flags = needAck ? 0x01 : 0x00;
          final frame = Uint8List(_wsBinaryHeaderBytes + chunk.length);
          frame[0] = _wsBinaryMagic0;
          frame[1] = _wsBinaryMagic1;
          frame[2] = _wsBinaryVersion;
          frame[3] = flags;
          final header = ByteData.sublistView(frame, 0, _wsBinaryHeaderBytes);
          header.setUint32(4, streamId, Endian.big);
          header.setUint32(8, seq, Endian.big);
          frame.setRange(_wsBinaryHeaderBytes, frame.length, chunk);
          conn.socket.add(frame);
          reporter.add(chunk.length);

          if ((seq - window.ackedSeq) * _wsBinaryChunkSize >= _wsWindowBytes) {
            if (!await _waitForWsWindow(offer.transferId, window, seq)) {
              throw const HttpException('接收确认超时');
            }
          }
        }
      } else {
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
            reporter.add(slice.length);
            if (ackFuture != null && !await ackFuture) {
              throw const HttpException('接收确认超时');
            }
          }
        }
      }

      final sent = reporter.bytes;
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
    } finally {
      _wsWindowStates.remove(offer.transferId)?.fail();
    }
  }

  Future<void> _failIncomingWsTransfer(
    _PeerConnection conn,
    _IncomingTransfer incoming,
    String errorMessage,
  ) async {
    _disposeIncoming(incoming, queueCleanup: false);
    await _closeIncomingSinkAndPart(incoming);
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
      final offer = _outgoingOffers.remove(transferId);
      if (offer != null) _disposeOutgoing(offer);
      final incoming = _incomingTransfers.remove(transferId);
      if (incoming != null) _disposeIncoming(incoming);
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
      final offer = _outgoingOffers.remove(transferId);
      if (offer != null) _disposeOutgoing(offer);
    }

    if (await _ensureConnectedAndTry(
      peer,
      (conn) => _trySendRecallOnSocket(conn, message),
      acceptAliveSocket: true,
    )) {
      return true;
    }

    return _postPinnedJson(peer, '/api/v1/recall', {
      'senderId': _localInfo.id,
      'messageId': message.id,
      'transferId': message.transferId ?? '',
    });
  }

  Future<void> _deleteIfExists(File? file) async {
    if (file == null) return;
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}

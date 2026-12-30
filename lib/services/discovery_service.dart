import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/subnet_utils.dart';
import '../core/tls_certificate.dart';
import '../models/device.dart';

class ScanState {
  const ScanState({
    this.isScanning = false,
    this.scanned = 0,
    this.total = 0,
    this.foundCount = 0,
    this.targetSubnets = const <String>[],
    this.currentPhase = '',
  });

  final bool isScanning;
  final int scanned;
  final int total;
  final int foundCount;
  final List<String> targetSubnets;
  final String currentPhase;

  double get progress {
    if (total <= 0) return isScanning ? 0.0 : 0.0;
    return (scanned / total).clamp(0.0, 1.0);
  }
}

class DiscoveryService {
  DiscoveryService({
    required this.onPeerFound,
    required this.onScanStateChanged,
  });

  static const String multicastGroup = '224.0.0.168';
  static const int multicastPort = 53318;
  static const int maxConcurrency = 48;

  final void Function(PeerDevice peer) onPeerFound;
  final void Function(ScanState state) onScanStateChanged;

  RawDatagramSocket? _udpSocket;
  int _scanToken = 0;
  ScanState _scanState = const ScanState();

  ScanState get scanState => _scanState;

  void _emitState(ScanState next) {
    _scanState = next;
    onScanStateChanged(next);
  }

  Future<void> startMulticast(LocalDeviceInfo localInfo) async {
    await stopMulticast();
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        multicastPort,
        reuseAddress: true,
        reusePort: false,
      );
      socket.broadcastEnabled = true;
      final group = InternetAddress(multicastGroup);
      var joinedAny = false;
      try {
        final interfaces = await NetworkInterface.list(
          type: InternetAddressType.IPv4,
          includeLoopback: false,
          includeLinkLocal: false,
        );
        for (final iface in interfaces) {
          if (isVirtualInterfaceName(iface.name)) continue;
          final hasUsableIp = iface.addresses.any(
            (addr) => !isExcludedLocalIp(addr.address),
          );
          if (!hasUsableIp) continue;
          try {
            socket.joinMulticast(group, iface);
            joinedAny = true;
          } catch (_) {
            // Skip adapters that reject multicast join.
          }
        }
      } catch (_) {
        // Fallback below.
      }
      if (!joinedAny) {
        try {
          socket.joinMulticast(group);
        } catch (_) {
          // Some Windows/virtual interfaces deny multicast join; still listen UDP.
        }
      }
      _udpSocket = socket;
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          final datagram = socket.receive();
          if (datagram == null) return;
          _handleDatagram(datagram, localInfo);
        },
        onError: (_) {},
      );
      announce(localInfo);
    } catch (_) {
      // If UDP port is busy or blocked, HTTP cross-subnet scanning still works.
    }
  }

  void _handleDatagram(Datagram datagram, LocalDeviceInfo localInfo) {
    try {
      final text = utf8.decode(datagram.data);
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['app'] != 'zysend') return;
      final info = LocalDeviceInfo.fromJson(decoded);
      if (info.id.isEmpty || info.id == localInfo.id) return;
      final senderIp = datagram.address.address;
      final isReply = decoded['reply'] == true;
      onPeerFound(
        PeerDevice(
          id: info.id,
          alias: info.alias,
          platform: info.platform,
          ip: senderIp,
          port: info.port,
          discoverySource: DiscoverySource.multicast,
          isOnline: true,
          isConnected: false,
          isPinned: false,
          lastSeen: DateTime.now(),
          certFingerprint: info.certFingerprint,
          deviceModel: info.deviceModel,
        ),
      );
      // Respond once directly to the announcer so discovery works both ways.
      if (!isReply) {
        final replyMap = <String, dynamic>{
          ...localInfo.toJson(),
          'reply': true,
        };
        try {
          _udpSocket?.send(
            utf8.encode(jsonEncode(replyMap)),
            datagram.address,
            multicastPort,
          );
        } catch (_) {}
      }
    } catch (_) {
      // Ignore malformed packets.
    }
  }

  void announce(LocalDeviceInfo localInfo) {
    final socket = _udpSocket;
    if (socket == null) return;
    final payload = utf8.encode(jsonEncode(localInfo.toJson()));
    final targets = <String>{multicastGroup, '255.255.255.255'};
    for (final ip in localInfo.localIps) {
      if (isExcludedLocalIp(ip)) continue;
      final bcast = toSlash24Broadcast(ip);
      if (bcast != null) targets.add(bcast);
    }
    for (final addr in targets) {
      try {
        socket.send(payload, InternetAddress(addr), multicastPort);
      } catch (_) {}
    }
  }

  Future<void> stopMulticast() async {
    final socket = _udpSocket;
    _udpSocket = null;
    socket?.close();
  }

  void cancelScan() {
    _scanToken++;
    if (_scanState.isScanning) {
      _emitState(
        ScanState(
          isScanning: false,
          scanned: _scanState.scanned,
          total: _scanState.total,
          foundCount: _scanState.foundCount,
          targetSubnets: _scanState.targetSubnets,
          currentPhase: '已取消扫描',
        ),
      );
    }
  }

  Future<void> scanAll({
    required LocalDeviceInfo localInfo,
    required List<PeerDevice> knownPeers,
    required List<String> customSubnets,
    required bool includeAdjacentSubnets,
    List<LocalInterfaceInfo> interfaces = const <LocalInterfaceInfo>[],
  }) async {
    final myToken = ++_scanToken;
    announce(localInfo);

    final selfIps = localInfo.localIps.toSet();
    final selfPort = localInfo.port;
    final seenTargets = <String>{};
    final queue = <ProbeTarget>[];
    final subnetLabels = <String>{};

    void enqueue(ProbeTarget target) {
      if (selfIps.contains(target.ip) && target.port == selfPort) return;
      if (seenTargets.add(target.key)) {
        queue.add(target);
      }
    }

    // 1. Priority: previously known / pinned peers.
    for (final peer in knownPeers) {
      if (isValidIpv4(peer.ip)) {
        enqueue(
          ProbeTarget(
            ip: peer.ip,
            port: peer.port,
            subnetLabel: toSlash24(peer.ip) ?? peer.ip,
          ),
        );
      }
    }

    // 2. Priority: custom configured cross-subnet targets.
    for (final expr in customSubnets) {
      final targets = parseTargetExpression(expr, defaultPort: selfPort);
      for (final t in targets) {
        subnetLabels.add(t.subnetLabel);
        enqueue(t);
      }
    }

    // 3. Priority: auto-inferred adjacent subnets (e.g. 192.168.0.x -> 192.168.1.0/24).
    if (includeAdjacentSubnets) {
      final adjacent = inferAdjacentSubnets(localInfo.localIps);
      for (final cidr in adjacent) {
        subnetLabels.add(cidr);
        final targets = parseTargetExpression(cidr, defaultPort: selfPort);
        for (final t in targets) {
          enqueue(t);
        }
      }
    }

    // 4. Local /24 subnets (prefer physical adapters to skip WSL/Docker/VPN).
    final physicalIps = interfaces
        .where((e) => !e.isVirtualHint)
        .map((e) => e.ip)
        .toList();
    final localScanIps =
        physicalIps.isNotEmpty ? physicalIps : localInfo.localIps;
    for (final ip in localScanIps) {
      final cidr = toSlash24(ip);
      if (cidr == null) continue;
      subnetLabels.add(cidr);
      final targets = parseTargetExpression(cidr, defaultPort: selfPort);
      for (final t in targets) {
        enqueue(t);
      }
    }

    if (queue.isEmpty) {
      _emitState(
        const ScanState(
          isScanning: false,
          currentPhase: '未检测到可扫描的局域网网段',
        ),
      );
      return;
    }

    final labels = subnetLabels.toList()..sort();
    var scanned = 0;
    var found = 0;
    final foundIds = <String>{};
    var cursor = 0;
    var lastEmitMs = DateTime.now().millisecondsSinceEpoch;

    _emitState(
      ScanState(
        isScanning: true,
        scanned: 0,
        total: queue.length,
        foundCount: 0,
        targetSubnets: labels,
        currentPhase: '正在探测 ${labels.length} 个网段...',
      ),
    );

    Future<void> worker() async {
      while (_scanToken == myToken) {
        final index = cursor++;
        if (index >= queue.length) break;
        final target = queue[index];

        final peer = await _probeSingle(
          target: target,
          localInfo: localInfo,
          timeout: const Duration(milliseconds: 2000),
          overrideSource: null,
        );

        if (_scanToken != myToken) break;
        scanned++;
        if (peer != null && foundIds.add(peer.id)) {
          found++;
          onPeerFound(peer);
        }
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (peer != null || scanned == queue.length || nowMs - lastEmitMs >= 100) {
          lastEmitMs = nowMs;
          _emitState(
            ScanState(
              isScanning: true,
              scanned: scanned,
              total: queue.length,
              foundCount: found,
              targetSubnets: labels,
              currentPhase: '正在扫描 ${target.subnetLabel}',
            ),
          );
        }
      }
    }

    try {
      final workerCount =
          queue.length < maxConcurrency ? queue.length : maxConcurrency;
      await Future.wait(List.generate(workerCount, (_) => worker()));
    } catch (_) {}

    if (_scanToken == myToken) {
      _emitState(
        ScanState(
          isScanning: false,
          scanned: scanned,
          total: queue.length,
          foundCount: found,
          targetSubnets: labels,
          currentPhase: found > 0 ? '扫描完成，发现 $found 台设备' : '扫描完成，未发现其他设备',
        ),
      );
    }
  }

  String _describeProbeError(Object error, ProbeTarget target) {
    if (error is TimeoutException) {
      return '连接 ${target.ip}:${target.port} 超时，请确认对方在线且端口未被防火墙拦截';
    }
    if (error is HandshakeException || error is TlsException) {
      return '与 ${target.ip}:${target.port} 建立 TLS 加密握手失败：$error';
    }
    if (error is SocketException) {
      final msg = error.message;
      if (msg.toLowerCase().contains('refused') || error.osError?.errorCode == 10061) {
        return '${target.ip}:${target.port} 拒绝连接，请确认对方已打开 ZYSend 且监听端口一致';
      }
      return '无法连接 ${target.ip}:${target.port}：$msg';
    }
    return '无法连接 ${target.ip}:${target.port}：$error';
  }

  Future<PeerDevice> probeDirect(
    String rawInput,
    LocalDeviceInfo localInfo,
  ) async {
    final target = parseDirectEndpoint(rawInput, defaultPort: localInfo.port);
    if (target == null) {
      throw const FormatException('IP 格式无效，请输入例如 192.168.1.50 或 192.168.1.50:53318');
    }

    String? errorDetail;
    final peer = await _probeSingle(
      target: target,
      localInfo: localInfo,
      timeout: const Duration(milliseconds: 3500),
      overrideSource: DiscoverySource.manual,
      onError: (err) => errorDetail = err,
    );
    if (peer == null) {
      throw StateError(
        errorDetail ??
            '无法连接 ${target.ip}:${target.port}，请确认对方已运行 ZYSend 且端口未被防火墙拦截',
      );
    }
    return peer;
  }

  Future<PeerDevice?> _probeSingle({
    required ProbeTarget target,
    required LocalDeviceInfo localInfo,
    required Duration timeout,
    required DiscoverySource? overrideSource,
    void Function(String detail)? onError,
  }) async {
    String? seenFingerprint;
    final client = createPinnedHttpClient(
      onCertificateSeen: (fp) => seenFingerprint = fp,
      connectionTimeout: const Duration(milliseconds: 1200),
    );
    try {
      final uri = Uri(
        scheme: 'https',
        host: target.ip,
        port: target.port,
        path: '/api/v1/info',
      );
      final req = await client.getUrl(uri).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        onError?.call('${target.ip}:${target.port} 返回异常状态 HTTP ${resp.statusCode}');
        return null;
      }
      final body = await utf8.decoder.bind(resp).join().timeout(timeout);
      final decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        onError?.call('${target.ip}:${target.port} 返回的数据格式不是 ZYSend 服务');
        return null;
      }
      if (decoded['app'] != 'zysend') {
        onError?.call('${target.ip}:${target.port} 端口被其他服务占用');
        return null;
      }
      final info = LocalDeviceInfo.fromJson(decoded);
      if (info.id.isEmpty || info.id == localInfo.id) {
        onError?.call('目标地址为本机设备');
        return null;
      }
      if (seenFingerprint == null ||
          info.certFingerprint.isEmpty ||
          seenFingerprint != info.certFingerprint) {
        onError?.call('${target.ip}:${target.port} TLS 证书指纹校验不匹配');
        return null;
      }

      final source = overrideSource ??
          (isSameSlash24(target.ip, localInfo.localIps)
              ? DiscoverySource.subnetScan
              : DiscoverySource.crossSubnet);
      return PeerDevice(
        id: info.id,
        alias: info.alias,
        platform: info.platform,
        ip: target.ip,
        port: target.port,
        discoverySource: source,
        isOnline: true,
        isConnected: false,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: seenFingerprint!,
        deviceModel: info.deviceModel,
      );
    } catch (e) {
      onError?.call(_describeProbeError(e, target));
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> dispose() async {
    cancelScan();
    await stopMulticast();
  }
}

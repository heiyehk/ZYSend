import 'dart:io';

class ProbeTarget {
  const ProbeTarget({
    required this.ip,
    required this.port,
    required this.subnetLabel,
  });

  final String ip;
  final int port;
  final String subnetLabel;

  String get key => '$ip:$port';
}

class LocalInterfaceInfo {
  const LocalInterfaceInfo({
    required this.name,
    required this.ip,
    required this.isVirtualHint,
  });

  final String name;
  final String ip;
  final bool isVirtualHint;
}

bool _isValidOctet(int value) => value >= 0 && value <= 255;

List<int>? parseIpv4Octets(String ip) {
  final parts = ip.trim().split('.');
  if (parts.length != 4) return null;
  final octets = <int>[];
  for (final part in parts) {
    if (part.isEmpty || part.length > 3) return null;
    final parsed = int.tryParse(part);
    if (parsed == null || !_isValidOctet(parsed)) return null;
    octets.add(parsed);
  }
  return octets;
}

bool isValidIpv4(String ip) => parseIpv4Octets(ip) != null;

bool isSameSlash24(String ip, List<String> localIps) {
  final target = parseIpv4Octets(ip);
  if (target == null) return false;
  for (final local in localIps) {
    final lo = parseIpv4Octets(local);
    if (lo != null &&
        lo[0] == target[0] &&
        lo[1] == target[1] &&
        lo[2] == target[2]) {
      return true;
    }
  }
  return false;
}

/// Infers common adjacent router subnets for double-NAT setups
/// (especially 192.168.0.x <-> 192.168.1.x).
List<String> inferAdjacentSubnets(List<String> localIps) {
  final localSlash24s = <String>{};
  final suggestions = <String>{};

  for (final ip in localIps) {
    final o = parseIpv4Octets(ip);
    if (o == null) continue;
    localSlash24s.add('${o[0]}.${o[1]}.${o[2]}.0/24');
  }

  for (final ip in localIps) {
    final o = parseIpv4Octets(ip);
    if (o == null) continue;
    if (o[0] == 192 && o[1] == 168) {
      if (o[2] == 0) {
        suggestions.add('192.168.1.0/24');
      } else if (o[2] == 1) {
        suggestions.add('192.168.0.0/24');
      } else {
        suggestions.add('192.168.0.0/24');
        suggestions.add('192.168.1.0/24');
      }
    }
  }

  suggestions.removeAll(localSlash24s);
  return suggestions.toList()..sort();
}

/// Converts a local IP to its /24 CIDR string.
String? toSlash24(String ip) {
  final o = parseIpv4Octets(ip);
  if (o == null) return null;
  return '${o[0]}.${o[1]}.${o[2]}.0/24';
}

/// Converts a local IPv4 address to its directed /24 broadcast address.
String? toSlash24Broadcast(String ip) {
  final o = parseIpv4Octets(ip);
  if (o == null) return null;
  return '${o[0]}.${o[1]}.${o[2]}.255';
}

/// Returns true for loopback, link-local, and RFC 2544 Fake-IP ranges
/// (198.18.0.0/15, commonly used by Clash / Mihomo / Sing-Box TUN).
bool isExcludedLocalIp(String ip) {
  final o = parseIpv4Octets(ip);
  if (o == null) return true;
  if (o[0] == 127) return true;
  if (o[0] == 169 && o[1] == 254) return true;
  if (o[0] == 198 && (o[1] == 18 || o[1] == 19)) return true;
  return false;
}

bool _isCgnatIp(String ip) {
  final o = parseIpv4Octets(ip);
  if (o == null) return false;
  return o[0] == 100 && o[1] >= 64 && o[1] <= 127;
}

/// Parses a single IP or IP:port expression for direct connection.
ProbeTarget? parseDirectEndpoint(String raw, {int defaultPort = 53318}) {
  var text = raw.trim();
  if (text.isEmpty) return null;
  // Strip optional scheme if user pasted a URL.
  text = text.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  text = text.split('/').first;

  var host = text;
  var port = defaultPort;

  if (text.contains(':')) {
    final parts = text.split(':');
    if (parts.length != 2) return null;
    host = parts[0].trim();
    final parsedPort = int.tryParse(parts[1].trim());
    if (parsedPort == null || parsedPort < 1 || parsedPort > 65535) {
      return null;
    }
    port = parsedPort;
  }

  final octets = parseIpv4Octets(host);
  if (octets == null) return null;
  return ProbeTarget(
    ip: octets.join('.'),
    port: port,
    subnetLabel: '${octets[0]}.${octets[1]}.${octets[2]}.0/24',
  );
}

/// Parses user-entered target expressions into probe targets:
/// - `192.168.1.50` or `192.168.1.50:53320`
/// - `192.168.1`, `192.168.1.`, `192.168.1.x`, `192.168.1.*`
/// - `192.168.1.0/24` (supports `/22`..`/32`, capped by [maxHosts])
/// - `192.168.1.10-192.168.1.50` or `192.168.1.10-50`
List<ProbeTarget> parseTargetExpression(
  String raw, {
  int defaultPort = 53318,
  int maxHosts = 512,
}) {
  final text = raw.trim();
  if (text.isEmpty) return const <ProbeTarget>[];

  // Extract optional trailing :port when not conflicting with CIDR or range.
  String expr = text;
  int port = defaultPort;
  final portMatch = RegExp(r'^([^:\s]+):(\d{1,5})$').firstMatch(text);
  if (portMatch != null) {
    final p = int.tryParse(portMatch.group(2)!);
    if (p == null || p < 1 || p > 65535) return const <ProbeTarget>[];
    expr = portMatch.group(1)!;
    port = p;
  }

  // 1. Short subnet syntax: 192.168.1 / 192.168.1. / 192.168.1.x / 192.168.1.*
  final shortSubnet =
      RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:\.(?:x|X|\*))?\.?$')
          .firstMatch(expr);
  if (shortSubnet != null) {
    final a = int.parse(shortSubnet.group(1)!);
    final b = int.parse(shortSubnet.group(2)!);
    final c = int.parse(shortSubnet.group(3)!);
    if (!_isValidOctet(a) || !_isValidOctet(b) || !_isValidOctet(c)) {
      return const <ProbeTarget>[];
    }
    final label = '$a.$b.$c.0/24';
    return List.generate(
      254,
      (i) => ProbeTarget(ip: '$a.$b.$c.${i + 1}', port: port, subnetLabel: label),
    );
  }

  // 2. CIDR syntax: 192.168.1.0/24
  if (expr.contains('/')) {
    final parts = expr.split('/');
    if (parts.length != 2) return const <ProbeTarget>[];
    final octets = parseIpv4Octets(parts[0]);
    final prefix = int.tryParse(parts[1]);
    if (octets == null || prefix == null || prefix < 22 || prefix > 32) {
      return const <ProbeTarget>[];
    }
    final ipInt = (octets[0] << 24) |
        (octets[1] << 16) |
        (octets[2] << 8) |
        octets[3];
    if (prefix == 32) {
      final ip = octets.join('.');
      return [
        ProbeTarget(
          ip: ip,
          port: port,
          subnetLabel: '${octets[0]}.${octets[1]}.${octets[2]}.0/24',
        ),
      ];
    }
    final mask = (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
    final network = ipInt & mask;
    final broadcast = network | (~mask & 0xFFFFFFFF);
    final start = prefix <= 30 ? network + 1 : network;
    final end = prefix <= 30 ? broadcast - 1 : broadcast;
    final count = end - start + 1;
    if (count <= 0 || count > maxHosts) return const <ProbeTarget>[];

    final label =
        '${(network >> 24) & 0xFF}.${(network >> 16) & 0xFF}.${(network >> 8) & 0xFF}.${network & 0xFF}/$prefix';
    final targets = <ProbeTarget>[];
    for (var addr = start; addr <= end; addr++) {
      final ip =
          '${(addr >> 24) & 0xFF}.${(addr >> 16) & 0xFF}.${(addr >> 8) & 0xFF}.${addr & 0xFF}';
      targets.add(ProbeTarget(ip: ip, port: port, subnetLabel: label));
    }
    return targets;
  }

  // 3. IP range syntax: 192.168.1.10-50 or 192.168.1.10-192.168.1.50
  if (expr.contains('-')) {
    final parts = expr.split('-');
    if (parts.length != 2) return const <ProbeTarget>[];
    final startOctets = parseIpv4Octets(parts[0]);
    if (startOctets == null) return const <ProbeTarget>[];
    final right = parts[1].trim();
    List<int>? endOctets;
    if (right.contains('.')) {
      endOctets = parseIpv4Octets(right);
    } else {
      final endLast = int.tryParse(right);
      if (endLast != null && _isValidOctet(endLast)) {
        endOctets = [startOctets[0], startOctets[1], startOctets[2], endLast];
      }
    }
    if (endOctets == null) return const <ProbeTarget>[];
    final startInt = (startOctets[0] << 24) |
        (startOctets[1] << 16) |
        (startOctets[2] << 8) |
        startOctets[3];
    final endInt = (endOctets[0] << 24) |
        (endOctets[1] << 16) |
        (endOctets[2] << 8) |
        endOctets[3];
    final lo = startInt <= endInt ? startInt : endInt;
    final hi = startInt <= endInt ? endInt : startInt;
    if (hi - lo + 1 > maxHosts) return const <ProbeTarget>[];
    final label = '${startOctets.join('.')}-$right';
    final targets = <ProbeTarget>[];
    for (var addr = lo; addr <= hi; addr++) {
      final ip =
          '${(addr >> 24) & 0xFF}.${(addr >> 16) & 0xFF}.${(addr >> 8) & 0xFF}.${addr & 0xFF}';
      targets.add(ProbeTarget(ip: ip, port: port, subnetLabel: label));
    }
    return targets;
  }

  // 4. Single IP
  final single = parseIpv4Octets(expr);
  if (single != null) {
    return [
      ProbeTarget(
        ip: single.join('.'),
        port: port,
        subnetLabel: '${single[0]}.${single[1]}.${single[2]}.0/24',
      ),
    ];
  }

  return const <ProbeTarget>[];
}

String? validateTargetExpression(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return '请输入网段或 IP 地址';
  final targets = parseTargetExpression(text);
  if (targets.isEmpty) {
    return '格式无效，支持 192.168.1、192.168.1.0/24、192.168.1.10-50 或 IP:端口（单次最多 512 个地址）';
  }
  return null;
}

String? normalizeSubnetRule(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final short =
      RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:\.(?:x|X|\*))?\.?$')
          .firstMatch(text);
  if (short != null) {
    final a = int.parse(short.group(1)!);
    final b = int.parse(short.group(2)!);
    final c = int.parse(short.group(3)!);
    if (_isValidOctet(a) && _isValidOctet(b) && _isValidOctet(c)) {
      return '$a.$b.$c.0/24';
    }
  }
  return text;
}

bool isVirtualInterfaceName(String name) {
  final lower = name.toLowerCase();
  return lower.contains('vmware') ||
      lower.contains('virtual') ||
      lower.contains('hyper-v') ||
      lower.contains('vethernet') ||
      lower.contains('docker') ||
      lower.contains('vbox') ||
      lower.contains('tailscale') ||
      lower.contains('zerotier') ||
      lower.contains('clash') ||
      lower.contains('meta') ||
      lower.contains('mihomo') ||
      lower.contains('sing-box') ||
      lower.contains('singbox') ||
      lower.contains('flclash') ||
      lower.contains('wintun') ||
      lower.contains('utun') ||
      lower.contains('wireguard') ||
      lower.contains('hamachi') ||
      lower.contains('radmin') ||
      lower.contains('npcap') ||
      lower.contains('tun') ||
      lower.contains('tap') ||
      lower.contains('wsl') ||
      lower.contains('loopback') ||
      lower.contains('bluetooth') ||
      lower.contains('蓝牙') ||
      lower.contains('本地连接*') ||
      lower.contains('local area connection*');
}

int _lanPriority(LocalInterfaceInfo info) {
  if (info.isVirtualHint) return 50;
  final o = parseIpv4Octets(info.ip);
  if (o == null) return 99;
  if (o[0] == 192 && o[1] == 168) return 0;
  if (o[0] == 10) return 10;
  if (o[0] == 172 && o[1] >= 16 && o[1] <= 31) return 20;
  return 40;
}

Future<List<LocalInterfaceInfo>> listLocalIpv4Interfaces() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final results = <LocalInterfaceInfo>[];
    final seenIps = <String>{};
    for (final iface in interfaces) {
      final isVirtualName = isVirtualInterfaceName(iface.name);
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (isExcludedLocalIp(ip)) continue;
        if (!seenIps.add(ip)) continue;
        results.add(
          LocalInterfaceInfo(
            name: iface.name,
            ip: ip,
            isVirtualHint: isVirtualName || _isCgnatIp(ip),
          ),
        );
      }
    }
    results.sort((a, b) {
      final pa = _lanPriority(a);
      final pb = _lanPriority(b);
      if (pa != pb) return pa.compareTo(pb);
      return a.ip.compareTo(b.ip);
    });
    return results;
  } catch (_) {
    return const <LocalInterfaceInfo>[];
  }
}

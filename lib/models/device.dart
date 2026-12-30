import 'dart:io';

export '../core/device_names.dart' show generateFriendlyDeviceAlias;

enum DevicePlatform {
  windows,
  android,
  macos,
  linux,
  ios,
  unknown;

  static DevicePlatform current() {
    if (Platform.isWindows) return DevicePlatform.windows;
    if (Platform.isAndroid) return DevicePlatform.android;
    if (Platform.isMacOS) return DevicePlatform.macos;
    if (Platform.isLinux) return DevicePlatform.linux;
    if (Platform.isIOS) return DevicePlatform.ios;
    return DevicePlatform.unknown;
  }

  static DevicePlatform fromName(String? value) {
    for (final item in DevicePlatform.values) {
      if (item.name == value) return item;
    }
    return DevicePlatform.unknown;
  }

  String get displayLabel => switch (this) {
        DevicePlatform.windows => 'Windows',
        DevicePlatform.android => 'Android',
        DevicePlatform.macos => 'macOS',
        DevicePlatform.linux => 'Linux',
        DevicePlatform.ios => 'iOS',
        DevicePlatform.unknown => '设备',
      };
}

enum DiscoverySource {
  multicast,
  subnetScan,
  crossSubnet,
  manual,
  inbound;

  static DiscoverySource fromName(String? value) {
    for (final item in DiscoverySource.values) {
      if (item.name == value) return item;
    }
    return DiscoverySource.manual;
  }

  String get label => switch (this) {
        DiscoverySource.multicast => '同网段',
        DiscoverySource.subnetScan => '同网段',
        DiscoverySource.crossSubnet => '跨网段',
        DiscoverySource.manual => '手动',
        DiscoverySource.inbound => '对方接入',
      };
}

class LocalDeviceInfo {
  const LocalDeviceInfo({
    required this.id,
    required this.alias,
    required this.platform,
    required this.port,
    required this.version,
    required this.localIps,
    this.certFingerprint = '',
    this.deviceModel = '',
  });

  final String id;
  final String alias;
  final DevicePlatform platform;
  final int port;
  final String version;
  final List<String> localIps;
  final String certFingerprint;
  final String deviceModel;

  Map<String, dynamic> toJson() => {
        'app': 'zysend',
        'id': id,
        'alias': alias,
        'platform': platform.name,
        'port': port,
        'version': version,
        'localIps': localIps,
        'certFingerprint': certFingerprint,
        'deviceModel': deviceModel,
      };

  factory LocalDeviceInfo.fromJson(Map<String, dynamic> json) {
    final rawIps = json['localIps'];
    return LocalDeviceInfo(
      id: (json['id'] as String?) ?? '',
      alias: (json['alias'] as String?) ?? '未知设备',
      platform: DevicePlatform.fromName(json['platform'] as String?),
      port: (json['port'] as num?)?.toInt() ?? 53318,
      version: (json['version'] as String?) ?? '0.0.3',
      localIps: rawIps is List
          ? rawIps.whereType<String>().toList()
          : const <String>[],
      certFingerprint: ((json['certFingerprint'] as String?) ?? '').toUpperCase(),
      deviceModel: ((json['deviceModel'] as String?) ?? '').trim(),
    );
  }
}

class PeerDevice {
  const PeerDevice({
    required this.id,
    required this.alias,
    required this.platform,
    required this.ip,
    required this.port,
    required this.discoverySource,
    required this.isOnline,
    required this.isConnected,
    required this.isPinned,
    required this.lastSeen,
    this.localAlias,
    this.certFingerprint = '',
    this.certificateMismatch = false,
    this.deviceModel = '',
    this.unreadCount = 0,
    this.lastMessagePreview,
    this.lastMessageTime,
  });

  final String id;
  final String alias;
  final String? localAlias;
  final DevicePlatform platform;
  final String ip;
  final int port;
  final DiscoverySource discoverySource;
  final bool isOnline;
  final bool isConnected;
  final bool isPinned;
  final DateTime lastSeen;
  final String certFingerprint;
  final bool certificateMismatch;
  final String deviceModel;
  final int unreadCount;
  final String? lastMessagePreview;
  final DateTime? lastMessageTime;

  /// Returns the local-only remark name when set, otherwise the remote alias.
  String get displayName {
    final remark = localAlias?.trim();
    if (remark != null && remark.isNotEmpty) return remark;
    return alias;
  }

  PeerDevice copyWith({
    String? id,
    String? alias,
    String? localAlias,
    bool clearLocalAlias = false,
    DevicePlatform? platform,
    String? ip,
    int? port,
    DiscoverySource? discoverySource,
    bool? isOnline,
    bool? isConnected,
    bool? isPinned,
    DateTime? lastSeen,
    String? certFingerprint,
    bool? certificateMismatch,
    String? deviceModel,
    int? unreadCount,
    String? lastMessagePreview,
    DateTime? lastMessageTime,
    bool clearPreview = false,
  }) {
    return PeerDevice(
      id: id ?? this.id,
      alias: alias ?? this.alias,
      localAlias: clearLocalAlias ? null : (localAlias ?? this.localAlias),
      platform: platform ?? this.platform,
      ip: ip ?? this.ip,
      port: port ?? this.port,
      discoverySource: discoverySource ?? this.discoverySource,
      isOnline: isOnline ?? this.isOnline,
      isConnected: isConnected ?? this.isConnected,
      isPinned: isPinned ?? this.isPinned,
      lastSeen: lastSeen ?? this.lastSeen,
      certFingerprint: certFingerprint ?? this.certFingerprint,
      certificateMismatch: certificateMismatch ?? this.certificateMismatch,
      deviceModel: deviceModel ?? this.deviceModel,
      unreadCount: unreadCount ?? this.unreadCount,
      lastMessagePreview:
          clearPreview ? null : (lastMessagePreview ?? this.lastMessagePreview),
      lastMessageTime:
          clearPreview ? null : (lastMessageTime ?? this.lastMessageTime),
    );
  }

  Map<String, dynamic> toPinnedJson() => {
        'id': id,
        'alias': alias,
        if (localAlias != null && localAlias!.trim().isNotEmpty)
          'localAlias': localAlias!.trim(),
        'platform': platform.name,
        'ip': ip,
        'port': port,
        'discoverySource': discoverySource.name,
        'isPinned': isPinned,
        'certFingerprint': certFingerprint,
        'deviceModel': deviceModel,
        'lastSeenMs': lastSeen.millisecondsSinceEpoch,
        'lastMessagePreview': lastMessagePreview,
        'lastMessageTimeMs': lastMessageTime?.millisecondsSinceEpoch,
      };

  factory PeerDevice.fromPinnedJson(Map<String, dynamic> json) {
    final lastSeenMs = (json['lastSeenMs'] as num?)?.toInt();
    final lastMsgMs = (json['lastMessageTimeMs'] as num?)?.toInt();
    final rawLocalAlias = (json['localAlias'] as String?)?.trim();
    return PeerDevice(
      id: (json['id'] as String?) ?? '',
      alias: (json['alias'] as String?) ?? 'Saved device',
      localAlias:
          (rawLocalAlias != null && rawLocalAlias.isNotEmpty)
              ? rawLocalAlias
              : null,
      platform: DevicePlatform.fromName(json['platform'] as String?),
      ip: (json['ip'] as String?) ?? '',
      port: (json['port'] as num?)?.toInt() ?? 53318,
      discoverySource:
          DiscoverySource.fromName(json['discoverySource'] as String?),
      isOnline: false,
      isConnected: false,
      isPinned: (json['isPinned'] as bool?) ?? true,
      certFingerprint: ((json['certFingerprint'] as String?) ?? '').toUpperCase(),
      deviceModel: ((json['deviceModel'] as String?) ?? '').trim(),
      lastSeen: lastSeenMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastSeenMs)
          : DateTime.fromMillisecondsSinceEpoch(0),
      lastMessagePreview: json['lastMessagePreview'] as String?,
      lastMessageTime: lastMsgMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastMsgMs)
          : null,
    );
  }
}

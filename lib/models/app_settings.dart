import 'package:flutter/material.dart';

enum ReceiveMode {
  ask,
  whitelist,
  autoAccept;

  static ReceiveMode fromName(String? value) {
    for (final mode in ReceiveMode.values) {
      if (mode.name == value) return mode;
    }
    return ReceiveMode.ask;
  }

  String get label => switch (this) {
        ReceiveMode.ask => '关闭',
        ReceiveMode.whitelist => '白名单',
        ReceiveMode.autoAccept => '默认接收',
      };

  String get description => switch (this) {
        ReceiveMode.ask => '收到未配对设备的消息或文件时弹窗提醒确认',
        ReceiveMode.whitelist => '仅白名单设备自动接收，其他设备弹窗确认',
        ReceiveMode.autoAccept => '自动接收所有在线设备发来的消息与文件',
      };
}

class AppSettings {
  const AppSettings({
    required this.deviceId,
    required this.alias,
    this.port = 53318,
    this.autoScanAdjacentSubnets = true,
    this.receiveMode = ReceiveMode.ask,
    this.whitelistedPeerIds = const <String>[],
    this.whitelistedPeerNames = const <String, String>{},
    this.customSubnets = const <String>[],
    this.saveDirectory,
    this.themeMode = ThemeMode.system,
    this.localeCode,
    this.windowsSendToInitialized = false,
  });

  final String deviceId;
  final String alias;
  final int port;
  final bool autoScanAdjacentSubnets;
  final ReceiveMode receiveMode;
  final List<String> whitelistedPeerIds;
  final Map<String, String> whitelistedPeerNames;
  final List<String> customSubnets;
  final String? saveDirectory;
  final ThemeMode themeMode;
  final String? localeCode;
  final bool windowsSendToInitialized;

  bool get autoAcceptFiles => receiveMode == ReceiveMode.autoAccept;

  AppSettings copyWith({
    String? deviceId,
    String? alias,
    int? port,
    bool? autoScanAdjacentSubnets,
    ReceiveMode? receiveMode,
    List<String>? whitelistedPeerIds,
    Map<String, String>? whitelistedPeerNames,
    List<String>? customSubnets,
    String? saveDirectory,
    bool clearSaveDirectory = false,
    ThemeMode? themeMode,
    String? localeCode,
    bool clearLocaleCode = false,
    bool? windowsSendToInitialized,
  }) {
    return AppSettings(
      deviceId: deviceId ?? this.deviceId,
      alias: alias ?? this.alias,
      port: port ?? this.port,
      autoScanAdjacentSubnets:
          autoScanAdjacentSubnets ?? this.autoScanAdjacentSubnets,
      receiveMode: receiveMode ?? this.receiveMode,
      whitelistedPeerIds: whitelistedPeerIds ?? this.whitelistedPeerIds,
      whitelistedPeerNames: whitelistedPeerNames ?? this.whitelistedPeerNames,
      customSubnets: customSubnets ?? this.customSubnets,
      saveDirectory:
          clearSaveDirectory ? null : (saveDirectory ?? this.saveDirectory),
      themeMode: themeMode ?? this.themeMode,
      localeCode: clearLocaleCode ? null : (localeCode ?? this.localeCode),
      windowsSendToInitialized:
          windowsSendToInitialized ?? this.windowsSendToInitialized,
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'alias': alias,
        'port': port,
        'autoScanAdjacentSubnets': autoScanAdjacentSubnets,
        'receiveMode': receiveMode.name,
        'autoAcceptFiles': autoAcceptFiles,
        'whitelistedPeerIds': whitelistedPeerIds,
        'whitelistedPeerNames': whitelistedPeerNames,
        'customSubnets': customSubnets,
        'saveDirectory': saveDirectory,
        'themeMode': themeMode.name,
        'localeCode': localeCode,
        'windowsSendToInitialized': windowsSendToInitialized,
      };

  factory AppSettings.fromJson(
    Map<String, dynamic> json, {
    required String fallbackDeviceId,
    required String fallbackAlias,
  }) {
    final modeName = json['themeMode'] as String?;
    final themeMode = switch (modeName) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    final rawReceiveMode = json['receiveMode'] as String?;
    final receiveMode = rawReceiveMode != null
        ? ReceiveMode.fromName(rawReceiveMode)
        : (((json['autoAcceptFiles'] as bool?) ?? false)
            ? ReceiveMode.autoAccept
            : ReceiveMode.ask);
    final rawWhitelist = json['whitelistedPeerIds'];
    final rawWhitelistNames = json['whitelistedPeerNames'];
    final whitelistNames = <String, String>{};
    if (rawWhitelistNames is Map) {
      rawWhitelistNames.forEach((k, v) {
        if (k is String && v is String && v.trim().isNotEmpty) {
          whitelistNames[k] = v.trim();
        }
      });
    }
    final rawSubnets = json['customSubnets'];
    final rawLocaleCode = (json['localeCode'] as String?)?.trim();
    return AppSettings(
      deviceId: (json['deviceId'] as String?)?.isNotEmpty == true
          ? json['deviceId'] as String
          : fallbackDeviceId,
      alias: (json['alias'] as String?)?.trim().isNotEmpty == true
          ? (json['alias'] as String).trim()
          : fallbackAlias,
      port: ((json['port'] as num?)?.toInt() ?? 53318).clamp(1024, 65520),
      autoScanAdjacentSubnets:
          (json['autoScanAdjacentSubnets'] as bool?) ?? true,
      receiveMode: receiveMode,
      whitelistedPeerIds: rawWhitelist is List
          ? rawWhitelist.whereType<String>().toList()
          : const <String>[],
      whitelistedPeerNames: whitelistNames,
      customSubnets: rawSubnets is List
          ? rawSubnets.whereType<String>().toList()
          : const <String>[],
      saveDirectory: json['saveDirectory'] as String?,
      themeMode: themeMode,
      localeCode:
          (rawLocaleCode != null && rawLocaleCode.isNotEmpty)
              ? rawLocaleCode
              : null,
      windowsSendToInitialized:
          (json['windowsSendToInitialized'] as bool?) ?? false,
    );
  }
}

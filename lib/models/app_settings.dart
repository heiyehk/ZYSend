import 'package:flutter/material.dart';

enum ReceiveMode {
  whitelist,
  autoAccept;

  static ReceiveMode fromName(String? value) {
    return value == 'autoAccept'
        ? ReceiveMode.autoAccept
        : ReceiveMode.whitelist;
  }
}

class AppSettings {
  const AppSettings({
    required this.deviceId,
    required this.alias,
    this.port = 53318,
    this.autoScanAdjacentSubnets = true,
    this.receiveMode = ReceiveMode.whitelist,
    this.whitelistedPeerIds = const <String>[],
    this.whitelistedPeerNames = const <String, String>{},
    this.customSubnets = const <String>[],
    this.saveDirectory,
    this.themeMode = ThemeMode.system,
    this.localeCode,
    this.windowsSendToInitialized = false,
    this.minimizeToTrayOnClose = true,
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
  final bool minimizeToTrayOnClose;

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
    bool? minimizeToTrayOnClose,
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
      minimizeToTrayOnClose:
          minimizeToTrayOnClose ?? this.minimizeToTrayOnClose,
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
        'minimizeToTrayOnClose': minimizeToTrayOnClose,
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
            : ReceiveMode.whitelist);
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
      minimizeToTrayOnClose:
          (json['minimizeToTrayOnClose'] as bool?) ?? true,
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../l10n/app_localizations.dart';
import 'format_utils.dart';

class PickedLocalFile {
  const PickedLocalFile({
    required this.path,
    required this.name,
    required this.size,
    required this.mimeType,
  });

  final String path;
  final String name;
  final int size;
  final String mimeType;
}

class SavedPublicFile {
  const SavedPublicFile({
    required this.displayPath,
    required this.contentUri,
    this.localPath,
    this.sourceDeleted = false,
  });

  final String displayPath;
  final String contentUri;
  final String? localPath;
  final bool sourceDeleted;
}

class WindowsFirewallStatus {
  const WindowsFirewallStatus({
    required this.allowed,
    required this.firewallEnabled,
    required this.isPublicProfile,
  });

  final bool allowed;
  final bool firewallEnabled;
  final bool isPublicProfile;

  static WindowsFirewallStatus? fromMap(Map<dynamic, dynamic>? raw) {
    if (raw == null) return null;
    final allowed = raw['allowed'];
    if (allowed is! bool) return null;
    return WindowsFirewallStatus(
      allowed: allowed,
      firewallEnabled: (raw['firewallEnabled'] as bool?) ?? true,
      isPublicProfile: (raw['isPublicProfile'] as bool?) ?? false,
    );
  }
}

class PendingSharePayload {
  const PendingSharePayload({
    this.text,
    this.files = const <PickedLocalFile>[],
  });

  final String? text;
  final List<PickedLocalFile> files;

  bool get isEmpty =>
      (text == null || text!.trim().isEmpty) && files.isEmpty;

  String summaryFor(AppLocalizations l10n) {
    if (files.isNotEmpty) {
      if (files.length == 1) return files.first.name;
      return l10n.nFilesSummary(files.length, files.first.name);
    }
    final t = (text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > 48 ? '${t.substring(0, 48)}...' : t;
  }

  String get summary {
    if (files.isNotEmpty) {
      if (files.length == 1) return files.first.name;
      return '${files.length} files (${files.first.name}...)';
    }
    final t = (text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length > 48 ? '${t.substring(0, 48)}...' : t;
  }
}

enum TaskbarProgressState { none, normal, indeterminate, error }

class NotificationActionButton {
  const NotificationActionButton({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;

  Map<String, String> toMap() => {'id': id, 'label': label};
}

class SystemNotificationRequest {
  const SystemNotificationRequest({
    required this.id,
    required this.category,
    required this.title,
    required this.body,
    this.subText,
    this.progress,
    this.ongoing = false,
    this.silent = false,
    this.actions = const <NotificationActionButton>[],
    this.payload = const <String, String>{},
  });

  final String id;
  final String category;
  final String title;
  final String body;
  final String? subText;
  final int? progress;
  final bool ongoing;
  final bool silent;
  final List<NotificationActionButton> actions;
  final Map<String, String> payload;

  Map<String, dynamic> toMap() => {
        'id': id,
        'category': category,
        'title': title,
        'body': body,
        if (subText != null && subText!.isNotEmpty) 'subText': subText,
        if (progress != null) 'progress': progress,
        'ongoing': ongoing,
        'silent': silent,
        'actions': actions.map((a) => a.toMap()).toList(),
        'payload': payload,
      };
}

class NotificationActionEvent {
  const NotificationActionEvent({
    required this.notificationId,
    required this.actionId,
    this.payload = const <String, String>{},
  });

  final String notificationId;
  final String actionId;
  final Map<String, String> payload;

  static NotificationActionEvent? fromDynamic(dynamic raw) {
    if (raw is! Map) return null;
    final notificationId = (raw['notificationId'] as String?) ?? '';
    final actionId = (raw['actionId'] as String?) ?? 'open';
    final rawPayload = raw['payload'];
    final payload = <String, String>{};
    if (rawPayload is Map) {
      rawPayload.forEach((key, value) {
        if (key is String && value != null) {
          payload[key] = value.toString();
        }
      });
    }
    return NotificationActionEvent(
      notificationId: notificationId,
      actionId: actionId,
      payload: payload,
    );
  }
}

/// Zero-plugin native bridge backed by `MethodChannel("io.github.heiyehk.zysend/platform")`.
///
/// Implemented in `MainActivity.kt` (Android) and `flutter_window.cpp` (Windows)
/// so the project builds without Windows Developer Mode plugin symlinks.
class PlatformBridge {
  PlatformBridge({
    this._appDataDirOverride,
    this._cacheDirOverride,
    this._managedCacheDirsOverride,
  }) {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static const _channel = MethodChannel('io.github.heiyehk.zysend/platform');

  final Directory? _appDataDirOverride;
  final Directory? _cacheDirOverride;
  final List<Directory>? _managedCacheDirsOverride;

  bool get hasDirOverride =>
      _appDataDirOverride != null ||
      _cacheDirOverride != null ||
      _managedCacheDirsOverride != null;
  final StreamController<List<String>> _droppedFilesController =
      StreamController<List<String>>.broadcast();
  final StreamController<PendingSharePayload> _incomingShareController =
      StreamController<PendingSharePayload>.broadcast();
  final StreamController<NotificationActionEvent>
      _notificationActionController =
      StreamController<NotificationActionEvent>.broadcast();
  final StreamController<bool> _windowVisibilityController =
      StreamController<bool>.broadcast();

  Stream<List<String>> get onFilesDropped => _droppedFilesController.stream;
  Stream<PendingSharePayload> get onIncomingShare =>
      _incomingShareController.stream;
  Stream<NotificationActionEvent> get onNotificationAction =>
      _notificationActionController.stream;
  Stream<bool> get onWindowVisibilityChanged =>
      _windowVisibilityController.stream;

  bool get isAndroid => Platform.isAndroid;
  bool get isWindows => Platform.isWindows;
  bool get isMacOS => Platform.isMacOS;
  bool get isLinux => Platform.isLinux;
  bool get isDesktop =>
      Platform.isWindows || Platform.isMacOS || Platform.isLinux;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onFilesDropped') {
      final raw = call.arguments;
      if (raw is List) {
        final paths = raw.whereType<String>().toList();
        if (paths.isNotEmpty && !_droppedFilesController.isClosed) {
          _droppedFilesController.add(paths);
        }
      }
    } else if (call.method == 'onIncomingShare') {
      final payload = _parseShareMap(call.arguments);
      if (payload != null &&
          !payload.isEmpty &&
          !_incomingShareController.isClosed) {
        _incomingShareController.add(payload);
      }
    } else if (call.method == 'onIncomingSharePaths') {
      final raw = call.arguments;
      if (raw is List) {
        final paths = raw.whereType<String>().toList();
        final files = await filesFromPaths(paths);
        if (files.isNotEmpty && !_incomingShareController.isClosed) {
          _incomingShareController.add(PendingSharePayload(files: files));
        }
      }
    } else if (call.method == 'onNotificationAction') {
      final event = NotificationActionEvent.fromDynamic(call.arguments);
      if (event != null && !_notificationActionController.isClosed) {
        _notificationActionController.add(event);
      }
    } else if (call.method == 'onWindowVisibilityChanged') {
      final raw = call.arguments;
      final visible = raw is Map ? (raw['visible'] as bool?) : null;
      if (visible != null && !_windowVisibilityController.isClosed) {
        _windowVisibilityController.add(visible);
      }
    }
    return null;
  }

  PendingSharePayload? _parseShareMap(dynamic raw) {
    if (raw is! Map) return null;
    final type = raw['type'] as String?;
    if (type == 'text') {
      final text = (raw['text'] as String?)?.trim();
      if (text == null || text.isEmpty) return null;
      return PendingSharePayload(text: text);
    }
    if (type == 'files') {
      final list = raw['files'];
      final files = _parsePickedList(list);
      if (files.isEmpty) return null;
      return PendingSharePayload(files: files);
    }
    return null;
  }

  List<PickedLocalFile> _parsePickedList(dynamic raw) {
    if (raw is! List) return const <PickedLocalFile>[];
    final results = <PickedLocalFile>[];
    for (final item in raw) {
      if (item is Map) {
        final path = item['path'] as String?;
        final name = item['name'] as String?;
        final size = (item['size'] as num?)?.toInt() ?? 0;
        final mimeType =
            (item['mimeType'] as String?) ?? guessMimeType(name ?? '');
        if (path != null && name != null) {
          results.add(
            PickedLocalFile(
              path: path,
              name: name,
              size: size,
              mimeType: mimeType,
            ),
          );
        }
      }
    }
    return results;
  }

  void dispose() {
    _droppedFilesController.close();
    _incomingShareController.close();
    _notificationActionController.close();
    _windowVisibilityController.close();
  }

  Future<void> configureTray({
    required bool minimizeToTrayOnClose,
    required String tooltip,
    required String showLabel,
    required String quitLabel,
  }) async {
    if (!isDesktop) return;
    try {
      await _channel.invokeMethod<void>('configureTray', {
        'minimizeToTrayOnClose': minimizeToTrayOnClose,
        'tooltip': tooltip,
        'showLabel': showLabel,
        'quitLabel': quitLabel,
      });
    } catch (_) {
      // Ignore platforms or test environments without native tray support.
    }
  }

  Future<bool> requestNotificationPermission() async {
    try {
      return (await _channel.invokeMethod<bool>(
            'requestNotificationPermission',
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<NotificationActionEvent?> consumePendingNotificationAction() async {
    try {
      final raw = await _channel.invokeMethod<dynamic>(
        'consumePendingNotificationAction',
      );
      return NotificationActionEvent.fromDynamic(raw);
    } catch (_) {
      return null;
    }
  }

  Future<bool> showNotification(SystemNotificationRequest request) async {
    try {
      return (await _channel.invokeMethod<bool>(
            'showNotification',
            request.toMap(),
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> cancelNotification(String id) async {
    if (id.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('cancelNotification', {'id': id});
    } catch (_) {
      // Ignore platforms without notification backend.
    }
  }

  Future<void> updateTaskbarProgress({
    required TaskbarProgressState state,
    int progress = 0,
  }) async {
    try {
      await _channel.invokeMethod<void>('updateTaskbarProgress', {
        'state': state.name,
        'progress': progress.clamp(0, 100),
      });
    } catch (_) {
      // Ignore platforms without taskbar/dock progress integration.
    }
  }

  Future<void> bringToFront() async {
    try {
      await _channel.invokeMethod<void>('bringToFront');
    } catch (_) {
      // Ignore unsupported environments.
    }
  }

  Future<PendingSharePayload?> consumePendingShare() async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<dynamic>('consumePendingShare');
      return _parseShareMap(raw);
    } catch (_) {
      return null;
    }
  }

  /// Reads files (CF_HDROP), images/screenshots (PNG/CF_BITMAP saved as temp PNG),
  /// or plain text from the clipboard. On non-Windows platforms falls back to
  /// Flutter's plain-text clipboard API.
  Future<PendingSharePayload?> readRichClipboard() async {
    if (Platform.isWindows) {
      try {
        final raw =
            await _channel.invokeMapMethod<String, dynamic>('readClipboard');
        if (raw != null) {
          final type = raw['type'] as String?;
          if (type == 'files') {
            final paths = (raw['paths'] is List)
                ? (raw['paths'] as List).whereType<String>().toList()
                : const <String>[];
            final files = await filesFromPaths(paths);
            if (files.isNotEmpty) {
              return PendingSharePayload(files: files);
            }
            return null;
          }
          if (type == 'text') {
            final text = raw['text'] as String?;
            if (text != null && text.trim().isNotEmpty) {
              return PendingSharePayload(text: text);
            }
            return null;
          }
          if (type == 'empty') {
            return null;
          }
        }
      } catch (_) {
        // Fall through to plain text fallback.
      }
    }
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null && text.trim().isNotEmpty) {
        return PendingSharePayload(text: text);
      }
    } catch (_) {}
    return null;
  }

  Future<({String deviceName, String deviceModel})>
      getNativeDeviceInfo() async {
    try {
      final raw =
          await _channel.invokeMapMethod<String, dynamic>('getDeviceInfo');
      if (raw != null) {
        final name = ((raw['deviceName'] as String?) ?? '').trim();
        final model = ((raw['deviceModel'] as String?) ?? '').trim();
        return (deviceName: name, deviceModel: model);
      }
    } catch (_) {
      // Fallback below.
    }
    final envHost =
        (Platform.environment['COMPUTERNAME'] ??
                Platform.environment['HOSTNAME'] ??
                Platform.localHostname)
            .trim();
    return (
      deviceName: envHost,
      deviceModel: Platform.isWindows
          ? 'Windows PC'
          : (Platform.isMacOS
              ? 'macOS'
              : (Platform.isLinux
                  ? 'Linux'
                  : (Platform.isAndroid ? 'Android' : ''))),
    );
  }

  Future<bool> isWindowsSendToEnabled() async {
    if (!Platform.isWindows) return false;
    try {
      return (await _channel.invokeMethod<bool>('isSendToInstalled')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> setWindowsSendToEnabled(bool enabled) async {
    if (!Platform.isWindows) return false;
    return (await _channel.invokeMethod<bool>(
          'setSendToInstalled',
          {'enabled': enabled},
        )) ??
        false;
  }

  Future<WindowsFirewallStatus?> checkWindowsFirewallStatus(int port) async {
    if (!isWindows) return null;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'checkFirewallStatus',
        {'port': port},
      );
      return WindowsFirewallStatus.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  Future<({bool ok, bool cancelled, WindowsFirewallStatus? status})>
      requestAllowWindowsFirewall(int port) async {
    if (!isWindows) {
      return (ok: false, cancelled: false, status: null);
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'allowFirewall',
        {'port': port},
      );
      return (
        ok: (raw?['ok'] as bool?) ?? false,
        cancelled: (raw?['cancelled'] as bool?) ?? false,
        status: WindowsFirewallStatus.fromMap(raw),
      );
    } catch (_) {
      return (ok: false, cancelled: false, status: null);
    }
  }

  Future<Directory> getAppDataDirectory() async {
    if (_appDataDirOverride != null) {
      await _appDataDirOverride.create(recursive: true);
      return _appDataDirOverride;
    }
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.isNotEmpty) {
        final dir = Directory(p.join(appData, 'ZYSend'));
        await dir.create(recursive: true);
        return dir;
      }
    }
    if (Platform.isMacOS) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory(
          p.join(home, 'Library', 'Application Support', 'ZYSend'),
        );
        await dir.create(recursive: true);
        return dir;
      }
    }
    if (Platform.isLinux) {
      final xdg = Platform.environment['XDG_CONFIG_HOME'];
      final home = Platform.environment['HOME'];
      final base = (xdg != null && xdg.isNotEmpty)
          ? xdg
          : (home != null && home.isNotEmpty ? p.join(home, '.config') : null);
      if (base != null) {
        final dir = Directory(p.join(base, 'ZYSend'));
        await dir.create(recursive: true);
        return dir;
      }
    }
    if (Platform.isAndroid) {
      try {
        final path = await _channel.invokeMethod<String>('getAppDataDir');
        if (path != null && path.isNotEmpty) {
          final dir = Directory(path);
          await dir.create(recursive: true);
          return dir;
        }
      } catch (_) {
        // Fallback below if channel unavailable.
      }
    }
    final fallback = Directory(p.join(Directory.systemTemp.path, 'ZYSend'));
    await fallback.create(recursive: true);
    return fallback;
  }

  Future<List<PickedLocalFile>> pickFiles({bool imagesOnly = false}) async {
    if (Platform.isAndroid) {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'pickFiles',
        {'mimeType': imagesOnly ? 'image/*' : '*/*'},
      );
      return _parsePickedList(raw);
    }

    if (Platform.isWindows || Platform.isMacOS) {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'pickFiles',
        {'imagesOnly': imagesOnly},
      );
      if (raw == null) return const <PickedLocalFile>[];
      return filesFromPaths(raw.whereType<String>().toList());
    }

    if (Platform.isLinux) {
      final paths = await _pickFilesLinux(imagesOnly: imagesOnly);
      return filesFromPaths(paths);
    }

    return const <PickedLocalFile>[];
  }

  Future<List<String>> _pickFilesLinux({required bool imagesOnly}) async {
    try {
      final args = <String>[
        '--file-selection',
        '--multiple',
        '--separator=\n',
        if (imagesOnly) '--file-filter=Images | *.jpg *.jpeg *.png *.gif *.webp *.bmp',
      ];
      final res = await Process.run('zenity', args);
      if (res.exitCode == 0) {
        return (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
      if (res.exitCode == 1) return const <String>[];
    } catch (_) {
      // Fallback to kdialog below.
    }
    try {
      final args = <String>[
        '--getopenfilename',
        '--multiple',
        '--separate-output',
        if (imagesOnly) '*.jpg *.jpeg *.png *.gif *.webp *.bmp',
      ];
      final res = await Process.run('kdialog', args);
      if (res.exitCode == 0) {
        return (res.stdout as String)
            .split('\n')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const <String>[];
  }

  Future<List<PickedLocalFile>> filesFromPaths(List<String> paths) async {
    final results = <PickedLocalFile>[];
    for (final filePath in paths) {
      final file = File(filePath);
      if (!await file.exists()) continue;
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final name = p.basename(filePath);
      results.add(
        PickedLocalFile(
          path: filePath,
          name: name,
          size: stat.size,
          mimeType: guessMimeType(name),
        ),
      );
    }
    return results;
  }

  Future<String?> pickSaveDirectory() async {
    if (Platform.isWindows || Platform.isMacOS) {
      return _channel.invokeMethod<String>('pickDirectory');
    }
    if (Platform.isLinux) {
      try {
        final res =
            await Process.run('zenity', ['--file-selection', '--directory']);
        if (res.exitCode == 0) {
          final path = (res.stdout as String).trim();
          return path.isEmpty ? null : path;
        }
        if (res.exitCode == 1) return null;
      } catch (_) {}
      try {
        final res = await Process.run('kdialog', ['--getexistingdirectory']);
        if (res.exitCode == 0) {
          final path = (res.stdout as String).trim();
          return path.isEmpty ? null : path;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Directory> getDefaultSaveDirectory() async {
    if (Platform.isWindows) {
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        final dir = Directory(p.join(userProfile, 'Downloads', 'ZYSend'));
        await dir.create(recursive: true);
        return dir;
      }
    }
    if (Platform.isMacOS || Platform.isLinux) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) {
        final dir = Directory(p.join(home, 'Downloads', 'ZYSend'));
        await dir.create(recursive: true);
        return dir;
      }
    }
    final dataDir = await getAppDataDirectory();
    final dir = Directory(p.join(dataDir.path, 'received'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<SavedPublicFile?> persistReceivedFileToPublicDownloads(
    String sourcePath,
    String fileName,
    String mimeType,
  ) async {
    if (!Platform.isAndroid) return null;
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'saveToDownloads',
      {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
      },
    );
    if (res == null) return null;
    final rawLocal = (res['localPath'] as String?)?.trim() ?? '';
    return SavedPublicFile(
      displayPath:
          (res['displayPath'] as String?) ?? 'Download/ZYSend/$fileName',
      contentUri: (res['contentUri'] as String?) ?? '',
      localPath: rawLocal.isEmpty ? null : rawLocal,
      sourceDeleted: res['sourceDeleted'] == true,
    );
  }

  Future<Directory> getCacheDirectory() async {
    if (_cacheDirOverride != null) {
      await _cacheDirOverride.create(recursive: true);
      return _cacheDirOverride;
    }
    if (Platform.isAndroid) {
      try {
        final path = await _channel.invokeMethod<String>('getCacheDir');
        if (path != null && path.isNotEmpty) {
          final dir = Directory(path);
          await dir.create(recursive: true);
          return dir;
        }
      } catch (_) {
        // Fallback below if channel unavailable.
      }
      final appData = await getAppDataDirectory();
      final fallback = Directory(p.join(appData.path, 'cache'));
      await fallback.create(recursive: true);
      return fallback;
    }
    if (Platform.isWindows) {
      return Directory(p.join(Directory.systemTemp.path, 'ZYSend', 'clipboard'));
    }
    final appData = await getAppDataDirectory();
    return Directory(p.join(appData.path, 'cache'));
  }

  Future<List<Directory>> getManagedCacheDirectories() async {
    final override = _managedCacheDirsOverride;
    if (override != null) return List<Directory>.from(override);
    if (_cacheDirOverride != null) {
      final base = _cacheDirOverride.path;
      return [
        Directory(p.join(base, 'outgoing')),
        Directory(p.join(base, 'thumbs')),
        Directory(p.join(base, 'install')),
        if (_appDataDirOverride != null)
          Directory(p.join(_appDataDirOverride.path, 'received')),
      ];
    }
    if (_appDataDirOverride != null) {
      return [Directory(p.join(_appDataDirOverride.path, 'cache'))];
    }
    if (Platform.isAndroid) {
      final cache = await getCacheDirectory();
      final appData = await getAppDataDirectory();
      return [
        Directory(p.join(cache.path, 'outgoing')),
        Directory(p.join(cache.path, 'thumbs')),
        Directory(p.join(cache.path, 'install')),
        Directory(p.join(appData.path, 'received')),
      ];
    }
    if (Platform.isWindows) {
      return [Directory(p.join(Directory.systemTemp.path, 'ZYSend', 'clipboard'))];
    }
    final appData = await getAppDataDirectory();
    return [Directory(p.join(appData.path, 'cache'))];
  }

  Future<Directory?> getOutgoingCacheDirectory() async {
    if (_cacheDirOverride != null) {
      return Directory(p.join(_cacheDirOverride.path, 'outgoing'));
    }
    if (Platform.isAndroid) {
      final cache = await getCacheDirectory();
      return Directory(p.join(cache.path, 'outgoing'));
    }
    return null;
  }

  Future<String?> createImageThumbnail(
    String sourcePath, {
    int maxDimension = 720,
    int quality = 78,
  }) async {
    if (!Platform.isAndroid || sourcePath.isEmpty) return null;
    try {
      final path = await _channel.invokeMethod<String>(
        'createImageThumbnail',
        {
          'sourcePath': sourcePath,
          'maxDimension': maxDimension,
          'quality': quality,
        },
      );
      return (path != null && path.isNotEmpty) ? path : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> deletePublicFile(String contentUri) async {
    if (!Platform.isAndroid || contentUri.isEmpty) return false;
    try {
      return (await _channel.invokeMethod<bool>(
            'deletePublicFile',
            {'contentUri': contentUri},
          )) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> copyImageToClipboard({
    required String? localPath,
    String? contentUri,
    String? mimeType,
  }) async {
    if (Platform.isAndroid) {
      try {
        return (await _channel.invokeMethod<bool>('copyImageToClipboard', {
              'filePath': localPath ?? '',
              'contentUri': contentUri ?? '',
              'mimeType': mimeType ?? 'image/*',
            })) ??
            false;
      } catch (_) {
        return false;
      }
    }
    if (localPath == null || localPath.isEmpty) return false;
    if (Platform.isWindows || Platform.isMacOS) {
      try {
        return (await _channel.invokeMethod<bool>(
              'copyImageToClipboard',
              {'path': localPath},
            )) ??
            false;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isLinux) {
      final resolvedMime =
          (mimeType != null && mimeType.startsWith('image/'))
              ? mimeType
              : guessMimeType(localPath);
      try {
        final proc = await Process.start('wl-copy', ['--type', resolvedMime]);
        proc.stdin.add(await File(localPath).readAsBytes());
        await proc.stdin.close();
        if (await proc.exitCode == 0) return true;
      } catch (_) {}
      try {
        final res = await Process.run(
          'xclip',
          ['-selection', 'clipboard', '-t', resolvedMime, '-i', localPath],
        );
        return res.exitCode == 0;
      } catch (_) {}
    }
    return false;
  }

  Future<bool> copyFileToClipboard(String localPath) async {
    if (localPath.isEmpty) return false;
    if (Platform.isWindows || Platform.isMacOS) {
      try {
        return (await _channel.invokeMethod<bool>(
              'copyFileToClipboard',
              {'path': localPath},
            )) ??
            false;
      } catch (_) {
        return false;
      }
    }
    if (Platform.isLinux) {
      final uriText = '${Uri.file(localPath)}\n';
      try {
        final proc = await Process.start('wl-copy', ['--type', 'text/uri-list']);
        proc.stdin.write(uriText);
        await proc.stdin.close();
        if (await proc.exitCode == 0) return true;
      } catch (_) {}
      try {
        final proc = await Process.start(
          'xclip',
          ['-selection', 'clipboard', '-t', 'text/uri-list'],
        );
        proc.stdin.write(uriText);
        await proc.stdin.close();
        return await proc.exitCode == 0;
      } catch (_) {}
    }
    return false;
  }

  Future<bool> shareFile({
    required String? localPath,
    String? contentUri,
    String? mimeType,
  }) async {
    if (!Platform.isAndroid) return false;
    final res = await _channel.invokeMethod<bool>('shareFile', {
      'filePath': localPath ?? '',
      'contentUri': contentUri ?? '',
      'mimeType': mimeType ?? '*/*',
    });
    return res ?? false;
  }

  Future<bool> openFile({
    required String? localPath,
    String? contentUri,
    String? mimeType,
  }) async {
    if (Platform.isAndroid) {
      final opened = await _channel.invokeMethod<bool>('openFile', {
        'filePath': localPath ?? '',
        'contentUri': contentUri ?? '',
        'mimeType': mimeType ?? '*/*',
      });
      return opened ?? true;
    }
    if (localPath == null || localPath.isEmpty) {
      throw const FileSystemException('File path is empty');
    }
    if (Platform.isWindows) {
      await _channel.invokeMethod<bool>('openTarget', {'target': localPath});
    } else if (Platform.isMacOS) {
      await Process.run('open', [localPath]);
    } else {
      await Process.run('xdg-open', [localPath]);
    }
    return true;
  }

  Future<void> openUrl(String url) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return;
    if (Platform.isAndroid) {
      await _channel.invokeMethod<bool>('openUrl', {'url': trimmed});
      return;
    }
    if (Platform.isWindows) {
      await _channel.invokeMethod<bool>('openTarget', {'target': trimmed});
    } else if (Platform.isMacOS) {
      await Process.run('open', [trimmed]);
    } else {
      await Process.run('xdg-open', [trimmed]);
    }
  }

  Future<void> revealInFolder(String filePath) async {
    if (Platform.isWindows) {
      await _channel.invokeMethod<bool>('revealInFolder', {'path': filePath});
    } else if (Platform.isMacOS) {
      await Process.run('open', ['-R', filePath]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [p.dirname(filePath)]);
    }
  }

  Future<void> openDirectory(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    if (Platform.isWindows) {
      await _channel.invokeMethod<bool>('openTarget', {'target': dirPath});
    } else if (Platform.isMacOS) {
      await Process.run('open', [dirPath]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [dirPath]);
    }
  }

  Future<void> acquireMulticastLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('acquireMulticastLock');
    } catch (_) {
      // Ignore if device refuses multicast lock.
    }
  }

  Future<void> releaseMulticastLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('releaseMulticastLock');
    } catch (_) {
      // Ignore cleanup errors.
    }
  }
}

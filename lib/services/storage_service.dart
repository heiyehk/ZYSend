import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../core/format_utils.dart';
import '../core/platform_bridge.dart';
import '../core/tls_certificate.dart';
import '../models/app_settings.dart';
import '../models/cache_stats.dart';
import '../models/chat_message.dart';
import '../models/device.dart';
import '../models/message_group.dart';

class StorageService {
  StorageService(this._platformBridge);

  static const int maxMessagesPerPeer = 2000;
  final PlatformBridge _platformBridge;
  final Uuid _uuid = const Uuid();
  final Map<String, Future<void>> _writeQueues = {};

  Directory? _baseDir;

  Future<Directory> _ensureBaseDir() async {
    final cached = _baseDir;
    if (cached != null) return cached;
    final dir = await _platformBridge.getAppDataDirectory();
    await dir.create(recursive: true);
    _baseDir = dir;
    return dir;
  }

  Future<Directory> _ensureChatsDir() async {
    final base = await _ensureBaseDir();
    final chats = Directory(p.join(base.path, 'chats'));
    await chats.create(recursive: true);
    return chats;
  }

  Future<File> _settingsFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'settings.json'));
  }

  Future<File> _pinnedPeersFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'pinned_peers.json'));
  }

  Future<File> _chatFile(String peerId) async {
    final chats = await _ensureChatsDir();
    return File(p.join(chats.path, '${sanitizeIdForFile(peerId)}.json'));
  }

  Future<File> _groupsFile(String peerId) async {
    final chats = await _ensureChatsDir();
    return File(p.join(chats.path, '${sanitizeIdForFile(peerId)}.groups.json'));
  }

  Future<File> _tlsCertFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'tls_cert.pem'));
  }

  Future<File> _tlsKeyFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'tls_key.pem'));
  }

  Future<File> _trustedFingerprintsFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'trusted_fingerprints.json'));
  }

  Future<File> _cacheStatsFile() async {
    final base = await _ensureBaseDir();
    return File(p.join(base.path, 'cache_stats.json'));
  }

  Future<CacheStats> loadCacheStats() async {
    try {
      final file = await _cacheStatsFile();
      if (!await file.exists()) return const CacheStats();
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return CacheStats.fromJson(decoded);
      }
    } catch (_) {
      // Ignore corrupt cache stats and start fresh.
    }
    return const CacheStats();
  }

  Future<void> saveCacheStats(CacheStats stats) async {
    try {
      final file = await _cacheStatsFile();
      await _writeJsonFile(file, stats.toJson());
    } catch (_) {
      // Ignore transient disk errors.
    }
  }

  Future<Set<String>> loadReferencedLocalPaths({
    Set<MessageStatus>? statuses,
  }) async {
    final paths = <String>{};
    try {
      final chatsDir = await _ensureChatsDir();
      await for (final entity in chatsDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        if (!name.endsWith('.json') || name.endsWith('.groups.json')) continue;
        try {
          final raw = await entity.readAsString();
          final decoded = jsonDecode(raw);
          if (decoded is! List) continue;
          for (final item in decoded) {
            if (item is! Map<String, dynamic>) continue;
            final msg = ChatMessage.fromJson(item);
            if (statuses != null && !statuses.contains(msg.status)) continue;
            final localPath = msg.localPath;
            if (localPath != null && localPath.isNotEmpty) {
              paths.add(localPath);
            }
          }
        } catch (_) {
          // Skip malformed chat files rather than aborting scan.
        }
      }
    } catch (_) {
      // Ignore directory listing failures.
    }
    return paths;
  }

  Future<TlsIdentity> loadOrCreateTlsIdentity({String commonName = 'ZYSend'}) async {
    try {
      final certFile = await _tlsCertFile();
      final keyFile = await _tlsKeyFile();
      if (await certFile.exists() && await keyFile.exists()) {
        final certPem = await certFile.readAsString();
        final keyPem = await keyFile.readAsString();
        final parsed = parseStoredTlsIdentity(certPem, keyPem);
        if (parsed != null) return parsed;
      }
    } catch (_) {
      // Regenerate below.
    }
    return regenerateTlsIdentity(commonName: commonName);
  }

  Future<TlsIdentity> regenerateTlsIdentity({String commonName = 'ZYSend'}) async {
    final identity = generateSelfSignedTlsIdentity(commonName: commonName);
    try {
      final certFile = await _tlsCertFile();
      final keyFile = await _tlsKeyFile();
      await certFile.writeAsString(identity.certPem, flush: true);
      await keyFile.writeAsString(identity.keyPem, flush: true);
    } catch (_) {
      // Keep running with in-memory certificate if disk write fails.
    }
    return identity;
  }

  Future<Map<String, String>> loadTrustedFingerprints() async {
    try {
      final file = await _trustedFingerprintsFile();
      if (!await file.exists()) return <String, String>{};
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      final out = <String, String>{};
      decoded.forEach((key, value) {
        if (key is String && value is String && value.isNotEmpty) {
          out[key] = value.toUpperCase();
        }
      });
      return out;
    } catch (_) {
      return <String, String>{};
    }
  }

  Future<void> saveTrustedFingerprints(Map<String, String> fingerprints) async {
    try {
      final file = await _trustedFingerprintsFile();
      await _writeJsonFile(file, fingerprints);
    } catch (_) {
      // Ignore transient disk errors.
    }
  }

  Future<void> _writeJsonFile(File file, Object data) {
    final encoded = jsonEncode(data);
    final key = file.path;
    final previous = _writeQueues[key] ?? Future<void>.value();
    final next = previous.catchError((_) {}).then((_) async {
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(encoded, flush: true);
      if (await file.exists()) {
        await file.delete();
      }
      await temp.rename(file.path);
    });
    _writeQueues[key] = next;
    return next.whenComplete(() {
      if (identical(_writeQueues[key], next)) {
        _writeQueues.remove(key);
      }
    });
  }

  bool _isGenericAlias(String alias) {
    final trimmed = alias.trim();
    return trimmed.isEmpty ||
        trimmed == 'Android 手机' ||
        trimmed == 'Windows 电脑' ||
        trimmed == 'ZYSend 设备' ||
        trimmed.toLowerCase() == 'android';
  }

  Future<AppSettings> loadSettings({
    String? preferredDefaultAlias,
    Locale? locale,
  }) async {
    final fallbackId = _uuid.v4();
    final fallbackAlias =
        (preferredDefaultAlias != null && !_isGenericAlias(preferredDefaultAlias))
            ? preferredDefaultAlias.trim()
            : generateFriendlyDeviceAlias(locale: locale);
    final defaults = AppSettings(
      deviceId: fallbackId,
      alias: fallbackAlias,
    );

    try {
      final file = await _settingsFile();
      if (!await file.exists()) {
        await saveSettings(defaults);
        return defaults;
      }
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        var loaded = AppSettings.fromJson(
          decoded,
          fallbackDeviceId: fallbackId,
          fallbackAlias: fallbackAlias,
        );
        if (_isGenericAlias(loaded.alias)) {
          loaded = loaded.copyWith(alias: fallbackAlias);
          await saveSettings(loaded);
        }
        return loaded;
      }
    } catch (_) {
      // Corrupt settings file: fall back to defaults and rewrite cleanly.
    }
    await saveSettings(defaults);
    return defaults;
  }

  Future<void> saveSettings(AppSettings settings) async {
    try {
      final file = await _settingsFile();
      await _writeJsonFile(file, settings.toJson());
    } catch (_) {
      // Keep running even if disk write fails temporarily.
    }
  }

  Future<List<PeerDevice>> loadPinnedPeers() async {
    try {
      final file = await _pinnedPeersFile();
      if (!await file.exists()) return <PeerDevice>[];
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <PeerDevice>[];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(PeerDevice.fromPinnedJson)
          .where((peer) => peer.id.isNotEmpty && peer.ip.isNotEmpty)
          .toList();
    } catch (_) {
      return <PeerDevice>[];
    }
  }

  Future<void> savePinnedPeers(List<PeerDevice> peers) async {
    try {
      final file = await _pinnedPeersFile();
      final data = peers.map((p) => p.toPinnedJson()).toList();
      await _writeJsonFile(file, data);
    } catch (_) {
      // Ignore transient disk errors.
    }
  }

  Future<List<ChatMessage>> loadMessages(String peerId) async {
    try {
      final file = await _chatFile(peerId);
      if (!await file.exists()) return <ChatMessage>[];
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <ChatMessage>[];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .where((m) => m.id.isNotEmpty)
          .toList();
    } catch (_) {
      return <ChatMessage>[];
    }
  }

  Future<void> saveMessages(String peerId, List<ChatMessage> messages) async {
    try {
      final file = await _chatFile(peerId);
      final trimmed = messages.length > maxMessagesPerPeer
          ? messages.sublist(messages.length - maxMessagesPerPeer)
          : messages;
      final data = trimmed.map((m) => m.toJson()).toList();
      await _writeJsonFile(file, data);
    } catch (_) {
      // Ignore transient disk errors.
    }
  }

  Future<void> deleteMessages(String peerId) async {
    try {
      final file = await _chatFile(peerId);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore deletion errors.
    }
  }

  Future<List<MessageGroup>> loadMessageGroups(String peerId) async {
    try {
      final file = await _groupsFile(peerId);
      if (!await file.exists()) return <MessageGroup>[];
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <MessageGroup>[];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(MessageGroup.fromJson)
          .where((g) => g.id.isNotEmpty)
          .toList();
    } catch (_) {
      return <MessageGroup>[];
    }
  }

  Future<void> saveMessageGroups(
    String peerId,
    List<MessageGroup> groups,
  ) async {
    try {
      final file = await _groupsFile(peerId);
      final data = groups.map((g) => g.toJson()).toList();
      await _writeJsonFile(file, data);
    } catch (_) {
      // Ignore transient disk errors.
    }
  }

  Future<void> deleteMessageGroups(String peerId) async {
    try {
      final file = await _groupsFile(peerId);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {
      // Ignore deletion errors.
    }
  }
}

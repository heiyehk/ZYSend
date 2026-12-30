import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/platform_bridge.dart';
import 'package:zysend/models/app_settings.dart';
import 'package:zysend/models/chat_message.dart';
import 'package:zysend/models/device.dart';
import 'package:zysend/services/storage_service.dart';
import 'package:zysend/state/app_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppController enforces ask, whitelist, and autoAccept receive modes',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_policy_');
    try {
      // Legacy settings migration check
      final migrated = AppSettings.fromJson(
        const {'autoAcceptFiles': true},
        fallbackDeviceId: 'self',
        fallbackAlias: 'Me',
      );
      expect(migrated.receiveMode, ReceiveMode.autoAccept);
      expect(migrated.windowsSendToInitialized, isFalse);

      final roundTripped = AppSettings.fromJson(
        migrated.copyWith(windowsSendToInitialized: true).toJson(),
        fallbackDeviceId: 'self',
        fallbackAlias: 'Me',
      );
      expect(roundTripped.windowsSendToInitialized, isTrue);

      final peer = PeerDevice(
        id: 'unpaired-1',
        alias: '陌生手机',
        platform: DevicePlatform.android,
        ip: '192.168.1.99',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 30),
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(
          deviceId: 'self',
          alias: 'Me',
          receiveMode: ReceiveMode.ask,
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      // 1. Default 'ask' mode queues unpaired text message instead of appending directly.
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 't1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30),
          status: MessageStatus.delivered,
          text: '你好，请确认接收',
        ),
      );
      expect(controller.pendingIncomingCount, 1);
      expect(controller.messagesFor(peer.id), isEmpty);

      // Approving and adding to whitelist reveals the message and persists whitelist.
      await controller.approveIncomingRequest(
        controller.pendingIncomingRequest!,
        addToWhitelist: true,
      );
      expect(controller.pendingIncomingCount, 0);
      expect(controller.messagesFor(peer.id).length, 1);
      expect(controller.isPeerWhitelisted(peer.id), isTrue);

      // 2. 'whitelist' mode skips prompt for whitelisted peer, prompts non-whitelisted peer.
      await controller.setReceiveMode(ReceiveMode.whitelist);
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 't2',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30),
          status: MessageStatus.delivered,
          text: '白名单直通',
        ),
      );
      expect(controller.pendingIncomingCount, 0);
      expect(controller.messagesFor(peer.id).length, 2);

      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'f-unlisted',
          peerId: 'stranger-2',
          direction: MessageDirection.incoming,
          type: MessageType.file,
          timestamp: DateTime(2026, 12, 30),
          status: MessageStatus.pendingAccept,
          transferId: 'tr-1',
          fileName: 'doc.pdf',
          fileSize: 1024,
        ),
      );
      expect(controller.pendingIncomingCount, 1);

      // 3. 'autoAccept' mode never prompts and drains earlier pending requests.
      await controller.setReceiveMode(ReceiveMode.autoAccept);
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 't3',
          peerId: 'stranger-3',
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30),
          status: MessageStatus.delivered,
          text: '自动接收消息',
        ),
      );
      expect(controller.messagesFor('stranger-3').length, 1);
      expect(controller.pendingIncomingCount, 0);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      controller.dispose();
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      try {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  test('selectPeer on empty chats dir allows sending and receiving messages',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_empty_');
    try {
      final peer = PeerDevice(
        id: 'fresh-peer-1',
        alias: '潮汐灯塔',
        platform: DevicePlatform.android,
        ip: '192.168.0.102',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 30),
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(
          deviceId: 'self',
          alias: 'HEIYEHK',
          receiveMode: ReceiveMode.autoAccept,
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      // Loads empty history from disk (no chats/<peerId>.json exists yet).
      await controller.selectPeer(peer.id);
      expect(controller.messagesFor(peer.id), isEmpty);

      // Must NOT throw UnsupportedError on unmodifiable const list.
      await controller.sendText(peer, '第一条真实消息');
      expect(controller.messagesFor(peer.id).length, 1);
      expect(controller.messagesFor(peer.id).first.text, '第一条真实消息');

      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'incoming-1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30),
          status: MessageStatus.delivered,
          text: '对方回复',
        ),
      );
      expect(controller.messagesFor(peer.id).length, 2);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      final chatFile = File(
        '${tempRoot.path}${Platform.pathSeparator}chats${Platform.pathSeparator}${peer.id}.json',
      );
      expect(await chatFile.exists(), isTrue);

      // Unpinned peer with chat/file history must be persisted so it survives restart while offline.
      final storage = StorageService(PlatformBridge(appDataDirOverride: tempRoot));
      final restored = await storage.loadPinnedPeers();
      expect(restored.any((p) => p.id == peer.id && !p.isPinned), isTrue);
      expect(
        restored.firstWhere((p) => p.id == peer.id).lastMessagePreview,
        '对方回复',
      );

      controller.dispose();
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      try {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  test('toggleWhitelistPeer upgrades ask mode and drains waiting requests',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_wl_');
    try {
      final peer = PeerDevice(
        id: 'wl-peer',
        alias: '白名单测试',
        platform: DevicePlatform.android,
        ip: '192.168.0.105',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 30),
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(
          deviceId: 'self',
          alias: 'Me',
          receiveMode: ReceiveMode.ask,
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'wl-file-1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.file,
          timestamp: DateTime(2026, 12, 30, 10, 0),
          status: MessageStatus.pendingAccept,
          transferId: 'tr-wl-1',
          fileName: 'photo.jpg',
          fileSize: 512,
        ),
      );
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'wl-text-1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30, 10, 1),
          status: MessageStatus.delivered,
          text: '顺便发条消息',
        ),
      );
      expect(controller.pendingIncomingCount, 2);
      expect(controller.messagesFor(peer.id), isEmpty);
      expect(controller.isPeerWhitelistAutoAcceptActive(peer.id), isFalse);

      // Toggling per-peer whitelist upgrades ReceiveMode.ask -> ReceiveMode.whitelist.
      await controller.toggleWhitelistPeer(peer.id);
      expect(controller.settings.receiveMode, ReceiveMode.whitelist);
      expect(controller.isPeerWhitelisted(peer.id), isTrue);
      expect(controller.isPeerWhitelistAutoAcceptActive(peer.id), isTrue);
      expect(controller.pendingIncomingCount, 0);
      expect(
        controller.messagesFor(peer.id).map((m) => m.id).toList(),
        ['wl-file-1', 'wl-text-1'],
      );

      // Explicitly turning global receive mode back to ask disables whitelist auto-accept.
      await controller.setReceiveMode(ReceiveMode.ask);
      expect(controller.isPeerWhitelisted(peer.id), isTrue);
      expect(controller.isPeerWhitelistAutoAcceptActive(peer.id), isFalse);
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'wl-file-2',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.file,
          timestamp: DateTime(2026, 12, 30, 10, 2),
          status: MessageStatus.pendingAccept,
          transferId: 'tr-wl-2',
          fileName: 'doc.txt',
          fileSize: 128,
        ),
      );
      expect(controller.pendingIncomingCount, 1);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      controller.dispose();
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      try {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  test('orders late-accepted files by receipt and resent messages by send time',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_ord_');
    try {
      final peer = PeerDevice(
        id: 'ord-peer',
        alias: '排序测试',
        platform: DevicePlatform.android,
        ip: '192.168.0.106',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 30),
      );
      final waitingFile = ChatMessage(
        id: 'f-wait',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 30, 10, 0),
        status: MessageStatus.pendingAccept,
        transferId: 'tr-wait',
        fileName: 'archive.zip',
        fileSize: 1024,
      );
      final newerText = ChatMessage(
        id: 't-new',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.text,
        timestamp: DateTime(2026, 12, 30, 10, 1),
        status: MessageStatus.delivered,
        text: '后发消息',
      );
      final failedOut = ChatMessage(
        id: 't-fail',
        peerId: peer.id,
        direction: MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime(2026, 12, 30, 9, 55),
        status: MessageStatus.failed,
        text: '失败重发消息',
      );
      final staleIncoming = ChatMessage(
        id: 'f-stale',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 30, 9, 50),
        status: MessageStatus.failed,
        transferId: 'tr-stale-1',
        fileName: 'retry.bin',
        fileSize: 100,
      );

      final controller = AppController.forTesting(
        settings: const AppSettings(
          deviceId: 'self',
          alias: 'Me',
          receiveMode: ReceiveMode.whitelist,
          whitelistedPeerIds: ['ord-peer'],
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
        conversations: {
          peer.id: [staleIncoming, failedOut, waitingFile, newerText],
        },
      );

      // Accepting a waiting file moves it to the end (receipt order).
      await controller.acceptFile(waitingFile);
      expect(
        controller.messagesFor(peer.id).map((m) => m.id).toList(),
        ['f-stale', 't-fail', 't-new', 'f-wait'],
      );

      // Retrying a failed outgoing message updates timestamp and sorts by send time.
      await controller.retryText(failedOut);
      final afterRetry = controller.messagesFor(peer.id);
      expect(afterRetry.map((m) => m.id).toList(), [
        'f-stale',
        't-new',
        'f-wait',
        't-fail',
      ]);
      expect(afterRetry.last.timestamp.isAfter(newerText.timestamp), isTrue);

      // Resent incoming file reusing a stale failed id replaces it and appends at the end.
      controller.debugSimulateIncomingMessage(
        staleIncoming.copyWith(
          status: MessageStatus.pendingAccept,
          transferId: 'tr-stale-2',
          timestamp: DateTime(2026, 12, 30, 10, 5),
        ),
      );
      expect(controller.messagesFor(peer.id).map((m) => m.id).toList(), [
        't-new',
        'f-wait',
        't-fail',
        'f-stale',
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      controller.dispose();
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      try {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      } catch (_) {}
    }
  });

  test('closing sender dismisses pending file popup and leaves receiver chat empty',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_expire_');
    try {
      final peer = PeerDevice(
        id: 'sender-exit',
        alias: '退出发送方',
        platform: DevicePlatform.windows,
        ip: '192.168.0.108',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 31),
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(
          deviceId: 'self',
          alias: 'Me',
          receiveMode: ReceiveMode.ask,
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      final pendingFile = ChatMessage(
        id: 'f-expire-1',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 31, 1, 0),
        status: MessageStatus.pendingAccept,
        transferId: 'tr-expire-1',
        fileName: 'gone.zip',
        fileSize: 2048,
      );
      controller.debugSimulateIncomingMessage(pendingFile);
      expect(controller.pendingIncomingCount, 1);
      expect(controller.messagesFor(peer.id), isEmpty);

      // Sender disconnects before receiver accepts: popup dismissed and chat stays empty.
      controller.debugSimulatePeerDisconnected(peer.id);
      expect(controller.pendingIncomingCount, 0);
      expect(controller.messagesFor(peer.id), isEmpty);

      // If receiver already accepted right as offer expired, receiver removes it cleanly.
      final expiringFile = pendingFile.copyWith(
        id: 'f-expire-2',
        transferId: 'tr-expire-2',
      );
      controller.debugSimulateIncomingMessage(expiringFile);
      expect(controller.pendingIncomingCount, 1);
      await controller.approveIncomingRequest(
        controller.pendingIncomingRequest!,
      );
      expect(controller.messagesFor(peer.id).length, 1);

      controller.debugSimulateIncomingOfferCancelled(peer.id, expiringFile.id);
      expect(controller.messagesFor(peer.id), isEmpty);
      expect(controller.sortedPeers.first.lastMessagePreview, isNull);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      controller.dispose();
    } finally {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      try {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      } catch (_) {}
    }
  });
}

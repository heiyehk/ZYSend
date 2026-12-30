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

      // 3. 'autoAccept' mode never prompts for new text messages.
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
      expect(controller.pendingIncomingCount, 1); // Only earlier unlisted file remains.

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
}

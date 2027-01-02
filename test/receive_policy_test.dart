import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/platform_bridge.dart';
import 'package:zysend/models/app_settings.dart';
import 'package:zysend/models/cache_stats.dart';
import 'package:zysend/models/chat_message.dart';
import 'package:zysend/models/device.dart';
import 'package:zysend/models/message_group.dart';
import 'package:zysend/services/discovery_service.dart';
import 'package:zysend/services/storage_service.dart';
import 'package:zysend/state/app_controller.dart';

class _FakeNotificationBridge extends PlatformBridge {
  _FakeNotificationBridge({super.appDataDirOverride});

  final StreamController<NotificationActionEvent> _actionController =
      StreamController<NotificationActionEvent>.broadcast();
  final List<SystemNotificationRequest> shown = [];
  final List<String> cancelledIds = [];
  final List<({TaskbarProgressState state, int progress})> taskbarUpdates = [];

  @override
  Stream<NotificationActionEvent> get onNotificationAction =>
      _actionController.stream;

  void emitAction(NotificationActionEvent event) {
    _actionController.add(event);
  }

  @override
  Future<bool> showNotification(SystemNotificationRequest request) async {
    shown.add(request);
    return true;
  }

  @override
  Future<void> cancelNotification(String id) async {
    cancelledIds.add(id);
  }

  @override
  Future<void> updateTaskbarProgress({
    required TaskbarProgressState state,
    int progress = 0,
  }) async {
    taskbarUpdates.add((state: state, progress: progress));
  }

  @override
  void dispose() {
    _actionController.close();
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AppController enforces whitelist (default) and autoAccept receive modes',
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

      final migratedAsk = AppSettings.fromJson(
        const {'receiveMode': 'ask'},
        fallbackDeviceId: 'self',
        fallbackAlias: 'Me',
      );
      expect(migratedAsk.receiveMode, ReceiveMode.whitelist);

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
        ),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      // 1. Default 'whitelist' mode queues non-whitelisted text message.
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

  test('toggleWhitelistPeer drains waiting requests in whitelist mode',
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
      expect(controller.isPeerWhitelisted(peer.id), isFalse);

      // Toggling per-peer whitelist enables auto-accept and drains waiting requests.
      await controller.toggleWhitelistPeer(peer.id);
      expect(controller.settings.receiveMode, ReceiveMode.whitelist);
      expect(controller.isPeerWhitelisted(peer.id), isTrue);
      expect(controller.pendingIncomingCount, 0);
      expect(
        controller.messagesFor(peer.id).map((m) => m.id).toList(),
        ['wl-file-1', 'wl-text-1'],
      );

      // Removing peer from whitelist prompts for subsequent incoming files again.
      await controller.toggleWhitelistPeer(peer.id);
      expect(controller.isPeerWhitelisted(peer.id), isFalse);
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

  test('scan and transfer progress notifiers stay isolated from root listeners',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_perf_');
    try {
      final peer = PeerDevice(
        id: 'perf-peer',
        alias: '性能测试',
        platform: DevicePlatform.windows,
        ip: '192.168.0.120',
        port: 53318,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 31),
      );
      final fileMsg = ChatMessage(
        id: 'perf-file-1',
        peerId: peer.id,
        direction: MessageDirection.outgoing,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 31, 1, 30),
        status: MessageStatus.transferring,
        transferId: 'tr-perf-1',
        fileName: 'big.bin',
        fileSize: 1000,
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(deviceId: 'self', alias: 'Me'),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
        conversations: {peer.id: [fileMsg]},
      );

      var rootNotifications = 0;
      var appThemeNotifications = 0;
      var scanNotifications = 0;
      var transferNotifications = 0;
      controller.addListener(() => rootNotifications++);
      controller.appThemeLocaleNotifier.addListener(() => appThemeNotifications++);
      controller.scanStateNotifier.addListener(() => scanNotifications++);
      controller.transferTickNotifier.addListener(() => transferNotifications++);

      // sortedPeers returns the cached list instance until peers mutate.
      final firstPeers = controller.sortedPeers;
      final secondPeers = controller.sortedPeers;
      expect(identical(firstPeers, secondPeers), isTrue);

      // Scan state updates must NOT trigger root or MaterialApp rebuilds.
      controller.debugSetScanState(
        const ScanState(isScanning: true, scanned: 10, total: 100),
      );
      expect(scanNotifications, 1);
      expect(rootNotifications, 0);
      expect(appThemeNotifications, 0);

      // Pure transfer progress ticks update only transferTickNotifier.
      controller.debugSimulateProgressUpdate(
        peer.id,
        fileMsg.id,
        transferredBytes: 500,
        speedBytesPerSec: 1024,
      );
      expect(transferNotifications, 1);
      expect(rootNotifications, 0);
      expect(appThemeNotifications, 0);
      expect(controller.messageById(peer.id, fileMsg.id)?.transferredBytes, 500);

      // Theme change triggers appThemeLocaleNotifier once.
      await controller.updateSettings(
        controller.settings.copyWith(themeMode: ThemeMode.dark),
      );
      expect(appThemeNotifications, 1);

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

  test('notifications handle background actions, throttled progress, and foreground cleanup',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_notif_');
    try {
      final fakeBridge = _FakeNotificationBridge(appDataDirOverride: tempRoot);
      final peer = PeerDevice(
        id: 'notif-peer',
        alias: '远端笔记本',
        platform: DevicePlatform.windows,
        ip: '192.168.0.130',
        port: 53318,
        discoverySource: DiscoverySource.multicast,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime(2026, 12, 31),
      );
      final fileMsg = ChatMessage(
        id: 'notif-file-1',
        peerId: peer.id,
        direction: MessageDirection.outgoing,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 31, 2, 0),
        status: MessageStatus.transferring,
        transferId: 'tr-notif-1',
        fileName: 'archive.zip',
        fileSize: 1000,
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(deviceId: 'self', alias: 'Me'),
        interfaces: const [],
        peers: [peer],
        platformBridge: fakeBridge,
        conversations: {peer.id: [fileMsg]},
      );

      // Background incoming unpaired request emits notification with accept/trust/reject.
      controller.setAppForeground(false);
      final incomingMsg = ChatMessage(
        id: 'in-req-1',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 31, 2, 1),
        status: MessageStatus.pendingAccept,
        transferId: 'tr-in-1',
        fileName: 'photo.png',
        fileSize: 4096,
      );
      controller.debugSimulateIncomingMessage(incomingMsg);
      final reqNotif = fakeBridge.shown.firstWhere(
        (n) => n.category == 'incoming_request',
      );
      expect(
        reqNotif.actions.map((a) => a.id).toList(),
        ['accept', 'trust', 'reject'],
      );

      // Clicking "trust" approves & whitelists the peer and cancels the request notification.
      fakeBridge.emitAction(
        NotificationActionEvent(
          notificationId: reqNotif.id,
          actionId: 'trust',
          payload: reqNotif.payload,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(controller.isPeerWhitelisted(peer.id), isTrue);
      expect(controller.pendingIncomingCount, 0);
      expect(fakeBridge.cancelledIds, contains(reqNotif.id));

      // Background trusted text emits chat_message notification.
      controller.debugSimulateIncomingMessage(
        ChatMessage(
          id: 'in-txt-1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 31, 2, 2),
          status: MessageStatus.delivered,
          text: 'hello from background',
        ),
      );
      expect(
        fakeBridge.shown.any((n) => n.category == 'chat_message'),
        isTrue,
      );

      // Rapid progress ticks emit only one throttled notification update.
      controller.debugSimulateProgressUpdate(
        peer.id,
        fileMsg.id,
        transferredBytes: 200,
        speedBytesPerSec: 1000,
      );
      controller.debugSimulateProgressUpdate(
        peer.id,
        fileMsg.id,
        transferredBytes: 400,
        speedBytesPerSec: 1000,
      );
      final progressNotifs = fakeBridge.shown
          .where((n) => n.category == 'transfer_progress')
          .toList();
      expect(progressNotifs.length, 1);
      expect(progressNotifs.first.actions.map((a) => a.id).toList(), ['cancel']);
      expect(
        fakeBridge.taskbarUpdates.any((u) => u.state == TaskbarProgressState.normal),
        isTrue,
      );

      // Completing transfer cancels progress notification, shows transfer_done, and resets taskbar.
      controller.debugSimulateTransferStatus(
        peer.id,
        fileMsg.id,
        status: MessageStatus.completed,
        transferredBytes: 1000,
      );
      expect(fakeBridge.cancelledIds, contains('xfer_${fileMsg.id}'));
      expect(
        fakeBridge.shown.any((n) => n.category == 'transfer_done'),
        isTrue,
      );
      expect(fakeBridge.taskbarUpdates.last.state, TaskbarProgressState.none);

      // Returning to foreground clears passive notifications.
      controller.setAppForeground(true);
      expect(fakeBridge.cancelledIds, contains('done_${fileMsg.id}'));
      expect(fakeBridge.cancelledIds, contains('msg_${peer.id}'));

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

  test('offline peer queues text and file, cancels manually, and flushes on reconnect',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_wait_');
    try {
      final docFile = File('${tempRoot.path}\\queued.txt')
        ..writeAsStringSync('queued content');
      final peer = PeerDevice(
        id: 'wait-peer',
        alias: '离线设备',
        platform: DevicePlatform.windows,
        ip: '192.168.1.99',
        port: 53318,
        discoverySource: DiscoverySource.manual,
        isOnline: false,
        isConnected: false,
        isPinned: true,
        lastSeen: DateTime(2026, 12, 31, 16, 0),
      );
      final controller = AppController.forTesting(
        settings: const AppSettings(deviceId: 'self', alias: 'Me'),
        interfaces: const [],
        peers: [peer],
        platformBridge: PlatformBridge(appDataDirOverride: tempRoot),
      );

      // Offline sends enter waitingOnline queue instead of failing immediately.
      await controller.sendText(peer, 'first message');
      await controller.sendText(peer, 'cancel me');
      await controller.sendPickedFiles(
        peer,
        [
          PickedLocalFile(
            path: docFile.path,
            name: 'queued.txt',
            size: 14,
            mimeType: 'text/plain',
          ),
        ],
      );
      expect(controller.waitingOnlineCountFor(peer.id), 3);

      // Manual cancel removes only the targeted item from waiting queue.
      final cancelTarget = controller
          .messagesFor(peer.id)
          .firstWhere((m) => m.text == 'cancel me');
      controller.cancelWaitingMessage(cancelTarget);
      expect(
        controller.messageById(peer.id, cancelTarget.id)?.status,
        MessageStatus.cancelled,
      );
      expect(controller.waitingOnlineCountFor(peer.id), 2);

      // Reconnecting flushes remaining queued items out of waitingOnline.
      await controller.debugSimulatePeerConnected(
        peer.copyWith(isOnline: true, isConnected: true),
      );
      expect(controller.waitingOnlineCountFor(peer.id), 0);
      final after = controller.messagesFor(peer.id);
      expect(
        after.firstWhere((m) => m.text == 'first message').status,
        isNot(MessageStatus.waitingOnline),
      );
      expect(
        after.firstWhere((m) => m.fileName == 'queued.txt').status,
        isNot(MessageStatus.waitingOnline),
      );
      expect(
        after.firstWhere((m) => m.text == 'cancel me').status,
        MessageStatus.cancelled,
      );

      // Persistence check: waitingOnline deserializes as cancelled after cold restart.
      final reloaded = ChatMessage.fromJson(
        ChatMessage(
          id: 'persisted-wait',
          peerId: peer.id,
          direction: MessageDirection.outgoing,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 31, 16, 10),
          status: MessageStatus.waitingOnline,
          text: 'stale',
        ).toJson(),
      );
      expect(reloaded.status, MessageStatus.cancelled);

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

  test(
      'AppController tracks cache stats, protects active files, and cleans deleted chat cache',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_cache_');
    try {
      final appDataDir = Directory('${tempRoot.path}${Platform.pathSeparator}data');
      final cacheDir = Directory('${tempRoot.path}${Platform.pathSeparator}cache');
      final outgoingDir =
          Directory('${cacheDir.path}${Platform.pathSeparator}outgoing');
      final thumbsDir =
          Directory('${cacheDir.path}${Platform.pathSeparator}thumbs');
      final externalUserFile =
          File('${tempRoot.path}${Platform.pathSeparator}user_doc.txt');
      await appDataDir.create(recursive: true);
      await outgoingDir.create(recursive: true);
      await thumbsDir.create(recursive: true);
      await externalUserFile.writeAsBytes(List<int>.filled(512, 7));

      final staleFile =
          File('${outgoingDir.path}${Platform.pathSeparator}stale.bin');
      final waitingFile =
          File('${outgoingDir.path}${Platform.pathSeparator}waiting.bin');
      final stagedFile =
          File('${outgoingDir.path}${Platform.pathSeparator}staged.bin');
      final groupThumb =
          File('${thumbsDir.path}${Platform.pathSeparator}group_thumb.jpg');
      final chatThumb =
          File('${thumbsDir.path}${Platform.pathSeparator}chat_thumb.jpg');
      await staleFile.writeAsBytes(List<int>.filled(1000, 1));
      await waitingFile.writeAsBytes(List<int>.filled(2000, 2));
      await stagedFile.writeAsBytes(List<int>.filled(3000, 3));
      await groupThumb.writeAsBytes(List<int>.filled(400, 4));
      await chatThumb.writeAsBytes(List<int>.filled(600, 5));

      final peer = PeerDevice(
        id: 'peer-cache',
        alias: 'Cache Peer',
        platform: DevicePlatform.android,
        ip: '192.168.1.50',
        port: 53318,
        discoverySource: DiscoverySource.manual,
        isOnline: false,
        isConnected: false,
        isPinned: false,
        lastSeen: DateTime(2027, 1, 2, 14),
      );
      final bridge = PlatformBridge(
        appDataDirOverride: appDataDir,
        cacheDirOverride: cacheDir,
      );
      final controller = AppController.forTesting(
        platformBridge: bridge,
        settings: const AppSettings(
          deviceId: 'self-cache',
          alias: 'Self',
          port: 53318,
          localeCode: 'zh',
        ),
        interfaces: const [],
        peers: [peer],
        messageGroups: {
          peer.id: [
            MessageGroup(
              id: 'grp-del',
              name: 'To Delete',
              createdAt: DateTime(2027, 1, 2, 14),
              updatedAt: DateTime(2027, 1, 2, 14),
            ),
          ],
        },
        conversations: {
          peer.id: [
            ChatMessage(
              id: 'm-wait',
              peerId: peer.id,
              direction: MessageDirection.outgoing,
              type: MessageType.file,
              timestamp: DateTime(2027, 1, 2, 14, 0),
              status: MessageStatus.waitingOnline,
              fileName: 'waiting.bin',
              fileSize: 2000,
              localPath: waitingFile.path,
            ),
            ChatMessage(
              id: 'm-grp',
              peerId: peer.id,
              direction: MessageDirection.incoming,
              type: MessageType.image,
              timestamp: DateTime(2027, 1, 2, 14, 1),
              status: MessageStatus.completed,
              fileName: 'g.jpg',
              fileSize: 400,
              localPath: groupThumb.path,
              groupId: 'grp-del',
              groupName: 'To Delete',
            ),
            ChatMessage(
              id: 'm-chat',
              peerId: peer.id,
              direction: MessageDirection.incoming,
              type: MessageType.image,
              timestamp: DateTime(2027, 1, 2, 14, 2),
              status: MessageStatus.completed,
              fileName: 'c.jpg',
              fileSize: 600,
              localPath: chatThumb.path,
            ),
            ChatMessage(
              id: 'm-ext',
              peerId: peer.id,
              direction: MessageDirection.outgoing,
              type: MessageType.file,
              timestamp: DateTime(2027, 1, 2, 14, 3),
              status: MessageStatus.completed,
              fileName: 'user_doc.txt',
              fileSize: 512,
              localPath: externalUserFile.path,
            ),
          ],
        },
      );

      controller.stageFiles(peer.id, [
        PickedLocalFile(
          path: stagedFile.path,
          name: 'staged.bin',
          size: 3000,
          mimeType: 'application/octet-stream',
        ),
      ]);

      final initialStats = await controller.refreshCacheStats();
      expect(initialStats.sizeBytes, 7000);
      expect(initialStats.fileCount, 5);

      final storage = StorageService(bridge);
      final persisted = await storage.loadCacheStats();
      expect(persisted.sizeBytes, 7000);
      expect(persisted.fileCount, 5);

      // clearCache removes stale + unreferenced thumbs, keeps waitingOnline + staged.
      final freed = await controller.clearCache();
      expect(freed, 2000);
      expect(await staleFile.exists(), isFalse);
      expect(await groupThumb.exists(), isFalse);
      expect(await chatThumb.exists(), isFalse);
      expect(await waitingFile.exists(), isTrue);
      expect(await stagedFile.exists(), isTrue);
      expect(await externalUserFile.exists(), isTrue);
      expect(controller.cacheSizeBytes, 5000);
      expect(controller.cacheFileCount, 2);
      expect((await storage.loadCacheStats()).lastClearedBytes, 2000);

      // Recreate thumbs and verify deleteMessageGroup / clearChatHistory cleanup.
      await groupThumb.writeAsBytes(List<int>.filled(400, 4));
      await chatThumb.writeAsBytes(List<int>.filled(600, 5));
      await controller.deleteMessageGroup(peer.id, 'grp-del');
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(await groupThumb.exists(), isFalse);
      expect(await chatThumb.exists(), isTrue);
      expect(await externalUserFile.exists(), isTrue);

      await controller.clearChatHistory(peer.id);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(await chatThumb.exists(), isFalse);
      expect(await waitingFile.exists(), isFalse);
      expect(await externalUserFile.exists(), isTrue);
      expect(await stagedFile.exists(), isTrue);

      final finalStats = await controller.refreshCacheStats();
      expect(finalStats.sizeBytes, 3000);
      expect(CacheStats.fromJson(finalStats.toJson()).sizeBytes, 3000);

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

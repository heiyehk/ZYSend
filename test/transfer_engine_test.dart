import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zysend/core/platform_bridge.dart';
import 'package:zysend/core/tls_certificate.dart';
import 'package:zysend/models/chat_message.dart';
import 'package:zysend/models/device.dart';
import 'package:zysend/services/transfer_engine.dart';

void main() {
  test('asymmetric double-NAT duplex chat and push/pull file transfer',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_test_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcDir = Directory(p.join(tempRoot.path, 'src'));
    await srcDir.create(recursive: true);

    final bDiscoveredA = Completer<PeerDevice>();
    final bReceivedText = Completer<ChatMessage>();
    final aReceivedText = Completer<ChatMessage>();
    final aTextAcked = Completer<void>();
    final bTextAcked = Completer<void>();

    final bFileOffer = Completer<ChatMessage>();
    final bFileDone = Completer<String>();
    final aFileOffer = Completer<ChatMessage>();
    final aFileDone = Completer<String>();
    final bProfileUpdated = Completer<PeerDevice>();
    final bReceivedAfterDrop = Completer<ChatMessage>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Laptop-0x');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Phone-1x');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'peer-a',
        alias: 'Laptop-0x',
        platform: DevicePlatform.windows,
        port: 0,
        version: '1.0.0',
        localIps: const ['192.168.0.10'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.type == MessageType.text && !aReceivedText.isCompleted) {
          aReceivedText.complete(msg);
        } else if (msg.isFileLike && !aFileOffer.isCompleted) {
          aFileOffer.complete(msg);
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.delivered && !aTextAcked.isCompleted) {
          aTextAcked.complete();
        }
        if (status == MessageStatus.completed &&
            localPath != null &&
            !aFileDone.isCompleted) {
          aFileDone.complete(localPath);
        }
      },
    );

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'peer-b',
        alias: 'Phone-1x',
        platform: DevicePlatform.android,
        port: 0,
        version: '1.0.0',
        localIps: const ['192.168.1.20'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onPeerConnected: (peer, {required isInbound}) {
        if (isInbound && !bDiscoveredA.isCompleted) {
          bDiscoveredA.complete(peer);
        }
      },
      onPeerProfileUpdated: (peer) {
        if (!bProfileUpdated.isCompleted) {
          bProfileUpdated.complete(peer);
        }
      },
      onIncomingMessage: (msg) {
        if (msg.type == MessageType.text) {
          if (!bReceivedText.isCompleted) {
            bReceivedText.complete(msg);
          } else if (msg.id == 'msg-a-reconnect' &&
              !bReceivedAfterDrop.isCompleted) {
            bReceivedAfterDrop.complete(msg);
          }
        } else if (msg.isFileLike && !bFileOffer.isCompleted) {
          bFileOffer.complete(msg);
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.delivered && !bTextAcked.isCompleted) {
          bTextAcked.complete();
        }
        if (status == MessageStatus.completed &&
            localPath != null &&
            !bFileDone.isCompleted) {
          bFileDone.complete(localPath);
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);

      // MITM / wrong fingerprint MUST be rejected before WSS opens.
      final rejected = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: 'F' * 64,
        sourceHint: DiscoverySource.crossSubnet,
      );
      expect(rejected, isNull);

      // Simulate asymmetric connectivity: ONLY A dials B over TLS (WSS).
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
        sourceHint: DiscoverySource.crossSubnet,
      );
      expect(peerB, isNotNull);
      expect(peerB!.id, 'peer-b');
      expect(peerB.certFingerprint, certB.fingerprint);

      // B discovers A via inbound WS hello.
      final peerAFromB = await bDiscoveredA.future.timeout(
        const Duration(seconds: 3),
      );
      expect(peerAFromB.id, 'peer-a');

      // A -> B UTF-8 chat text
      const textFromA = '你好，跨网段对话测试！\n链接：https://example.com/zysend';
      final msgA = ChatMessage(
        id: 'msg-a-1',
        peerId: peerB.id,
        direction: MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        text: textFromA,
      );
      expect(await engineA.sendText(peerB, msgA), isTrue);
      final gotB =
          await bReceivedText.future.timeout(const Duration(seconds: 3));
      expect(gotB.text, textFromA);
      await aTextAcked.future.timeout(const Duration(seconds: 3));

      // B -> A reply text over the existing inbound WS
      const textFromB = '收到！不用下 txt 直接回复 ✅';
      final msgB = ChatMessage(
        id: 'msg-b-1',
        peerId: peerAFromB.id,
        direction: MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        text: textFromB,
      );
      expect(await engineB.sendText(peerAFromB, msgB), isTrue);
      final gotA =
          await aReceivedText.future.timeout(const Duration(seconds: 3));
      expect(gotA.text, textFromB);
      await bTextAcked.future.timeout(const Duration(seconds: 3));

      // Binary payload (256 KB)
      final rng = Random(42);
      final bytesA = List<int>.generate(256 * 1024, (_) => rng.nextInt(256));
      final fileA = File(p.join(srcDir.path, 'push_sample.bin'));
      await fileA.writeAsBytes(bytesA, flush: true);

      // A -> B (receiver has inbound WS -> triggers HTTP POST push mode!)
      final pickedA = PickedLocalFile(
        path: fileA.path,
        name: 'push_sample.bin',
        size: bytesA.length,
        mimeType: 'application/octet-stream',
      );
      await engineA.sendFileMessage(
        peerB,
        engineA.createOutgoingFileMessage(peerB, pickedA),
        pickedA,
      );
      final offerOnB =
          await bFileOffer.future.timeout(const Duration(seconds: 3));
      await engineB.acceptFile(offerOnB);
      final savedOnBPath =
          await bFileDone.future.timeout(const Duration(seconds: 5));
      expect(await File(savedOnBPath).readAsBytes(), equals(bytesA));

      // B -> A (receiver A has outbound WS -> triggers HTTP GET pull mode!)
      final bytesB = List<int>.generate(256 * 1024, (_) => rng.nextInt(256));
      final fileB = File(p.join(srcDir.path, 'pull_sample.bin'));
      await fileB.writeAsBytes(bytesB, flush: true);

      final pickedB = PickedLocalFile(
        path: fileB.path,
        name: 'pull_sample.bin',
        size: bytesB.length,
        mimeType: 'application/octet-stream',
      );
      await engineB.sendFileMessage(
        peerAFromB,
        engineB.createOutgoingFileMessage(peerAFromB, pickedB),
        pickedB,
      );
      final offerOnA =
          await aFileOffer.future.timeout(const Duration(seconds: 3));
      await engineA.acceptFile(offerOnA);
      final savedOnAPath =
          await aFileDone.future.timeout(const Duration(seconds: 5));
      expect(await File(savedOnAPath).readAsBytes(), equals(bytesB));

      // Live profile_update syncs renamed nickname across active WSS.
      engineA.updateLocalInfo(
        LocalDeviceInfo(
          id: 'peer-a',
          alias: '星云快艇',
          platform: DevicePlatform.windows,
          port: engineA.boundPort,
          version: '0.0.1',
          localIps: const ['192.168.0.10'],
          certFingerprint: certA.fingerprint,
          deviceModel: 'Windows PC',
        ),
      );
      engineA.broadcastLocalProfileUpdate();
      final updatedOnB =
          await bProfileUpdated.future.timeout(const Duration(seconds: 3));
      expect(updatedOnB.alias, '星云快艇');

      // Dead socket auto-reconnects and still delivers text.
      await engineA.debugForceCloseConnection(peerB.id);
      final retryMsg = ChatMessage(
        id: 'msg-a-reconnect',
        peerId: peerB.id,
        direction: MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        text: '断线重连测试成功',
      );
      expect(await engineA.sendText(peerB, retryMsg), isTrue);
      final gotReconnect =
          await bReceivedAfterDrop.future.timeout(const Duration(seconds: 3));
      expect(gotReconnect.text, '断线重连测试成功');
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('WSS file streaming fallback transfers files accurately both ways',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_ws_fb_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcDir = Directory(p.join(tempRoot.path, 'src'));
    await srcDir.create(recursive: true);

    final bDiscoveredA = Completer<PeerDevice>();
    final bFileOffer = Completer<ChatMessage>();
    final bFileDone = Completer<String>();
    final aFileOffer = Completer<ChatMessage>();
    final aFileDone = Completer<String>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'PC');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Phone');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'ws-a',
        alias: 'PC',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.1',
        localIps: const ['192.168.0.10'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !aFileOffer.isCompleted) {
          aFileOffer.complete(msg);
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed &&
            localPath != null &&
            !aFileDone.isCompleted) {
          aFileDone.complete(localPath);
        }
      },
    )..debugForceWsFileFallback = true;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'ws-b',
        alias: 'Phone',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.1',
        localIps: const ['192.168.1.20'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onPeerConnected: (peer, {required isInbound}) {
        if (isInbound && !bDiscoveredA.isCompleted) {
          bDiscoveredA.complete(peer);
        }
      },
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !bFileOffer.isCompleted) {
          bFileOffer.complete(msg);
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed &&
            localPath != null &&
            !bFileDone.isCompleted) {
          bFileDone.complete(localPath);
        }
      },
    )..debugForceWsFileFallback = true;

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);

      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);
      final peerAFromB = await bDiscoveredA.future.timeout(
        const Duration(seconds: 3),
      );

      final rng = Random(7);
      final bytesA = List<int>.generate(160 * 1024, (_) => rng.nextInt(256));
      final fileA = File(p.join(srcDir.path, 'ws_push.bin'));
      await fileA.writeAsBytes(bytesA, flush: true);

      final pickedWsA = PickedLocalFile(
        path: fileA.path,
        name: 'ws_push.bin',
        size: bytesA.length,
        mimeType: 'application/octet-stream',
      );
      await engineA.sendFileMessage(
        peerB!,
        engineA.createOutgoingFileMessage(peerB, pickedWsA),
        pickedWsA,
      );
      final offerOnB =
          await bFileOffer.future.timeout(const Duration(seconds: 3));
      await engineB.acceptFile(offerOnB);
      final savedOnBPath =
          await bFileDone.future.timeout(const Duration(seconds: 10));
      expect(await File(savedOnBPath).readAsBytes(), equals(bytesA));

      final bytesB = List<int>.generate(160 * 1024, (_) => rng.nextInt(256));
      final fileB = File(p.join(srcDir.path, 'ws_pull.bin'));
      await fileB.writeAsBytes(bytesB, flush: true);

      final pickedWsB = PickedLocalFile(
        path: fileB.path,
        name: 'ws_pull.bin',
        size: bytesB.length,
        mimeType: 'application/octet-stream',
      );
      await engineB.sendFileMessage(
        peerAFromB,
        engineB.createOutgoingFileMessage(peerAFromB, pickedWsB),
        pickedWsB,
      );
      final offerOnA =
          await aFileOffer.future.timeout(const Duration(seconds: 3));
      await engineA.acceptFile(offerOnA);
      final savedOnAPath =
          await aFileDone.future.timeout(const Duration(seconds: 10));
      expect(await File(savedOnAPath).readAsBytes(), equals(bytesB));
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('recall works over WSS and disconnect marks pending offers failed',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_recall_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcDir = Directory(p.join(tempRoot.path, 'src'));
    await srcDir.create(recursive: true);

    final bRecalledText = Completer<String>();
    final bFileOffer = Completer<ChatMessage>();
    final aOfferFailed = Completer<String>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Sender');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Receiver');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'sender-1',
        alias: 'Sender',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.1',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.failed &&
            messageId == 'pending-file-1' &&
            !aOfferFailed.isCompleted) {
          aOfferFailed.complete(errorMessage ?? '');
        }
      },
    );

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'receiver-1',
        alias: 'Receiver',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.1',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !bFileOffer.isCompleted) {
          bFileOffer.complete(msg);
        }
      },
      onMessageRecalled: (peerId, messageId) {
        if (messageId == 'txt-recall-1' && !bRecalledText.isCompleted) {
          bRecalledText.complete(messageId);
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);

      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      final textMsg = ChatMessage(
        id: 'txt-recall-1',
        peerId: peerB!.id,
        direction: MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        text: 'Recall me within 5 minutes',
      );
      expect(await engineA.sendText(peerB, textMsg), isTrue);

      final recalledOk = await engineA.recallMessage(
        peerB,
        textMsg.copyWith(status: MessageStatus.delivered),
      );
      expect(recalledOk, isTrue);
      expect(
        await bRecalledText.future.timeout(const Duration(seconds: 3)),
        'txt-recall-1',
      );

      final sampleFile = File(p.join(srcDir.path, 'disconnect.bin'));
      await sampleFile.writeAsBytes(List<int>.filled(1024, 7), flush: true);
      final fileMsg = ChatMessage(
        id: 'pending-file-1',
        peerId: peerB.id,
        direction: MessageDirection.outgoing,
        type: MessageType.file,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        transferId: 'tr-disconnect-1',
        fileName: 'disconnect.bin',
        fileSize: 1024,
        mimeType: 'application/octet-stream',
        localPath: sampleFile.path,
        downloadToken: 'tok-1',
      );
      expect(
        await engineA.sendFileMessage(
          peerB,
          fileMsg,
          PickedLocalFile(
            path: sampleFile.path,
            name: 'disconnect.bin',
            size: 1024,
            mimeType: 'application/octet-stream',
          ),
        ),
        isTrue,
      );
      await bFileOffer.future.timeout(const Duration(seconds: 3));

      // Closing B drops the WSS connection; A must fail the pending offer.
      await engineB.stop();
      final failReason =
          await aOfferFailed.future.timeout(const Duration(seconds: 3));
      expect(failReason, isNotEmpty);
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test(
      'stopping sender or accepting expired offer notifies receiver via onIncomingOfferCancelled',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_expired_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcDir = Directory(p.join(tempRoot.path, 'src'));
    await srcDir.create(recursive: true);

    final bOffer = Completer<ChatMessage>();
    final bCancelledOnStop = Completer<String>();
    final bCancelledOnExpiredAccept = Completer<String>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'SenderA');
    final certB = generateSelfSignedTlsIdentity(commonName: 'ReceiverB');

    final engineA1 = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'sender-a',
        alias: 'SenderA',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.2',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
    );
    final engineA2 = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'sender-a',
        alias: 'SenderA',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.2',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
    );
    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'receiver-b',
        alias: 'ReceiverB',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.2',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !bOffer.isCompleted) {
          bOffer.complete(msg);
        }
      },
      onIncomingOfferCancelled: (peerId, messageId) {
        if (messageId == 'offer-stop-1' && !bCancelledOnStop.isCompleted) {
          bCancelledOnStop.complete(messageId);
        } else if (messageId == 'offer-stale-2' &&
            !bCancelledOnExpiredAccept.isCompleted) {
          bCancelledOnExpiredAccept.complete(messageId);
        }
      },
    );

    try {
      await engineA1.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);

      final peerB = await engineA1.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      final sampleFile = File(p.join(srcDir.path, 'waiting.bin'));
      await sampleFile.writeAsBytes(List<int>.filled(512, 9), flush: true);
      final fileMsg = ChatMessage(
        id: 'offer-stop-1',
        peerId: peerB!.id,
        direction: MessageDirection.outgoing,
        type: MessageType.file,
        timestamp: DateTime.now(),
        status: MessageStatus.sending,
        transferId: 'tr-stop-1',
        fileName: 'waiting.bin',
        fileSize: 512,
        mimeType: 'application/octet-stream',
        localPath: sampleFile.path,
        downloadToken: 'tok-stop-1',
      );
      expect(
        await engineA1.sendFileMessage(
          peerB,
          fileMsg,
          PickedLocalFile(
            path: sampleFile.path,
            name: 'waiting.bin',
            size: 512,
            mimeType: 'application/octet-stream',
          ),
        ),
        isTrue,
      );
      await bOffer.future.timeout(const Duration(seconds: 3));

      // Stopping sender A must cancel the pending offer on receiver B.
      await engineA1.stop();
      expect(
        await bCancelledOnStop.future.timeout(const Duration(seconds: 3)),
        'offer-stop-1',
      );

      // Restart sender A fresh and have B accept a stale offer ID.
      await engineA2.start(preferredPort: 0, allowPortFallback: false);
      final peerB2 = await engineA2.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB2, isNotNull);

      await engineB.acceptFile(
        ChatMessage(
          id: 'offer-stale-2',
          peerId: 'sender-a',
          direction: MessageDirection.incoming,
          type: MessageType.file,
          timestamp: DateTime.now(),
          status: MessageStatus.pendingAccept,
          transferId: 'tr-stale-2',
          fileName: 'waiting.bin',
          fileSize: 512,
          mimeType: 'application/octet-stream',
          downloadToken: 'tok-stale-2',
        ),
      );
      expect(
        await bCancelledOnExpiredAccept.future
            .timeout(const Duration(seconds: 3)),
        'offer-stale-2',
      );
    } finally {
      await engineA1.stop();
      await engineA2.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('message groups preserve groupId and groupName over WebSocket and HTTPS',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_grp_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcFile = File(p.join(tempRoot.path, 'notes.txt'));
    await srcFile.writeAsString('grouped file content');

    final receivedTexts = <ChatMessage>[];
    final bUngroupedText = Completer<ChatMessage>();
    final bGroupedText = Completer<ChatMessage>();
    final bHttpFallbackText = Completer<ChatMessage>();
    final bGroupedOffer = Completer<ChatMessage>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Sender-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Receiver-B');

    final infoA = LocalDeviceInfo(
      id: 'grp-peer-a',
      alias: 'Sender-A',
      platform: DevicePlatform.windows,
      port: 0,
      version: '0.0.10',
      localIps: const ['127.0.0.1'],
      certFingerprint: certA.fingerprint,
    );
    final engineA = TransferEngine(
      localInfo: infoA,
      saveDirectory: saveDirA,
      tlsIdentity: certA,
    );
    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'grp-peer-b',
        alias: 'Receiver-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onIncomingMessage: (msg) {
        if (msg.type == MessageType.text) {
          receivedTexts.add(msg);
          if (msg.id == 'm-ungrouped' && !bUngroupedText.isCompleted) {
            bUngroupedText.complete(msg);
          } else if (msg.id == 'm-grouped' && !bGroupedText.isCompleted) {
            bGroupedText.complete(msg);
          } else if (msg.id == 'm-http-grouped' &&
              !bHttpFallbackText.isCompleted) {
            bHttpFallbackText.complete(msg);
          }
        } else if (msg.isFileLike && !bGroupedOffer.isCompleted) {
          bGroupedOffer.complete(msg);
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      expect(
        await engineA.sendText(
          peerB!,
          ChatMessage(
            id: 'm-ungrouped',
            peerId: peerB.id,
            direction: MessageDirection.outgoing,
            type: MessageType.text,
            timestamp: DateTime.now(),
            status: MessageStatus.sending,
            text: '普通消息',
          ),
        ),
        isTrue,
      );
      final ungroupedMsg =
          await bUngroupedText.future.timeout(const Duration(seconds: 3));
      expect(ungroupedMsg.groupId, isNull);
      expect(ungroupedMsg.groupName, isNull);

      expect(
        await engineA.sendText(
          peerB,
          ChatMessage(
            id: 'm-grouped',
            peerId: peerB.id,
            direction: MessageDirection.outgoing,
            type: MessageType.text,
            timestamp: DateTime.now(),
            status: MessageStatus.sending,
            text: '分组消息',
            groupId: 'grp-1',
            groupName: '工作资料',
          ),
        ),
        isTrue,
      );
      final groupedMsg =
          await bGroupedText.future.timeout(const Duration(seconds: 3));
      expect(groupedMsg.groupId, 'grp-1');
      expect(groupedMsg.groupName, '工作资料');

      final picked = PickedLocalFile(
        path: srcFile.path,
        name: 'notes.txt',
        size: await srcFile.length(),
        mimeType: 'text/plain',
      );
      final offerMsg = engineA.createOutgoingFileMessage(
        peerB,
        picked,
        groupId: 'grp-1',
        groupName: '工作资料',
      );
      expect(await engineA.sendFileMessage(peerB, offerMsg, picked), isTrue);
      final recvOffer =
          await bGroupedOffer.future.timeout(const Duration(seconds: 3));
      expect(recvOffer.groupId, 'grp-1');
      expect(recvOffer.groupName, '工作资料');

      // Direct HTTPS /api/v1/text fallback should also preserve group metadata.
      final client = createPinnedHttpClient(
        expectedFingerprint: certB.fingerprint,
      );
      try {
        final req = await client.postUrl(
          Uri.parse('https://127.0.0.1:$portB/api/v1/text'),
        );
        req.headers.contentType = ContentType.json;
        req.write(
          jsonEncode({
            'messageId': 'm-http-grouped',
            'senderId': infoA.id,
            'sender': infoA.toJson(),
            'text': 'HTTPS 分组消息',
            'timestampMs': DateTime.now().millisecondsSinceEpoch,
            'groupId': 'grp-http',
            'groupName': '离线兜底组',
          }),
        );
        final resp = await req.close();
        await resp.drain<void>();
        expect(resp.statusCode, HttpStatus.ok);
      } finally {
        client.close(force: true);
      }
      final httpMsg =
          await bHttpFallbackText.future.timeout(const Duration(seconds: 3));
      expect(httpMsg.groupId, 'grp-http');
      expect(httpMsg.groupName, '离线兜底组');
      expect(receivedTexts.length, 3);
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('parallel HTTP Range download transfers large file accurately',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_range_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcFile = File(p.join(tempRoot.path, 'large_range.bin'));
    final rng = Random(42);
    final payload = List<int>.generate(1200 * 1024, (_) => rng.nextInt(256));
    await srcFile.writeAsBytes(payload);

    final aOffer = Completer<ChatMessage>();
    final aDone = Completer<String>();
    final bSenderDone = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Receiver-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Sender-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rng-a',
        alias: 'Receiver-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !aOffer.isCompleted) aOffer.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed &&
            localPath != null &&
            !aDone.isCompleted) {
          aDone.complete(localPath);
        }
      },
    )..debugParallelRangeMinSize = 256 * 1024;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rng-b',
        alias: 'Sender-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed && !bSenderDone.isCompleted) {
          bSenderDone.complete();
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      // A initiates outbound socket so A pulls via parallel HTTP Range GET.
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      final picked = PickedLocalFile(
        path: srcFile.path,
        name: 'large_range.bin',
        size: payload.length,
        mimeType: 'application/octet-stream',
      );
      final peerA = PeerDevice(
        id: 'rng-a',
        alias: 'Receiver-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );
      final offerMsg = engineB.createOutgoingFileMessage(peerA, picked);
      expect(await engineB.sendFileMessage(peerA, offerMsg, picked), isTrue);

      final recvOffer =
          await aOffer.future.timeout(const Duration(seconds: 5));
      await engineA.acceptFile(recvOffer);
      final savedPath =
          await aDone.future.timeout(const Duration(seconds: 15));
      await bSenderDone.future.timeout(const Duration(seconds: 15));
      expect(await File(savedPath).readAsBytes(), equals(payload));
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('binary WebSocket sliding-window fallback transfers large files both ways',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_wsbin_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcA = File(p.join(tempRoot.path, 'ws_a.bin'));
    final srcB = File(p.join(tempRoot.path, 'ws_b.bin'));
    final rng = Random(99);
    final payloadA = List<int>.generate(1100 * 1024, (_) => rng.nextInt(256));
    final payloadB = List<int>.generate(950 * 1024, (_) => rng.nextInt(256));
    await srcA.writeAsBytes(payloadA);
    await srcB.writeAsBytes(payloadB);

    final bOffer = Completer<ChatMessage>();
    final bDone = Completer<String>();
    final aOffer = Completer<ChatMessage>();
    final aDone = Completer<String>();
    final aPeerReady = Completer<PeerDevice>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'WS-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'WS-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'wsbin-a',
        alias: 'WS-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !aOffer.isCompleted) aOffer.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed &&
            localPath != null &&
            !aDone.isCompleted) {
          aDone.complete(localPath);
        }
      },
    )..debugForceWsFileFallback = true;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'wsbin-b',
        alias: 'WS-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onPeerConnected: (peer, {required isInbound}) {
        if (isInbound && !aPeerReady.isCompleted) aPeerReady.complete(peer);
      },
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !bOffer.isCompleted) bOffer.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed &&
            localPath != null &&
            !bDone.isCompleted) {
          bDone.complete(localPath);
        }
      },
    )..debugForceWsFileFallback = true;

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);
      final peerA = await aPeerReady.future.timeout(const Duration(seconds: 5));

      final pickedA = PickedLocalFile(
        path: srcA.path,
        name: 'ws_a.bin',
        size: payloadA.length,
        mimeType: 'application/octet-stream',
      );
      final offerA = engineA.createOutgoingFileMessage(peerB!, pickedA);
      expect(await engineA.sendFileMessage(peerB, offerA, pickedA), isTrue);
      await engineB.acceptFile(
        await bOffer.future.timeout(const Duration(seconds: 5)),
      );
      final savedB = await bDone.future.timeout(const Duration(seconds: 15));
      expect(await File(savedB).readAsBytes(), equals(payloadA));

      final pickedB = PickedLocalFile(
        path: srcB.path,
        name: 'ws_b.bin',
        size: payloadB.length,
        mimeType: 'application/octet-stream',
      );
      final offerB = engineB.createOutgoingFileMessage(peerA, pickedB);
      expect(await engineB.sendFileMessage(peerA, offerB, pickedB), isTrue);
      await engineA.acceptFile(
        await aOffer.future.timeout(const Duration(seconds: 5)),
      );
      final savedA = await aDone.future.timeout(const Duration(seconds: 15));
      expect(await File(savedA).readAsBytes(), equals(payloadB));
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('legacy peer without capabilities falls back cleanly to single HTTP and base64 WS',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_legacy_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcHttp = File(p.join(tempRoot.path, 'legacy_http.bin'));
    final srcWs = File(p.join(tempRoot.path, 'legacy_ws.bin'));
    final rng = Random(7);
    final payloadHttp = List<int>.generate(300 * 1024, (_) => rng.nextInt(256));
    final payloadWs = List<int>.generate(160 * 1024, (_) => rng.nextInt(256));
    await srcHttp.writeAsBytes(payloadHttp);
    await srcWs.writeAsBytes(payloadWs);

    final aOffers = <ChatMessage>[];
    final aDoneById = <String, String>{};
    final doneCompleter = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Modern-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Legacy-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'leg-a',
        alias: 'Modern-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.isFileLike) {
          aOffers.add(msg);
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed && localPath != null) {
          aDoneById[messageId] = localPath;
          if (aDoneById.length == 2 && !doneCompleter.isCompleted) {
            doneCompleter.complete();
          }
        }
      },
    )..debugParallelRangeMinSize = 64 * 1024;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'leg-b',
        alias: 'Legacy-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.7',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
    )..debugDisableCapabilities = true;

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      final peerA = PeerDevice(
        id: 'leg-a',
        alias: 'Modern-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );

      final pickedHttp = PickedLocalFile(
        path: srcHttp.path,
        name: 'legacy_http.bin',
        size: payloadHttp.length,
        mimeType: 'application/octet-stream',
      );
      final offerHttp = engineB.createOutgoingFileMessage(peerA, pickedHttp);
      expect(await engineB.sendFileMessage(peerA, offerHttp, pickedHttp), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await engineA.acceptFile(aOffers.firstWhere((m) => m.id == offerHttp.id));

      engineA.debugForceWsFileFallback = true;
      final pickedWs = PickedLocalFile(
        path: srcWs.path,
        name: 'legacy_ws.bin',
        size: payloadWs.length,
        mimeType: 'application/octet-stream',
      );
      final offerWs = engineB.createOutgoingFileMessage(peerA, pickedWs);
      expect(await engineB.sendFileMessage(peerA, offerWs, pickedWs), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await engineA.acceptFile(aOffers.firstWhere((m) => m.id == offerWs.id));

      await doneCompleter.future.timeout(const Duration(seconds: 15));
      expect(
        await File(aDoneById[offerHttp.id]!).readAsBytes(),
        equals(payloadHttp),
      );
      expect(
        await File(aDoneById[offerWs.id]!).readAsBytes(),
        equals(payloadWs),
      );
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('pooled HTTP handles concurrent multi-file batch and isolated cancellation',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_pool_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final rng = Random(2026);
    final files = <File>[];
    final payloads = <String, List<int>>{};
    for (var i = 0; i < 6; i++) {
      final f = File(p.join(tempRoot.path, 'batch_$i.bin'));
      final data = List<int>.generate(128 * 1024, (_) => rng.nextInt(256));
      await f.writeAsBytes(data);
      files.add(f);
      payloads['batch_$i.bin'] = data;
    }

    final aDoneByName = <String, String>{};
    final doneCompleter = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Pool-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Pool-B');

    late TransferEngine engineA;
    engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'pool-a',
        alias: 'Pool-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (!msg.isFileLike) return;
        if (msg.fileName == 'batch_0.bin') {
          engineA.cancelTransfer(msg);
        } else {
          unawaited(engineA.acceptFile(msg));
        }
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed && localPath != null) {
          aDoneByName[p.basename(localPath)] = localPath;
          if (aDoneByName.length == 5 && !doneCompleter.isCompleted) {
            doneCompleter.complete();
          }
        }
      },
    );

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'pool-b',
        alias: 'Pool-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      final peerA = PeerDevice(
        id: 'pool-a',
        alias: 'Pool-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );

      await Future.wait(
        files.map((f) async {
          final name = p.basename(f.path);
          final picked = PickedLocalFile(
            path: f.path,
            name: name,
            size: await f.length(),
            mimeType: 'application/octet-stream',
          );
          final offer = engineB.createOutgoingFileMessage(peerA, picked);
          expect(await engineB.sendFileMessage(peerA, offer, picked), isTrue);
        }),
      );

      await doneCompleter.future.timeout(const Duration(seconds: 15));
      expect(aDoneByName.containsKey('batch_0.bin'), isFalse);
      for (var i = 1; i < 6; i++) {
        final name = 'batch_$i.bin';
        expect(aDoneByName.containsKey(name), isTrue);
        expect(
          await File(aDoneByName[name]!).readAsBytes(),
          equals(payloads[name]),
        );
      }
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test(
      'parallel Range falls back to single HTTP when source file grows or shrinks',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_resize_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final growFile = File(p.join(tempRoot.path, 'grow.bin'));
    final shrinkFile = File(p.join(tempRoot.path, 'shrink.bin'));
    final rng = Random(314);
    final initialBytes = List<int>.generate(600 * 1024, (_) => rng.nextInt(256));
    final extraBytes = List<int>.generate(100 * 1024, (_) => rng.nextInt(256));
    final grownBytes = [...initialBytes, ...extraBytes];
    final shrunkBytes = initialBytes.sublist(0, 300 * 1024);
    await growFile.writeAsBytes(initialBytes);
    await shrinkFile.writeAsBytes(initialBytes);

    final offersByName = <String, ChatMessage>{};
    final offerCompleters = <String, Completer<ChatMessage>>{
      'grow.bin': Completer<ChatMessage>(),
      'shrink.bin': Completer<ChatMessage>(),
    };
    final doneByName = <String, Completer<String>>{
      'grow.bin': Completer<String>(),
      'shrink.bin': Completer<String>(),
    };

    final certA = generateSelfSignedTlsIdentity(commonName: 'Resize-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Resize-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rsz-a',
        alias: 'Resize-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (!msg.isFileLike) return;
        final name = msg.fileName ?? '';
        offersByName[name] = msg;
        final c = offerCompleters[name];
        if (c != null && !c.isCompleted) c.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed && localPath != null) {
          for (final entry in offersByName.entries) {
            if (entry.value.id == messageId) {
              final c = doneByName[entry.key];
              if (c != null && !c.isCompleted) c.complete(localPath);
            }
          }
        }
      },
    )..debugParallelRangeMinSize = 256 * 1024;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rsz-b',
        alias: 'Resize-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      expect(
        await engineA.connectToPeer(
          '127.0.0.1',
          portB,
          expectedFingerprint: certB.fingerprint,
        ),
        isNotNull,
      );
      final peerA = PeerDevice(
        id: 'rsz-a',
        alias: 'Resize-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );

      final growPicked = PickedLocalFile(
        path: growFile.path,
        name: 'grow.bin',
        size: initialBytes.length,
        mimeType: 'application/octet-stream',
      );
      final growMsg = engineB.createOutgoingFileMessage(peerA, growPicked);
      expect(await engineB.sendFileMessage(peerA, growMsg, growPicked), isTrue);
      final recvGrow =
          await offerCompleters['grow.bin']!.future.timeout(const Duration(seconds: 5));
      await growFile.writeAsBytes(grownBytes);
      await engineA.acceptFile(recvGrow);
      final savedGrow =
          await doneByName['grow.bin']!.future.timeout(const Duration(seconds: 15));
      expect(await File(savedGrow).readAsBytes(), equals(grownBytes));

      final shrinkPicked = PickedLocalFile(
        path: shrinkFile.path,
        name: 'shrink.bin',
        size: initialBytes.length,
        mimeType: 'application/octet-stream',
      );
      final shrinkMsg = engineB.createOutgoingFileMessage(peerA, shrinkPicked);
      expect(
        await engineB.sendFileMessage(peerA, shrinkMsg, shrinkPicked),
        isTrue,
      );
      final recvShrink = await offerCompleters['shrink.bin']!
          .future
          .timeout(const Duration(seconds: 5));
      await shrinkFile.writeAsBytes(shrunkBytes);
      await engineA.acceptFile(recvShrink);
      final savedShrink = await doneByName['shrink.bin']!
          .future
          .timeout(const Duration(seconds: 15));
      expect(await File(savedShrink).readAsBytes(), equals(shrunkBytes));

      final leftoverParts = saveDirA
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test(
      'parallel Range mid-transfer failure marks sender failed and cleans part file',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_rfail_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final srcFile = File(p.join(tempRoot.path, 'fail_range.bin'));
    final payload = List<int>.filled(1024 * 1024, 0x5A);
    await srcFile.writeAsBytes(payload);

    final aOffer = Completer<ChatMessage>();
    final aFailed = Completer<void>();
    final bFailed = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Fail-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Fail-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rf-a',
        alias: 'Fail-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (msg.isFileLike && !aOffer.isCompleted) aOffer.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.failed && !aFailed.isCompleted) {
          aFailed.complete();
        }
      },
    )
      ..debugParallelRangeMinSize = 256 * 1024
      ..debugAbortRangeAfterBytes = 64 * 1024;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rf-b',
        alias: 'Fail-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.failed && !bFailed.isCompleted) {
          bFailed.complete();
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      expect(
        await engineA.connectToPeer(
          '127.0.0.1',
          portB,
          expectedFingerprint: certB.fingerprint,
        ),
        isNotNull,
      );
      final peerA = PeerDevice(
        id: 'rf-a',
        alias: 'Fail-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );
      final picked = PickedLocalFile(
        path: srcFile.path,
        name: 'fail_range.bin',
        size: payload.length,
        mimeType: 'application/octet-stream',
      );
      final offer = engineB.createOutgoingFileMessage(peerA, picked);
      expect(await engineB.sendFileMessage(peerA, offer, picked), isTrue);
      await engineA.acceptFile(
        await aOffer.future.timeout(const Duration(seconds: 5)),
      );
      await aFailed.future.timeout(const Duration(seconds: 10));
      await bFailed.future.timeout(const Duration(seconds: 10));

      final leftoverParts = saveDirA
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test(
      'in-flight pooled HTTP transfer cancellation does not affect sibling transfer',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_cancel_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final bigFile = File(p.join(tempRoot.path, 'big_cancel.bin'));
    final smallFile = File(p.join(tempRoot.path, 'sibling_ok.bin'));
    final chunk = List<int>.generate(1024 * 1024, (i) => i % 251);
    final bigSink = bigFile.openWrite();
    for (var i = 0; i < 32; i++) {
      bigSink.add(chunk);
    }
    await bigSink.close();
    final rng = Random(1337);
    final smallPayload = List<int>.generate(256 * 1024, (_) => rng.nextInt(256));
    await smallFile.writeAsBytes(smallPayload);

    final offersByName = <String, ChatMessage>{};
    final offerCompleters = <String, Completer<ChatMessage>>{
      'big_cancel.bin': Completer<ChatMessage>(),
      'sibling_ok.bin': Completer<ChatMessage>(),
    };
    final aBigCancelled = Completer<void>();
    final bBigCancelled = Completer<void>();
    final bBigStarted = Completer<void>();
    final aSmallDone = Completer<String>();
    String? bigMsgId;
    String? smallMsgId;

    final certA = generateSelfSignedTlsIdentity(commonName: 'Cancel-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Cancel-B');

    late TransferEngine engineA;
    engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'cnl-a',
        alias: 'Cancel-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onIncomingMessage: (msg) {
        if (!msg.isFileLike) return;
        final name = msg.fileName ?? '';
        offersByName[name] = msg;
        final c = offerCompleters[name];
        if (c != null && !c.isCompleted) c.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (messageId == bigMsgId &&
            status == MessageStatus.cancelled &&
            !aBigCancelled.isCompleted) {
          aBigCancelled.complete();
        }
        if (messageId == smallMsgId &&
            status == MessageStatus.completed &&
            localPath != null &&
            !aSmallDone.isCompleted) {
          aSmallDone.complete(localPath);
        }
      },
    )..debugParallelRangeMinSize = 256 * 1024;

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'cnl-b',
        alias: 'Cancel-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (messageId == bigMsgId &&
            status == MessageStatus.transferring &&
            !bBigStarted.isCompleted) {
          bBigStarted.complete();
        }
        if (messageId == bigMsgId &&
            status == MessageStatus.cancelled &&
            !bBigCancelled.isCompleted) {
          bBigCancelled.complete();
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      expect(
        await engineA.connectToPeer(
          '127.0.0.1',
          portB,
          expectedFingerprint: certB.fingerprint,
        ),
        isNotNull,
      );
      final peerA = PeerDevice(
        id: 'cnl-a',
        alias: 'Cancel-A',
        platform: DevicePlatform.windows,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );

      final bigPicked = PickedLocalFile(
        path: bigFile.path,
        name: 'big_cancel.bin',
        size: await bigFile.length(),
        mimeType: 'application/octet-stream',
      );
      final smallPicked = PickedLocalFile(
        path: smallFile.path,
        name: 'sibling_ok.bin',
        size: smallPayload.length,
        mimeType: 'application/octet-stream',
      );
      final bigOffer = engineB.createOutgoingFileMessage(peerA, bigPicked);
      final smallOffer = engineB.createOutgoingFileMessage(peerA, smallPicked);
      bigMsgId = bigOffer.id;
      smallMsgId = smallOffer.id;
      expect(await engineB.sendFileMessage(peerA, bigOffer, bigPicked), isTrue);
      expect(
        await engineB.sendFileMessage(peerA, smallOffer, smallPicked),
        isTrue,
      );

      final recvBig = await offerCompleters['big_cancel.bin']!
          .future
          .timeout(const Duration(seconds: 5));
      final recvSmall = await offerCompleters['sibling_ok.bin']!
          .future
          .timeout(const Duration(seconds: 5));

      await engineA.acceptFile(recvBig);
      await engineA.acceptFile(recvSmall);
      await bBigStarted.future.timeout(const Duration(seconds: 5));
      engineA.cancelTransfer(recvBig);

      await aBigCancelled.future.timeout(const Duration(seconds: 10));
      await bBigCancelled.future.timeout(const Duration(seconds: 10));
      final savedSmall =
          await aSmallDone.future.timeout(const Duration(seconds: 15));
      expect(await File(savedSmall).readAsBytes(), equals(smallPayload));

      await Future<void>.delayed(const Duration(milliseconds: 100));
      final leftoverParts = saveDirA
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test('concurrent multi-file sendFileMessage recovers cleanly after dropped socket',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_reconn_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final files = <File>[];
    for (var i = 0; i < 3; i++) {
      final f = File(p.join(tempRoot.path, 'rec_$i.bin'));
      await f.writeAsBytes(List<int>.filled(4096, i + 1));
      files.add(f);
    }

    final receivedNames = <String>{};
    final allOffersArrived = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Rec-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Rec-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rc-a',
        alias: 'Rec-A',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
    );

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'rc-b',
        alias: 'Rec-B',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
      onIncomingMessage: (msg) {
        if (!msg.isFileLike) return;
        receivedNames.add(msg.fileName ?? '');
        if (receivedNames.length == 3 && !allOffersArrived.isCompleted) {
          allOffersArrived.complete();
        }
      },
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      final peerB = await engineA.connectToPeer(
        '127.0.0.1',
        portB,
        expectedFingerprint: certB.fingerprint,
      );
      expect(peerB, isNotNull);

      await engineB.debugForceCloseConnection(engineA.localInfo.id);

      final results = await Future.wait(
        files.map((f) async {
          final picked = PickedLocalFile(
            path: f.path,
            name: p.basename(f.path),
            size: await f.length(),
            mimeType: 'application/octet-stream',
          );
          final offer = engineA.createOutgoingFileMessage(peerB!, picked);
          return engineA.sendFileMessage(peerB, offer, picked);
        }),
      );
      expect(results, everyElement(isTrue));
      await allOffersArrived.future.timeout(const Duration(seconds: 10));
      expect(receivedNames, equals({'rec_0.bin', 'rec_1.bin', 'rec_2.bin'}));
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });

  test(
      'incoming completion clears localPath or switches to thumbnail when sourceDeleted is true',
      () async {
    final tempRoot = await Directory.systemTemp.createTemp('zysend_pubdel_');
    final saveDirA = Directory(p.join(tempRoot.path, 'save_a'));
    final saveDirB = Directory(p.join(tempRoot.path, 'save_b'));
    final thumbFile = File(p.join(tempRoot.path, 'thumb.jpg'));
    await thumbFile.writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
    final srcDoc = File(p.join(tempRoot.path, 'note.bin'));
    final srcImg = File(p.join(tempRoot.path, 'pic.jpg'));
    await srcDoc.writeAsBytes(List<int>.filled(2048, 0x22));
    await srcImg.writeAsBytes(List<int>.filled(2048, 0x33));

    final aOffers = <String, ChatMessage>{};
    final aOfferDone = <String, Completer<ChatMessage>>{
      'note.bin': Completer<ChatMessage>(),
      'pic.jpg': Completer<ChatMessage>(),
    };
    final completedEvents = <String, ({
      String? localPath,
      String? contentUri,
      String? displayPath,
      bool clearLocalPath,
    })>{};
    final doneCompleter = Completer<void>();

    final certA = generateSelfSignedTlsIdentity(commonName: 'Pub-A');
    final certB = generateSelfSignedTlsIdentity(commonName: 'Pub-B');

    final engineA = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'pub-a',
        alias: 'Pub-A',
        platform: DevicePlatform.android,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certA.fingerprint,
      ),
      saveDirectory: saveDirA,
      tlsIdentity: certA,
      onPersistToPublicDownloads: (sourcePath, fileName, mimeType) async {
        final f = File(sourcePath);
        if (await f.exists()) await f.delete();
        final isImg = fileName.endsWith('.jpg');
        return SavedPublicFile(
          displayPath: 'Download/ZYSend/$fileName',
          contentUri: 'content://media/external/downloads/$fileName',
          localPath: isImg ? thumbFile.path : null,
          sourceDeleted: true,
        );
      },
      onIncomingMessage: (msg) {
        if (!msg.isFileLike) return;
        final name = msg.fileName ?? '';
        aOffers[msg.id] = msg;
        final c = aOfferDone[name];
        if (c != null && !c.isCompleted) c.complete(msg);
      },
      onMessageUpdated: (
        peerId,
        messageId, {
        MessageStatus? status,
        int? transferredBytes,
        double? speedBytesPerSec,
        String? localPath,
        String? contentUri,
        String? displayPath,
        String? errorMessage,
        bool clearError = false,
        bool clearLocalPath = false,
      }) {
        if (status == MessageStatus.completed) {
          final name = aOffers[messageId]?.fileName ?? messageId;
          completedEvents[name] = (
            localPath: localPath,
            contentUri: contentUri,
            displayPath: displayPath,
            clearLocalPath: clearLocalPath,
          );
          if (completedEvents.length == 2 && !doneCompleter.isCompleted) {
            doneCompleter.complete();
          }
        }
      },
    );

    final engineB = TransferEngine(
      localInfo: LocalDeviceInfo(
        id: 'pub-b',
        alias: 'Pub-B',
        platform: DevicePlatform.windows,
        port: 0,
        version: '0.0.10',
        localIps: const ['127.0.0.1'],
        certFingerprint: certB.fingerprint,
      ),
      saveDirectory: saveDirB,
      tlsIdentity: certB,
    );

    try {
      await engineA.start(preferredPort: 0, allowPortFallback: false);
      final portB =
          await engineB.start(preferredPort: 0, allowPortFallback: false);
      expect(
        await engineA.connectToPeer(
          '127.0.0.1',
          portB,
          expectedFingerprint: certB.fingerprint,
        ),
        isNotNull,
      );
      final peerA = PeerDevice(
        id: 'pub-a',
        alias: 'Pub-A',
        platform: DevicePlatform.android,
        ip: '127.0.0.1',
        port: engineA.boundPort,
        discoverySource: DiscoverySource.inbound,
        isOnline: true,
        isConnected: true,
        isPinned: false,
        lastSeen: DateTime.now(),
        certFingerprint: certA.fingerprint,
      );

      final docPicked = PickedLocalFile(
        path: srcDoc.path,
        name: 'note.bin',
        size: await srcDoc.length(),
        mimeType: 'application/octet-stream',
      );
      final imgPicked = PickedLocalFile(
        path: srcImg.path,
        name: 'pic.jpg',
        size: await srcImg.length(),
        mimeType: 'image/jpeg',
      );
      final docMsg = engineB.createOutgoingFileMessage(peerA, docPicked);
      final imgMsg = engineB.createOutgoingFileMessage(peerA, imgPicked);
      expect(await engineB.sendFileMessage(peerA, docMsg, docPicked), isTrue);
      expect(await engineB.sendFileMessage(peerA, imgMsg, imgPicked), isTrue);

      await engineA.acceptFile(
        await aOfferDone['note.bin']!.future.timeout(const Duration(seconds: 5)),
      );
      await engineA.acceptFile(
        await aOfferDone['pic.jpg']!.future.timeout(const Duration(seconds: 5)),
      );
      await doneCompleter.future.timeout(const Duration(seconds: 10));

      expect(completedEvents['note.bin']?.clearLocalPath, isTrue);
      expect(completedEvents['note.bin']?.localPath, isNull);
      expect(
        completedEvents['note.bin']?.contentUri,
        'content://media/external/downloads/note.bin',
      );
      expect(
        completedEvents['note.bin']?.displayPath,
        'Download/ZYSend/note.bin',
      );

      expect(completedEvents['pic.jpg']?.clearLocalPath, isFalse);
      expect(completedEvents['pic.jpg']?.localPath, thumbFile.path);
      expect(
        completedEvents['pic.jpg']?.contentUri,
        'content://media/external/downloads/pic.jpg',
      );
      expect(
        completedEvents['pic.jpg']?.displayPath,
        'Download/ZYSend/pic.jpg',
      );
    } finally {
      await engineA.stop();
      await engineB.stop();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    }
  });
}

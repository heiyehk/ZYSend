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
      version: '0.0.8',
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
        version: '0.0.8',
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
}

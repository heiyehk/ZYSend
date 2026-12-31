import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/platform_bridge.dart';
import 'package:zysend/core/subnet_utils.dart';
import 'package:zysend/main.dart';
import 'package:zysend/models/app_settings.dart';
import 'package:zysend/models/chat_message.dart';
import 'package:zysend/models/device.dart';
import 'package:zysend/services/discovery_service.dart';
import 'package:zysend/state/app_controller.dart';

class _WindowsTestBridge extends PlatformBridge {
  @override
  bool get isWindows => true;
}

class _FakePasteBridge extends PlatformBridge {
  _FakePasteBridge(this.payload, {this.pickedFiles = const []});

  PendingSharePayload? payload;
  List<PickedLocalFile> pickedFiles;
  int readCount = 0;
  int pickCount = 0;
  int copyImageCount = 0;
  int copyFileCount = 0;
  String? lastCopiedImagePath;
  String? lastCopiedFilePath;

  @override
  bool get isDesktop => true;

  @override
  Future<List<PickedLocalFile>> pickFiles({bool imagesOnly = false}) async {
    pickCount++;
    return pickedFiles;
  }

  @override
  Future<PendingSharePayload?> readRichClipboard() async {
    readCount++;
    return payload;
  }

  @override
  Future<bool> copyImageToClipboard({
    required String? localPath,
    String? contentUri,
    String? mimeType,
  }) async {
    copyImageCount++;
    lastCopiedImagePath = localPath;
    return true;
  }

  @override
  Future<bool> copyFileToClipboard(String localPath) async {
    copyFileCount++;
    lastCopiedFilePath = localPath;
    return true;
  }
}

AppController _buildTestController({
  ThemeMode themeMode = ThemeMode.light,
  String? localeCode = 'zh',
  PendingSharePayload? pendingShare,
  List<IncomingRequest>? pendingIncomingRequests,
  WindowsFirewallStatus? firewallStatus,
  PlatformBridge? platformBridge,
}) {
  final peer = PeerDevice(
    id: 'peer-1',
    alias: '晨光白鹭',
    platform: DevicePlatform.android,
    ip: '192.168.1.88',
    port: 53318,
    discoverySource: DiscoverySource.crossSubnet,
    isOnline: true,
    isConnected: true,
    isPinned: true,
    deviceModel: 'Xiaomi 14',
    lastSeen: DateTime(2026, 12, 30, 18, 0),
    certFingerprint:
        '11223344556677889900AABBCCDDEEFF11223344556677889900AABBCCDDEEFF',
    lastMessagePreview: '你好，跨网段消息',
    lastMessageTime: DateTime(2026, 12, 30, 18, 2),
  );

  return AppController.forTesting(
    settings: AppSettings(
      deviceId: 'self-1',
      alias: '星云快艇',
      port: 53318,
      themeMode: themeMode,
      localeCode: localeCode,
    ),
    pendingShare: pendingShare,
    pendingIncomingRequests: pendingIncomingRequests,
    firewallStatus: firewallStatus,
    platformBridge: platformBridge,
    interfaces: const [
      LocalInterfaceInfo(
        name: 'WLAN',
        ip: '192.168.0.15',
        isVirtualHint: false,
      ),
    ],
    peers: [peer],
    conversations: {
      peer.id: [
        ChatMessage(
          id: 'm1',
          peerId: peer.id,
          direction: MessageDirection.incoming,
          type: MessageType.text,
          timestamp: DateTime(2026, 12, 30, 18, 2),
          status: MessageStatus.delivered,
          text: '你好，跨网段消息 https://example.com',
        ),
      ],
    },
  );
}

void main() {
  testWidgets('desktop split layout renders cross-subnet badge and chat bubble',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController(themeMode: ThemeMode.light);
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
    expect(find.text('跨网段'), findsWidgets);
    expect(find.text('晨光白鹭'), findsWidgets);
    expect(find.textContaining('TLS · A1B2:C3D4'), findsNothing);
    expect(find.text('复制'), findsOneWidget);

    // Unified sidebar header shows local alias, full endpoint, and copy icon.
    expect(find.text('星云快艇'), findsOneWidget);
    expect(find.text('192.168.0.15:53318'), findsOneWidget);
    expect(find.byTooltip('复制本机地址'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Quick nickname edit dialog opens cleanly.
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.text('修改设备昵称'), findsOneWidget);
    expect(find.text('随机昵称'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile dark mode layout renders share banner without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController(
      themeMode: ThemeMode.dark,
      pendingShare: const PendingSharePayload(text: '来自分享面板的测试文本'),
    );
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
    expect(find.text('晨光白鹭'), findsOneWidget);
    expect(find.text('跨网段'), findsOneWidget);
    expect(find.textContaining('待发送：'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings shows 2-mode receive policy and switches cleanly',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_wt_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final controller = _buildTestController(
      platformBridge: PlatformBridge(appDataDirOverride: tempDir),
    );
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    expect(find.text('接收方式'), findsOneWidget);
    expect(find.text('关闭'), findsNothing);
    expect(find.text('仅白名单'), findsOneWidget);
    expect(find.text('全部接收'), findsOneWidget);
    expect(find.text('跨网段扫描'), findsOneWidget);
    // Language, Cross-subnet scan, and Advanced rows all display trailing chevrons.
    expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(3));
    expect(find.text('高级设置'), findsOneWidget);
    expect(find.text('传输加密（TLS）'), findsNothing);
    expect(find.text('监听端口'), findsNothing);

    // Card 1 order: nickname -> theme -> language -> receive mode -> save dir -> cross-subnet scan -> advanced.
    final aliasY = tester.getTopLeft(find.text('设备昵称')).dy;
    final themeY = tester.getTopLeft(find.text('外观主题')).dy;
    final langY = tester.getTopLeft(find.text('语言')).dy;
    final receiveY = tester.getTopLeft(find.text('接收方式')).dy;
    final saveDirY = tester.getTopLeft(find.text('文件保存位置')).dy;
    final radarY = tester.getTopLeft(find.text('跨网段扫描')).dy;
    final advancedY = tester.getTopLeft(find.text('高级设置')).dy;
    expect(aliasY < themeY, isTrue);
    expect(themeY < langY, isTrue);
    expect(langY < receiveY, isTrue);
    expect(receiveY < saveDirY, isTrue);
    expect(saveDirY < radarY, isTrue);
    expect(radarY < advancedY, isTrue);

    // Desktop right-alignment for SegmentedButton<ThemeMode>.
    final themeLabelPos = tester.getTopLeft(find.text('外观主题'));
    final themeSegPos =
        tester.getTopLeft(find.byType(SegmentedButton<ThemeMode>));
    expect(themeSegPos.dx > themeLabelPos.dx + 120, isTrue);
    expect((themeSegPos.dy - themeLabelPos.dy).abs() < 32, isTrue);

    expect(controller.settings.receiveMode, ReceiveMode.whitelist);

    await tester.tap(find.text('全部接收'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pumpAndSettle();
    expect(controller.settings.receiveMode, ReceiveMode.autoAccept);

    await tester.tap(find.text('仅白名单'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pumpAndSettle();
    expect(controller.settings.receiveMode, ReceiveMode.whitelist);

    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();
    expect(find.text('监听端口'), findsOneWidget);
    expect(find.text('传输加密（TLS）'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await tester.tap(find.text('跨网段扫描'));
    await tester.pumpAndSettle();
    expect(find.text('网段扫描'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings renders cleanly on narrow mobile screen',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    expect(find.text('设备昵称'), findsOneWidget);
    expect(find.text('外观主题'), findsOneWidget);
    expect(find.text('接收方式'), findsOneWidget);
    expect(find.text('文件保存位置'), findsOneWidget);
    expect(find.text('跨网段扫描'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('windows firewall banner renders when not allowed',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController(
      platformBridge: _WindowsTestBridge(),
      firewallStatus: const WindowsFirewallStatus(
        allowed: false,
        firewallEnabled: true,
        isPublicProfile: true,
      ),
    );
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('防火墙尚未放行'), findsOneWidget);
    expect(find.text('一键放行'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('暂不提示'));
    await tester.pumpAndSettle();
    expect(find.text('防火墙尚未放行'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unpaired incoming request dialog appears automatically',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final req = IncomingRequest(
      id: 'req-1',
      peerId: 'stranger-9',
      peerAlias: '未知安卓机',
      peerModel: 'Pixel 9',
      peerIp: '192.168.1.77',
      peerPort: 53318,
      certFingerprint: 'AABBCCDDEEFF00112233445566778899',
      isPeerWhitelisted: false,
      message: ChatMessage(
        id: 'file-1',
        peerId: 'stranger-9',
        direction: MessageDirection.incoming,
        type: MessageType.file,
        timestamp: DateTime(2026, 12, 30, 20, 0),
        status: MessageStatus.pendingAccept,
        transferId: 'tr-9',
        fileName: 'report.pdf',
        fileSize: 2048,
      ),
    );
    final controller = _buildTestController(pendingIncomingRequests: [req]);
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('未配对设备请求发送文件'), findsOneWidget);
    expect(find.text('未知安卓机'), findsOneWidget);
    expect(find.textContaining('report.pdf'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.text('仅本次接收'), findsOneWidget);
    expect(find.text('加入白名单并接收'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Triggering paste without targetPeer queues pendingShare banner.
    await tester.tap(find.text('拒绝'));
    await tester.pumpAndSettle();
    await controller.handlePastePayload(
      const PendingSharePayload(text: '粘贴的跨网段内容'),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('待发送：粘贴的跨网段内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer omits paste icon, sends messages, and handles Ctrl+V',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pasteBridge = _FakePasteBridge(
      const PendingSharePayload(text: '来自剪贴板的文本'),
    );
    final peer = PeerDevice(
      id: 'peer-fresh',
      alias: '潮汐灯塔',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 30, 20, 50),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: pasteBridge,
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Left clipboard and separate image buttons are removed.
    expect(find.byIcon(Icons.content_paste_go_rounded), findsNothing);
    expect(find.byIcon(Icons.image_outlined), findsNothing);
    expect(find.byIcon(Icons.attach_file_rounded), findsOneWidget);

    // Focus composer and send via Ctrl+V + Enter.
    final input = find.byType(TextField);
    await tester.tap(input);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(pasteBridge.readCount, 1);
    expect(find.text('来自剪贴板的文本'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(controller.messagesFor(peer.id).length, 1);
    expect(controller.messagesFor(peer.id).first.text, '来自剪贴板的文本');

    // Type another message and tap send button.
    await tester.enterText(input, '按钮发送测试');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(controller.messagesFor(peer.id).length, 2);
    expect(controller.messagesFor(peer.id).last.text, '按钮发送测试');
    expect(tester.takeException(), isNull);
  });

  testWidgets('chat opens anchored at the newest message at the bottom',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peer = PeerDevice(
      id: 'peer-scroll',
      alias: '长对话设备',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 30, 21, 0),
    );
    final manyMessages = List<ChatMessage>.generate(
      30,
      (i) => ChatMessage(
        id: 'm-$i',
        peerId: peer.id,
        direction:
            i.isEven ? MessageDirection.incoming : MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime(2026, 12, 30, 21, 0).add(Duration(seconds: i)),
        status: MessageStatus.delivered,
        text: '消息 #$i',
      ),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      conversations: {peer.id: manyMessages},
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('消息 #29'), findsOneWidget);
    expect(find.text('消息 #0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('completed file card shows right-side Open and Folder pills',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_card_');
    final sampleFile =
        File('${tempDir.path}${Platform.pathSeparator}ZYSend-0.0.1-android-arm64-v8a.apk')
          ..writeAsBytesSync(const [1, 2, 3, 4]);
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final peer = PeerDevice(
      id: 'peer-file',
      alias: '潮汐灯塔',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 30, 21, 15),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: _WindowsTestBridge(),
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'f1',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.file,
            timestamp: DateTime(2026, 12, 30, 21, 15),
            status: MessageStatus.completed,
            fileName: 'ZYSend-0.0.1-android-arm64-v8a.apk',
            fileSize: 8808038,
            localPath: sampleFile.path,
            displayPath: sampleFile.path,
          ),
        ],
      },
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('打开'), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'header puts Scan and Direct IP left of Settings and floating progress causes zero layout shift',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    final scanBtn = find.byTooltip('扫描设备');
    final directBtn = find.byTooltip('直连 IP');
    final settingsBtn = find.byTooltip('设置');
    expect(scanBtn, findsOneWidget);
    expect(directBtn, findsOneWidget);
    expect(settingsBtn, findsOneWidget);

    final scanX = tester.getTopLeft(scanBtn).dx;
    final directX = tester.getTopLeft(directBtn).dx;
    final settingsX = tester.getTopLeft(settingsBtn).dx;
    expect(scanX < directX, isTrue);
    expect(directX < settingsX, isTrue);

    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining('扫描完成'), findsNothing);

    final peerYBefore = tester.getTopLeft(find.text('晨光白鹭').first).dy;

    controller.debugSetScanState(
      const ScanState(
        isScanning: true,
        scanned: 120,
        total: 507,
        currentPhase: '正在扫描',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byTooltip('停止扫描'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.textContaining('正在扫描'), findsNothing);

    final peerYAfter = tester.getTopLeft(find.text('晨光白鹭').first).dy;
    expect(peerYAfter, equals(peerYBefore));

    final barSize = tester.getSize(find.byType(LinearProgressIndicator));
    expect(barSize.width, equals(280.0));
    expect(tester.takeException(), isNull);
  });

  testWidgets('chat overflow menu aligns whitelist label left and check right',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();

    final reconnectX = tester.getTopLeft(find.text('重新连接设备')).dx;
    final renameX = tester.getTopLeft(find.text('重命名')).dx;
    final whitelistX = tester.getTopLeft(find.text('白名单自动接收此设备')).dx;
    final clearX = tester.getTopLeft(find.text('清空聊天记录')).dx;
    final checkX =
        tester.getTopLeft(find.byIcon(Icons.radio_button_unchecked_rounded)).dx;

    expect((renameX - reconnectX).abs() < 1.0, isTrue);
    expect((whitelistX - reconnectX).abs() < 1.0, isTrue);
    expect((clearX - reconnectX).abs() < 1.0, isTrue);
    expect(checkX > whitelistX, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'conversation list right-click and mobile long-press support local-only rename',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Right-click on the peer tile opens the context menu directly.
    final peerTileCenter = tester.getCenter(find.text('晨光白鹭').first);
    await tester.tapAt(peerTileCenter, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();

    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('取消置顶'), findsOneWidget);
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();

    expect(find.text('重命名设备（仅本机可见）'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '卧室手机');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final updated = controller.sortedPeers.first;
    expect(updated.alias, '晨光白鹭');
    expect(updated.localAlias, '卧室手机');
    expect(updated.displayName, '卧室手机');
    expect(find.text('卧室手机'), findsWidgets);

    // Restore original via chat header overflow menu.
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(find.text('恢复原名'), findsOneWidget);
    await tester.tap(find.text('恢复原名'));
    await tester.pumpAndSettle();
    expect(controller.sortedPeers.first.localAlias, isNull);
    expect(controller.sortedPeers.first.displayName, '晨光白鹭');

    // Mobile long-press also opens the context menu.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('晨光白鹭').first);
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('白名单自动接收此设备'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('right-click on image and file cards copies to clipboard',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_clip_');
    // Minimal valid 1x1 transparent PNG.
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final imgFile =
        File('${tempDir.path}${Platform.pathSeparator}sample.png')
          ..writeAsBytesSync(pngBytes);
    final docFile =
        File('${tempDir.path}${Platform.pathSeparator}notes.pdf')
          ..writeAsBytesSync(const [37, 80, 68, 70]);
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final fakeBridge = _FakePasteBridge(null);
    final peer = PeerDevice(
      id: 'peer-media',
      alias: '媒体测试',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 30, 22, 0),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: fakeBridge,
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'img-1',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.image,
            timestamp: DateTime(2026, 12, 30, 22, 0),
            status: MessageStatus.completed,
            fileName: 'sample.png',
            fileSize: pngBytes.length,
            mimeType: 'image/png',
            localPath: imgFile.path,
          ),
          ChatMessage(
            id: 'doc-1',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.file,
            timestamp: DateTime(2026, 12, 30, 22, 1),
            status: MessageStatus.completed,
            fileName: 'notes.pdf',
            fileSize: 4,
            mimeType: 'application/pdf',
            localPath: docFile.path,
          ),
        ],
      },
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getCenter(find.text('sample.png')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制图片'), findsOneWidget);
    expect(find.text('复制文件'), findsOneWidget);
    await tester.tap(find.text('复制图片'));
    await tester.pumpAndSettle();
    expect(fakeBridge.copyImageCount, 1);
    expect(fakeBridge.lastCopiedImagePath, imgFile.path);

    await tester.tapAt(
      tester.getCenter(find.text('notes.pdf')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制图片'), findsNothing);
    expect(find.text('复制文件'), findsOneWidget);
    await tester.tap(find.text('复制文件'));
    await tester.pumpAndSettle();
    expect(fakeBridge.copyFileCount, 1);
    expect(fakeBridge.lastCopiedFilePath, docFile.path);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings footer shows update button, repo link, and copyright',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    expect(find.text('ZYSend v0.0.7'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('完全免费且开源 · 暂未上架任何应用商店'), findsOneWidget);
    expect(find.text('github.com/heiyehk/ZYSend'), findsOneWidget);
    expect(find.text('Copyright © 2026 heiyehk'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('English and Arabic (RTL) locales render without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final enController = _buildTestController(localeCode: 'en');
    await tester.pumpWidget(ZYSendApp(controller: enController));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.text('Cross-subnet'), findsWidgets);
    expect(tester.takeException(), isNull);

    final arController = _buildTestController(localeCode: 'ar');
    await tester.pumpWidget(ZYSendApp(controller: arController));
    await tester.pumpAndSettle();
    expect(find.byTooltip('الإعدادات'), findsOneWidget);
    final dir = Directionality.of(tester.element(find.byType(Scaffold).first));
    expect(dir, TextDirection.rtl);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'failed file card shows bottom-right resend button and 5-minute recall works',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peer = PeerDevice(
      id: 'peer-rr',
      alias: '潮汐灯塔',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: false,
      isConnected: false,
      isPinned: false,
      lastSeen: DateTime.now(),
    );

    final tempDir = Directory.systemTemp.createTempSync('zysend_rr_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final now = DateTime.now();
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: PlatformBridge(appDataDirOverride: tempDir),
      debugAllowOfflineRecall: true,
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'old-msg',
            peerId: peer.id,
            direction: MessageDirection.outgoing,
            type: MessageType.text,
            timestamp: now.subtract(const Duration(minutes: 6)),
            status: MessageStatus.delivered,
            text: '超过五分钟的历史消息',
          ),
          ChatMessage(
            id: 'fresh-msg',
            peerId: peer.id,
            direction: MessageDirection.outgoing,
            type: MessageType.text,
            timestamp: now.subtract(const Duration(minutes: 1)),
            status: MessageStatus.delivered,
            text: '一分钟前刚发的消息',
          ),
          ChatMessage(
            id: 'recalled-in',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.text,
            timestamp: now.subtract(const Duration(seconds: 30)),
            status: MessageStatus.recalled,
          ),
          ChatMessage(
            id: 'failed-file',
            peerId: peer.id,
            direction: MessageDirection.outgoing,
            type: MessageType.file,
            timestamp: now,
            status: MessageStatus.failed,
            fileName: 'ZYSend-Setup-0.0.1-windows-x64.exe',
            fileSize: 9920780,
            errorMessage: '连接 192.168.0.102:53318 超时',
          ),
        ],
      },
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Failed file card shows resend icon button at bottom-right.
    expect(find.byTooltip('重新发送'), findsOneWidget);
    // Incoming recalled notice renders.
    expect(find.text('对方撤回了一条消息'), findsOneWidget);

    // Right-click on failed file card shows Resend in context menu.
    await tester.tapAt(
      tester.getCenter(find.text('ZYSend-Setup-0.0.1-windows-x64.exe')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('重新发送'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Right-click on 6-minute-old outgoing message omits Recall.
    await tester.tapAt(
      tester.getCenter(find.text('超过五分钟的历史消息')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('撤回'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // Right-click on 1-minute-old outgoing message shows Recall and replaces bubble.
    await tester.tapAt(
      tester.getCenter(find.text('一分钟前刚发的消息')),
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('撤回'), findsOneWidget);
    await tester.tap(find.text('撤回'));
    await tester.pumpAndSettle();

    expect(find.text('一分钟前刚发的消息'), findsNothing);
    expect(find.text('你撤回了一条消息'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'composer stages multiple files for combined send and renders message times',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_stage_');
    final f1 = File('${tempDir.path}${Platform.pathSeparator}report.pdf')
      ..writeAsBytesSync(List<int>.filled(2048, 1));
    final f2 = File('${tempDir.path}${Platform.pathSeparator}notes.txt')
      ..writeAsBytesSync(List<int>.filled(512, 2));
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final fakeBridge = _FakePasteBridge(
      null,
      pickedFiles: [
        PickedLocalFile(
          path: f1.path,
          name: 'report.pdf',
          size: 2048,
          mimeType: 'application/pdf',
        ),
        PickedLocalFile(
          path: f2.path,
          name: 'notes.txt',
          size: 512,
          mimeType: 'text/plain',
        ),
      ],
    );
    final peer = PeerDevice(
      id: 'peer-stage',
      alias: '组合发送测试',
      platform: DevicePlatform.android,
      ip: '192.168.0.110',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 30, 14, 5),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-1',
        alias: 'HEIYEHK',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: fakeBridge,
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'existing-file',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.file,
            timestamp: DateTime(2026, 12, 30, 14, 5),
            status: MessageStatus.completed,
            fileName: 'history.zip',
            fileSize: 4096,
            localPath: f1.path,
            displayPath: f1.path,
          ),
          ChatMessage(
            id: 'existing-text',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.text,
            timestamp: DateTime(2026, 12, 30, 14, 6),
            status: MessageStatus.delivered,
            text: '旧消息',
          ),
        ],
      },
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Both file card and text bubble display formatted timestamps.
    expect(find.textContaining('14:05'), findsOneWidget);
    expect(find.textContaining('14:06'), findsOneWidget);

    // Picking files stages them in composer tray without sending immediately.
    await tester.tap(find.byTooltip('添加文件'));
    await tester.pumpAndSettle();
    expect(fakeBridge.pickCount, 1);
    expect(controller.messagesFor(peer.id).length, 2);
    expect(find.textContaining('待发送 2 个文件'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);

    // Removing the first attachment leaves 1 staged file.
    await tester.tap(find.byTooltip('移除').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('待发送 1 个文件'), findsOneWidget);
    expect(find.text('report.pdf'), findsNothing);
    expect(find.text('notes.txt'), findsOneWidget);

    // Sending with text dispatches the remaining file + text together and clears the tray.
    await tester.enterText(find.byType(TextField), '请查收附件');
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();

    expect(find.textContaining('待发送'), findsNothing);
    final msgs = controller.messagesFor(peer.id);
    expect(msgs.length, 4);
    expect(msgs[2].type, MessageType.file);
    expect(msgs[2].fileName, 'notes.txt');
    expect(msgs[3].type, MessageType.text);
    expect(msgs[3].text, '请查收附件');

    // Staging again and pressing Enter with empty text sends the staged files.
    await tester.tap(find.byTooltip('添加文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('待发送 2 个文件'), findsOneWidget);
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.textContaining('待发送'), findsNothing);
    expect(controller.messagesFor(peer.id).length, 6);
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'PC Escape pops settings L2/L3 pages one level at a time without bypassing dialogs',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Open Settings (L2)
    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('外观主题'), findsOneWidget);

    // Open Advanced Settings (L3)
    await tester.scrollUntilVisible(find.text('高级设置'), 200);
    await tester.tap(find.text('高级设置'));
    await tester.pumpAndSettle();
    expect(find.text('监听端口'), findsOneWidget);

    // Esc pops L3 -> L2
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('监听端口'), findsNothing);
    expect(find.text('外观主题'), findsOneWidget);

    // Open Cross-subnet Radar (L3)
    await tester.scrollUntilVisible(find.text('跨网段扫描'), 200);
    await tester.tap(find.text('跨网段扫描'));
    await tester.pumpAndSettle();
    expect(find.text('网段扫描'), findsOneWidget);

    // Esc pops Radar -> L2
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('网段扫描'), findsNothing);
    expect(find.text('外观主题'), findsOneWidget);

    // Open language dialog on L2; Esc closes dialog only
    await tester.ensureVisible(find.text('语言'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('语言'));
    await tester.pumpAndSettle();
    expect(find.text('English'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('English'), findsNothing);
    expect(find.text('外观主题'), findsOneWidget);

    // Esc pops L2 -> Home
    await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('外观主题'), findsNothing);
    expect(find.byTooltip('设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'compact 920x640 desktop layout renders split view and settings without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController();
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.byTooltip('设置'), findsOneWidget);
    expect(find.byType(VerticalDivider), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('完全免费且开源 · 暂未上架任何应用商店'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'pasting file without focusing composer and pressing Enter sends immediately',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_enter_paste_');
    final file = File('${tempDir.path}\\notes.txt')..writeAsStringSync('hello');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final pasteBridge = _FakePasteBridge(
      PendingSharePayload(
        files: [
          PickedLocalFile(
            path: file.path,
            name: 'notes.txt',
            size: 5,
            mimeType: 'text/plain',
          ),
        ],
      ),
    );
    final peer = PeerDevice(
      id: 'peer-paste-enter',
      alias: '潮汐灯塔',
      platform: DevicePlatform.android,
      ip: '192.168.0.102',
      port: 53318,
      discoverySource: DiscoverySource.inbound,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 31, 16, 40),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-pe',
        alias: 'Studio-PC',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      platformBridge: pasteBridge,
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Global Ctrl+V while composer is unfocused stages the file.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(pasteBridge.readCount, 1);
    expect(find.textContaining('待发送 1 个文件'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);

    // Pressing Enter sends immediately.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    expect(find.textContaining('待发送'), findsNothing);
    expect(controller.messagesFor(peer.id).length, 1);
    expect(controller.messagesFor(peer.id).first.fileName, 'notes.txt');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'offline peer queues text and file with cancel buttons and no overflow',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_off_ui_');
    final file = File('${tempDir.path}\\doc.pdf')..writeAsBytesSync([1, 2, 3]);
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final peer = PeerDevice(
      id: 'peer-offline-ui',
      alias: '远端笔记本',
      platform: DevicePlatform.windows,
      ip: '192.168.1.50',
      port: 53318,
      discoverySource: DiscoverySource.manual,
      isOnline: false,
      isConnected: false,
      isPinned: true,
      lastSeen: DateTime(2026, 12, 31, 16, 40),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-off',
        alias: 'Studio-PC',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.textContaining('对方当前离线'), findsOneWidget);

    controller.stageFiles(
      peer.id,
      [
        PickedLocalFile(
          path: file.path,
          name: 'doc.pdf',
          size: 3,
          mimeType: 'application/pdf',
        ),
      ],
    );
    await tester.enterText(find.byType(TextField), '上线后请查收');
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();

    expect(controller.waitingOnlineCountFor(peer.id), 2);
    expect(find.textContaining('2 条内容等待上线后自动发送'), findsOneWidget);
    expect(find.text('等待对方上线'), findsOneWidget);
    expect(find.text('取消发送'), findsNWidgets(2));
    expect(find.text('全部取消'), findsOneWidget);

    // Cancel one message via inline button.
    await tester.tap(find.text('取消发送').first);
    await tester.pumpAndSettle();
    expect(controller.waitingOnlineCountFor(peer.id), 1);
    expect(find.text('已取消'), findsOneWidget);

    // Cancel remaining via banner button.
    await tester.tap(find.text('全部取消'));
    await tester.pumpAndSettle();
    expect(controller.waitingOnlineCountFor(peer.id), 0);
    expect(find.textContaining('对方当前离线'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

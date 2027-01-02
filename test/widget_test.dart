import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/format_utils.dart';
import 'package:zysend/core/platform_bridge.dart';
import 'package:zysend/core/subnet_utils.dart';
import 'package:zysend/main.dart';
import 'package:zysend/models/app_settings.dart';
import 'package:zysend/models/chat_message.dart';
import 'package:zysend/models/device.dart';
import 'package:zysend/models/message_group.dart';
import 'package:zysend/services/discovery_service.dart';
import 'package:zysend/services/storage_service.dart';
import 'package:zysend/state/app_controller.dart';

class _WindowsTestBridge extends PlatformBridge {
  @override
  bool get isWindows => true;
}

class _MobileTestBridge extends PlatformBridge {
  @override
  bool get isDesktop => false;

  @override
  bool get isAndroid => true;
}

class _DesktopTrayTestBridge extends PlatformBridge {
  _DesktopTrayTestBridge({super.appDataDirOverride});

  final List<({bool minimize, String tooltip, String showLabel, String quitLabel})>
      trayCalls = [];

  @override
  bool get isDesktop => true;

  @override
  Future<void> configureTray({
    required bool minimizeToTrayOnClose,
    required String tooltip,
    required String showLabel,
    required String quitLabel,
  }) async {
    trayCalls.add((
      minimize: minimizeToTrayOnClose,
      tooltip: tooltip,
      showLabel: showLabel,
      quitLabel: quitLabel,
    ));
  }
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
    await tester.pump();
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

    expect(find.text('ZYSend v0.0.10'), findsOneWidget);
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
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byTooltip('2 条待发送'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('2 条待发送'),
        matching: find.text('2'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('2 条内容等待上线后自动发送'), findsOneWidget);
    expect(find.text('等待对方上线'), findsOneWidget);
    expect(find.text('取消发送'), findsNWidgets(2));
    expect(find.text('全部取消'), findsOneWidget);

    // Cancel one message via inline button.
    await tester.tap(find.text('取消发送').first);
    await tester.pumpAndSettle();
    expect(controller.waitingOnlineCountFor(peer.id), 1);
    expect(find.byTooltip('1 条待发送'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('1 条待发送'),
        matching: find.text('1'),
      ),
      findsOneWidget,
    );
    expect(find.text('已取消'), findsOneWidget);

    // Cancel remaining via banner button.
    await tester.tap(find.text('全部取消'));
    await tester.pumpAndSettle();
    expect(controller.waitingOnlineCountFor(peer.id), 0);
    expect(find.byTooltip('1 条待发送'), findsNothing);
    expect(find.byTooltip('2 条待发送'), findsNothing);
    expect(find.textContaining('对方当前离线'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'message groups support length cap, isolation, local rename, reply, and delete',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peerA = PeerDevice(
      id: 'peer-grp-a',
      alias: '设备 A',
      platform: DevicePlatform.android,
      ip: '192.168.0.10',
      port: 53318,
      discoverySource: DiscoverySource.multicast,
      isOnline: false,
      isConnected: false,
      isPinned: true,
      lastSeen: DateTime(2026, 12, 31, 18, 0),
    );
    final peerB = PeerDevice(
      id: 'peer-grp-b',
      alias: '设备 B',
      platform: DevicePlatform.windows,
      ip: '192.168.0.20',
      port: 53318,
      discoverySource: DiscoverySource.multicast,
      isOnline: false,
      isConnected: false,
      isPinned: true,
      lastSeen: DateTime(2026, 12, 31, 18, 1),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-grp',
        alias: 'Self-PC',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peerA, peerB],
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Send a default ungrouped message.
    await tester.enterText(find.byType(TextField), '默认消息');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(controller.messagesFor(peerA.id).single.groupId, isNull);

    // Create a group with name exceeding kMaxMessageGroupNameLength (24 chars).
    await tester.tap(find.text('新建组'));
    await tester.pumpAndSettle();
    final longName = '一二三四五六七八九十甲乙丙丁戊己庚辛壬癸子丑寅卯辰巳';
    expect(longName.runes.length > kMaxMessageGroupNameLength, isTrue);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      longName,
    );
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();

    final createdGroup = controller.messageGroupsFor(peerA.id).single;
    expect(createdGroup.name.runes.length, kMaxMessageGroupNameLength);
    expect(
      find.text('当前消息组：${createdGroup.displayName}'),
      findsOneWidget,
    );

    // Peer B must not see Peer A's message group.
    expect(controller.messageGroupsFor(peerB.id), isEmpty);

    // Send inside the active group -> attaches groupId and original group.name.
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
        .clearSnackBars();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '组内第一条');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    final grpMsg = controller
        .messagesFor(peerA.id)
        .firstWhere((m) => m.text == '组内第一条');
    expect(grpMsg.groupId, createdGroup.id);
    expect(grpMsg.groupName, createdGroup.name);

    // Rename locally -> displayName changes, wire name stays untouched.
    await tester.tap(find.byTooltip('本地重命名'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '我的备注组',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final renamed = controller.messageGroupById(peerA.id, createdGroup.id)!;
    expect(renamed.displayName, '我的备注组');
    expect(renamed.name, createdGroup.name);
    expect(find.text('当前消息组：我的备注组'), findsOneWidget);

    // Replying inside the locally renamed group still transmits original group.name.
    ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first))
        .clearSnackBars();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '组内回复');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    final replyMsg =
        controller.messagesFor(peerA.id).firstWhere((m) => m.text == '组内回复');
    expect(replyMsg.groupId, createdGroup.id);
    expect(replyMsg.groupName, createdGroup.name);

    // Switching back to "所有消息" exits group mode and shows ungrouped + grouped badge.
    await tester.tap(find.text('所有消息'));
    await tester.pumpAndSettle();
    expect(controller.activeGroupIdFor(peerA.id), isNull);
    expect(find.text('默认消息'), findsOneWidget);
    expect(find.text('组内第一条'), findsOneWidget);
    expect(find.text('我的备注组'), findsWidgets);

    // Tap group list tab -> shows card -> delete group removes group & all its messages.
    await tester.tap(find.text('消息组 (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的备注组').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除消息组'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('删除消息组'),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.messageGroupsFor(peerA.id), isEmpty);
    final remaining = controller.messagesFor(peerA.id);
    expect(remaining.length, 1);
    expect(remaining.single.text, '默认消息');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'receiver discovers incoming group badge and taps into group list',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peer = PeerDevice(
      id: 'peer-recv-grp',
      alias: '远端发送方',
      platform: DevicePlatform.android,
      ip: '192.168.1.99',
      port: 53318,
      discoverySource: DiscoverySource.crossSubnet,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 31, 18, 10),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-recv',
        alias: 'Desktop',
        port: 53318,
        receiveMode: ReceiveMode.autoAccept,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
    );

    controller.debugSimulateIncomingMessage(
      ChatMessage(
        id: 'incoming-grp-1',
        peerId: peer.id,
        direction: MessageDirection.incoming,
        type: MessageType.text,
        timestamp: DateTime(2026, 12, 31, 18, 11),
        status: MessageStatus.delivered,
        text: '这是项目 A 的资料',
        groupId: 'grp-alpha',
        groupName: '项目A',
      ),
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(controller.messageGroupsFor(peer.id).single.name, '项目A');
    expect(find.text('这是项目 A 的资料'), findsWidgets);
    // Tap the group badge directly on the bubble to enter 项目A.
    await tester.tap(
      find.descendant(
        of: find.byType(ListView).last,
        matching: find.text('项目A'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前消息组：项目A'), findsOneWidget);
    expect(find.text('这是项目 A 的资料'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paginated message loading renders latest page and loads older',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peer = PeerDevice(
      id: 'peer-page',
      alias: '高频对话设备',
      platform: DevicePlatform.windows,
      ip: '192.168.0.123',
      port: 53318,
      discoverySource: DiscoverySource.multicast,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 31, 18, 20),
    );
    final messages = List<ChatMessage>.generate(
      75,
      (i) => ChatMessage(
        id: 'pg-$i',
        peerId: peer.id,
        direction:
            i.isEven ? MessageDirection.incoming : MessageDirection.outgoing,
        type: MessageType.text,
        timestamp: DateTime(2026, 12, 31, 18, 0).add(Duration(seconds: i)),
        status: MessageStatus.delivered,
        text: '分页消息 #$i',
      ),
    );
    final controller = AppController.forTesting(
      settings: const AppSettings(
        deviceId: 'self-page',
        alias: 'Self',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      conversations: {peer.id: messages},
    );

    final initialPage = controller.pagedMessagesFor(
      peer.id,
      limit: AppController.defaultMessagePageSize,
    );
    expect(initialPage.items.length, 30);
    expect(initialPage.totalCount, 75);
    expect(initialPage.hasMore, isTrue);
    expect(initialPage.items.first.id, 'pg-45');
    expect(initialPage.items.last.id, 'pg-74');

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('分页消息 #74'), findsOneWidget);
    expect(find.text('分页消息 #0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'desktop settings enables minimize to tray by default and configures tray',
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_tray_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final bridge = _DesktopTrayTestBridge(appDataDirOverride: tempDir);
    final controller = _buildTestController(platformBridge: bridge);
    expect(controller.settings.minimizeToTrayOnClose, isTrue);
    expect(
      AppSettings.fromJson(
        const <String, dynamic>{},
        fallbackDeviceId: 'd1',
        fallbackAlias: 'A1',
      ).minimizeToTrayOnClose,
      isTrue,
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();

    final trayTile = find.text('关闭窗口时缩小到托盘');
    await tester.ensureVisible(trayTile);
    await tester.pumpAndSettle();
    expect(trayTile, findsOneWidget);

    await tester.tap(trayTile);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pumpAndSettle();

    expect(controller.settings.minimizeToTrayOnClose, isFalse);
    expect(bridge.trayCalls, isNotEmpty);
    expect(bridge.trayCalls.last.minimize, isFalse);
    expect(bridge.trayCalls.last.showLabel, '显示 ZYSend');
    expect(bridge.trayCalls.last.quitLabel, '退出 ZYSend');
    expect(tester.takeException(), isNull);
  });

  testWidgets('message groups UI renders cleanly on mobile and Arabic RTL',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final peer = PeerDevice(
      id: 'peer-ar-grp',
      alias: 'هاتف الاختبار',
      platform: DevicePlatform.android,
      ip: '192.168.1.42',
      port: 53318,
      discoverySource: DiscoverySource.crossSubnet,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 31, 18, 30),
    );
    final tempDir = Directory.systemTemp.createTempSync('zysend_ar_grp_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final controller = AppController.forTesting(
      platformBridge: PlatformBridge(appDataDirOverride: tempDir),
      settings: const AppSettings(
        deviceId: 'self-ar',
        alias: 'Desktop',
        port: 53318,
        localeCode: 'ar',
      ),
      interfaces: const [],
      peers: [peer],
      messageGroups: {
        peer.id: [
          MessageGroup(
            id: 'g-ar-1',
            name: 'ملفات العمل المهمة',
            createdAt: DateTime(2026, 12, 31, 18, 0),
            updatedAt: DateTime(2026, 12, 31, 18, 5),
          ),
        ],
      },
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'ar-m1',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.text,
            timestamp: DateTime(2026, 12, 31, 18, 5),
            status: MessageStatus.delivered,
            text: 'مرحبا من المجموعة',
            groupId: 'g-ar-1',
            groupName: 'ملفات العمل المهمة',
          ),
        ],
      },
    );

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.runAsync(() => controller.selectPeer(peer.id));
    await tester.tap(find.text('هاتف الاختبار'));
    await tester.pumpAndSettle();
    expect(find.text('المجموعات (1)'), findsOneWidget);

    await tester.tap(find.text('المجموعات (1)'));
    await tester.pumpAndSettle();
    expect(find.text('مرحبا من المجموعة'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('StorageService persists and reloads message groups', () async {
    final tempDir = await Directory.systemTemp.createTemp('zysend_store_grp_');
    try {
      final storage = StorageService(
        PlatformBridge(appDataDirOverride: tempDir),
      );
      final g = MessageGroup(
        id: 'grp-persist-1',
        name: '共享文档',
        localName: '本地别名',
        createdAt: DateTime(2026, 12, 31, 12, 0),
        updatedAt: DateTime(2026, 12, 31, 12, 30),
      );
      await storage.saveMessageGroups('peer-x', [g]);
      final loaded = await storage.loadMessageGroups('peer-x');
      expect(loaded.length, 1);
      expect(loaded.single.id, 'grp-persist-1');
      expect(loaded.single.name, '共享文档');
      expect(loaded.single.localName, '本地别名');
      expect(loaded.single.displayName, '本地别名');

      await storage.deleteMessageGroups('peer-x');
      expect(await storage.loadMessageGroups('peer-x'), isEmpty);
    } finally {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    }
  });

  testWidgets(
      'chat header tabs and composer controls align cleanly and disable empty send',
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
      (tester) async {
    tester.view.physicalSize = const Size(920, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = _buildTestController(
      platformBridge: _FakePasteBridge(null),
    );
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    // Top switcher container vs "新建组" button should share exact height and top/bottom edges.
    final allTabFinder = find.text('所有消息');
    final tabsContainerFinder = find
        .ancestor(
          of: allTabFinder,
          matching: find.byType(Container),
        )
        .at(1);
    final newGroupBtnFinder = find.ancestor(
      of: find.text('新建组'),
      matching: find.byType(OutlinedButton),
    );
    final tabsRect = tester.getRect(tabsContainerFinder);
    final newGroupRect = tester.getRect(newGroupBtnFinder);
    expect((tabsRect.height - 36.0).abs() <= 0.5, isTrue);
    expect((newGroupRect.height - 36.0).abs() <= 0.5, isTrue);
    expect((tabsRect.top - newGroupRect.top).abs() <= 0.5, isTrue);
    expect((tabsRect.bottom - newGroupRect.bottom).abs() <= 0.5, isTrue);

    // Bottom attach icon button, painted composer box, and Send FilledButton align at 44px height.
    final attachRect = tester.getRect(
      find.ancestor(
        of: find.byIcon(Icons.attach_file_rounded),
        matching: find.byType(IconButton),
      ),
    );
    final inputBoxFinder = find.byKey(const ValueKey('composer_input_box'));
    final fieldRect = tester.getRect(inputBoxFinder);
    final sendBtnFinder = find.ancestor(
      of: find.byIcon(Icons.send_rounded),
      matching: find.byType(FilledButton),
    );
    final sendRect = tester.getRect(sendBtnFinder);
    expect((attachRect.height - 44.0).abs() <= 0.5, isTrue);
    expect((fieldRect.height - 44.0).abs() <= 0.5, isTrue);
    expect((sendRect.height - 44.0).abs() <= 0.5, isTrue);
    expect((attachRect.top - fieldRect.top).abs() <= 0.5, isTrue);
    expect((attachRect.bottom - fieldRect.bottom).abs() <= 0.5, isTrue);
    expect((fieldRect.top - sendRect.top).abs() <= 0.5, isTrue);
    expect((fieldRect.bottom - sendRect.bottom).abs() <= 0.5, isTrue);

    // Desktop placeholder keeps Enter hint.
    expect(find.text('输入消息，Enter 发送（Shift+Enter 换行）'), findsOneWidget);

    // Send button is disabled when input is empty or whitespace-only.
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNull);
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNull);
    expect((tester.getRect(inputBoxFinder).height - 44.0).abs() <= 0.5, isTrue);

    // Typing non-empty text enables Send; clearing/sending disables it again.
    await tester.enterText(find.byType(TextField), '测试发送');
    await tester.pump();
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNotNull);

    await tester.tap(sendBtnFinder);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile composer hides Enter hint and enables send with staged files',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempDir = Directory.systemTemp.createTempSync('zysend_mob_hint_');
    final sample = File('${tempDir.path}${Platform.pathSeparator}note.txt')
      ..writeAsStringSync('hi');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    final controller = _buildTestController(
      platformBridge: _MobileTestBridge(),
    );
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.runAsync(() => controller.selectPeer('peer-1'));
    await tester.tap(find.text('晨光白鹭'));
    await tester.pumpAndSettle();

    expect(find.text('输入消息...'), findsOneWidget);
    expect(find.textContaining('Enter'), findsNothing);
    final sendBtnFinder = find.ancestor(
      of: find.byIcon(Icons.send_rounded),
      matching: find.byType(FilledButton),
    );
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNull);

    controller.stageFiles(
      'peer-1',
      [
        PickedLocalFile(
          path: sample.path,
          name: 'note.txt',
          size: 2,
          mimeType: 'text/plain',
        ),
      ],
    );
    await tester.pumpAndSettle();

    expect(find.text('添加附言，或直接点击发送'), findsOneWidget);
    expect(find.textContaining('Enter'), findsNothing);
    expect(tester.widget<FilledButton>(sendBtnFinder).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'long text bubble expands on wide desktop while staying capped on mobile',
      (tester) async {
    const longText =
        '优化ERP所有连接器同步功能，对于连接器接口参数，最好能够自动根据参数做好下拉框选择、数字类型最大最小校验，对于最近同步的消息只记录3次并允许缓存查看与一键清理。';
    final peer = PeerDevice(
      id: 'peer-wide-bubble',
      alias: '桌面宽屏设备',
      platform: DevicePlatform.windows,
      ip: '192.168.1.21',
      port: 53318,
      discoverySource: DiscoverySource.crossSubnet,
      isOnline: true,
      isConnected: true,
      isPinned: false,
      lastSeen: DateTime(2026, 12, 31, 22, 15),
    );
    final tempDir = Directory.systemTemp.createTempSync('zysend_wide_');
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final controller = AppController.forTesting(
      platformBridge: PlatformBridge(appDataDirOverride: tempDir),
      settings: const AppSettings(
        deviceId: 'self-wide',
        alias: 'Self',
        port: 53318,
        localeCode: 'zh',
      ),
      interfaces: const [],
      peers: [peer],
      conversations: {
        peer.id: [
          ChatMessage(
            id: 'wide-m1',
            peerId: peer.id,
            direction: MessageDirection.incoming,
            type: MessageType.text,
            timestamp: DateTime(2026, 12, 31, 22, 15),
            status: MessageStatus.delivered,
            text: longText,
          ),
        ],
      },
    );

    // Wide desktop (1920x1080): bubble widens well beyond the legacy 520px limit, capped at 1040px.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    final desktopBubble = find
        .ancestor(
          of: find.text(longText),
          matching: find.byType(ConstrainedBox),
        )
        .first;
    final desktopWidth = tester.getSize(desktopBubble).width;
    expect(desktopWidth > 800.0, isTrue);
    expect(desktopWidth <= 1040.0, isTrue);
    expect(tester.takeException(), isNull);

    // Mobile (390x844): bubble remains capped at 300px without overflow.
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await tester.runAsync(() => controller.selectPeer(peer.id));
    await tester.tap(find.text('桌面宽屏设备'));
    await tester.pumpAndSettle();

    final mobileBubble = find
        .ancestor(
          of: find.descendant(
            of: find.byType(ListView).last,
            matching: find.text(longText),
          ),
          matching: find.byType(ConstrainedBox),
        )
        .first;
    final mobileWidth = tester.getSize(mobileBubble).width;
    expect(mobileWidth <= 300.0, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings shows recorded cache size and clears cache on confirm',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tempRoot = Directory.systemTemp.createTempSync('zysend_wcache_');
    addTearDown(() {
      try {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cacheDir =
        Directory('${tempRoot.path}${Platform.pathSeparator}cache');
    final outgoingDir =
        Directory('${cacheDir.path}${Platform.pathSeparator}outgoing');
    outgoingDir.createSync(recursive: true);
    final dummyFile =
        File('${outgoingDir.path}${Platform.pathSeparator}tmp.bin');
    dummyFile.writeAsBytesSync(List<int>.filled(4096, 9));

    final controller = _buildTestController(
      platformBridge: PlatformBridge(
        appDataDirOverride: tempRoot,
        cacheDirOverride: cacheDir,
      ),
    );
    await tester.runAsync(() => controller.refreshCacheStats());

    await tester.pumpWidget(ZYSendApp(controller: controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.text('应用缓存'), findsOneWidget);
    expect(find.text('${formatBytes(4096)} · 1 个临时文件'), findsOneWidget);

    await tester.tap(find.text('清理缓存'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '清理缓存'),
      ),
    );
    await tester.pump();
    for (var i = 0;
        i < 80 &&
            (dummyFile.existsSync() ||
                controller.cacheSizeBytes > 0 ||
                controller.isClearingCache);
        i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(dummyFile.existsSync(), isFalse);
    expect(controller.isClearingCache, isFalse);
    expect(controller.cacheSizeBytes, 0);
    expect(find.text('0 B · 暂无临时缓存'), findsOneWidget);
    final clearBtn = find.widgetWithText(TextButton, '清理缓存');
    expect(tester.widget<TextButton>(clearBtn).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });
}

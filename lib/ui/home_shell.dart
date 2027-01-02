import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../core/tls_certificate.dart';
import '../../l10n/app_localizations.dart';
import '../../models/device.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import 'pages/chat_page.dart';
import 'pages/settings_page.dart';
import 'pages/subnet_radar_page.dart';
import 'widgets/chat_pane.dart';
import 'widgets/device_list_panel.dart';
import 'widgets/ui_helpers.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  static const double _desktopBreakpoint = 720;
  String? _activeMobileChatPeerId;
  bool _isHandlingPaste = false;
  bool _incomingDialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
    widget.controller.addListener(_handleControllerUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          widget.controller.pendingIncomingRequest != null &&
          !_incomingDialogOpen) {
        unawaited(_showIncomingRequestDialog());
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    widget.controller.removeListener(_handleControllerUpdate);
    super.dispose();
  }

  bool _isEditingText() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    if (focusContext.widget is EditableText) return true;
    return focusContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.keyV) return false;
    final primaryModifier = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    if (!primaryModifier ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }
    if (_isEditingText() || _incomingDialogOpen || _isHandlingPaste) {
      return false;
    }
    final rootRoute = ModalRoute.of(context);
    if (rootRoute != null &&
        !rootRoute.isCurrent &&
        _activeMobileChatPeerId == null) {
      return false;
    }
    unawaited(_triggerGlobalPaste());
    return true;
  }

  Future<void> _triggerGlobalPaste() async {
    _isHandlingPaste = true;
    try {
      final payload = await widget.controller.platformBridge.readRichClipboard();
      if (!mounted) return;
      if (payload == null || payload.isEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(context.l10n.clipboardEmpty),
              duration: const Duration(seconds: 2),
            ),
          );
        return;
      }
      PeerDevice? targetPeer;
      if (_activeMobileChatPeerId != null) {
        targetPeer = widget.controller.peerById(_activeMobileChatPeerId!);
      } else {
        final isDesktop =
            MediaQuery.sizeOf(context).width >= _desktopBreakpoint;
        if (isDesktop) {
          targetPeer = widget.controller.selectedPeer;
        }
      }
      await widget.controller.handlePastePayload(
        payload,
        targetPeer: targetPeer,
      );
      if (targetPeer == null && mounted) {
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    } finally {
      _isHandlingPaste = false;
    }
  }

  Future<void> _showIncomingRequestDialog() async {
    if (_incomingDialogOpen || !mounted) return;
    if (widget.controller.pendingIncomingRequest == null) return;
    _incomingDialogOpen = true;
    var autoPopped = false;

    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogCtx) => ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            final req = widget.controller.pendingIncomingRequest;
            if (req == null) {
              if (!autoPopped) {
                autoPopped = true;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (dialogCtx.mounted) {
                    Navigator.of(dialogCtx).pop();
                  }
                });
              }
              return const SizedBox.shrink();
            }

            final l10n = context.l10n;
            final colors = context.zyColors;
            final theme = Theme.of(context);
            final isFile = req.message.isFileLike;
            final remaining = widget.controller.pendingIncomingCount - 1;
            final title = req.isPeerWhitelisted
                ? l10n.incomingFileRequestTitle
                : (isFile
                    ? l10n.incomingUnpairedFileTitle
                    : l10n.incomingUnpairedMsgTitle);
            final preview = isFile
                ? '${req.message.fileName ?? l10n.fileTag} (${formatBytes(req.message.fileSize ?? 0)})'
                : (req.message.text ?? '').trim();

            return AlertDialog(
              title: Row(
                children: [
                  Icon(
                    req.isPeerWhitelisted
                        ? Icons.file_download_outlined
                        : Icons.shield_outlined,
                    color: req.isPeerWhitelisted
                        ? theme.colorScheme.primary
                        : colors.crossSubnetFg,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(title)),
                ],
              ),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: colors.mutedSurface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.surfaceBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            req.peerAlias,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (req.peerModel.isNotEmpty) req.peerModel,
                              '${req.peerIp}:${req.peerPort}',
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.mutedText,
                            ),
                          ),
                          if (req.certFingerprint.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              'TLS · ${formatShortFingerprint(req.certFingerprint)}',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.mutedText,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (req.message.hasGroup) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary
                              .withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          l10n.incomingGroupLabel(
                            widget.controller.groupDisplayNameFor(
                                  req.peerId,
                                  req.message.groupId,
                                  fallbackName: req.message.groupName,
                                ) ??
                                req.message.groupName ??
                                '',
                          ),
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    Text(
                      isFile ? l10n.incomingFileInfo : l10n.incomingMsgContent,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: colors.mutedText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      preview,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 14, height: 1.4),
                    ),
                    if (remaining > 0) ...[
                      const SizedBox(height: 10),
                      Text(
                        l10n.incomingRemaining(remaining),
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.mutedText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () =>
                      widget.controller.rejectIncomingRequest(req),
                  child: Text(l10n.reject),
                ),
                OutlinedButton(
                  onPressed: () => unawaited(
                    widget.controller.approveIncomingRequest(
                      req,
                      addToWhitelist: false,
                    ),
                  ),
                  child: Text(isFile ? l10n.acceptOnce : l10n.allowOnce),
                ),
                if (!req.isPeerWhitelisted)
                  FilledButton(
                    onPressed: () => unawaited(
                      widget.controller.approveIncomingRequest(
                        req,
                        addToWhitelist: true,
                      ),
                    ),
                    child: Text(
                      isFile
                          ? l10n.whitelistAndAccept
                          : l10n.whitelistAndAllow,
                    ),
                  ),
              ],
            );
          },
        ),
      );
    } finally {
      _incomingDialogOpen = false;
      if (mounted && widget.controller.pendingIncomingRequest != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.controller.pendingIncomingRequest != null &&
              !_incomingDialogOpen) {
            unawaited(_showIncomingRequestDialog());
          }
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isResumed = state == AppLifecycleState.resumed;
    widget.controller.setAppForeground(isResumed);
    if (isResumed) {
      widget.controller.onAppResumed();
    }
  }

  void _handleControllerUpdate() {
    final openPeerId = widget.controller.consumePendingOpenPeerId();
    if (openPeerId != null && mounted) {
      final peer = widget.controller.peerById(openPeerId);
      if (peer != null) {
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) {
          Navigator.of(context).popUntil((r) => r.isFirst);
        }
        final isDesktop =
            MediaQuery.sizeOf(context).width >= _desktopBreakpoint;
        unawaited(_openPeerChat(peer, isDesktop: isDesktop));
      }
    }
    if (widget.controller.pendingShare != null && mounted) {
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) {
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    }
    if (widget.controller.pendingIncomingRequest != null &&
        !_incomingDialogOpen &&
        mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.controller.pendingIncomingRequest != null &&
            !_incomingDialogOpen) {
          unawaited(_showIncomingRequestDialog());
        }
      });
    }
    final msg = widget.controller.toastMessage;
    if (msg == null || msg.isEmpty || !mounted) return;
    widget.controller.clearToast();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(msg),
            duration: const Duration(seconds: 3),
          ),
        );
    });
  }

  void _openSettings({required bool isDesktop}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsPage(
          controller: widget.controller,
          onOpenRadar: () => _openSubnetRadar(isDesktop: isDesktop),
        ),
      ),
    );
  }

  void _openSubnetRadar({required bool isDesktop}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SubnetRadarPage(
          controller: widget.controller,
          onJumpToChat: (peer) {
            Navigator.of(context).popUntil((r) => r.isFirst);
            unawaited(_openPeerChat(peer, isDesktop: isDesktop));
          },
        ),
      ),
    );
  }

  Future<void> _openPeerChat(PeerDevice peer, {required bool isDesktop}) async {
    final hasPendingShare = widget.controller.pendingShare != null;
    await widget.controller.selectPeer(peer.id);
    if (!mounted) return;
    if (isDesktop) {
      if (hasPendingShare) {
        widget.controller.stagePendingShareToPeer(peer);
      }
    } else {
      _activeMobileChatPeerId = peer.id;
      try {
        final route = Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ChatPage(
              controller: widget.controller,
              peerId: peer.id,
            ),
          ),
        );
        if (hasPendingShare) {
          widget.controller.stagePendingShareToPeer(peer);
        }
        await route;
      } finally {
        if (_activeMobileChatPeerId == peer.id) {
          _activeMobileChatPeerId = null;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final overlay = systemOverlayStyleFor(context);
        if (!widget.controller.initialized) {
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlay,
            child: const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            ),
          );
        }

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isDesktop = constraints.maxWidth >= _desktopBreakpoint;
              if (isDesktop) {
                return _buildDesktopLayout(context);
              }
              return _buildMobileLayout(context);
            },
          ),
        );
      },
    );
  }

  Widget _buildDesktopLayout(BuildContext context) {
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final selectedPeer = widget.controller.selectedPeer;

    return Scaffold(
      body: Row(
        children: [
          SizedBox(
            width: 280,
            child: Material(
              color: theme.colorScheme.surface,
              child: DeviceListPanel(
                controller: widget.controller,
                onSelectPeer: (peer) => _openPeerChat(peer, isDesktop: true),
                onOpenRadar: () => _openSubnetRadar(isDesktop: true),
                onOpenSettings: () => _openSettings(isDesktop: true),
              ),
            ),
          ),
          VerticalDivider(color: colors.surfaceBorder),
          Expanded(
            child: selectedPeer != null
                ? ChatPane(
                    key: ValueKey(selectedPeer.id),
                    controller: widget.controller,
                    peer: selectedPeer,
                  )
                : const _EmptyChatPlaceholder(),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: Material(
        color: theme.colorScheme.surface,
        child: SafeArea(
          child: DeviceListPanel(
            controller: widget.controller,
            onSelectPeer: (peer) => _openPeerChat(peer, isDesktop: false),
            onOpenRadar: () => _openSubnetRadar(isDesktop: false),
            onOpenSettings: () => _openSettings(isDesktop: false),
          ),
        ),
      ),
    );
  }
}

class _EmptyChatPlaceholder extends StatelessWidget {
  const _EmptyChatPlaceholder();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.forum_outlined,
              size: 48,
              color: colors.mutedText.withValues(alpha: 0.55),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.selectDeviceTitle,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.selectDeviceSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.mutedText),
            ),
          ],
        ),
      ),
    );
  }
}

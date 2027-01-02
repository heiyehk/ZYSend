import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../core/platform_bridge.dart';
import '../../core/tls_certificate.dart';
import '../../l10n/app_localizations.dart';
import '../../models/chat_message.dart';
import '../../models/device.dart';
import '../../models/message_group.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import 'peer_context_menu.dart';
import 'ui_helpers.dart';

class ChatPane extends StatefulWidget {
  const ChatPane({
    super.key,
    required this.controller,
    required this.peer,
    this.showBackButton = false,
  });

  final AppController controller;
  final PeerDevice peer;
  final bool showBackButton;

  @override
  State<ChatPane> createState() => _ChatPaneState();
}

class _ChatPaneState extends State<ChatPane> {
  static const int _pageSize = AppController.defaultMessagePageSize;

  final _inputController = TextEditingController();
  final _scrollController = ScrollController();
  late final FocusNode _inputFocusNode;
  int _lastCount = 0;
  int _lastStagedCount = 0;
  int _syncedDraftRevision = 0;
  bool _globalEnterRegistered = false;
  int _visibleLimit = _pageSize;
  String _scopeKey = '';
  bool _currentHasMore = false;
  bool _loadingMoreScheduled = false;

  void _syncDraftToController() {
    widget.controller.setDraftText(widget.peer.id, _inputController.text);
  }

  void _handleScrollForPagination() {
    if (!_scrollController.hasClients ||
        !_currentHasMore ||
        _loadingMoreScheduled) {
      return;
    }
    final pos = _scrollController.position;
    if (pos.pixels >= pos.maxScrollExtent - 160) {
      _loadingMoreScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadingMoreScheduled = false;
        if (!mounted || !_currentHasMore) return;
        setState(() => _visibleLimit += _pageSize);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _inputController.text = widget.controller.draftTextFor(widget.peer.id);
    _syncedDraftRevision = widget.controller.draftRevisionFor(widget.peer.id);
    _lastStagedCount = widget.controller.stagedFilesFor(widget.peer.id).length;
    _inputController.addListener(_syncDraftToController);
    _scrollController.addListener(_handleScrollForPagination);
    if (widget.controller.platformBridge.isDesktop) {
      HardwareKeyboard.instance.addHandler(_handleGlobalEnterKey);
      _globalEnterRegistered = true;
    }
    _inputFocusNode = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.keyV &&
            (Platform.isMacOS
                ? HardwareKeyboard.instance.isMetaPressed
                : HardwareKeyboard.instance.isControlPressed) &&
            !HardwareKeyboard.instance.isAltPressed &&
            !HardwareKeyboard.instance.isShiftPressed) {
          if (!widget.peer.certificateMismatch) {
            unawaited(_handleComposerPaste());
          }
          return KeyEventResult.handled;
        }
        if (!widget.controller.platformBridge.isDesktop) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
            !HardwareKeyboard.instance.isShiftPressed &&
            !HardwareKeyboard.instance.isControlPressed) {
          final composing = _inputController.value.composing;
          if (composing.isValid && !composing.isCollapsed) {
            return KeyEventResult.ignored;
          }
          _sendComposed();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
  }

  bool _handleGlobalEnterKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return false;
    }
    if (HardwareKeyboard.instance.isShiftPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isMetaPressed) {
      return false;
    }
    if (!_mountedForSend()) {
      return false;
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext != null &&
        (focusContext.widget is EditableText ||
            focusContext.findAncestorWidgetOfExactType<EditableText>() !=
                null)) {
      return false;
    }
    final hasStaged = widget.controller.stagedFilesFor(widget.peer.id).isNotEmpty;
    final hasText = _inputController.text.trim().isNotEmpty;
    if (!hasStaged && !hasText) return false;
    _sendComposed();
    return true;
  }

  bool _mountedForSend() {
    if (!mounted ||
        widget.peer.certificateMismatch ||
        _inputFocusNode.hasFocus) {
      return false;
    }
    final viewMode = widget.controller.chatViewModeFor(widget.peer.id);
    final activeGroup = widget.controller.activeGroupFor(widget.peer.id);
    if (viewMode == ChatViewMode.groups && activeGroup == null) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return false;
    }
    return true;
  }

  @override
  void dispose() {
    if (_globalEnterRegistered) {
      HardwareKeyboard.instance.removeHandler(_handleGlobalEnterKey);
      _globalEnterRegistered = false;
    }
    _scrollController.removeListener(_handleScrollForPagination);
    _inputController.removeListener(_syncDraftToController);
    _inputFocusNode.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      if (_scrollController.offset <= 0) return;
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  void _sendComposed() {
    final text = _inputController.text.trim();
    final staged = widget.controller.stagedFilesFor(widget.peer.id);
    if (text.isEmpty && staged.isEmpty) return;
    _inputController.clear();
    unawaited(
      widget.controller.sendComposedMessage(widget.peer, text: text),
    );
    _scrollToBottom();
  }

  Future<void> _handleComposerPaste() async {
    final payload = await widget.controller.platformBridge.readRichClipboard();
    if (!mounted || payload == null || payload.isEmpty) return;
    if (payload.files.isNotEmpty) {
      widget.controller.stageFiles(widget.peer.id, payload.files);
      if (widget.controller.platformBridge.isDesktop &&
          !_inputFocusNode.hasFocus) {
        _inputFocusNode.requestFocus();
      }
    }
    final text = payload.text;
    if (text == null || text.isEmpty) return;
    final value = _inputController.value;
    final len = value.text.length;
    final sel = value.selection;
    final start =
        sel.isValid ? math.min(sel.start, sel.end).clamp(0, len) : len;
    final end = sel.isValid ? math.max(sel.start, sel.end).clamp(0, len) : len;
    final nextText = value.text.replaceRange(start, end, text);
    _inputController.value = value.copyWith(
      text: nextText,
      selection: TextSelection.collapsed(offset: start + text.length),
      composing: TextRange.empty,
    );
  }

  Future<void> _showSecurityDialog() async {
    final l10n = context.l10n;
    final peer = widget.peer;
    final fp = peer.certFingerprint;
    final displayFp =
        fp.isNotEmpty ? formatFullFingerprint(fp) : l10n.tlsWaitingHandshake;
    final colors = context.zyColors;

    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(
          children: [
            Icon(
              peer.certificateMismatch
                  ? Icons.gpp_maybe_rounded
                  : Icons.verified_user_rounded,
              color: peer.certificateMismatch
                  ? Theme.of(context).colorScheme.error
                  : colors.onlineDot,
            ),
            const SizedBox(width: 8),
            Text(l10n.tlsSecurityTitle),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.tlsDevicePrefix(peer.displayName, peer.ip, peer.port),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                peer.certificateMismatch
                    ? l10n.tlsMismatchWarning
                    : l10n.tlsProtocolInfo,
                style: TextStyle(
                  fontSize: 13,
                  color: peer.certificateMismatch
                      ? Theme.of(context).colorScheme.error
                      : colors.mutedText,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                l10n.tlsPeerFingerprintLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: colors.mutedText,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.mutedSurface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colors.surfaceBorder),
                ),
                child: SelectableText(
                  displayFp,
                  style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                l10n.tlsCheckHint,
                style: TextStyle(fontSize: 12, color: colors.mutedText),
              ),
            ],
          ),
        ),
        actions: [
          if (fp.isNotEmpty)
            TextButton.icon(
              onPressed: () =>
                  copyWithFeedback(context, displayFp, l10n.fingerprintCopied),
              icon: const Icon(Icons.copy_rounded, size: 16),
              label: Text(l10n.copyFingerprint),
            ),
          if (peer.certificateMismatch)
            FilledButton(
              onPressed: () {
                Navigator.of(context).pop();
                widget.controller.trustChangedCertificate(peer.id);
              },
              child: Text(l10n.trustNewCertificate),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }

  Future<void> _showCreateGroupDialog() async {
    final l10n = context.l10n;
    final createdName = await showDialog<String>(
      context: context,
      builder: (_) => _MessageGroupNameDialog(
        title: l10n.createMessageGroupTitle,
        hintText: l10n.messageGroupNameHint,
        emptyErrorText: l10n.messageGroupNameEmptyError,
        confirmLabel: l10n.create,
      ),
    );
    if (createdName == null || !mounted) return;
    widget.controller.createMessageGroup(widget.peer.id, createdName);
  }

  Future<void> _showRenameGroupDialog(MessageGroup group) async {
    final l10n = context.l10n;
    final newName = await showDialog<String>(
      context: context,
      builder: (_) => _MessageGroupNameDialog(
        title: l10n.renameMessageGroupLocal,
        initialText: group.displayName,
        hintText: l10n.messageGroupNameHint,
        helperText: l10n.messageGroupLocalRenameHint,
        emptyErrorText: l10n.messageGroupNameEmptyError,
        confirmLabel: l10n.save,
      ),
    );
    if (newName == null || !mounted) return;
    await widget.controller.renameMessageGroupLocally(
      widget.peer.id,
      group.id,
      newName,
    );
  }

  Future<void> _showDeleteGroupDialog(
    MessageGroup group,
    int messageCount,
  ) async {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text(l10n.deleteMessageGroupConfirmTitle(group.displayName)),
        content: Text(l10n.deleteMessageGroupConfirmBody(messageCount)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: theme.colorScheme.error,
              foregroundColor: theme.colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: Text(l10n.deleteMessageGroup),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await widget.controller.deleteMessageGroup(widget.peer.id, group.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final viewMode = widget.controller.chatViewModeFor(widget.peer.id);
    final activeGroup = widget.controller.activeGroupFor(widget.peer.id);
    final activeGroupId = activeGroup?.id;
    final isShowingGroupList =
        viewMode == ChatViewMode.groups && activeGroup == null;
    final groupSummaries =
        widget.controller.messageGroupSummariesFor(widget.peer.id);
    final nextScopeKey = '${widget.peer.id}|${activeGroupId ?? '__all__'}';
    if (nextScopeKey != _scopeKey) {
      _scopeKey = nextScopeKey;
      _visibleLimit = _pageSize;
      _lastCount = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        _scrollController.jumpTo(0);
      });
    }
    final paged = widget.controller.pagedMessagesFor(
      widget.peer.id,
      groupId: activeGroupId,
      limit: _visibleLimit,
    );
    final messages = paged.items;
    _currentHasMore = paged.hasMore;
    final stagedFiles = widget.controller.stagedFilesFor(widget.peer.id);
    final draftRev = widget.controller.draftRevisionFor(widget.peer.id);
    if (draftRev != _syncedDraftRevision) {
      _syncedDraftRevision = draftRev;
      final injected = widget.controller.draftTextFor(widget.peer.id);
      _inputController.value = TextEditingValue(
        text: injected,
        selection: TextSelection.collapsed(offset: injected.length),
      );
    }

    if (paged.totalCount > _lastCount) {
      final nearBottom =
          !_scrollController.hasClients || _scrollController.offset < 120;
      _lastCount = paged.totalCount;
      if (nearBottom) {
        _scrollToBottom();
      }
    } else if (paged.totalCount != _lastCount) {
      _lastCount = paged.totalCount;
    }
    if (stagedFiles.length > _lastStagedCount &&
        widget.controller.platformBridge.isDesktop &&
        !widget.peer.certificateMismatch) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) return;
        if (!_inputFocusNode.hasFocus) {
          _inputFocusNode.requestFocus();
        }
      });
    }
    _lastStagedCount = stagedFiles.length;
    final waitingCount = widget.controller.waitingOnlineCountFor(widget.peer.id);

    final statusLabel = widget.peer.isConnected
        ? (widget.peer.discoverySource == DiscoverySource.crossSubnet
            ? l10n.statusCrossSubnetConnected
            : (widget.peer.discoverySource == DiscoverySource.inbound
                ? l10n.statusInboundConnected
                : l10n.statusOnlineDirect))
        : (widget.peer.isOnline
            ? l10n.statusDiscoveredPending
            : l10n.statusOffline);
    final statusDotColor = widget.peer.isConnected
        ? colors.onlineDot
        : (widget.peer.isOnline ? Colors.amber.shade700 : colors.offlineDot);

    return Column(
      children: [
        // Header
        Material(
          color: theme.colorScheme.surface,
          child: Container(
            padding: EdgeInsets.fromLTRB(
              widget.showBackButton ? 4 : 16,
              10,
              8,
              10,
            ),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: colors.surfaceBorder),
              ),
            ),
            child: Row(
              children: [
                if (widget.showBackButton)
                  IconButton(
                    tooltip: l10n.backToDevices,
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back_rounded),
                  ),
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: colors.mutedSurface,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    widget.peer.platform == DevicePlatform.android ||
                            widget.peer.platform == DevicePlatform.ios
                        ? Icons.smartphone_rounded
                        : Icons.desktop_windows_rounded,
                    color: widget.peer.isOnline
                        ? theme.colorScheme.primary
                        : colors.mutedText,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.peer.displayName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      Row(
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: statusDotColor,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              [
                                statusLabel,
                                if (widget.peer.deviceModel.isNotEmpty)
                                  widget.peer.deviceModel,
                                '${widget.peer.ip}:${widget.peer.port}',
                              ].join(' · '),
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.mutedText,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (!widget.peer.isConnected)
                  IconButton(
                    tooltip: l10n.reconnectDevice,
                    onPressed: () =>
                        widget.controller.reconnectPeer(widget.peer.id),
                    icon: Icon(
                      Icons.refresh_rounded,
                      color: theme.colorScheme.primary,
                      size: 20,
                    ),
                  ),
                IconButton(
                  tooltip: widget.peer.certificateMismatch
                      ? l10n.tlsWarningTooltip
                      : l10n.tlsInfoTooltip,
                  onPressed: _showSecurityDialog,
                  icon: Icon(
                    widget.peer.certificateMismatch
                        ? Icons.gpp_maybe_rounded
                        : Icons.lock_rounded,
                    color: widget.peer.certificateMismatch
                        ? theme.colorScheme.error
                        : colors.onlineDot,
                    size: 19,
                  ),
                ),
                IconButton(
                  tooltip:
                      widget.peer.isPinned ? l10n.unpinDevice : l10n.pinDevice,
                  onPressed: () =>
                      widget.controller.togglePinPeer(widget.peer.id),
                  icon: Icon(
                    widget.peer.isPinned
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    color: widget.peer.isPinned
                        ? theme.colorScheme.secondary
                        : colors.mutedText,
                    size: 20,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: l10n.moreActions,
                  icon: Icon(Icons.more_vert_rounded, color: colors.mutedText),
                  onSelected: (value) => handlePeerMenuAction(
                    context,
                    widget.controller,
                    widget.peer,
                    value,
                    onRemoved: () {
                      if (widget.showBackButton && context.mounted) {
                        Navigator.of(context).maybePop();
                      }
                    },
                  ),
                  itemBuilder: (context) => buildPeerMenuItems(
                    context,
                    widget.controller,
                    widget.peer,
                    includePin: false,
                  ),
                ),
              ],
            ),
          ),
        ),
        // View mode switcher & historical message groups strip
        _ChatGroupHeaderBar(
          viewMode: viewMode,
          activeGroup: activeGroup,
          groupSummaries: groupSummaries,
          activeGroupMessageCount: paged.totalCount,
          onSelectAllMessages: () => widget.controller.setChatViewMode(
            widget.peer.id,
            ChatViewMode.allMessages,
          ),
          onSelectGroupsView: () => widget.controller.setChatViewMode(
            widget.peer.id,
            ChatViewMode.groups,
          ),
          onEnterGroup: (groupId) =>
              widget.controller.enterMessageGroup(widget.peer.id, groupId),
          onExitGroup: () => widget.controller.exitMessageGroup(widget.peer.id),
          onCreateGroup: _showCreateGroupDialog,
          onRenameActiveGroup: () {
            if (activeGroup != null) {
              unawaited(_showRenameGroupDialog(activeGroup));
            }
          },
          onDeleteActiveGroup: () {
            if (activeGroup != null) {
              unawaited(
                _showDeleteGroupDialog(activeGroup, paged.totalCount),
              );
            }
          },
        ),
        // Certificate mismatch warning banner
        if (widget.peer.certificateMismatch)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            color: colors.crossSubnetBg,
            child: Row(
              children: [
                Icon(
                  Icons.gpp_maybe_rounded,
                  color: theme.colorScheme.error,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.tlsMismatchWarning,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.crossSubnetFg,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => widget.controller
                      .trustChangedCertificate(widget.peer.id),
                  child: Text(l10n.trustNewCertificate),
                ),
              ],
            ),
          ),
        // Group list or paginated messages
        if (isShowingGroupList)
          Expanded(
            child: _MessageGroupListView(
              summaries: groupSummaries,
              onCreateGroup: _showCreateGroupDialog,
              onOpenGroup: (groupId) =>
                  widget.controller.enterMessageGroup(widget.peer.id, groupId),
              onRenameGroup: (group) => unawaited(_showRenameGroupDialog(group)),
              onDeleteGroup: (summary) => unawaited(
                _showDeleteGroupDialog(summary.group, summary.messageCount),
              ),
            ),
          )
        else ...[
        Expanded(
          child: messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          activeGroup != null
                              ? Icons.folder_open_rounded
                              : Icons.chat_bubble_outline_rounded,
                          size: 40,
                          color: colors.mutedText.withValues(alpha: 0.6),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          activeGroup != null
                              ? l10n.emptyGroupChatTitle
                              : l10n.emptyChatTitle,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          activeGroup != null
                              ? l10n.emptyGroupChatSubtitle
                              : l10n.emptyChatSubtitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: colors.mutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final listInnerWidth =
                        math.max(0.0, constraints.maxWidth - 32.0);
                    final isDesktopWidth =
                        MediaQuery.sizeOf(context).width >= 720;
                    final rawDesktopMax =
                        math.min(listInnerWidth * 0.80, 1040.0);
                    final textBubbleMaxWidth = isDesktopWidth
                        ? (listInnerWidth >= 260.0
                            ? math.max(260.0, rawDesktopMax)
                            : listInnerWidth)
                        : 300.0;
                    return ListView.builder(
                      controller: _scrollController,
                      reverse: true,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      itemCount: messages.length + (paged.hasMore ? 1 : 0),
                      itemBuilder: (context, index) {
                        if (index == messages.length) {
                          final remaining = paged.totalCount - messages.length;
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Center(
                              child: TextButton.icon(
                                onPressed: () {
                                  setState(() => _visibleLimit += _pageSize);
                                },
                                icon:
                                    const Icon(Icons.history_rounded, size: 16),
                                label: Text(l10n.loadOlderMessages(remaining)),
                              ),
                            ),
                          );
                        }
                        final msg = messages[messages.length - 1 - index];
                        final showGroupBadge =
                            activeGroupId == null && msg.hasGroup;
                        final badgeLabel = showGroupBadge
                            ? widget.controller.groupDisplayNameFor(
                                msg.peerId,
                                msg.groupId,
                                fallbackName: msg.groupName,
                              )
                            : null;
                        final onTapGroup = showGroupBadge
                            ? () => widget.controller
                                .enterMessageGroup(msg.peerId, msg.groupId!)
                            : null;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: msg.isRecalled
                              ? _RecalledNotice(
                                  text: msg.isOutgoing
                                      ? l10n.recalledBySelf
                                      : l10n.recalledByPeer,
                                )
                              : (msg.type == MessageType.text
                                  ? _TextBubble(
                                      message: msg,
                                      controller: widget.controller,
                                      groupBadgeLabel: badgeLabel,
                                      onTapGroup: onTapGroup,
                                      maxWidth: textBubbleMaxWidth,
                                    )
                                  : _FileTransferCard(
                                      message: msg,
                                      controller: widget.controller,
                                      groupBadgeLabel: badgeLabel,
                                      onTapGroup: onTapGroup,
                                    )),
                        );
                      },
                    );
                  },
                ),
        ),
        // Preparing files banner
        if (widget.controller.isPreparingFiles)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: colors.sameSubnetBg,
            child: Row(
              children: [
                const RepaintBoundary(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  l10n.preparingFiles,
                  style: TextStyle(fontSize: 12, color: colors.sameSubnetFg),
                ),
              ],
            ),
          ),
        // Offline waiting notice banner
        if (!widget.peer.isOnline && !widget.peer.certificateMismatch)
          Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(
              14,
              waitingCount > 0 ? 4 : 7,
              waitingCount > 0 ? 8 : 14,
              waitingCount > 0 ? 4 : 7,
            ),
            decoration: BoxDecoration(
              color: waitingCount > 0
                  ? colors.crossSubnetBg
                  : colors.mutedSurface,
              border: Border(
                top: BorderSide(color: colors.surfaceBorder),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.schedule_rounded,
                  size: 15,
                  color: waitingCount > 0
                      ? colors.crossSubnetFg
                      : colors.mutedText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    waitingCount > 0
                        ? l10n.waitingOnlineBanner(waitingCount)
                        : l10n.offlineComposeHint,
                    style: TextStyle(
                      fontSize: 12,
                      color: waitingCount > 0
                          ? colors.crossSubnetFg
                          : colors.mutedText,
                      fontWeight: waitingCount > 0
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ),
                if (waitingCount > 0)
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 28),
                      foregroundColor: colors.crossSubnetFg,
                    ),
                    onPressed: () => widget.controller
                        .cancelAllWaitingForPeer(widget.peer.id),
                    child: Text(l10n.cancelAllWaiting),
                  ),
              ],
            ),
          ),
        // Composer
        Material(
          color: theme.colorScheme.surface,
          child: SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 12, 8),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colors.surfaceBorder),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stagedFiles.isNotEmpty) ...[
                    _StagedAttachmentsTray(
                      files: stagedFiles,
                      fileExists: widget.controller.cachedFileExists,
                      onRemove: (idx) => widget.controller
                          .removeStagedFile(widget.peer.id, idx),
                      onClearAll: () =>
                          widget.controller.clearStagedFiles(widget.peer.id),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      SizedBox(
                        width: 44,
                        height: 44,
                        child: IconButton(
                          tooltip: l10n.attachFiles,
                          style: IconButton.styleFrom(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size(44, 44),
                            fixedSize: const Size(44, 44),
                            visualDensity: VisualDensity.standard,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: widget.peer.certificateMismatch
                              ? null
                              : () => widget.controller
                                  .pickAndStageFiles(widget.peer),
                          icon: const Icon(Icons.attach_file_rounded),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: ListenableBuilder(
                          listenable: _inputFocusNode,
                          builder: (context, _) {
                            final hasFocus = _inputFocusNode.hasFocus;
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: widget.peer.certificateMismatch
                                  ? null
                                  : () => _inputFocusNode.requestFocus(),
                              child: Container(
                                key: const ValueKey('composer_input_box'),
                                constraints:
                                    const BoxConstraints(minHeight: 44),
                                alignment: AlignmentDirectional.centerStart,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: colors.mutedSurface,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: hasFocus
                                        ? theme.colorScheme.primary
                                        : colors.surfaceBorder,
                                    width: hasFocus ? 1.5 : 1.0,
                                  ),
                                ),
                                child: TextField(
                                  controller: _inputController,
                                  focusNode: _inputFocusNode,
                                  enabled: !widget.peer.certificateMismatch,
                                  minLines: 1,
                                  maxLines: 5,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    height: 1.38,
                                  ),
                                  strutStyle: const StrutStyle(
                                    fontSize: 14.5,
                                    height: 1.38,
                                    forceStrutHeight: true,
                                  ),
                                  textInputAction: TextInputAction.newline,
                                  contextMenuBuilder:
                                      (context, editableTextState) {
                                    final items =
                                        List<ContextMenuButtonItem>.from(
                                      editableTextState.contextMenuButtonItems,
                                    );
                                    final pasteIndex = items.indexWhere(
                                      (item) =>
                                          item.type ==
                                          ContextMenuButtonType.paste,
                                    );
                                    final customPaste = ContextMenuButtonItem(
                                      type: ContextMenuButtonType.paste,
                                      label: l10n.paste,
                                      onPressed: () {
                                        ContextMenuController.removeAny();
                                        unawaited(_handleComposerPaste());
                                      },
                                    );
                                    if (pasteIndex >= 0) {
                                      items[pasteIndex] = customPaste;
                                    } else {
                                      items.add(customPaste);
                                    }
                                    return AdaptiveTextSelectionToolbar
                                        .buttonItems(
                                      anchors:
                                          editableTextState.contextMenuAnchors,
                                      buttonItems: items,
                                    );
                                  },
                                  decoration: InputDecoration(
                                    isCollapsed: true,
                                    filled: false,
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    disabledBorder: InputBorder.none,
                                    contentPadding: EdgeInsets.zero,
                                    hintText: widget.peer.certificateMismatch
                                        ? l10n.composerPlaceholderMismatch
                                        : (stagedFiles.isNotEmpty
                                            ? (widget.controller.platformBridge
                                                    .isDesktop
                                                ? l10n
                                                    .composerPlaceholderWithFiles
                                                : l10n
                                                    .composerPlaceholderWithFilesMobile)
                                            : (activeGroup != null
                                                ? l10n
                                                    .composerPlaceholderInGroup(
                                                    activeGroup.displayName,
                                                  )
                                                : (widget.controller
                                                        .platformBridge
                                                        .isDesktop
                                                    ? l10n.composerPlaceholder
                                                    : l10n
                                                        .composerPlaceholderMobile))),
                                    hintStyle:
                                        TextStyle(color: colors.mutedText),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _inputController,
                        builder: (context, value, _) {
                          final canSend = !widget.peer.certificateMismatch &&
                              (value.text.trim().isNotEmpty ||
                                  stagedFiles.isNotEmpty);
                          return SizedBox(
                            width: 44,
                            height: 44,
                            child: Tooltip(
                              message: l10n.send,
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(44, 44),
                                  fixedSize: const Size(44, 44),
                                  visualDensity: VisualDensity.standard,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  disabledBackgroundColor: colors.mutedSurface,
                                  disabledForegroundColor: colors.mutedText
                                      .withValues(alpha: 0.45),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: canSend ? _sendComposed : null,
                                child:
                                    const Icon(Icons.send_rounded, size: 20),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        ],
      ],
    );
  }
}

class _ChatGroupHeaderBar extends StatelessWidget {
  const _ChatGroupHeaderBar({
    required this.viewMode,
    required this.activeGroup,
    required this.groupSummaries,
    required this.activeGroupMessageCount,
    required this.onSelectAllMessages,
    required this.onSelectGroupsView,
    required this.onEnterGroup,
    required this.onExitGroup,
    required this.onCreateGroup,
    required this.onRenameActiveGroup,
    required this.onDeleteActiveGroup,
  });

  final ChatViewMode viewMode;
  final MessageGroup? activeGroup;
  final List<MessageGroupSummary> groupSummaries;
  final int activeGroupMessageCount;
  final VoidCallback onSelectAllMessages;
  final VoidCallback onSelectGroupsView;
  final ValueChanged<String> onEnterGroup;
  final VoidCallback onExitGroup;
  final VoidCallback onCreateGroup;
  final VoidCallback onRenameActiveGroup;
  final VoidCallback onDeleteActiveGroup;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final isAllSelected =
        viewMode == ChatViewMode.allMessages && activeGroup == null;
    final isGroupsSelected = viewMode == ChatViewMode.groups;
    final groupTabLabel = groupSummaries.isEmpty
        ? l10n.chatViewMessageGroups
        : '${l10n.chatViewMessageGroups} (${groupSummaries.length})';

    return Material(
      color: theme.colorScheme.surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: colors.surfaceBorder)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 360;
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 36,
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: colors.mutedSurface,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: colors.surfaceBorder),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: _ChatViewModePill(
                                  label: l10n.chatViewAllMessages,
                                  selected: isAllSelected,
                                  onTap: onSelectAllMessages,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: _ChatViewModePill(
                                  label: groupTabLabel,
                                  selected: isGroupsSelected,
                                  onTap: onSelectGroupsView,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (compact)
                        SizedBox(
                          width: 36,
                          height: 36,
                          child: IconButton.outlined(
                            tooltip: l10n.newMessageGroup,
                            style: IconButton.styleFrom(
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(36, 36),
                              fixedSize: const Size(36, 36),
                              visualDensity: VisualDensity.standard,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              side: BorderSide(color: colors.surfaceBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: onCreateGroup,
                            icon: const Icon(
                              Icons.create_new_folder_outlined,
                              size: 18,
                            ),
                          ),
                        )
                      else
                        SizedBox(
                          height: 36,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              fixedSize: const Size.fromHeight(36),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 11),
                              visualDensity: VisualDensity.standard,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              side: BorderSide(color: colors.surfaceBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            onPressed: onCreateGroup,
                            icon: const Icon(
                              Icons.create_new_folder_outlined,
                              size: 16,
                            ),
                            label: Text(
                              l10n.newMessageGroup,
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
            if (groupSummaries.isNotEmpty)
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  itemCount: groupSummaries.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 6),
                  itemBuilder: (context, index) {
                    final summary = groupSummaries[index];
                    final selected = activeGroup?.id == summary.group.id;
                    return Material(
                      color: selected
                          ? theme.colorScheme.primary.withValues(alpha: 0.14)
                          : colors.mutedSurface,
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => onEnterGroup(summary.group.id),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: selected
                                  ? theme.colorScheme.primary
                                      .withValues(alpha: 0.45)
                                  : colors.surfaceBorder,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                selected
                                    ? Icons.folder_open_rounded
                                    : Icons.folder_outlined,
                                size: 13,
                                color: selected
                                    ? theme.colorScheme.primary
                                    : colors.mutedText,
                              ),
                              const SizedBox(width: 4),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 140),
                                child: Text(
                                  summary.group.displayName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: selected
                                        ? theme.colorScheme.primary
                                        : theme.colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '${summary.messageCount}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: selected
                                      ? theme.colorScheme.primary
                                      : colors.mutedText,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            if (activeGroup != null)
              Container(
                padding: const EdgeInsetsDirectional.fromSTEB(4, 5, 6, 5),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.08),
                  border: Border(top: BorderSide(color: colors.surfaceBorder)),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: l10n.backToMessageGroups,
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 34, minHeight: 34),
                      onPressed: onExitGroup,
                      icon: Icon(
                        Icons.arrow_back_rounded,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    Icon(
                      Icons.folder_open_rounded,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.currentMessageGroupLabel(activeGroup!.displayName),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.surfaceBorder),
                      ),
                      child: Text(
                        l10n.groupMessageCount(activeGroupMessageCount),
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.mutedText,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.renameMessageGroupLocal,
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: onRenameActiveGroup,
                      icon: Icon(
                        Icons.edit_outlined,
                        size: 17,
                        color: colors.mutedText,
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.deleteMessageGroup,
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints(minWidth: 32, minHeight: 32),
                      onPressed: onDeleteActiveGroup,
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 17,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChatViewModePill extends StatelessWidget {
  const _ChatViewModePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.zyColors;
    return Material(
      color: selected ? theme.colorScheme.surface : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          height: double.infinity,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: selected
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.surfaceBorder),
                )
              : null,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? theme.colorScheme.onSurface : colors.mutedText,
            ),
          ),
        ),
      ),
    );
  }
}

class _MessageGroupListView extends StatelessWidget {
  const _MessageGroupListView({
    required this.summaries,
    required this.onCreateGroup,
    required this.onOpenGroup,
    required this.onRenameGroup,
    required this.onDeleteGroup,
  });

  final List<MessageGroupSummary> summaries;
  final VoidCallback onCreateGroup;
  final ValueChanged<String> onOpenGroup;
  final ValueChanged<MessageGroup> onRenameGroup;
  final ValueChanged<MessageGroupSummary> onDeleteGroup;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);

    if (summaries.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.folder_copy_outlined,
                size: 42,
                color: colors.mutedText.withValues(alpha: 0.6),
              ),
              const SizedBox(height: 10),
              Text(
                l10n.noMessageGroupsTitle,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.noMessageGroupsSubtitle,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: colors.mutedText),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: onCreateGroup,
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: Text(l10n.newMessageGroup),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(14),
      itemCount: summaries.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final summary = summaries[index];
        final latest = summary.latestMessage;
        final preview = latest == null
            ? l10n.groupNoMessagesYet
            : (latest.isRecalled
                ? l10n.recalledPreview
                : latest.toPreviewText());
        return Material(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => onOpenGroup(summary.group.id),
            child: Container(
              padding: const EdgeInsetsDirectional.fromSTEB(12, 11, 6, 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: colors.surfaceBorder),
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.folder_outlined,
                      color: theme.colorScheme.primary,
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                summary.group.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: colors.mutedSurface,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                l10n.groupMessageCount(summary.messageCount),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.mutedText,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: colors.mutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatMessageTime(summary.lastActivity),
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.mutedText,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: l10n.moreActions,
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 32, minHeight: 28),
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          size: 18,
                          color: colors.mutedText,
                        ),
                        onSelected: (value) {
                          if (value == 'rename') {
                            onRenameGroup(summary.group);
                          } else if (value == 'delete') {
                            onDeleteGroup(summary);
                          }
                        },
                        itemBuilder: (ctx) => [
                          PopupMenuItem<String>(
                            value: 'rename',
                            child: Text(l10n.renameMessageGroupLocal),
                          ),
                          PopupMenuItem<String>(
                            value: 'delete',
                            child: Text(
                              l10n.deleteMessageGroup,
                              style:
                                  TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _MessageGroupNameDialog extends StatefulWidget {
  const _MessageGroupNameDialog({
    required this.title,
    required this.hintText,
    required this.emptyErrorText,
    required this.confirmLabel,
    this.initialText = '',
    this.helperText,
  });

  final String title;
  final String hintText;
  final String emptyErrorText;
  final String confirmLabel;
  final String initialText;
  final String? helperText;

  @override
  State<_MessageGroupNameDialog> createState() =>
      _MessageGroupNameDialogState();
}

class _MessageGroupNameDialogState extends State<_MessageGroupNameDialog> {
  late final TextEditingController _textCtrl;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  void _submit() {
    final clean = sanitizeMessageGroupName(_textCtrl.text);
    if (clean == null) {
      setState(() => _errorText = widget.emptyErrorText);
      return;
    }
    Navigator.of(context).pop(clean);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(widget.title),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _textCtrl,
              autofocus: true,
              maxLength: kMaxMessageGroupNameLength,
              textInputAction: TextInputAction.done,
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                hintText: widget.hintText,
                errorText: _errorText,
              ),
            ),
            if (widget.helperText != null) ...[
              const SizedBox(height: 6),
              Text(
                widget.helperText!,
                style: TextStyle(
                  fontSize: 12,
                  color: context.zyColors.mutedText,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _MessageGroupTag extends StatelessWidget {
  const _MessageGroupTag({
    required this.label,
    required this.onTap,
    this.onDark = false,
  });

  final String label;
  final VoidCallback? onTap;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.18)
        : theme.colorScheme.primary.withValues(alpha: 0.1);
    final fg = onDark ? Colors.white : theme.colorScheme.primary;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.folder_outlined, size: 12, color: fg),
              const SizedBox(width: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              if (onTap != null) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 13,
                  color: onDark ? Colors.white70 : colors.mutedText,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TextBubble extends StatelessWidget {
  const _TextBubble({
    required this.message,
    required this.controller,
    this.groupBadgeLabel,
    this.onTapGroup,
    this.maxWidth,
  });

  final ChatMessage message;
  final AppController controller;
  final String? groupBadgeLabel;
  final VoidCallback? onTapGroup;
  final double? maxWidth;

  Future<void> _showTextContextMenu(
    BuildContext context,
    Offset globalPosition,
  ) async {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final text = message.text ?? '';
    final canCancelWaiting =
        message.isOutgoing && message.status == MessageStatus.waitingOnline;
    final canResend = message.isOutgoing &&
        (message.status == MessageStatus.failed ||
            message.status == MessageStatus.cancelled);
    final canRecall = message.canRecallAt(DateTime.now());

    final action = await showAnchoredMenu<String>(
      context,
      globalPosition,
      [
        PopupMenuItem<String>(
          value: 'copy',
          child: Text(l10n.copy),
        ),
        if (canCancelWaiting)
          PopupMenuItem<String>(
            value: 'cancel_waiting',
            child: Text(l10n.cancelSend),
          ),
        if (canResend)
          PopupMenuItem<String>(
            value: 'resend',
            child: Text(l10n.resend),
          ),
        if (canRecall)
          PopupMenuItem<String>(
            value: 'recall',
            child: Text(
              l10n.recall,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case 'copy':
        copyWithFeedback(context, text, l10n.textCopied);
        break;
      case 'cancel_waiting':
        controller.cancelWaitingMessage(message);
        break;
      case 'resend':
        await controller.retryText(message);
        break;
      case 'recall':
        await controller.recallMessage(message);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final outgoing = message.isOutgoing;
    final text = message.text ?? '';
    final urls = extractUrls(text);

    final bg = outgoing ? colors.outgoingBubble : colors.incomingBubble;
    final fg = outgoing ? colors.onOutgoingBubble : colors.onIncomingBubble;
    final subColor = outgoing
        ? colors.onOutgoingBubble.withValues(alpha: 0.8)
        : colors.mutedText;

    return Align(
      alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth:
              maxWidth ?? (MediaQuery.sizeOf(context).width >= 760 ? 520 : 300),
        ),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapDown: (details) =>
              unawaited(_showTextContextMenu(context, details.globalPosition)),
          onLongPressStart: (details) {
            HapticFeedback.mediumImpact();
            unawaited(_showTextContextMenu(context, details.globalPosition));
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(14),
                topRight: const Radius.circular(14),
                bottomLeft: Radius.circular(outgoing ? 14 : 4),
                bottomRight: Radius.circular(outgoing ? 4 : 14),
              ),
              border: outgoing ? null : Border.all(color: colors.surfaceBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (groupBadgeLabel != null && groupBadgeLabel!.isNotEmpty) ...[
                  _MessageGroupTag(
                    label: groupBadgeLabel!,
                    onTap: onTapGroup,
                    onDark: outgoing,
                  ),
                  const SizedBox(height: 6),
                ],
                SelectableText(
                  text,
                  style: TextStyle(fontSize: 15, color: fg, height: 1.42),
                  contextMenuBuilder: (ctx, editableTextState) {
                    final items = List<ContextMenuButtonItem>.from(
                      editableTextState.contextMenuButtonItems,
                    );
                    if (message.isOutgoing &&
                        message.status == MessageStatus.waitingOnline) {
                      items.add(
                        ContextMenuButtonItem(
                          label: l10n.cancelSend,
                          onPressed: () {
                            ContextMenuController.removeAny();
                            controller.cancelWaitingMessage(message);
                          },
                        ),
                      );
                    }
                    if (message.isOutgoing &&
                        (message.status == MessageStatus.failed ||
                            message.status == MessageStatus.cancelled)) {
                      items.add(
                        ContextMenuButtonItem(
                          label: l10n.resend,
                          onPressed: () {
                            ContextMenuController.removeAny();
                            unawaited(controller.retryText(message));
                          },
                        ),
                      );
                    }
                    if (message.canRecallAt(DateTime.now())) {
                      items.add(
                        ContextMenuButtonItem(
                          label: l10n.recall,
                          onPressed: () {
                            ContextMenuController.removeAny();
                            unawaited(controller.recallMessage(message));
                          },
                        ),
                      );
                    }
                    return AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: editableTextState.contextMenuAnchors,
                      buttonItems: items,
                    );
                  },
                ),
                if (urls.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: urls.take(4).map((url) {
                      return ActionChip(
                        visualDensity: VisualDensity.compact,
                        avatar: Icon(
                          Icons.open_in_new_rounded,
                          size: 14,
                          color: outgoing ? Colors.white : colors.sameSubnetFg,
                        ),
                        backgroundColor: outgoing
                            ? Colors.white.withValues(alpha: 0.18)
                            : colors.sameSubnetBg,
                        side: BorderSide.none,
                        label: Text(
                          url.length > 36 ? '${url.substring(0, 36)}...' : url,
                          style: TextStyle(
                            fontSize: 12,
                            color: outgoing ? Colors.white : colors.sameSubnetFg,
                          ),
                        ),
                        onPressed: () async {
                          try {
                            await controller.platformBridge.openUrl(url);
                          } catch (e) {
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(l10n.openLinkFailed('$e')),
                              ),
                            );
                          }
                        },
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 4),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      formatMessageTime(message.timestamp),
                      style: TextStyle(
                        fontSize: 11,
                        color: subColor,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(width: 6),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () =>
                          copyWithFeedback(context, text, l10n.textCopied),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: subColor),
                            const SizedBox(width: 2),
                            Text(
                              l10n.copy,
                              style: TextStyle(fontSize: 11, color: subColor),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (outgoing) ...[
                      const SizedBox(width: 6),
                      if (message.status == MessageStatus.sending)
                        Icon(Icons.schedule_rounded, size: 13, color: subColor)
                      else if (message.status == MessageStatus.waitingOnline)
                        const Icon(
                          Icons.schedule_rounded,
                          size: 13,
                          color: Color(0xFFFDE68A),
                        )
                      else if (message.status == MessageStatus.delivered)
                        Icon(Icons.done_all_rounded, size: 14, color: subColor)
                      else if (message.status == MessageStatus.failed)
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 14,
                          color: Color(0xFFFDE68A),
                        ),
                    ],
                  ],
                ),
                if (outgoing &&
                    message.status == MessageStatus.waitingOnline) ...[
                  const SizedBox(height: 5),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          l10n.statusWaitingOnline,
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFFFDE68A),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => controller.cancelWaitingMessage(message),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            l10n.cancelSend,
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ] else if (outgoing &&
                    (message.status == MessageStatus.failed ||
                        message.status == MessageStatus.cancelled)) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Flexible(
                        child: Text(
                          message.status == MessageStatus.cancelled
                              ? l10n.statusCancelled
                              : ((message.errorMessage != null &&
                                      message.errorMessage!.isNotEmpty)
                                  ? message.errorMessage!
                                  : l10n.statusFailed),
                          style: TextStyle(
                            fontSize: 11,
                            color: message.status == MessageStatus.cancelled
                                ? subColor
                                : const Color(0xFFFDE68A),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: l10n.resend,
                        child: Material(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(8),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => controller.retryText(message),
                            child: const SizedBox(
                              width: 26,
                              height: 26,
                              child: Icon(
                                Icons.refresh_rounded,
                                size: 15,
                                color: Color(0xFFFDE68A),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

(IconData, Color, Color) _fileVisualStyle(
  ZYSendColors colors,
  FileVisualKind kind,
) {
  return switch (kind) {
    FileVisualKind.image => (
        Icons.image_rounded,
        colors.crossSubnetBg,
        colors.crossSubnetFg,
      ),
    FileVisualKind.video => (
        Icons.movie_outlined,
        colors.crossSubnetBg,
        colors.crossSubnetFg,
      ),
    FileVisualKind.audio => (
        Icons.audiotrack_rounded,
        colors.inboundBg,
        colors.inboundFg,
      ),
    FileVisualKind.apk => (
        Icons.android_rounded,
        colors.inboundBg,
        colors.inboundFg,
      ),
    FileVisualKind.pdf => (
        Icons.picture_as_pdf_rounded,
        colors.crossSubnetBg,
        colors.crossSubnetFg,
      ),
    FileVisualKind.archive => (
        Icons.folder_zip_outlined,
        colors.manualBg,
        colors.manualFg,
      ),
    FileVisualKind.code => (
        Icons.code_rounded,
        colors.manualBg,
        colors.manualFg,
      ),
    FileVisualKind.installer => (
        Icons.install_desktop_rounded,
        colors.sameSubnetBg,
        colors.sameSubnetFg,
      ),
    FileVisualKind.document => (
        Icons.description_outlined,
        colors.sameSubnetBg,
        colors.sameSubnetFg,
      ),
    FileVisualKind.generic => (
        Icons.insert_drive_file_rounded,
        colors.sameSubnetBg,
        colors.sameSubnetFg,
      ),
  };
}

class _StagedAttachmentsTray extends StatelessWidget {
  const _StagedAttachmentsTray({
    required this.files,
    required this.fileExists,
    required this.onRemove,
    required this.onClearAll,
  });

  final List<PickedLocalFile> files;
  final bool Function(String? path) fileExists;
  final ValueChanged<int> onRemove;
  final VoidCallback onClearAll;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final totalBytes = files.fold<int>(0, (sum, f) => sum + f.size);

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 8),
      decoration: BoxDecoration(
        color: colors.mutedSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.stagedFilesSummary(files.length, formatBytes(totalBytes)),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.mutedText,
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: onClearAll,
                child: Text(l10n.clear, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 58,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: files.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final file = files[index];
                final kind = classifyFileKind(file.name, file.mimeType);
                final (icon, bg, fg) = _fileVisualStyle(colors, kind);
                final isImg =
                    file.mimeType.startsWith('image/') ||
                        isImageFileName(file.name);
                final showThumb = isImg && fileExists(file.path);

                return Container(
                  width: 196,
                  padding: const EdgeInsetsDirectional.fromSTEB(8, 7, 4, 7),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: colors.surfaceBorder),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: showThumb
                            ? Image.file(
                                File(file.path),
                                fit: BoxFit.cover,
                                cacheWidth: 96,
                                gaplessPlayback: true,
                                errorBuilder: (_, _, _) =>
                                    Icon(icon, color: fg, size: 20),
                              )
                            : Icon(icon, color: fg, size: 20),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              file.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 1),
                            Text(
                              formatBytes(file.size),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.mutedText,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: l10n.removeAttachment,
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints(minWidth: 28, minHeight: 28),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => onRemove(index),
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: colors.mutedText,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _FileTransferCard extends StatelessWidget {
  const _FileTransferCard({
    required this.message,
    required this.controller,
    this.groupBadgeLabel,
    this.onTapGroup,
  });

  final ChatMessage message;
  final AppController controller;
  final String? groupBadgeLabel;
  final VoidCallback? onTapGroup;

  Future<void> _copyImage(BuildContext context) async {
    final l10n = context.l10n;
    final ok = await controller.platformBridge.copyImageToClipboard(
      localPath: message.localPath,
      contentUri: message.contentUri,
      mimeType: message.mimeType,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(ok ? l10n.imageCopied : l10n.imageCopyFailed),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _copyFile(BuildContext context, String path) async {
    final l10n = context.l10n;
    final ok = await controller.platformBridge.copyFileToClipboard(path);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(ok ? l10n.fileCopied : l10n.fileCopyFailed),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  Future<void> _openFile(BuildContext context) async {
    final l10n = context.l10n;
    try {
      final opened = await controller.platformBridge.openFile(
        localPath: message.localPath,
        contentUri: message.contentUri,
        mimeType: message.mimeType,
      );
      if (!opened && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.apkPermissionHint),
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.openFileFailed('$e'))),
      );
    }
  }

  Future<void> _shareFile(BuildContext context) async {
    final l10n = context.l10n;
    try {
      await controller.platformBridge.shareFile(
        localPath: message.localPath,
        contentUri: message.contentUri,
        mimeType: message.mimeType,
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.shareFailedToast('$e'))),
      );
    }
  }

  Future<void> _showFileContextMenu(
    BuildContext context, {
    required Offset globalPosition,
    required bool isImage,
    required bool hasLocalFile,
    required bool hasContentUri,
    required bool canPreviewImage,
    required bool canOpenFile,
    required String openLabel,
  }) async {
    final l10n = context.l10n;
    final localPath = message.localPath;
    final fileName = message.fileName ?? '';
    final isDesktop = controller.platformBridge.isDesktop;
    final isAndroid = controller.platformBridge.isAndroid;
    final theme = Theme.of(context);
    final canCancelWaiting =
        message.isOutgoing && message.status == MessageStatus.waitingOnline;
    final canResend = message.isOutgoing &&
        (message.status == MessageStatus.failed ||
            message.status == MessageStatus.cancelled);
    final canRecall = message.canRecallAt(DateTime.now());

    final items = <PopupMenuEntry<String>>[
      if (canCancelWaiting)
        PopupMenuItem<String>(
          value: 'cancel_waiting',
          child: Text(l10n.cancelSend),
        ),
      if (canResend)
        PopupMenuItem<String>(
          value: 'resend',
          child: Text(l10n.resend),
        ),
      if (isImage && (hasLocalFile || hasContentUri))
        PopupMenuItem<String>(
          value: 'copy_image',
          child: Text(l10n.copyImage),
        ),
      if (canPreviewImage)
        PopupMenuItem<String>(
          value: 'preview',
          child: Text(l10n.preview),
        ),
      if (canOpenFile)
        PopupMenuItem<String>(
          value: 'open',
          child: Text(openLabel),
        ),
      if (isDesktop && hasLocalFile)
        PopupMenuItem<String>(
          value: 'copy_file',
          child: Text(l10n.copyFile),
        ),
      if (isDesktop && hasLocalFile)
        PopupMenuItem<String>(
          value: 'reveal',
          child: Text(l10n.folder),
        ),
      if (isAndroid && (hasLocalFile || hasContentUri))
        PopupMenuItem<String>(
          value: 'share',
          child: Text(l10n.share),
        ),
      if (fileName.isNotEmpty)
        PopupMenuItem<String>(
          value: 'copy_name',
          child: Text(l10n.copyFileName),
        ),
      if (isDesktop && hasLocalFile)
        PopupMenuItem<String>(
          value: 'copy_path',
          child: Text(l10n.copyFilePath),
        ),
      if (canRecall)
        PopupMenuItem<String>(
          value: 'recall',
          child: Text(
            l10n.recall,
            style: TextStyle(color: theme.colorScheme.error),
          ),
        ),
    ];

    final action = await showAnchoredMenu<String>(
      context,
      globalPosition,
      items,
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case 'cancel_waiting':
        controller.cancelWaitingMessage(message);
        break;
      case 'resend':
        await controller.retryFile(message);
        break;
      case 'recall':
        await controller.recallMessage(message);
        break;
      case 'copy_image':
        await _copyImage(context);
        break;
      case 'preview':
        if (localPath != null && localPath.isNotEmpty) {
          _showImagePreview(
            context,
            localPath,
            canOpenFile: canOpenFile,
            openLabel: openLabel,
          );
        }
        break;
      case 'open':
        await _openFile(context);
        break;
      case 'copy_file':
        if (localPath != null && localPath.isNotEmpty) {
          await _copyFile(context, localPath);
        }
        break;
      case 'reveal':
        if (localPath != null && localPath.isNotEmpty) {
          await controller.platformBridge.revealInFolder(localPath);
        }
        break;
      case 'share':
        await _shareFile(context);
        break;
      case 'copy_name':
        copyWithFeedback(context, fileName, l10n.fileNameCopied);
        break;
      case 'copy_path':
        if (localPath != null && localPath.isNotEmpty) {
          copyWithFeedback(context, localPath, l10n.filePathCopied);
        }
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final outgoing = message.isOutgoing;
    final isImage = message.type == MessageType.image;
    final localPath = message.localPath;
    final hasLocalFile = controller.cachedFileExists(localPath);
    final hasContentUri = message.contentUri?.isNotEmpty ?? false;
    final canPreviewImage = isImage &&
        hasLocalFile &&
        (outgoing || message.status == MessageStatus.completed);
    final maxCardWidth = MediaQuery.sizeOf(context).width >= 760 ? 376.0 : 320.0;
    final decodeWidth = (maxCardWidth * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(320, 960);

    String statusLineFor(ChatMessage msg) {
      final statusText = switch (msg.status) {
        MessageStatus.waitingOnline => l10n.statusWaitingOnlineFile,
        MessageStatus.pendingAccept =>
          outgoing ? l10n.statusPendingAcceptOut : l10n.statusPendingAcceptIn,
        MessageStatus.transferring =>
          l10n.statusTransferring((msg.progress * 100).round()),
        MessageStatus.completed => outgoing ? l10n.statusSent : l10n.statusSaved,
        MessageStatus.rejected => l10n.statusRejected,
        MessageStatus.cancelled => l10n.statusCancelled,
        MessageStatus.failed => msg.errorMessage ?? l10n.statusFailed,
        _ => '',
      };
      final speedText = msg.status == MessageStatus.transferring
          ? formatSpeed(msg.speedBytesPerSec)
          : '';
      return [
        formatBytes(msg.fileSize ?? 0),
        statusText,
        if (speedText.isNotEmpty) speedText,
      ].where((e) => e.isNotEmpty).join(' · ');
    }

    final isTransferring = message.status == MessageStatus.transferring;
    final canOpenFile = message.status == MessageStatus.completed &&
        (hasLocalFile || hasContentUri);
    final canResend = outgoing &&
        (message.status == MessageStatus.failed ||
            message.status == MessageStatus.cancelled);
    final canRevealFolder = controller.platformBridge.isDesktop && hasLocalFile;
    final openLabel = controller.platformBridge.isAndroid &&
            ((message.fileName ?? '').toLowerCase().endsWith('.apk') ||
                message.mimeType == 'application/vnd.android.package-archive')
        ? l10n.install
        : l10n.open;

    final fileKind = classifyFileKind(message.fileName, message.mimeType);
    final (fileIcon, fileBg, fileFg) = _fileVisualStyle(colors, fileKind);

    void openContextMenu(Offset pos) {
      unawaited(
        _showFileContextMenu(
          context,
          globalPosition: pos,
          isImage: isImage,
          hasLocalFile: hasLocalFile,
          hasContentUri: hasContentUri,
          canPreviewImage: canPreviewImage,
          canOpenFile: canOpenFile,
          openLabel: openLabel,
        ),
      );
    }

    return Align(
      alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxCardWidth),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTapDown: (details) =>
              openContextMenu(details.globalPosition),
          onLongPressStart: (details) {
            HapticFeedback.mediumImpact();
            openContextMenu(details.globalPosition);
          },
          child: Container(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.surfaceBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (canPreviewImage)
                  GestureDetector(
                    onTap: () => _showImagePreview(
                      context,
                      localPath,
                      canOpenFile: canOpenFile,
                      openLabel: openLabel,
                    ),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 210),
                      child: Image.file(
                        File(localPath!),
                        fit: BoxFit.cover,
                        cacheWidth: decodeWidth,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (groupBadgeLabel != null &&
                          groupBadgeLabel!.isNotEmpty) ...[
                        _MessageGroupTag(
                          label: groupBadgeLabel!,
                          onTap: onTapGroup,
                        ),
                        const SizedBox(height: 8),
                      ],
                      Row(
                        crossAxisAlignment: canResend
                            ? CrossAxisAlignment.end
                            : CrossAxisAlignment.center,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: fileBg,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              fileIcon,
                              color: fileFg,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  message.fileName ?? l10n.unknownFile,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 3),
                                if (isTransferring)
                                  ValueListenableBuilder<int>(
                                    valueListenable:
                                        controller.transferTickNotifier,
                                    builder: (_, _, _) {
                                      final live = controller.messageById(
                                            message.peerId,
                                            message.id,
                                          ) ??
                                          message;
                                      return Text(
                                        statusLineFor(live),
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: colors.mutedText,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      );
                                    },
                                  )
                                else
                                  Text(
                                    statusLineFor(message),
                                    style: TextStyle(
                                      fontSize: 12,
                                      color:
                                          message.status == MessageStatus.failed
                                              ? theme.colorScheme.error
                                              : (message.status ==
                                                      MessageStatus
                                                          .waitingOnline
                                                  ? colors.crossSubnetFg
                                                  : colors.mutedText),
                                    ),
                                    maxLines: canResend ? 2 : 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                          if (canResend) ...[
                            const SizedBox(width: 8),
                            Tooltip(
                              message: l10n.resend,
                              child: Material(
                                color: message.status == MessageStatus.failed
                                    ? theme.colorScheme.error
                                        .withValues(alpha: 0.1)
                                    : theme.colorScheme.primary
                                        .withValues(alpha: 0.11),
                                borderRadius: BorderRadius.circular(9),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(9),
                                  onTap: () => controller.retryFile(message),
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color: message.status ==
                                                MessageStatus.failed
                                            ? theme.colorScheme.error
                                                .withValues(alpha: 0.25)
                                            : theme.colorScheme.primary
                                                .withValues(alpha: 0.22),
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.refresh_rounded,
                                      size: 18,
                                      color:
                                          message.status == MessageStatus.failed
                                              ? theme.colorScheme.error
                                              : theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (canOpenFile) ...[
                            const SizedBox(width: 10),
                            IntrinsicWidth(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _FileActionPill(
                                    icon: Icons.open_in_new_rounded,
                                    label: openLabel,
                                    backgroundColor: theme.colorScheme.primary
                                        .withValues(alpha: 0.11),
                                    foregroundColor: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                    onTap: () => _openFile(context),
                                  ),
                                  if (canRevealFolder) ...[
                                    const SizedBox(height: 5),
                                    _FileActionPill(
                                      icon: Icons.folder_open_rounded,
                                      label: l10n.folder,
                                      backgroundColor: colors.mutedSurface,
                                      foregroundColor:
                                          theme.colorScheme.onSurface,
                                      iconColor: colors.mutedText,
                                      borderColor: colors.surfaceBorder,
                                      fontWeight: FontWeight.w500,
                                      onTap: () => controller.platformBridge
                                          .revealInFolder(localPath!),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (isTransferring) ...[
                        const SizedBox(height: 10),
                        RepaintBoundary(
                          child: ValueListenableBuilder<int>(
                            valueListenable: controller.transferTickNotifier,
                            builder: (_, _, _) {
                              final live = controller.messageById(
                                    message.peerId,
                                    message.id,
                                  ) ??
                                  message;
                              return ClipRRect(
                                borderRadius: BorderRadius.circular(4),
                                child: LinearProgressIndicator(
                                  value: live.fileSize != null &&
                                          live.fileSize! > 0
                                      ? live.progress
                                      : null,
                                  minHeight: 5,
                                ),
                              );
                            },
                          ),
                        ),
                      ],
                      if (!outgoing &&
                          message.status == MessageStatus.pendingAccept) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 40),
                                ),
                                onPressed: () => controller.acceptFile(message),
                                child: Text(l10n.accept),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  minimumSize: const Size(0, 40),
                                  side: BorderSide(color: colors.surfaceBorder),
                                ),
                                onPressed: () => controller.rejectFile(message),
                                child: Text(l10n.reject),
                              ),
                            ),
                          ],
                        ),
                      ] else if (outgoing &&
                          message.status == MessageStatus.waitingOnline) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () =>
                                controller.cancelWaitingMessage(message),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: Text(l10n.cancelSend),
                          ),
                        ),
                      ] else if (message.status ==
                          MessageStatus.transferring) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: TextButton.icon(
                            onPressed: () => controller.cancelTransfer(message),
                            icon: const Icon(Icons.close_rounded, size: 16),
                            label: Text(l10n.cancel),
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      if (!outgoing &&
                          message.status == MessageStatus.completed &&
                          message.displayPath != null &&
                          message.displayPath!.isNotEmpty)
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                l10n.pathPrefix(message.displayPath!),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: colors.mutedText,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              formatMessageTime(message.timestamp),
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.mutedText,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        )
                      else
                        Align(
                          alignment: outgoing
                              ? Alignment.centerRight
                              : Alignment.centerLeft,
                          child: Text(
                            formatMessageTime(message.timestamp),
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.mutedText,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showImagePreview(
    BuildContext context,
    String path, {
    required bool canOpenFile,
    required String openLabel,
  }) {
    final l10n = context.l10n;
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: Colors.black,
        child: GestureDetector(
          onSecondaryTapDown: (details) async {
            final action = await showAnchoredMenu<String>(
              dialogCtx,
              details.globalPosition,
              [
                PopupMenuItem<String>(
                  value: 'copy_image',
                  child: Text(l10n.copyImage),
                ),
                if (controller.platformBridge.isDesktop)
                  PopupMenuItem<String>(
                    value: 'reveal',
                    child: Text(l10n.folder),
                  ),
              ],
            );
            if (!dialogCtx.mounted) return;
            if (action == 'copy_image') {
              await _copyImage(dialogCtx);
            } else if (action == 'reveal') {
              await controller.platformBridge.revealInFolder(path);
            }
          },
          child: Stack(
            children: [
              InteractiveViewer(
                child: Center(
                  child: Image.file(
                    File(path),
                    fit: BoxFit.contain,
                    cacheWidth: 2048,
                    gaplessPlayback: true,
                  ),
                ),
              ),
              Positioned(
                top: 8,
                right: 8,
                child: Wrap(
                  spacing: 6,
                  children: [
                    IconButton.filledTonal(
                      tooltip: l10n.copyImage,
                      onPressed: () => _copyImage(dialogCtx),
                      icon: const Icon(Icons.copy_rounded, size: 18),
                    ),
                    if (canOpenFile)
                      IconButton.filledTonal(
                        tooltip: openLabel,
                        onPressed: () => _openFile(dialogCtx),
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      ),
                    if (controller.platformBridge.isDesktop)
                      IconButton.filledTonal(
                        tooltip: l10n.folder,
                        onPressed: () =>
                            controller.platformBridge.revealInFolder(path),
                        icon: const Icon(Icons.folder_open_rounded, size: 18),
                      )
                    else if (controller.platformBridge.isAndroid)
                      IconButton.filledTonal(
                        tooltip: l10n.share,
                        onPressed: () => _shareFile(dialogCtx),
                        icon: const Icon(Icons.share_rounded, size: 18),
                      ),
                    IconButton.filledTonal(
                      tooltip: l10n.close,
                      onPressed: () => Navigator.of(dialogCtx).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecalledNotice extends StatelessWidget {
  const _RecalledNotice({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = context.zyColors;
    return Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: colors.mutedSurface,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 12, color: colors.mutedText),
        ),
      ),
    );
  }
}

class _FileActionPill extends StatelessWidget {
  const _FileActionPill({
    required this.icon,
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.fontWeight,
    required this.onTap,
    this.iconColor,
    this.borderColor,
  });

  final IconData icon;
  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final Color? iconColor;
  final Color? borderColor;
  final FontWeight fontWeight;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(7),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: borderColor != null
              ? BoxDecoration(
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(color: borderColor!),
                )
              : null,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: iconColor ?? foregroundColor),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: fontWeight,
                  color: foregroundColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

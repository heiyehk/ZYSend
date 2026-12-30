import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../models/device.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';

/// Builds the shared peer action menu items with left-aligned labels and a
/// trailing check indicator for whitelist auto-accept.
List<PopupMenuEntry<String>> buildPeerMenuItems(
  BuildContext context,
  AppController controller,
  PeerDevice peer, {
  bool includePin = false,
}) {
  final l10n = context.l10n;
  final theme = Theme.of(context);
  final colors = context.zyColors;
  final isWhitelisted = controller.isPeerWhitelistAutoAcceptActive(peer.id);

  return [
    PopupMenuItem<String>(
      value: 'reconnect',
      child: Text(l10n.reconnectDevice),
    ),
    PopupMenuItem<String>(
      value: 'rename',
      child: Text(l10n.renameLocal),
    ),
    if (includePin)
      PopupMenuItem<String>(
        value: 'toggle_pin',
        child: Text(peer.isPinned ? l10n.unpinDevice : l10n.pinDevice),
      ),
    PopupMenuItem<String>(
      value: 'toggle_whitelist',
      child: Row(
        children: [
          Expanded(child: Text(l10n.whitelistAutoAccept)),
          const SizedBox(width: 12),
          Icon(
            isWhitelisted
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 18,
            color: isWhitelisted
                ? theme.colorScheme.primary
                : colors.mutedText.withValues(alpha: 0.55),
          ),
        ],
      ),
    ),
    PopupMenuItem<String>(
      value: 'clear',
      child: Text(l10n.clearChatHistory),
    ),
    if (!peer.isConnected)
      PopupMenuItem<String>(
        value: 'remove',
        child: Text(
          l10n.removeFromList,
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ),
  ];
}

Future<void> handlePeerMenuAction(
  BuildContext context,
  AppController controller,
  PeerDevice peer,
  String action, {
  VoidCallback? onRemoved,
}) async {
  switch (action) {
    case 'reconnect':
      await controller.reconnectPeer(peer.id);
      break;
    case 'rename':
      await showLocalRenamePeerDialog(context, controller, peer);
      break;
    case 'toggle_pin':
      await controller.togglePinPeer(peer.id);
      break;
    case 'toggle_whitelist':
      await controller.toggleWhitelistPeer(peer.id);
      break;
    case 'clear':
      await confirmClearPeerHistory(context, controller, peer);
      break;
    case 'remove':
      await controller.removeOfflinePeer(peer.id);
      onRemoved?.call();
      break;
  }
}

Future<void> showPeerContextMenu(
  BuildContext context, {
  required AppController controller,
  required PeerDevice peer,
  required Offset globalPosition,
  bool includePin = true,
}) async {
  final overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final position = RelativeRect.fromRect(
    Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
    Offset.zero & overlay.size,
  );
  final action = await showMenu<String>(
    context: context,
    position: position,
    items: buildPeerMenuItems(
      context,
      controller,
      peer,
      includePin: includePin,
    ),
  );
  if (action == null || !context.mounted) return;
  await handlePeerMenuAction(context, controller, peer, action);
}

Future<void> confirmClearPeerHistory(
  BuildContext context,
  AppController controller,
  PeerDevice peer,
) async {
  final l10n = context.l10n;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.clearChatTitle),
      content: Text(l10n.clearChatContent(peer.displayName)),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(l10n.clear),
        ),
      ],
    ),
  );
  if (confirmed == true) {
    await controller.clearChatHistory(peer.id);
  }
}

Future<void> showLocalRenamePeerDialog(
  BuildContext context,
  AppController controller,
  PeerDevice peer,
) async {
  final result = await showDialog<String?>(
    context: context,
    builder: (_) => _LocalRenameDialog(peer: peer),
  );
  if (result == null) return;
  await controller.setPeerLocalAlias(peer.id, result);
}

class _LocalRenameDialog extends StatefulWidget {
  const _LocalRenameDialog({required this.peer});

  final PeerDevice peer;

  @override
  State<_LocalRenameDialog> createState() => _LocalRenameDialogState();
}

class _LocalRenameDialogState extends State<_LocalRenameDialog> {
  late final TextEditingController _textCtrl;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.peer.displayName);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final hasLocalRemark =
        (widget.peer.localAlias?.trim().isNotEmpty ?? false);

    return AlertDialog(
      title: Text(l10n.renameLocalTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.renameLocalDescription,
              style: TextStyle(fontSize: 13, color: colors.mutedText),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _textCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.renameLocal,
                hintText: l10n.renameLocalHint,
              ),
              onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
            ),
            if (hasLocalRemark) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l10n.originalNamePrefix(widget.peer.alias),
                      style: TextStyle(fontSize: 12, color: colors.mutedText),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(''),
                    child: Text(l10n.restoreOriginalName),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_textCtrl.text.trim()),
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

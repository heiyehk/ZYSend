import 'package:flutter/material.dart';

import '../../core/subnet_utils.dart';
import '../../l10n/app_localizations.dart';
import '../../models/device.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';

Future<PeerDevice?> showDirectConnectDialog(
  BuildContext context,
  AppController controller,
) {
  return showDialog<PeerDevice>(
    context: context,
    builder: (_) => _DirectConnectDialog(controller: controller),
  );
}

class _DirectConnectDialog extends StatefulWidget {
  const _DirectConnectDialog({required this.controller});

  final AppController controller;

  @override
  State<_DirectConnectDialog> createState() => _DirectConnectDialogState();
}

class _DirectConnectDialogState extends State<_DirectConnectDialog> {
  final _textController = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final suggested = widget.controller.suggestedAdjacentSubnets;
    if (suggested.isNotEmpty) {
      final prefix = suggested.first.replaceFirst('.0/24', '.');
      _textController.text = prefix;
      _textController.selection = TextSelection.collapsed(offset: prefix.length);
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final raw = _textController.text.trim();
    final parsed =
        parseDirectEndpoint(raw, defaultPort: widget.controller.boundPort);
    if (parsed == null) {
      setState(() {
        _error = context.l10n
            .directConnectInvalid(widget.controller.boundPort);
      });
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final peer = await widget.controller.directConnect(raw);
      if (!mounted) return;
      Navigator.of(context).pop(peer);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString().replaceFirst('Bad state: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final defaultPort = widget.controller.boundPort;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.link_rounded),
          const SizedBox(width: 8),
          Text(l10n.directConnectIp),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.directConnectDesc,
              style: TextStyle(fontSize: 13, color: colors.mutedText),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _textController,
              autofocus: true,
              enabled: !_submitting,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: l10n.targetIpLabel,
                hintText: '192.168.1.50:$defaultPort',
                errorText: _error,
                errorMaxLines: 3,
                prefixIcon: const Icon(Icons.lan_outlined, size: 20),
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 10),
            Text(
              l10n.directConnectDefaultPort(defaultPort),
              style: TextStyle(fontSize: 12, color: colors.mutedText),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton.icon(
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.bolt_rounded, size: 18),
          label: Text(_submitting ? l10n.connecting : l10n.connect),
        ),
      ],
    );
  }
}

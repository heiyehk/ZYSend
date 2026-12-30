import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../../models/device.dart';
import '../../state/app_controller.dart';

/// Pops the current route when pressing Escape on desktop, only if this route
/// is the topmost modal route (so dialogs and popup menus still consume Esc).
class DesktopEscapePopScope extends StatefulWidget {
  const DesktopEscapePopScope({
    super.key,
    required this.child,
    this.enabled,
  });

  final Widget child;
  final bool? enabled;

  @override
  State<DesktopEscapePopScope> createState() => _DesktopEscapePopScopeState();
}

class _DesktopEscapePopScopeState extends State<DesktopEscapePopScope> {
  bool _registered = false;

  bool get _isEnabled =>
      widget.enabled ??
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  @override
  void initState() {
    super.initState();
    _syncHandler();
  }

  @override
  void didUpdateWidget(covariant DesktopEscapePopScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncHandler();
  }

  @override
  void dispose() {
    if (_registered) {
      HardwareKeyboard.instance.removeHandler(_handleKey);
      _registered = false;
    }
    super.dispose();
  }

  void _syncHandler() {
    final shouldRegister = _isEnabled;
    if (shouldRegister && !_registered) {
      HardwareKeyboard.instance.addHandler(_handleKey);
      _registered = true;
    } else if (!shouldRegister && _registered) {
      HardwareKeyboard.instance.removeHandler(_handleKey);
      _registered = false;
    }
  }

  bool _handleKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !mounted) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent || !route.canPop) {
      return false;
    }
    Navigator.of(context).maybePop();
    return true;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Shared transparent edge-to-edge system bar overlay matching theme brightness.
SystemUiOverlayStyle systemOverlayStyleFor(BuildContext context) {
  final isDark = Theme.of(context).brightness == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
    statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness:
        isDark ? Brightness.light : Brightness.dark,
    systemNavigationBarContrastEnforced: false,
  );
}

/// Shows a popup menu anchored at [globalPosition] inside the nearest overlay.
Future<T?> showAnchoredMenu<T>(
  BuildContext context,
  Offset globalPosition,
  List<PopupMenuEntry<T>> items,
) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null || items.isEmpty) return Future<T?>.value(null);
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromLTWH(globalPosition.dx, globalPosition.dy, 0, 0),
      Offset.zero & overlay.size,
    ),
    items: items,
  );
}

/// Copies [text] to the system clipboard and displays a brief [message] toast.
void copyWithFeedback(BuildContext context, String text, String message) {
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 2),
    ),
  );
}

/// Opens the shared dialog to rename the local device alias.
Future<void> showEditSelfAliasDialog(
  BuildContext context,
  AppController controller, {
  bool showUpdatedToast = false,
}) async {
  final saved = await showDialog<String>(
    context: context,
    builder: (_) => _EditSelfAliasDialog(
      initialAlias: controller.settings.alias,
      nativeName: controller.nativeDeviceName,
    ),
  );
  if (saved == null ||
      saved.isEmpty ||
      saved == controller.settings.alias) {
    return;
  }
  await controller.updateSettings(controller.settings.copyWith(alias: saved));
  if (showUpdatedToast && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.l10n.nicknameUpdated),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

class _EditSelfAliasDialog extends StatefulWidget {
  const _EditSelfAliasDialog({
    required this.initialAlias,
    required this.nativeName,
  });

  final String initialAlias;
  final String nativeName;

  @override
  State<_EditSelfAliasDialog> createState() => _EditSelfAliasDialogState();
}

class _EditSelfAliasDialogState extends State<_EditSelfAliasDialog> {
  late final TextEditingController _textCtrl;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.initialAlias);
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  void _applyText(String value) {
    _textCtrl.text = value;
    _textCtrl.selection = TextSelection.collapsed(offset: value.length);
  }

  void _submit() {
    final trimmed = _textCtrl.text.trim();
    if (trimmed.isNotEmpty) {
      Navigator.of(context).pop(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final currentLocale = Localizations.localeOf(context);
    return AlertDialog(
      title: Text(l10n.editNicknameTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _textCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.displayNicknameLabel,
                hintText: l10n.displayNicknameHint,
                suffixIcon: IconButton(
                  tooltip: l10n.randomOneTooltip,
                  onPressed: () => _applyText(
                    generateFriendlyDeviceAlias(locale: currentLocale),
                  ),
                  icon: const Icon(Icons.casino_outlined, size: 20),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.casino_outlined, size: 15),
                  label: Text(l10n.randomNickname),
                  onPressed: () => _applyText(
                    generateFriendlyDeviceAlias(locale: currentLocale),
                  ),
                ),
                if (widget.nativeName.isNotEmpty)
                  ActionChip(
                    avatar: const Icon(Icons.devices_outlined, size: 15),
                    label: Text(l10n.useSystemName(widget.nativeName)),
                    onPressed: () => _applyText(widget.nativeName),
                  ),
              ],
            ),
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
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

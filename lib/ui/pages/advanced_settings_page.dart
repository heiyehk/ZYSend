import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/tls_certificate.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';

class AdvancedSettingsPage extends StatefulWidget {
  const AdvancedSettingsPage({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  State<AdvancedSettingsPage> createState() => _AdvancedSettingsPageState();
}

class _AdvancedSettingsPageState extends State<AdvancedSettingsPage> {
  late final TextEditingController _portController;
  String? _portError;

  @override
  void initState() {
    super.initState();
    _portController = TextEditingController(
      text: widget.controller.settings.port.toString(),
    );
  }

  @override
  void dispose() {
    _portController.dispose();
    super.dispose();
  }

  Future<void> _savePort() async {
    final l10n = context.l10n;
    final port = int.tryParse(_portController.text.trim());
    if (port == null || port < 1024 || port > 65520) {
      setState(() => _portError = l10n.portRangeError);
      return;
    }
    setState(() => _portError = null);
    await widget.controller.updateSettings(
      widget.controller.settings.copyWith(port: port),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(l10n.portApplied),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final overlay = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    );

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = context.zyColors;
        final controller = widget.controller;
        final port = controller.boundPort;
        final firewallCmd =
            'New-NetFirewallRule -DisplayName "ZYSend TCP" -Direction Inbound -Protocol TCP -LocalPort $port -Profile Any -Action Allow; '
            'New-NetFirewallRule -DisplayName "ZYSend UDP" -Direction Inbound -Protocol UDP -LocalPort $port -Profile Any -Action Allow';

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: Scaffold(
            appBar: AppBar(title: Text(l10n.advancedSettingsTitle)),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Card 1: Listening port
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  l10n.listeningPort,
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _portController,
                                        keyboardType: TextInputType.number,
                                        decoration: InputDecoration(
                                          helperText: l10n.portHelper(port),
                                          errorText: _portError,
                                          isDense: true,
                                          prefixIcon: const Icon(
                                            Icons.router_outlined,
                                            size: 18,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    FilledButton.tonal(
                                      onPressed: _savePort,
                                      child: Text(l10n.apply),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        // Card 2: TLS encryption & fingerprints
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      Icons.lock_rounded,
                                      size: 18,
                                      color: colors.onlineDot,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      l10n.tlsEncryptionTitle,
                                      style: const TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  l10n.tlsEncryptionDesc,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.mutedText,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: colors.mutedSurface,
                                    borderRadius: BorderRadius.circular(10),
                                    border:
                                        Border.all(color: colors.surfaceBorder),
                                  ),
                                  child: SelectableText(
                                    controller.localCertFingerprint.isNotEmpty
                                        ? formatFullFingerprint(
                                            controller.localCertFingerprint,
                                          )
                                        : l10n.initializing,
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontFamily: 'Consolas',
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: [
                                    TextButton.icon(
                                      onPressed: () {
                                        final fp = formatFullFingerprint(
                                          controller.localCertFingerprint,
                                        );
                                        Clipboard.setData(
                                          ClipboardData(text: fp),
                                        );
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                              l10n.certFingerprintCopied,
                                            ),
                                          ),
                                        );
                                      },
                                      icon: const Icon(
                                        Icons.copy_rounded,
                                        size: 15,
                                      ),
                                      label: Text(l10n.copyFingerprint),
                                    ),
                                    TextButton.icon(
                                      onPressed: () async {
                                        final ok = await showDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                            title:
                                                Text(l10n.regenerateCertTitle),
                                            content: Text(
                                              l10n.regenerateCertContent,
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.of(ctx)
                                                        .pop(false),
                                                child: Text(l10n.cancel),
                                              ),
                                              FilledButton(
                                                onPressed: () =>
                                                    Navigator.of(ctx).pop(true),
                                                child: Text(l10n.regenerate),
                                              ),
                                            ],
                                          ),
                                        );
                                        if (ok == true) {
                                          await controller
                                              .regenerateCertificate();
                                        }
                                      },
                                      icon: const Icon(
                                        Icons.autorenew_rounded,
                                        size: 15,
                                      ),
                                      label: Text(l10n.regenerate),
                                    ),
                                    TextButton.icon(
                                      onPressed:
                                          controller.trustedPeerCount == 0
                                              ? null
                                              : () => controller
                                                  .clearTrustedFingerprints(),
                                      icon: const Icon(
                                        Icons.delete_sweep_outlined,
                                        size: 15,
                                      ),
                                      label: Text(
                                        l10n.clearTrustedCount(
                                          controller.trustedPeerCount,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        // Card 3: Manual Windows firewall command
                        if (controller.platformBridge.isWindows) ...[
                          const SizedBox(height: 12),
                          Card(
                            child: ListTile(
                              leading: Icon(
                                Icons.terminal_rounded,
                                size: 22,
                                color: colors.mutedText,
                              ),
                              title: Text(l10n.copyFirewallCmd),
                              subtitle: Text(
                                'TCP/UDP $port',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.mutedText,
                                ),
                              ),
                              trailing: Icon(
                                Icons.copy_rounded,
                                size: 18,
                                color: colors.mutedText,
                              ),
                              onTap: () {
                                Clipboard.setData(
                                  ClipboardData(text: firewallCmd),
                                );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(l10n.firewallCmdCopied),
                                    duration: const Duration(seconds: 2),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                        // Card 4: Recent diagnostic logs
                        if (controller.diagnosticLogs.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          l10n.recentLogs,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      TextButton.icon(
                                        onPressed: () {
                                          Clipboard.setData(
                                            ClipboardData(
                                              text: controller.diagnosticLogs
                                                  .join('\n'),
                                            ),
                                          );
                                          ScaffoldMessenger.of(context)
                                              .showSnackBar(
                                            SnackBar(
                                              content: Text(l10n.logsCopied),
                                              duration:
                                                  const Duration(seconds: 2),
                                            ),
                                          );
                                        },
                                        icon: const Icon(
                                          Icons.copy_rounded,
                                          size: 15,
                                        ),
                                        label: Text(l10n.copyLogs),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Container(
                                    width: double.infinity,
                                    constraints:
                                        const BoxConstraints(maxHeight: 240),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: colors.mutedSurface,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: colors.surfaceBorder,
                                      ),
                                    ),
                                    child: SingleChildScrollView(
                                      child: SelectableText(
                                        controller.diagnosticLogs.join('\n'),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontFamily: 'Consolas',
                                          height: 1.45,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

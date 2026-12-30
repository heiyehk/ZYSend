import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/subnet_utils.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/model_l10n.dart';
import '../../models/device.dart';
import '../../services/discovery_service.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/ui_helpers.dart';

class SubnetRadarPage extends StatefulWidget {
  const SubnetRadarPage({
    super.key,
    required this.controller,
    required this.onJumpToChat,
  });

  final AppController controller;
  final ValueChanged<PeerDevice> onJumpToChat;

  @override
  State<SubnetRadarPage> createState() => _SubnetRadarPageState();
}

class _SubnetRadarPageState extends State<SubnetRadarPage> {
  static const _presets = <String>[
    '192.168.0.0/24',
    '192.168.1.0/24',
    '192.168.2.0/24',
    '192.168.31.0/24',
    '192.168.50.0/24',
    '10.0.0.0/24',
  ];

  final _inputController = TextEditingController();
  String? _inputError;

  @override
  void dispose() {
    _inputController.dispose();
    super.dispose();
  }

  Future<void> _addCustomRule() async {
    final raw = _inputController.text.trim();
    final err = validateTargetExpression(raw);
    if (err != null) {
      setState(() => _inputError = err);
      return;
    }
    setState(() => _inputError = null);
    _inputController.clear();
    await widget.controller.addCustomSubnet(raw);
  }

  @override
  Widget build(BuildContext context) {
    final overlay = systemOverlayStyleFor(context);

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = context.zyColors;
        final theme = Theme.of(context);
        final controller = widget.controller;
        final suggested = controller.suggestedAdjacentSubnets;
        final peers = controller.sortedPeers;

        return DesktopEscapePopScope(
          child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: Scaffold(
            appBar: AppBar(
              title: Text(l10n.radarTitle),
              actions: [
                IconButton(
                  tooltip: l10n.refreshInterfaces,
                  onPressed: controller.refreshInterfaces,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Local interfaces
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.lan_rounded, size: 20),
                              const SizedBox(width: 8),
                              Text(
                                l10n.localInterfacesTitle,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (controller.interfaces.isEmpty)
                            Text(
                              l10n.noIpv4Interfaces,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.mutedText,
                              ),
                            )
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: controller.interfaces.map((iface) {
                                return Chip(
                                  avatar: Icon(
                                    iface.isVirtualHint
                                        ? Icons.hub_outlined
                                        : Icons.wifi_rounded,
                                    size: 16,
                                    color: iface.isVirtualHint
                                        ? colors.mutedText
                                        : theme.colorScheme.primary,
                                  ),
                                  label: Text(
                                    '${iface.ip} (${iface.name})',
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                );
                              }).toList(),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Auto adjacent subnets switch
                  Card(
                    child: SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 6,
                      ),
                      value: controller.settings.autoScanAdjacentSubnets,
                      onChanged: (val) => controller.updateSettings(
                        controller.settings
                            .copyWith(autoScanAdjacentSubnets: val),
                      ),
                      title: Text(
                        l10n.autoScanAdjacentTitle,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        suggested.isNotEmpty
                            ? l10n.autoScanAdjacentSubtitle(
                                suggested.join(l10n.listSeparator),
                              )
                            : l10n.autoScanAdjacentDefault,
                        style: TextStyle(fontSize: 13, color: colors.mutedText),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Preset & Custom Subnets
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.track_changes_rounded, size: 20),
                              const SizedBox(width: 8),
                              Text(
                                l10n.customSubnetsTitle,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            l10n.customSubnetsDesc,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: _presets.map((cidr) {
                              final selected = controller.settings.customSubnets
                                  .contains(cidr);
                              return FilterChip(
                                selected: selected,
                                label: Text(cidr),
                                onSelected: (_) =>
                                    controller.togglePresetSubnet(cidr),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _inputController,
                                  decoration: InputDecoration(
                                    hintText: l10n.customSubnetHint,
                                    errorText: _inputError,
                                    errorMaxLines: 2,
                                  ),
                                  onSubmitted: (_) => _addCustomRule(),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 44),
                                ),
                                onPressed: _addCustomRule,
                                icon: const Icon(Icons.add_rounded, size: 18),
                                label: Text(l10n.add),
                              ),
                            ],
                          ),
                          if (controller.settings.customSubnets.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Text(
                              l10n.addedRules,
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.mutedText,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: controller.settings.customSubnets
                                  .map((rule) {
                                return InputChip(
                                  label: Text(rule),
                                  onDeleted: () =>
                                      controller.removeCustomSubnet(rule),
                                );
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  // Scan action card
                  ValueListenableBuilder<ScanState>(
                    valueListenable: controller.scanStateNotifier,
                    builder: (_, scan, _) => Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(0, 48),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: scan.isScanning
                                  ? controller.cancelScan
                                  : controller.startScan,
                              icon: Icon(
                                scan.isScanning
                                    ? Icons.stop_rounded
                                    : Icons.radar_rounded,
                              ),
                              label: Text(
                                scan.isScanning
                                    ? l10n.stopScan
                                    : l10n.startScan,
                                style: const TextStyle(fontSize: 15),
                              ),
                            ),
                            if (scan.isScanning ||
                                scan.currentPhase.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              RepaintBoundary(
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: LinearProgressIndicator(
                                    value: scan.isScanning
                                        ? (scan.total > 0
                                            ? scan.progress
                                            : null)
                                        : (scan.total > 0 ? 1.0 : 0.0),
                                    minHeight: 6,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      scan.currentPhase,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: colors.mutedText,
                                      ),
                                    ),
                                  ),
                                  if (scan.total > 0)
                                    Text(
                                      '${scan.scanned} / ${scan.total}',
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: colors.mutedText,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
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
                  if (peers.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Text(
                      l10n.discoveredDevicesCount(peers.length),
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: colors.mutedText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Card(
                      child: Column(
                        children: peers.asMap().entries.map((entry) {
                          final index = entry.key;
                          final peer = entry.value;
                          return Column(
                            children: [
                              if (index > 0) const Divider(),
                              ListTile(
                                leading: Icon(
                                  peer.platform == DevicePlatform.android ||
                                          peer.platform == DevicePlatform.ios
                                      ? Icons.smartphone_rounded
                                      : Icons.desktop_windows_rounded,
                                  color: peer.isOnline
                                      ? theme.colorScheme.primary
                                      : colors.mutedText,
                                ),
                                title: Text(peer.displayName),
                                subtitle: Text(
                                  '${peer.ip}:${peer.port} · ${peer.discoverySource.localizedLabel(l10n)}',
                                ),
                                trailing: FilledButton.tonal(
                                  onPressed: () => widget.onJumpToChat(peer),
                                  child: Text(l10n.enterChat),
                                ),
                              ),
                            ],
                          );
                        }).toList(),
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
        ),
        );
      },
    );
  }
}

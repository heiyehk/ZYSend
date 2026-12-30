import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../core/platform_bridge.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/model_l10n.dart';
import '../../models/device.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import 'direct_connect_dialog.dart';
import 'peer_context_menu.dart';

class DeviceListPanel extends StatelessWidget {
  const DeviceListPanel({
    super.key,
    required this.controller,
    required this.onSelectPeer,
    this.onOpenRadar,
    this.onOpenSettings,
  });

  final AppController controller;
  final ValueChanged<PeerDevice> onSelectPeer;
  final VoidCallback? onOpenRadar;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final peers = controller.sortedPeers;
    final scan = controller.scanState;
    final primaryIp = controller.localIps.isNotEmpty
        ? controller.localIps.first
        : l10n.noLanIpDetected;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 12, 4),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: Image.asset(
                  'assets/images/zysend_logo.png',
                  width: 26,
                  height: 26,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, _, _) => Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: const Icon(
                      Icons.swap_horiz_rounded,
                      color: Colors.white,
                      size: 16,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'ZYSend',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Tooltip(
                message: scan.isScanning ? l10n.stopScanning : l10n.scanDevices,
                child: Material(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: scan.isScanning
                        ? controller.cancelScan
                        : controller.startScan,
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: scan.isScanning
                          ? Stack(
                              alignment: Alignment.center,
                              children: [
                                SizedBox(
                                  width: 26,
                                  height: 26,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                                Icon(
                                  Icons.pause_rounded,
                                  size: 14,
                                  color: theme.colorScheme.primary,
                                ),
                              ],
                            )
                          : Icon(
                              Icons.radar_rounded,
                              size: 19,
                              color: theme.colorScheme.primary,
                            ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: l10n.directConnectIp,
                child: Material(
                  color: colors.mutedSurface,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      final peer =
                          await showDirectConnectDialog(context, controller);
                      if (peer != null) {
                        onSelectPeer(peer);
                      }
                    },
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: colors.surfaceBorder),
                      ),
                      child: Icon(
                        Icons.add_link_rounded,
                        size: 18,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: l10n.settings,
                child: Material(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: onOpenSettings,
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: Icon(
                        Icons.settings_outlined,
                        size: 20,
                        color: colors.mutedText,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _LocalDeviceCard(
                alias: controller.settings.alias,
                ip: primaryIp,
                port: controller.boundPort,
                serverRunning: controller.serverRunning,
                extraIpCount: (controller.localIps.length - 1).clamp(0, 99),
                deviceModel: controller.deviceModel,
                onEditAlias: () => _showEditAliasDialog(context, controller),
              ),
              if (controller.showFirewallWarningBanner) ...[
                const SizedBox(height: 10),
                _FirewallWarningBanner(
                  isPublicProfile:
                      controller.firewallStatus?.isPublicProfile ?? false,
                  isBusy: controller.isConfiguringFirewall,
                  onAllow: controller.allowWindowsFirewall,
                  onDismiss: controller.dismissFirewallBanner,
                ),
              ],
              if (controller.pendingShare != null) ...[
                const SizedBox(height: 10),
                _PendingShareBanner(
                  payload: controller.pendingShare!,
                  onCancel: controller.clearPendingShare,
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: Stack(
            children: [
              peers.isEmpty
                  ? _EmptyDevicesView(
                      onScan: controller.startScan,
                      onDirectConnect: () async {
                        final peer =
                            await showDirectConnectDialog(context, controller);
                        if (peer != null) {
                          onSelectPeer(peer);
                        }
                      },
                      onOpenRadar: onOpenRadar,
                      suggestedSubnets: controller.suggestedAdjacentSubnets,
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      itemCount: peers.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final peer = peers[index];
                        final selected = controller.selectedPeerId == peer.id;
                        return _PeerTile(
                          peer: peer,
                          selected: selected,
                          isWhitelisted:
                            controller.isPeerWhitelistAutoAcceptActive(peer.id),
                          onTap: () => onSelectPeer(peer),
                          onShowContextMenu: (globalPosition) =>
                              showPeerContextMenu(
                            context,
                            controller: controller,
                            peer: peer,
                            globalPosition: globalPosition,
                            includePin: true,
                          ),
                        );
                      },
                    ),
              if (scan.isScanning)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                    child: LinearProgressIndicator(
                      value: scan.total > 0 ? scan.progress : null,
                      minHeight: 2.5,
                      backgroundColor: Colors.transparent,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

Future<void> _showEditAliasDialog(
  BuildContext context,
  AppController controller,
) async {
  final l10n = context.l10n;
  final currentLocale = Localizations.localeOf(context);
  final textCtrl = TextEditingController(text: controller.settings.alias);
  final nativeName = controller.nativeDeviceName;
  final saved = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.editNicknameTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: textCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.displayNicknameLabel,
                hintText: l10n.displayNicknameHint,
                suffixIcon: IconButton(
                  tooltip: l10n.randomOneTooltip,
                  onPressed: () {
                    final generated =
                        generateFriendlyDeviceAlias(locale: currentLocale);
                    textCtrl.text = generated;
                    textCtrl.selection =
                        TextSelection.collapsed(offset: generated.length);
                  },
                  icon: const Icon(Icons.casino_outlined, size: 20),
                ),
              ),
              onSubmitted: (value) {
                final trimmed = value.trim();
                if (trimmed.isNotEmpty) {
                  Navigator.of(ctx).pop(trimmed);
                }
              },
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                ActionChip(
                  avatar: const Icon(Icons.casino_outlined, size: 15),
                  label: Text(l10n.randomNickname),
                  onPressed: () {
                    final generated =
                        generateFriendlyDeviceAlias(locale: currentLocale);
                    textCtrl.text = generated;
                    textCtrl.selection =
                        TextSelection.collapsed(offset: generated.length);
                  },
                ),
                if (nativeName.isNotEmpty)
                  ActionChip(
                    avatar: const Icon(Icons.devices_outlined, size: 15),
                    label: Text(l10n.useSystemName(nativeName)),
                    onPressed: () {
                      textCtrl.text = nativeName;
                      textCtrl.selection =
                          TextSelection.collapsed(offset: nativeName.length);
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: () {
            final trimmed = textCtrl.text.trim();
            if (trimmed.isNotEmpty) {
              Navigator.of(ctx).pop(trimmed);
            }
          },
          child: Text(l10n.save),
        ),
      ],
    ),
  );
  textCtrl.dispose();
  if (saved != null && saved.isNotEmpty && saved != controller.settings.alias) {
    await controller.updateSettings(controller.settings.copyWith(alias: saved));
  }
}

class _PendingShareBanner extends StatelessWidget {
  const _PendingShareBanner({
    required this.payload,
    required this.onCancel,
  });

  final PendingSharePayload payload;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: colors.sameSubnetBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: theme.colorScheme.primary.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            payload.files.isNotEmpty
                ? Icons.file_present_rounded
                : Icons.text_snippet_rounded,
            color: colors.sameSubnetFg,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.pendingSend(payload.summaryFor(l10n)),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.sameSubnetFg,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  l10n.tapDeviceToSend,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.sameSubnetFg.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: onCancel,
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
  }
}

class _FirewallWarningBanner extends StatelessWidget {
  const _FirewallWarningBanner({
    required this.isPublicProfile,
    required this.isBusy,
    required this.onAllow,
    required this.onDismiss,
  });

  final bool isPublicProfile;
  final bool isBusy;
  final VoidCallback onAllow;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: colors.crossSubnetBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colors.crossSubnetFg.withValues(alpha: 0.25),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.shield_outlined,
            color: colors.crossSubnetFg,
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.firewallNotAllowed,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colors.crossSubnetFg,
                  ),
                ),
                Text(
                  isPublicProfile
                      ? l10n.firewallPublicWarning
                      : l10n.firewallGeneralWarning,
                  style: TextStyle(
                    fontSize: 11,
                    color: colors.crossSubnetFg.withValues(alpha: 0.85),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              textStyle: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: isBusy ? null : onAllow,
            child: isBusy
                ? const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Text(l10n.allowOneClick),
          ),
          IconButton(
            tooltip: l10n.dismissHint,
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            padding: EdgeInsets.zero,
            onPressed: onDismiss,
            icon: Icon(
              Icons.close_rounded,
              size: 16,
              color: colors.crossSubnetFg.withValues(alpha: 0.75),
            ),
          ),
        ],
      ),
    );
  }
}

class _LocalDeviceCard extends StatelessWidget {
  const _LocalDeviceCard({
    required this.alias,
    required this.ip,
    required this.port,
    required this.serverRunning,
    required this.extraIpCount,
    required this.deviceModel,
    required this.onEditAlias,
  });

  final String alias;
  final String ip;
  final int port;
  final bool serverRunning;
  final int extraIpCount;
  final String deviceModel;
  final VoidCallback onEditAlias;

  @override
  Widget build(BuildContext context) {
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final endpointText = '$ip:$port';

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        color: colors.mutedSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.surfaceBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        alias,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: serverRunning
                            ? colors.onlineDot
                            : theme.colorScheme.error,
                      ),
                    ),
                    const SizedBox(width: 4),
                    InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: onEditAlias,
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child: Icon(
                          Icons.edit_outlined,
                          size: 14,
                          color: colors.mutedText,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (deviceModel.isNotEmpty) deviceModel,
                    extraIpCount > 0
                        ? '$endpointText (+$extraIpCount)'
                        : endpointText,
                  ].join(' · '),
                  style: TextStyle(fontSize: 12, color: colors.mutedText),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: context.l10n.copyLocalAddress,
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: endpointText));
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(context.l10n.localAddressCopied),
                  duration: const Duration(seconds: 2),
                ),
              );
            },
            icon: Icon(
              Icons.copy_rounded,
              size: 18,
              color: colors.mutedText,
            ),
          ),
        ],
      ),
    );
  }
}

class _PeerTile extends StatelessWidget {
  const _PeerTile({
    required this.peer,
    required this.selected,
    required this.isWhitelisted,
    required this.onTap,
    required this.onShowContextMenu,
  });

  final PeerDevice peer;
  final bool selected;
  final bool isWhitelisted;
  final VoidCallback onTap;
  final ValueChanged<Offset> onShowContextMenu;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final theme = Theme.of(context);
    final (badgeBg, badgeFg) = switch (peer.discoverySource) {
      DiscoverySource.crossSubnet => (
          colors.crossSubnetBg,
          colors.crossSubnetFg
        ),
      DiscoverySource.inbound => (colors.inboundBg, colors.inboundFg),
      DiscoverySource.manual => (colors.manualBg, colors.manualFg),
      DiscoverySource.multicast || DiscoverySource.subnetScan => (
          colors.sameSubnetBg,
          colors.sameSubnetFg
        ),
    };

    final platformIcon = switch (peer.platform) {
      DevicePlatform.windows ||
      DevicePlatform.macos ||
      DevicePlatform.linux =>
        Icons.desktop_windows_rounded,
      DevicePlatform.android || DevicePlatform.ios => Icons.smartphone_rounded,
      DevicePlatform.unknown => Icons.devices_other_rounded,
    };

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onSecondaryTapDown: (details) => onShowContextMenu(details.globalPosition),
      onLongPressStart: (details) {
        HapticFeedback.mediumImpact();
        onShowContextMenu(details.globalPosition);
      },
      child: Material(
        color: selected
            ? theme.colorScheme.primary.withValues(alpha: 0.1)
            : theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(14),
          child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? theme.colorScheme.primary.withValues(alpha: 0.45)
                  : colors.surfaceBorder,
            ),
          ),
          child: Row(
            children: [
              Stack(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: colors.mutedSurface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      platformIcon,
                      size: 22,
                      color: peer.isOnline
                          ? theme.colorScheme.primary
                          : colors.mutedText,
                    ),
                  ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 11,
                      height: 11,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: peer.isConnected
                            ? colors.onlineDot
                            : (peer.isOnline
                                ? Colors.amber.shade700
                                : colors.offlineDot),
                        border: Border.all(
                          color: theme.colorScheme.surface,
                          width: 2,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (peer.certificateMismatch) ...[
                          Icon(
                            Icons.gpp_maybe_rounded,
                            size: 15,
                            color: theme.colorScheme.error,
                          ),
                          const SizedBox(width: 4),
                        ] else if (peer.isOnline &&
                            peer.certFingerprint.isNotEmpty) ...[
                          Icon(
                            Icons.lock_rounded,
                            size: 13,
                            color: colors.onlineDot,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (isWhitelisted) ...[
                          Icon(
                            Icons.verified_user_rounded,
                            size: 13,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (peer.isPinned) ...[
                          Icon(
                            Icons.push_pin_rounded,
                            size: 13,
                            color: theme.colorScheme.secondary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            peer.displayName,
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (peer.lastMessageTime != null)
                          Text(
                            formatTimeShort(peer.lastMessageTime!),
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.mutedText,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: badgeBg,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            peer.discoverySource.localizedLabel(l10n),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: badgeFg,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            peer.lastMessagePreview ??
                                [
                                  if (peer.deviceModel.isNotEmpty)
                                    peer.deviceModel,
                                  '${peer.ip}:${peer.port}',
                                ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.mutedText,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (peer.unreadCount > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${peer.unreadCount}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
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
}

class _EmptyDevicesView extends StatelessWidget {
  const _EmptyDevicesView({
    required this.onScan,
    required this.onDirectConnect,
    required this.suggestedSubnets,
    this.onOpenRadar,
  });

  final VoidCallback onScan;
  final VoidCallback onDirectConnect;
  final List<String> suggestedSubnets;
  final VoidCallback? onOpenRadar;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.zyColors;
    final hint = suggestedSubnets.isNotEmpty
        ? l10n.autoScanHint(suggestedSubnets.join(l10n.listSeparator))
        : l10n.emptyDevicesHint;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.devices_rounded,
              size: 44,
              color: colors.mutedText.withValues(alpha: 0.7),
            ),
            const SizedBox(height: 12),
            Text(
              l10n.noOtherDevicesFound,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: colors.mutedText),
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.tonalIcon(
                  onPressed: onScan,
                  icon: const Icon(Icons.radar_rounded, size: 18),
                  label: Text(l10n.scanDevices),
                ),
                OutlinedButton.icon(
                  onPressed: onDirectConnect,
                  icon: const Icon(Icons.add_link_rounded, size: 18),
                  label: Text(l10n.directConnectIp),
                ),
                if (onOpenRadar != null)
                  TextButton(
                    onPressed: onOpenRadar,
                    child: Text(l10n.configureSubnets),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

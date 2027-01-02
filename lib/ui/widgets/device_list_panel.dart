import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../core/platform_bridge.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/model_l10n.dart';
import '../../models/device.dart';
import '../../services/discovery_service.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import 'direct_connect_dialog.dart';
import 'peer_context_menu.dart';
import 'ui_helpers.dart';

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
    final primaryIp = controller.localIps.isNotEmpty
        ? controller.localIps.first
        : l10n.noLanIpDetected;
    final endpointText = '$primaryIp:${controller.boundPort}';
    final extraIpCount = (controller.localIps.length - 1).clamp(0, 99);
    final endpointDisplay =
        extraIpCount > 0 ? '$endpointText (+$extraIpCount)' : endpointText;
    final deviceModel = controller.deviceModel;
    final endpointStyle = TextStyle(
      fontSize: 11.5,
      color: colors.mutedText,
      height: 1.2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 10, 10),
          child: Row(
            children: [
              SizedBox(
                width: 38,
                height: 38,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Image.asset(
                        'assets/images/zysend_logo.png',
                        width: 36,
                        height: 36,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) => Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            borderRadius: BorderRadius.circular(9),
                          ),
                          child: const Icon(
                            Icons.swap_horiz_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: controller.serverRunning
                              ? colors.onlineDot
                              : theme.colorScheme.error,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: Tooltip(
                              message: l10n.editNicknameTitle,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () => showEditSelfAliasDialog(
                                    context, controller),
                                child: Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 2),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          controller.settings.alias,
                                          style: const TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            height: 1.2,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        Icons.edit_outlined,
                                        size: 13.5,
                                        color: colors.mutedText,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ValueListenableBuilder<ScanState>(
                          valueListenable: controller.scanStateNotifier,
                          builder: (_, scan, _) => Tooltip(
                            message: scan.isScanning
                                ? l10n.stopScanning
                                : l10n.scanDevices,
                            child: Material(
                              color: theme.colorScheme.primary
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(9),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(9),
                                onTap: scan.isScanning
                                    ? controller.cancelScan
                                    : controller.startScan,
                                child: SizedBox(
                                  width: 30,
                                  height: 30,
                                  child: scan.isScanning
                                      ? Stack(
                                          alignment: Alignment.center,
                                          children: [
                                            RepaintBoundary(
                                              child: SizedBox(
                                                width: 22,
                                                height: 22,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                  color:
                                                      theme.colorScheme.primary,
                                                ),
                                              ),
                                            ),
                                            Icon(
                                              Icons.pause_rounded,
                                              size: 13,
                                              color: theme.colorScheme.primary,
                                            ),
                                          ],
                                        )
                                      : Icon(
                                          Icons.radar_rounded,
                                          size: 18,
                                          color: theme.colorScheme.primary,
                                        ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Tooltip(
                          message: l10n.directConnectIp,
                          child: Material(
                            color: colors.mutedSurface,
                            borderRadius: BorderRadius.circular(9),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: () async {
                                final peer = await showDirectConnectDialog(
                                    context, controller);
                                if (peer != null) {
                                  onSelectPeer(peer);
                                }
                              },
                              child: Container(
                                width: 30,
                                height: 30,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(9),
                                  border:
                                      Border.all(color: colors.surfaceBorder),
                                ),
                                child: Icon(
                                  Icons.add_link_rounded,
                                  size: 17,
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Tooltip(
                          message: l10n.settings,
                          child: Material(
                            color: Colors.transparent,
                            borderRadius: BorderRadius.circular(9),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(9),
                              onTap: onOpenSettings,
                              child: SizedBox(
                                width: 30,
                                height: 30,
                                child: Icon(
                                  Icons.settings_outlined,
                                  size: 19,
                                  color: colors.mutedText,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Tooltip(
                      message: l10n.copyLocalAddress,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => copyWithFeedback(
                          context,
                          endpointText,
                          l10n.localAddressCopied,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: AlignmentDirectional.centerStart,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (deviceModel.isNotEmpty) ...[
                                  ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 88),
                                    child: Text(
                                      deviceModel,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: colors.mutedText,
                                        height: 1.2,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  Text(
                                    ' · ',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: colors.mutedText,
                                      height: 1.2,
                                    ),
                                  ),
                                ],
                                Text(
                                  endpointDisplay,
                                  style: endpointStyle,
                                  maxLines: 1,
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.copy_rounded,
                                  size: 12,
                                  color:
                                      colors.mutedText.withValues(alpha: 0.8),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (controller.showFirewallWarningBanner ||
            controller.pendingShare != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (controller.showFirewallWarningBanner)
                  _FirewallWarningBanner(
                    isPublicProfile:
                        controller.firewallStatus?.isPublicProfile ?? false,
                    isBusy: controller.isConfiguringFirewall,
                    onAllow: controller.allowWindowsFirewall,
                    onDismiss: controller.dismissFirewallBanner,
                  ),
                if (controller.showFirewallWarningBanner &&
                    controller.pendingShare != null)
                  const SizedBox(height: 10),
                if (controller.pendingShare != null)
                  _PendingShareBanner(
                    payload: controller.pendingShare!,
                    onCancel: controller.clearPendingShare,
                  ),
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
                          isWhitelisted: controller.isPeerWhitelisted(peer.id),
                          waitingCount:
                              controller.waitingOnlineCountFor(peer.id),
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
              ValueListenableBuilder<ScanState>(
                valueListenable: controller.scanStateNotifier,
                builder: (_, scan, _) => scan.isScanning
                    ? Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: RepaintBoundary(
                            child: LinearProgressIndicator(
                              value: scan.total > 0 ? scan.progress : null,
                              minHeight: 2.5,
                              backgroundColor: Colors.transparent,
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ],
    );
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
                ? const RepaintBoundary(
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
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

class _PeerTile extends StatelessWidget {
  const _PeerTile({
    required this.peer,
    required this.selected,
    required this.isWhitelisted,
    required this.waitingCount,
    required this.onTap,
    required this.onShowContextMenu,
  });

  final PeerDevice peer;
  final bool selected;
  final bool isWhitelisted;
  final int waitingCount;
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
                        if (waitingCount > 0) ...[
                          const SizedBox(width: 6),
                          Tooltip(
                            message: l10n.waitingOnlineBadge(waitingCount),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.crossSubnetBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: colors.crossSubnetFg
                                      .withValues(alpha: 0.25),
                                ),
                              ),
                              child: Text(
                                '$waitingCount',
                                style: TextStyle(
                                  color: colors.crossSubnetFg,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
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

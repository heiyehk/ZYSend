import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/format_utils.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/model_l10n.dart';
import '../../models/app_settings.dart';
import '../../services/update_service.dart';
import '../../state/app_controller.dart';
import '../../theme/app_theme.dart';
import '../widgets/ui_helpers.dart';
import 'advanced_settings_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    this.onOpenRadar,
  });

  final AppController controller;
  final VoidCallback? onOpenRadar;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _checkingUpdate = false;

  @override
  void initState() {
    super.initState();
    unawaited(widget.controller.refreshCacheStats());
  }

  Future<void> _confirmClearCache(BuildContext context) async {
    final l10n = context.l10n;
    final controller = widget.controller;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.clearCacheTitle),
        content: Text(
          l10n.clearCacheConfirmBody(formatBytes(controller.cacheSizeBytes)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.clearCache),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await controller.clearCache();
    }
  }

  Future<void> _showLanguagePicker() async {
    final l10n = context.l10n;
    final currentCode = widget.controller.settings.localeCode;
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.settingLanguage),
        contentPadding: const EdgeInsets.only(top: 12, bottom: 8),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340, maxHeight: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: AppLocalizations.languageOptions.map((opt) {
                final selected = opt.code == currentCode ||
                    (opt.code == null &&
                        (currentCode == null || currentCode.isEmpty));
                final label = opt.code == null
                    ? l10n.languageSystem
                    : opt.label;
                return ListTile(
                  title: Text(label),
                  trailing: selected
                      ? Icon(
                          Icons.check_rounded,
                          color: Theme.of(ctx).colorScheme.primary,
                        )
                      : null,
                  onTap: () => Navigator.of(ctx).pop(opt.code ?? '__system__'),
                );
              }).toList(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
    if (picked == null) return;
    if (picked == '__system__') {
      await widget.controller.updateSettings(
        widget.controller.settings.copyWith(clearLocaleCode: true),
      );
    } else {
      await widget.controller.updateSettings(
        widget.controller.settings.copyWith(localeCode: picked),
      );
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final result = await widget.controller.checkForUpdates();
      if (!mounted) return;
      final l10n = context.l10n;
      switch (result.status) {
        case UpdateCheckStatus.upToDate:
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(l10n.upToDate(result.currentVersion)),
              duration: const Duration(seconds: 3),
            ),
          );
          break;
        case UpdateCheckStatus.error:
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                l10n.updateCheckFailed(result.errorMessage ?? 'unknown'),
              ),
              duration: const Duration(seconds: 3),
            ),
          );
          break;
        case UpdateCheckStatus.updateAvailable:
          final latest = result.latestVersion ?? result.currentVersion;
          final url = result.releaseUrl ?? UpdateService.releasesUrl;
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(l10n.updateAvailableTitle(latest)),
              content: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.updateAvailableBody(result.currentVersion, latest),
                      style: const TextStyle(height: 1.5),
                    ),
                    if (result.releaseNotes != null &&
                        result.releaseNotes!.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: SingleChildScrollView(
                          child: Text(
                            result.releaseNotes!,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: context.zyColors.mutedText,
                              height: 1.45,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: Text(l10n.close),
                ),
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    widget.controller.platformBridge.openUrl(url);
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: Text(l10n.goToDownload),
                ),
              ],
            ),
          );
          break;
      }
    } finally {
      if (mounted) {
        setState(() => _checkingUpdate = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final overlay = systemOverlayStyleFor(context);

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final l10n = context.l10n;
        final colors = context.zyColors;
        final controller = widget.controller;
        final fw = controller.firewallStatus;
        final fwAllowed = fw?.allowed ?? false;

        final aliasSubtitle = [
          controller.settings.alias,
          if (controller.deviceModel.isNotEmpty &&
              controller.deviceModel != controller.settings.alias)
            controller.deviceModel,
        ].join(' · ');

        final subnetSubtitle = controller.settings.customSubnets.isNotEmpty
            ? '${controller.settings.autoScanAdjacentSubnets ? l10n.subnetAutoPrefix : ''}${l10n.subnetConfigured(controller.settings.customSubnets.length)}'
            : (controller.settings.autoScanAdjacentSubnets
                ? l10n.subnetAutoAdjacent
                : l10n.subnetLocalOnly);

        final fwSubtitle = fw == null
            ? l10n.firewallUnknownSubtitle
            : (fwAllowed
                ? l10n.firewallAllowedSubtitle
                : (fw.isPublicProfile
                    ? l10n.firewallPublicSubtitle
                    : l10n.firewallBlockedSubtitle));

        return DesktopEscapePopScope(
          child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: Scaffold(
            appBar: AppBar(title: Text(l10n.settings)),
            body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Card 1: General settings
                  Card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // 1. Device nickname
                        ListTile(
                          leading: Icon(
                            Icons.badge_outlined,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.settingNickname),
                          subtitle: Text(
                            aliasSubtitle,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                          ),
                          trailing: TextButton(
                            onPressed: () => showEditSelfAliasDialog(
                              context,
                              controller,
                              showUpdatedToast: true,
                            ),
                            child: Text(l10n.edit),
                          ),
                        ),
                        const Divider(),
                        // 2. Appearance theme
                        _ResponsiveSettingRow(
                          icon: Icons.palette_outlined,
                          title: l10n.settingTheme,
                          subtitle: l10n.settingThemeSubtitle,
                          trailing: SegmentedButton<ThemeMode>(
                            showSelectedIcon: false,
                            segments: [
                              ButtonSegment(
                                value: ThemeMode.system,
                                label: Text(l10n.themeSystem),
                                icon: const Icon(
                                  Icons.brightness_auto_rounded,
                                  size: 16,
                                ),
                              ),
                              ButtonSegment(
                                value: ThemeMode.light,
                                label: Text(l10n.themeLight),
                                icon: const Icon(
                                  Icons.light_mode_outlined,
                                  size: 16,
                                ),
                              ),
                              ButtonSegment(
                                value: ThemeMode.dark,
                                label: Text(l10n.themeDark),
                                icon: const Icon(
                                  Icons.dark_mode_outlined,
                                  size: 16,
                                ),
                              ),
                            ],
                            selected: {controller.settings.themeMode},
                            onSelectionChanged: (selection) {
                              controller.updateSettings(
                                controller.settings
                                    .copyWith(themeMode: selection.first),
                              );
                            },
                          ),
                        ),
                        const Divider(),
                        // 3. Language selector
                        ListTile(
                          leading: Icon(
                            Icons.translate_rounded,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.settingLanguage),
                          subtitle: Text(
                            AppLocalizations.nativeLanguageLabel(
                              controller.settings.localeCode,
                              l10n,
                            ),
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: colors.mutedText,
                          ),
                          onTap: _showLanguagePicker,
                        ),
                        const Divider(),
                        // 4. Receive policy
                        _ResponsiveSettingRow(
                          icon: Icons.inbox_outlined,
                          title: l10n.settingReceiveMode,
                          subtitle: controller.settings.receiveMode
                              .localizedDescription(l10n),
                          trailing: SegmentedButton<ReceiveMode>(
                            showSelectedIcon: false,
                            segments: [
                              ButtonSegment(
                                value: ReceiveMode.whitelist,
                                label: Text(l10n.receiveWhitelistLabel),
                                icon: const Icon(
                                  Icons.verified_user_outlined,
                                  size: 16,
                                ),
                              ),
                              ButtonSegment(
                                value: ReceiveMode.autoAccept,
                                label: Text(l10n.receiveAutoLabel),
                                icon: const Icon(
                                  Icons.download_done_rounded,
                                  size: 16,
                                ),
                              ),
                            ],
                            selected: {controller.settings.receiveMode},
                            onSelectionChanged: (selection) {
                              controller.setReceiveMode(selection.first);
                            },
                          ),
                          footer: controller
                                  .settings.whitelistedPeerIds.isEmpty
                              ? null
                              : Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      l10n.whitelistedDevicesCount(
                                        controller
                                            .settings.whitelistedPeerIds.length,
                                      ),
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: colors.mutedText,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: controller
                                          .settings.whitelistedPeerIds
                                          .map((peerId) {
                                        final peer =
                                            controller.peerById(peerId);
                                        final name = peer?.displayName ??
                                            controller.settings
                                                .whitelistedPeerNames[peerId] ??
                                            (peerId.length > 8
                                                ? peerId.substring(0, 8)
                                                : peerId);
                                        return InputChip(
                                          avatar: Icon(
                                            Icons.verified_user_rounded,
                                            size: 15,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .primary,
                                          ),
                                          label: Text(name),
                                          onDeleted: () => controller
                                              .setPeerWhitelisted(
                                            peerId,
                                            false,
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ],
                                ),
                        ),
                        const Divider(),
                        // 5. Save directory
                        ListTile(
                          leading: Icon(
                            Icons.folder_outlined,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.settingSaveLocation),
                          subtitle: Text(
                            controller.platformBridge.isAndroid
                                ? l10n.androidDownloadsPath
                                : controller.saveDirectoryPath,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: controller.platformBridge.isDesktop
                              ? Wrap(
                                  spacing: 4,
                                  children: [
                                    TextButton(
                                      onPressed: () =>
                                          controller.chooseSaveDirectory(),
                                      child: Text(l10n.change),
                                    ),
                                    TextButton(
                                      onPressed: () => controller.platformBridge
                                          .openDirectory(
                                        controller.saveDirectoryPath,
                                      ),
                                      child: Text(l10n.open),
                                    ),
                                  ],
                                )
                              : null,
                        ),
                        const Divider(),
                        // 6. Cache management
                        ListTile(
                          leading: Icon(
                            Icons.cleaning_services_outlined,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.settingCache),
                          subtitle: Text(
                            controller.cacheSizeBytes > 0
                                ? l10n.cacheSizeSummary(
                                    formatBytes(controller.cacheSizeBytes),
                                    controller.cacheFileCount,
                                  )
                                : l10n.cacheEmptySummary,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: TextButton(
                            onPressed: (controller.cacheSizeBytes == 0 ||
                                    controller.isClearingCache)
                                ? null
                                : () => _confirmClearCache(context),
                            child: Text(l10n.clearCache),
                          ),
                        ),
                        const Divider(),
                        // 7. Cross-subnet scan
                        ListTile(
                          leading: Icon(
                            Icons.radar_rounded,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.settingCrossSubnet),
                          subtitle: Text(
                            subnetSubtitle,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: colors.mutedText,
                          ),
                          onTap: widget.onOpenRadar,
                        ),
                        const Divider(),
                        // 7. Advanced settings
                        ListTile(
                          leading: Icon(
                            Icons.tune_rounded,
                            size: 22,
                            color: colors.mutedText,
                          ),
                          title: Text(l10n.advancedSettingsTitle),
                          subtitle: Text(
                            l10n.advancedSettingsSubtitle,
                            style: TextStyle(
                              fontSize: 13,
                              color: colors.mutedText,
                            ),
                          ),
                          trailing: Icon(
                            Icons.chevron_right_rounded,
                            color: colors.mutedText,
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => AdvancedSettingsPage(
                                  controller: controller,
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  // Card 2: Desktop Tray & Windows Integration
                  if (controller.platformBridge.isDesktop) ...[
                    const SizedBox(height: 12),
                    Card(
                      child: Column(
                        children: [
                          SwitchListTile(
                            secondary: Icon(
                              Icons.web_asset_outlined,
                              size: 22,
                              color: colors.mutedText,
                            ),
                            value: controller.settings.minimizeToTrayOnClose,
                            onChanged: (val) => controller.updateSettings(
                              controller.settings
                                  .copyWith(minimizeToTrayOnClose: val),
                            ),
                            title: Text(l10n.settingMinimizeToTray),
                            subtitle: Text(
                              l10n.settingMinimizeToTraySubtitle,
                              style: TextStyle(
                                fontSize: 13,
                                color: colors.mutedText,
                              ),
                            ),
                          ),
                          if (controller.platformBridge.isWindows) ...[
                            const Divider(),
                            SwitchListTile(
                              secondary: Icon(
                                Icons.shortcut_rounded,
                                size: 22,
                                color: colors.mutedText,
                              ),
                              value: controller.windowsSendToEnabled,
                              onChanged: (val) =>
                                  controller.setWindowsSendToEnabled(val),
                              title: Text(l10n.sendToMenuTitle),
                              subtitle: Text(
                                l10n.sendToMenuSubtitle,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.mutedText,
                                ),
                              ),
                            ),
                            const Divider(),
                            ListTile(
                              leading: Icon(
                                fwAllowed
                                    ? Icons.verified_user_rounded
                                    : Icons.gpp_maybe_outlined,
                                color: fwAllowed
                                    ? colors.onlineDot
                                    : colors.crossSubnetFg,
                              ),
                              title: Text(l10n.firewallTitle),
                              subtitle: Text(
                                fwSubtitle,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: colors.mutedText,
                                ),
                              ),
                              trailing: fwAllowed
                                  ? IconButton(
                                      tooltip: l10n.recheckFirewall,
                                      onPressed: () => controller
                                          .refreshWindowsFirewallStatus(),
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 20,
                                      ),
                                    )
                                  : FilledButton.tonal(
                                      onPressed: controller.isConfiguringFirewall
                                          ? null
                                          : controller.allowWindowsFirewall,
                                      child: controller.isConfiguringFirewall
                                          ? const RepaintBoundary(
                                              child: SizedBox(
                                                width: 14,
                                                height: 14,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                ),
                                              ),
                                            )
                                          : Text(l10n.allowOneClick),
                                    ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  // Footer: version + update button, GitHub link, copyright
                  Column(
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.asset(
                                  'assets/images/zysend_logo.png',
                                  width: 24,
                                  height: 24,
                                  filterQuality: FilterQuality.medium,
                                  errorBuilder: (_, _, _) => Icon(
                                    Icons.swap_horiz_rounded,
                                    size: 20,
                                    color: colors.mutedText,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'ZYSend v${AppController.appVersion}',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(context).colorScheme.onSurface,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 32),
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              textStyle: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                              side: BorderSide(color: colors.surfaceBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            onPressed:
                                _checkingUpdate ? null : _checkForUpdates,
                            icon: _checkingUpdate
                                ? const RepaintBoundary(
                                    child: SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    ),
                                  )
                                : const Icon(Icons.system_update_alt_rounded,
                                    size: 14),
                            label: Text(
                              _checkingUpdate
                                  ? l10n.checkingUpdates
                                  : l10n.checkForUpdates,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        l10n.openSourceNotice,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          color: colors.mutedText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => controller.platformBridge
                            .openUrl(UpdateService.repoUrl),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.code_rounded,
                                size: 14,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 5),
                              Text(
                                l10n.githubRepoLabel,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.open_in_new_rounded,
                                size: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .primary
                                    .withValues(alpha: 0.8),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.copyrightLine,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.mutedText,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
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

class _ResponsiveSettingRow extends StatelessWidget {
  const _ResponsiveSettingRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
    this.footer,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget trailing;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final colors = context.zyColors;
    final labelBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w400,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          subtitle,
          style: TextStyle(
            fontSize: 13,
            color: colors.mutedText,
          ),
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 560;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (isWide)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(icon, size: 22, color: colors.mutedText),
                    const SizedBox(width: 16),
                    Expanded(child: labelBlock),
                    const SizedBox(width: 16),
                    trailing,
                  ],
                )
              else ...[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(icon, size: 22, color: colors.mutedText),
                    ),
                    const SizedBox(width: 16),
                    Expanded(child: labelBlock),
                  ],
                ),
                const SizedBox(height: 10),
                trailing,
              ],
              if (footer != null) ...[
                const SizedBox(height: 10),
                Padding(
                  padding: EdgeInsets.only(left: isWide ? 38 : 0),
                  child: footer!,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

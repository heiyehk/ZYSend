import '../models/app_settings.dart';
import '../models/device.dart';
import 'app_localizations.dart';

extension DiscoverySourceL10n on DiscoverySource {
  String localizedLabel(AppLocalizations l10n) => switch (this) {
        DiscoverySource.multicast ||
        DiscoverySource.subnetScan =>
          l10n.sourceSameSubnet,
        DiscoverySource.crossSubnet => l10n.sourceCrossSubnet,
        DiscoverySource.manual => l10n.sourceManual,
        DiscoverySource.inbound => l10n.sourceInbound,
      };
}

extension ReceiveModeL10n on ReceiveMode {
  String localizedLabel(AppLocalizations l10n) => switch (this) {
        ReceiveMode.ask => l10n.receiveAskLabel,
        ReceiveMode.whitelist => l10n.receiveWhitelistLabel,
        ReceiveMode.autoAccept => l10n.receiveAutoLabel,
      };

  String localizedDescription(AppLocalizations l10n) => switch (this) {
        ReceiveMode.ask => l10n.receiveAskDesc,
        ReceiveMode.whitelist => l10n.receiveWhitelistDesc,
        ReceiveMode.autoAccept => l10n.receiveAutoDesc,
      };
}

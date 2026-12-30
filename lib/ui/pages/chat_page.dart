import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../widgets/chat_pane.dart';

class ChatPage extends StatelessWidget {
  const ChatPage({
    super.key,
    required this.controller,
    required this.peerId,
  });

  final AppController controller;
  final String peerId;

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
      listenable: controller,
      builder: (context, _) {
        final peer = controller.sortedPeers
            .where((p) => p.id == peerId)
            .firstOrNull;
        if (peer == null) {
          return AnnotatedRegion<SystemUiOverlayStyle>(
            value: overlay,
            child: Scaffold(
              appBar: AppBar(title: Text(context.l10n.chatTitle)),
              body: Center(child: Text(context.l10n.deviceRemoved)),
            ),
          );
        }
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlay,
          child: Scaffold(
            body: Column(
              children: [
                ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: SizedBox(
                    width: double.infinity,
                    height: MediaQuery.paddingOf(context).top,
                  ),
                ),
                Expanded(
                  child: ChatPane(
                    controller: controller,
                    peer: peer,
                    showBackButton: true,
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

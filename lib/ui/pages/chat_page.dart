import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../widgets/chat_pane.dart';
import '../widgets/ui_helpers.dart';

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
    final overlay = systemOverlayStyleFor(context);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final peer = controller.peerById(peerId);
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

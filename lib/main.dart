import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/app_localizations.dart';
import 'state/app_controller.dart';
import 'theme/app_theme.dart';
import 'ui/home_shell.dart';

void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid || Platform.isIOS) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  final controller = AppController();
  controller.init(initialSharedPaths: args);
  runApp(ZYSendApp(controller: controller));
}

class ZYSendApp extends StatelessWidget {
  const ZYSendApp({
    super.key,
    required this.controller,
  });

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.appThemeLocaleNotifier,
      builder: (context, _) {
        final cfg = controller.appThemeLocaleNotifier.value;
        return MaterialApp(
          title: 'ZYSend',
          debugShowCheckedModeBanner: false,
          locale: cfg.locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: cfg.themeMode,
          home: HomeShell(controller: controller),
        );
      },
    );
  }
}

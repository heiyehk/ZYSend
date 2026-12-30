import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/device_names.dart';
import 'package:zysend/l10n/app_localizations.dart';

void main() {
  test('all 11 supported locales contain every English key with non-empty text',
      () {
    final enTable = AppLocalizations.allTables['en']!;
    expect(AppLocalizations.supportedLocales.length, 11);
    expect(AppLocalizations.allTables.length, 11);

    for (final entry in AppLocalizations.allTables.entries) {
      final code = entry.key;
      final table = entry.value;
      final missing = enTable.keys.where((k) => !table.containsKey(k)).toList();
      final empty = table.entries
          .where((e) => e.value.trim().isEmpty)
          .map((e) => e.key)
          .toList();
      expect(missing, isEmpty, reason: 'Locale $code is missing keys: $missing');
      expect(empty, isEmpty, reason: 'Locale $code has empty keys: $empty');
    }
  });

  test('AppLocalizations resolves Traditional Chinese and RTL Arabic correctly',
      () {
    expect(
      AppLocalizations.codeForLocale(
        const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      ),
      'zh_Hant',
    );
    expect(
      AppLocalizations.codeForLocale(const Locale('zh', 'TW')),
      'zh_Hant',
    );
    expect(
      AppLocalizations.codeForLocale(const Locale('zh', 'CN')),
      'zh',
    );
    expect(
      AppLocalizations.forLocale(const Locale('ar')).settings,
      'الإعدادات',
    );
    expect(
      AppLocalizations.forLocale(const Locale('ja')).settings,
      '設定',
    );
    expect(
      AppLocalizations.forLocale(const Locale('en')).settings,
      'Settings',
    );
  });

  test('generateFriendlyDeviceAlias produces poetic non-empty names per locale',
      () {
    for (final locale in AppLocalizations.supportedLocales) {
      final results = <String>{};
      final rng = Random(12345);
      for (var i = 0; i < 8; i++) {
        final name = generateFriendlyDeviceAlias(random: rng, locale: locale);
        expect(name.trim().isNotEmpty, isTrue);
        results.add(name);
      }
      expect(
        results.length > 1,
        isTrue,
        reason: 'Expected varied aliases for locale $locale',
      );
    }
  });
}

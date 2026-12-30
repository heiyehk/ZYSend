import 'dart:io';

import 'package:flutter/material.dart';

@immutable
class ZYSendColors extends ThemeExtension<ZYSendColors> {
  const ZYSendColors({
    required this.surfaceBorder,
    required this.mutedSurface,
    required this.mutedText,
    required this.outgoingBubble,
    required this.onOutgoingBubble,
    required this.incomingBubble,
    required this.onIncomingBubble,
    required this.onlineDot,
    required this.offlineDot,
    required this.crossSubnetBg,
    required this.crossSubnetFg,
    required this.sameSubnetBg,
    required this.sameSubnetFg,
    required this.inboundBg,
    required this.inboundFg,
    required this.manualBg,
    required this.manualFg,
  });

  final Color surfaceBorder;
  final Color mutedSurface;
  final Color mutedText;
  final Color outgoingBubble;
  final Color onOutgoingBubble;
  final Color incomingBubble;
  final Color onIncomingBubble;
  final Color onlineDot;
  final Color offlineDot;
  final Color crossSubnetBg;
  final Color crossSubnetFg;
  final Color sameSubnetBg;
  final Color sameSubnetFg;
  final Color inboundBg;
  final Color inboundFg;
  final Color manualBg;
  final Color manualFg;

  static const light = ZYSendColors(
    surfaceBorder: Color(0xFFE2E8F0),
    mutedSurface: Color(0xFFF1F5F9),
    mutedText: Color(0xFF475569),
    outgoingBubble: Color(0xFF2563EB),
    onOutgoingBubble: Color(0xFFFFFFFF),
    incomingBubble: Color(0xFFFFFFFF),
    onIncomingBubble: Color(0xFF0F172A),
    onlineDot: Color(0xFF16A34A),
    offlineDot: Color(0xFF94A3B8),
    crossSubnetBg: Color(0xFFFEF3C7),
    crossSubnetFg: Color(0xFF92400E),
    sameSubnetBg: Color(0xFFDBEAFE),
    sameSubnetFg: Color(0xFF1E40AF),
    inboundBg: Color(0xFFDCFCE7),
    inboundFg: Color(0xFF166534),
    manualBg: Color(0xFFE2E8F0),
    manualFg: Color(0xFF334155),
  );

  static const dark = ZYSendColors(
    surfaceBorder: Color(0xFF1F2937),
    mutedSurface: Color(0xFF162032),
    mutedText: Color(0xFF94A3B8),
    outgoingBubble: Color(0xFF2563EB),
    onOutgoingBubble: Color(0xFFFFFFFF),
    incomingBubble: Color(0xFF1E293B),
    onIncomingBubble: Color(0xFFF8FAFC),
    onlineDot: Color(0xFF22C55E),
    offlineDot: Color(0xFF64748B),
    crossSubnetBg: Color(0xFF451A03),
    crossSubnetFg: Color(0xFFFCD34D),
    sameSubnetBg: Color(0xFF172554),
    sameSubnetFg: Color(0xFF93C5FD),
    inboundBg: Color(0xFF052E16),
    inboundFg: Color(0xFF86EFAC),
    manualBg: Color(0xFF334155),
    manualFg: Color(0xFFE2E8F0),
  );

  @override
  ZYSendColors copyWith({
    Color? surfaceBorder,
    Color? mutedSurface,
    Color? mutedText,
    Color? outgoingBubble,
    Color? onOutgoingBubble,
    Color? incomingBubble,
    Color? onIncomingBubble,
    Color? onlineDot,
    Color? offlineDot,
    Color? crossSubnetBg,
    Color? crossSubnetFg,
    Color? sameSubnetBg,
    Color? sameSubnetFg,
    Color? inboundBg,
    Color? inboundFg,
    Color? manualBg,
    Color? manualFg,
  }) {
    return ZYSendColors(
      surfaceBorder: surfaceBorder ?? this.surfaceBorder,
      mutedSurface: mutedSurface ?? this.mutedSurface,
      mutedText: mutedText ?? this.mutedText,
      outgoingBubble: outgoingBubble ?? this.outgoingBubble,
      onOutgoingBubble: onOutgoingBubble ?? this.onOutgoingBubble,
      incomingBubble: incomingBubble ?? this.incomingBubble,
      onIncomingBubble: onIncomingBubble ?? this.onIncomingBubble,
      onlineDot: onlineDot ?? this.onlineDot,
      offlineDot: offlineDot ?? this.offlineDot,
      crossSubnetBg: crossSubnetBg ?? this.crossSubnetBg,
      crossSubnetFg: crossSubnetFg ?? this.crossSubnetFg,
      sameSubnetBg: sameSubnetBg ?? this.sameSubnetBg,
      sameSubnetFg: sameSubnetFg ?? this.sameSubnetFg,
      inboundBg: inboundBg ?? this.inboundBg,
      inboundFg: inboundFg ?? this.inboundFg,
      manualBg: manualBg ?? this.manualBg,
      manualFg: manualFg ?? this.manualFg,
    );
  }

  @override
  ZYSendColors lerp(ThemeExtension<ZYSendColors>? other, double t) {
    if (other is! ZYSendColors) return this;
    return ZYSendColors(
      surfaceBorder: Color.lerp(surfaceBorder, other.surfaceBorder, t)!,
      mutedSurface: Color.lerp(mutedSurface, other.mutedSurface, t)!,
      mutedText: Color.lerp(mutedText, other.mutedText, t)!,
      outgoingBubble: Color.lerp(outgoingBubble, other.outgoingBubble, t)!,
      onOutgoingBubble:
          Color.lerp(onOutgoingBubble, other.onOutgoingBubble, t)!,
      incomingBubble: Color.lerp(incomingBubble, other.incomingBubble, t)!,
      onIncomingBubble:
          Color.lerp(onIncomingBubble, other.onIncomingBubble, t)!,
      onlineDot: Color.lerp(onlineDot, other.onlineDot, t)!,
      offlineDot: Color.lerp(offlineDot, other.offlineDot, t)!,
      crossSubnetBg: Color.lerp(crossSubnetBg, other.crossSubnetBg, t)!,
      crossSubnetFg: Color.lerp(crossSubnetFg, other.crossSubnetFg, t)!,
      sameSubnetBg: Color.lerp(sameSubnetBg, other.sameSubnetBg, t)!,
      sameSubnetFg: Color.lerp(sameSubnetFg, other.sameSubnetFg, t)!,
      inboundBg: Color.lerp(inboundBg, other.inboundBg, t)!,
      inboundFg: Color.lerp(inboundFg, other.inboundFg, t)!,
      manualBg: Color.lerp(manualBg, other.manualBg, t)!,
      manualFg: Color.lerp(manualFg, other.manualFg, t)!,
    );
  }
}

extension ZYSendThemeContext on BuildContext {
  ZYSendColors get zyColors =>
      Theme.of(this).extension<ZYSendColors>() ?? ZYSendColors.light;
}

class AppTheme {
  static ThemeData get light => _build(
        brightness: Brightness.light,
        primary: const Color(0xFF2563EB),
        onPrimary: const Color(0xFFFFFFFF),
        secondary: const Color(0xFFD97706),
        scaffoldBg: const Color(0xFFF8FAFC),
        surface: const Color(0xFFFFFFFF),
        onSurface: const Color(0xFF0F172A),
        error: const Color(0xFFDC2626),
        zyColors: ZYSendColors.light,
      );

  static ThemeData get dark => _build(
        brightness: Brightness.dark,
        primary: const Color(0xFF3B82F6),
        onPrimary: const Color(0xFFFFFFFF),
        secondary: const Color(0xFFF59E0B),
        scaffoldBg: const Color(0xFF0B1120),
        surface: const Color(0xFF111827),
        onSurface: const Color(0xFFF8FAFC),
        error: const Color(0xFFEF4444),
        zyColors: ZYSendColors.dark,
      );

  static ThemeData _build({
    required Brightness brightness,
    required Color primary,
    required Color onPrimary,
    required Color secondary,
    required Color scaffoldBg,
    required Color surface,
    required Color onSurface,
    required Color error,
    required ZYSendColors zyColors,
  }) {
    final scheme = ColorScheme(
      brightness: brightness,
      primary: primary,
      onPrimary: onPrimary,
      secondary: secondary,
      onSecondary: brightness == Brightness.light
          ? const Color(0xFFFFFFFF)
          : const Color(0xFF0B1120),
      secondaryContainer: primary.withValues(
        alpha: brightness == Brightness.dark ? 0.24 : 0.12,
      ),
      onSecondaryContainer: primary,
      error: error,
      onError: const Color(0xFFFFFFFF),
      surface: surface,
      onSurface: onSurface,
      onSurfaceVariant: zyColors.mutedText,
      surfaceContainerHighest: zyColors.mutedSurface,
      outline: zyColors.surfaceBorder,
    );

    final windowsFont = Platform.isWindows ? 'Microsoft YaHei UI' : null;
    final windowsFallback = Platform.isWindows
        ? const <String>['Microsoft YaHei', 'Segoe UI', 'SimHei']
        : null;

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldBg,
      fontFamily: windowsFont,
      fontFamilyFallback: windowsFallback,
      extensions: [zyColors],
      appBarTheme: AppBarTheme(
        backgroundColor: surface,
        foregroundColor: onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: zyColors.surfaceBorder),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: zyColors.surfaceBorder,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: zyColors.mutedSurface,
        isDense: true,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: zyColors.surfaceBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: zyColors.surfaceBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: primary, width: 1.5),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected) ? primary : surface;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected) ? onPrimary : onSurface;
          }),
          iconColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected)
                ? onPrimary
                : zyColors.mutedText;
          }),
          side: WidgetStatePropertyAll(
            BorderSide(color: zyColors.surfaceBorder),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
          maximumSize: const WidgetStatePropertyAll(Size(double.infinity, 36)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 12),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          textStyle: WidgetStatePropertyAll(
            TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              fontFamily: windowsFont,
              fontFamilyFallback: windowsFallback,
            ),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: zyColors.mutedSurface,
        side: BorderSide(color: zyColors.surfaceBorder),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: TextStyle(
          fontSize: 12,
          color: onSurface,
          fontFamily: windowsFont,
          fontFamilyFallback: windowsFallback,
        ),
      ),
    );
  }
}

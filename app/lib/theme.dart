import 'package:flutter/material.dart';

/// Apple-style look (apple-design skill): grouped grey canvas, white cards, restrained colour,
/// size-specific tracking, instant press feedback, and page motion that leaves the way it came.

// Apple system colours (light, dark).
const systemGreen = (Color(0xFF34C759), Color(0xFF30D158));
const systemOrange = (Color(0xFFFF9500), Color(0xFFFF9F0A));
const systemRed = (Color(0xFFFF3B30), Color(0xFFFF453A));
const _tint = (Color(0xFF00A3A3), Color(0xFF2FD3D3)); // Scanophy teal, tuned for both modes

Color adaptive((Color, Color) c, BuildContext context) => Theme.of(context).brightness == Brightness.dark ? c.$2 : c.$1;

ThemeData buildTheme(Brightness b, {bool highContrast = false}) {
  final dark = b == Brightness.dark;
  final canvas = dark ? Colors.black : const Color(0xFFF2F2F7); // grouped background
  final card = dark ? const Color(0xFF1C1C1E) : Colors.white;
  final field = dark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA); // systemGray5: visible on canvas and on cards
  final label = dark ? Colors.white : Colors.black;
  // Increase Contrast: solid secondary text and defined borders instead of faint translucent greys.
  final secondary = highContrast
      ? (dark ? const Color(0xFFEBEBF5) : const Color(0xFF3C3C43))
      : (dark ? const Color(0x99EBEBF5) : const Color(0x993C3C43));
  final hairline = highContrast
      ? (dark ? const Color(0xFF8E8E93) : const Color(0xFF6C6C70))
      : (dark ? const Color(0xFF38383A) : const Color(0xFFC6C6C8));
  final tint = dark ? _tint.$2 : _tint.$1;
  final scheme = ColorScheme.fromSeed(seedColor: tint, brightness: b).copyWith(
    primary: tint,
    onPrimary: Colors.white,
    surface: card,
    onSurface: label,
    onSurfaceVariant: secondary,
    surfaceContainerHighest: field,
    outline: secondary,
    outlineVariant: hairline,
    error: dark ? systemRed.$2 : systemRed.$1,
    errorContainer: dark ? const Color(0xFF3A1D1B) : const Color(0xFFFFE5E3),
  );

  // Tracking tightens as size grows; leading loosens as size shrinks.
  final base = (dark ? Typography.material2021().white : Typography.material2021().black);
  TextStyle? t(TextStyle? s, double tracking, double height, FontWeight w) =>
      s?.copyWith(letterSpacing: tracking, height: height, fontWeight: w, color: label);
  final text = base.copyWith(
    displayLarge: t(base.displayLarge, -1.2, 1.05, FontWeight.w700),
    displayMedium: t(base.displayMedium, -1.0, 1.05, FontWeight.w700),
    displaySmall: t(base.displaySmall, -0.6, 1.1, FontWeight.w700),
    headlineLarge: t(base.headlineLarge, -0.5, 1.15, FontWeight.w700),
    headlineMedium: t(base.headlineMedium, -0.4, 1.2, FontWeight.w700),
    headlineSmall: t(base.headlineSmall, -0.3, 1.25, FontWeight.w600),
    titleLarge: t(base.titleLarge, -0.2, 1.3, FontWeight.w600),
    titleMedium: t(base.titleMedium, -0.1, 1.35, FontWeight.w600),
    titleSmall: t(base.titleSmall, 0, 1.35, FontWeight.w600),
    bodyLarge: t(base.bodyLarge, 0, 1.45, FontWeight.w400),
    bodyMedium: t(base.bodyMedium, 0, 1.45, FontWeight.w400),
    bodySmall: base.bodySmall?.copyWith(letterSpacing: 0.1, height: 1.4, color: secondary),
    labelLarge: t(base.labelLarge, 0, 1.2, FontWeight.w600),
    labelMedium: base.labelMedium?.copyWith(letterSpacing: 0.1, color: secondary, fontWeight: FontWeight.w500),
  );

  final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  final pad = const EdgeInsets.symmetric(horizontal: 20, vertical: 14);
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: canvas,
    textTheme: text,
    // Feedback on press, instantly: a highlight instead of a slow ripple.
    splashFactory: NoSplash.splashFactory,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: canvas,
      foregroundColor: label,
      elevation: 0,
      scrolledUnderElevation: 0.5,
      surfaceTintColor: Colors.transparent,
      shadowColor: scheme.outlineVariant,
      centerTitle: false,
      titleTextStyle: text.titleLarge,
    ),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      color: card,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: highContrast ? BorderSide(color: hairline) : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: field,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: tint, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.error),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      labelStyle: TextStyle(color: secondary),
      floatingLabelStyle: TextStyle(color: tint, fontWeight: FontWeight.w600),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: rounded, padding: pad, elevation: 0),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: rounded,
        padding: pad,
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: rounded)),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        shape: rounded,
        side: BorderSide(color: scheme.outlineVariant),
        selectedBackgroundColor: tint,
        selectedForegroundColor: Colors.white,
      ),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: BorderSide.none,
      backgroundColor: field,
      selectedColor: tint.withValues(alpha: 0.18),
      labelStyle: TextStyle(color: label, fontWeight: FontWeight.w500),
    ),
    listTileTheme: ListTileThemeData(shape: rounded),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 0.5, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: card.withValues(alpha: 0.94),
      surfaceTintColor: Colors.transparent,
      indicatorColor: tint.withValues(alpha: 0.15),
    ),
    navigationRailTheme: NavigationRailThemeData(backgroundColor: canvas, indicatorColor: tint.withValues(alpha: 0.15)),
    tabBarTheme: TabBarThemeData(dividerColor: Colors.transparent, labelColor: tint, indicatorColor: tint),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: rounded),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: tint, linearTrackColor: field, circularTrackColor: field),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _Slide(),
        TargetPlatform.iOS: _Slide(),
        TargetPlatform.windows: _Slide(),
        TargetPlatform.macOS: _Slide(),
        TargetPlatform.linux: _Slide(),
        TargetPlatform.fuchsia: _Slide(),
      },
    ),
  );
}

/// Pages enter from the right and leave to the right (spatial consistency), following back-swipes 1:1.
/// With reduced motion requested, a short cross-fade instead.
class _Slide extends PageTransitionsBuilder {
  const _Slide();

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> a, Animation<double> b, Widget child) {
    if (MediaQuery.of(context).disableAnimations) return FadeTransition(opacity: a, child: child);
    return const CupertinoPageTransitionsBuilder().buildTransitions(route, context, a, b, child);
  }
}

import 'package:material_ui/material_ui.dart';

/// Colores de NC Energy: negro con amarillo dorado suave (no encandila).
abstract final class NcColors {
  static const black = Color(0xFF000000);
  static const bg = Color(0xFF0B0B0C);
  static const surface = Color(0xFF17181A);
  static const surfaceHigh = Color(0xFF202124);
  static const line = Color(0xFF2A2C30);
  static const gold = Color(0xFFE2B84A);
  static const goldSoft = Color(0xFFE8C976);
  static const goldDim = Color(0xFF2A2412);
  static const onGold = Color(0xFF17130A);
  static const text = Color(0xFFECEAE4);
  static const muted = Color(0xFFA3A6AB);
  static const ok = Color(0xFF7BE08E);
  static const error = Color(0xFFFF7A6B);
}

/// Color de las carpetas (el mismo amarillo de la marca).
const kFolderYellow = NcColors.gold;

ThemeData buildTheme() {
  const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: NcColors.gold,
    onPrimary: NcColors.onGold,
    primaryContainer: NcColors.goldDim,
    onPrimaryContainer: NcColors.goldSoft,
    secondary: NcColors.goldSoft,
    onSecondary: NcColors.onGold,
    secondaryContainer: NcColors.goldDim,
    onSecondaryContainer: NcColors.goldSoft,
    tertiary: NcColors.goldSoft,
    onTertiary: NcColors.onGold,
    tertiaryContainer: NcColors.goldDim,
    onTertiaryContainer: NcColors.goldSoft,
    error: NcColors.error,
    onError: NcColors.onGold,
    surface: NcColors.bg,
    onSurface: NcColors.text,
    onSurfaceVariant: NcColors.muted,
    surfaceContainerLowest: NcColors.black,
    surfaceContainerLow: NcColors.surface,
    surfaceContainer: NcColors.surface,
    surfaceContainerHigh: NcColors.surfaceHigh,
    surfaceContainerHighest: NcColors.surfaceHigh,
    outline: NcColors.muted,
    outlineVariant: NcColors.line,
    inverseSurface: NcColors.text,
    onInverseSurface: NcColors.bg,
    inversePrimary: NcColors.onGold,
  );
  final shape16 = RoundedRectangleBorder(borderRadius: BorderRadius.circular(16));
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: NcColors.bg,
    appBarTheme: const AppBarTheme(
      backgroundColor: NcColors.black,
      foregroundColor: NcColors.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: Border(bottom: BorderSide(color: NcColors.gold, width: 2)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: NcColors.gold,
        foregroundColor: NcColors.onGold,
        minimumSize: const Size(64, 52),
        shape: shape16,
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: NcColors.goldSoft,
        minimumSize: const Size(64, 48),
        side: const BorderSide(color: NcColors.line, width: 1.5),
        shape: shape16,
      ),
    ),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: NcColors.goldSoft)),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: NcColors.gold,
      foregroundColor: NcColors.onGold,
    ),
    cardTheme: CardThemeData(
      color: NcColors.surface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: NcColors.line),
      ),
    ),
    dividerTheme: const DividerThemeData(color: NcColors.line, space: 1),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: NcColors.surface, surfaceTintColor: Colors.transparent),
    dialogTheme: const DialogThemeData(backgroundColor: NcColors.surface, surfaceTintColor: Colors.transparent),
    popupMenuTheme: const PopupMenuThemeData(color: NcColors.surfaceHigh, surfaceTintColor: Colors.transparent),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: NcColors.surfaceHigh,
      contentTextStyle: TextStyle(color: NcColors.text),
      actionTextColor: NcColors.gold,
      behavior: SnackBarBehavior.floating,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: NcColors.surface,
      selectedColor: NcColors.gold,
      side: const BorderSide(color: NcColors.line),
      labelStyle: const TextStyle(color: NcColors.text),
      secondaryLabelStyle: const TextStyle(color: NcColors.onGold, fontWeight: FontWeight.w700),
      checkmarkColor: NcColors.onGold,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: NcColors.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: NcColors.line)),
      enabledBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: NcColors.line)),
      focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: NcColors.gold, width: 1.5)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: NcColors.gold),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? NcColors.onGold : NcColors.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? NcColors.gold : NcColors.surfaceHigh),
    ),
  );
}

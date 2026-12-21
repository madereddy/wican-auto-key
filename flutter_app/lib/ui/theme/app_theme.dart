// SPDX-License-Identifier: MPL-2.0
import 'package:flutter/material.dart';

/// Design tokens for the Tesla / Rivian-inspired look.
///
/// Tesla contributes the pure-black canvas, monochrome controls and the
/// "car is the interface" hero. Rivian contributes the atmospheric backdrop,
/// rounded grouped cards, warm status accents and the glanceable status rail.
class AppColors {
  AppColors._();

  static const Color canvas = Color(0xFF000000);
  static const Color surface = Color(0xFF101114);
  static const Color surfaceRaised = Color(0xFF17181C);
  static const Color surfaceHigh = Color(0xFF1F2126);
  static const Color hairline = Color(0xFF26282E);
  static const Color glassFill = Color.fromRGBO(255, 255, 255, 0.06);
  static const Color glassBorder = Color.fromRGBO(255, 255, 255, 0.10);

  static const Color textPrimary = Color(0xFFF5F5F7);
  static const Color textSecondary = Color(0xFF9A9CA3);
  static const Color textTertiary = Color(0xFF5E6068);

  /// Connected / BLE link (Tesla blue).
  static const Color link = Color(0xFF3E9BFF);

  /// Walk-up guard armed / healthy (Rivian compass green).
  static const Color armed = Color(0xFF34D399);

  /// Warnings and the factory-credential banner (Rivian amber).
  static const Color amber = Color(0xFFFFB547);

  /// Panic / faults.
  static const Color danger = Color(0xFFFF5A5F);
}

class AppRadii {
  AppRadii._();
  static const double card = 18;
  static const double sheet = 26;
  static const double pill = 999;
}

/// Shared rounded "glass" decoration used for status cards and grouped menus.
BoxDecoration glassCardDecoration({Color? tint, double radius = AppRadii.card}) {
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color.alphaBlend(
          (tint ?? Colors.white).withValues(alpha: 0.07),
          AppColors.surfaceRaised,
        ),
        AppColors.surface,
      ],
    ),
    border: Border.all(
      color: tint != null ? tint.withValues(alpha: 0.22) : AppColors.glassBorder,
    ),
  );
}

ThemeData buildAppTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  const scheme = ColorScheme.dark(
    primary: Colors.white,
    onPrimary: Colors.black,
    secondary: AppColors.link,
    surface: AppColors.surface,
    surfaceContainerHighest: AppColors.surfaceHigh,
    error: AppColors.danger,
  );

  return base.copyWith(
    scaffoldBackgroundColor: AppColors.canvas,
    colorScheme: scheme,
    dividerColor: AppColors.hairline,
    dividerTheme: const DividerThemeData(color: AppColors.hairline, thickness: 1),
    splashFactory: InkSparkle.splashFactory,
    textTheme: base.textTheme.apply(
      bodyColor: AppColors.textPrimary,
      displayColor: AppColors.textPrimary,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.surface,
      modalBackgroundColor: AppColors.surface,
      showDragHandle: false,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadii.sheet)),
      ),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: AppColors.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(AppRadii.sheet)),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : AppColors.textSecondary,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? AppColors.link : AppColors.surfaceHigh,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: Colors.white,
      inactiveTrackColor: AppColors.surfaceHigh,
      thumbColor: Colors.white,
      overlayColor: Color.fromRGBO(255, 255, 255, 0.08),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        shape: const StadiumBorder(),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: const BorderSide(color: AppColors.glassBorder),
        shape: const StadiumBorder(),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.white : Colors.transparent,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.black : AppColors.textPrimary,
        ),
        iconColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? Colors.black : AppColors.textPrimary,
        ),
        side: const WidgetStatePropertyAll(BorderSide(color: AppColors.glassBorder)),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.white : Colors.transparent,
      ),
      checkColor: const WidgetStatePropertyAll(Colors.black),
      side: const BorderSide(color: AppColors.textSecondary, width: 1.5),
    ),
    chipTheme: const ChipThemeData(
      backgroundColor: Colors.transparent,
      selectedColor: Colors.white,
      checkmarkColor: Colors.black,
      labelStyle: TextStyle(color: AppColors.textPrimary, fontWeight: FontWeight.w500),
      secondaryLabelStyle: TextStyle(color: Colors.black, fontWeight: FontWeight.w600),
      side: BorderSide(color: AppColors.glassBorder),
      shape: StadiumBorder(),
    ),
    popupMenuTheme: const PopupMenuThemeData(
      color: AppColors.surfaceHigh,
      surfaceTintColor: Colors.transparent,
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceHigh,
      contentTextStyle: TextStyle(color: AppColors.textPrimary),
      behavior: SnackBarBehavior.floating,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: AppColors.textSecondary,
      textColor: AppColors.textPrimary,
    ),
  );
}

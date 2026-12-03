import 'package:flutter/material.dart';

class BrandColors {
  static const Color bananaYellow = Color(0xFFFFD41F);
  static const Color matteBlack = Color(0xFF1A1A1A);
  static const Color leafGreen = Color(0xFF43A047);
  static const Color pureWhite = Color(0xFFFFFFFF);
  static const Color softSurface = Color(0xFFF7F7F5);

  static const String brandName = 'BananaGo';
  static const String slogan = 'Barato, rápido y sin vueltas';
  static const String logoAsset = 'assets/images/bananago_logo.jpg';
}

class BrandTheme {
  static ThemeData build() {
    final scheme = ColorScheme.fromSeed(
      seedColor: BrandColors.bananaYellow,
      primary: BrandColors.matteBlack,
      onPrimary: BrandColors.bananaYellow,
      secondary: BrandColors.leafGreen,
      onSecondary: BrandColors.pureWhite,
      surface: BrandColors.pureWhite,
      onSurface: BrandColors.matteBlack,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: BrandColors.softSurface,
      appBarTheme: const AppBarTheme(
        backgroundColor: BrandColors.matteBlack,
        foregroundColor: BrandColors.pureWhite,
        elevation: 0,
        iconTheme: IconThemeData(color: BrandColors.bananaYellow),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: BrandColors.bananaYellow,
          foregroundColor: BrandColors.matteBlack,
          disabledBackgroundColor: Colors.grey.shade300,
          disabledForegroundColor: Colors.black45,
          textStyle: const TextStyle(fontWeight: FontWeight.w800),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: BrandColors.matteBlack,
          side: const BorderSide(color: BrandColors.matteBlack, width: 1.2),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: BrandColors.leafGreen,
          textStyle: const TextStyle(fontWeight: FontWeight.w700),
        ),
      ),
      chipTheme: ChipThemeData(
        selectedColor: BrandColors.bananaYellow,
        backgroundColor: BrandColors.pureWhite,
        labelStyle: const TextStyle(
          color: BrandColors.matteBlack,
          fontWeight: FontWeight.w600,
        ),
        side: BorderSide(color: Colors.grey.shade300),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? BrandColors.bananaYellow
              : Colors.grey.shade400,
        ),
        trackColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? BrandColors.leafGreen
              : Colors.grey.shade700,
        ),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: BrandColors.matteBlack,
        foregroundColor: BrandColors.bananaYellow,
      ),
      cardTheme: CardThemeData(
        color: BrandColors.pureWhite,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: BrandColors.pureWhite,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: BrandColors.leafGreen, width: 2),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
    );
  }
}

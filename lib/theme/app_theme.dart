import 'package:flutter/material.dart';

class AppTheme {
  // Obsidian Dark + Cyan ECC Studio tokens
  static const Color background = Color(0xFF0B0D12);
  static const Color surface = Color(0xFF141821);
  static const Color surfaceElevated = Color(0xFF1B202C);
  static const Color primary = Color(0xFF0EA5E9); // Taki Cyan
  static const Color primaryLight = Color(0xFF38BDF8);
  static const Color secondary = Color(0xFF06B6D4); // Cyan-500
  static const Color accentPink = Color(0xFFE11D48);
  static const Color accentAmber = Color(0xFFF59E0B);
  
  // Text colors
  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFF94A3B8);
  static const Color textMuted = Color(0xFF64748B);

  // Gradients
  static const LinearGradient primaryGradient = LinearGradient(
    colors: [Color(0xFF0EA5E9), Color(0xFF0284C7)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient accentGradient = LinearGradient(
    colors: [Color(0xFF06B6D4), Color(0xFF3B82F6)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient fireGradient = LinearGradient(
    colors: [Color(0xFFEC4899), Color(0xFFF43F5E), Color(0xFFFB923C)],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );

  static const LinearGradient darkCardGradient = LinearGradient(
    colors: [Color(0xFF1B1E30), Color(0xFF131522)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  // Glass card decoration helper
  static BoxDecoration glassDecoration({
    double radius = 18,
    Border? border,
    Color? color,
  }) {
    return BoxDecoration(
      color: color ?? Colors.white.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(radius),
      border: border ??
          Border.all(
            color: Colors.white.withValues(alpha: 0.09),
            width: 1.0,
          ),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.25),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
      ],
    );
  }

  static ThemeData get darkTheme {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: background,
      primaryColor: primary,
      colorScheme: const ColorScheme.dark(
        primary: primary,
        secondary: secondary,
        surface: surface,
        surfaceContainerHighest: surfaceElevated,
        onSurface: textPrimary,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 22,
          fontWeight: FontWeight.w700,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: primary,
        inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
        thumbColor: Colors.white,
        overlayColor: primary.withValues(alpha: 0.24),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        trackHeight: 3,
      ),
    );
  }
}

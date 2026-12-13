import 'package:material_ui/material_ui.dart';

/// アプリケーションのダークテーマ・ライトテーマ定義。
///
/// 基本設計書4章に基づき、深紺×エメラルド基調の視認性の高いダークモードを標準としつつ、
/// 設定画面から切り替え可能な調和の取れたライトモードを併せて提供する。
abstract final class AppTheme {
  static const Color _darkBackground = Color(0xFF0B101B);
  static const Color _darkSurface = Color(0xFF131A29);
  static const Color _darkSurfaceHigh = Color(0xFF1C2538);
  static const Color _darkAccent = Color(0xFF10D683);
  static const Color _darkSecondaryAccent = Color(0xFF58A6FF);
  static const Color _darkDivider = Color(0xFF222C3F);

  static const Color _lightBackground = Color(0xFFF4F7F9);
  static const Color _lightSurface = Color(0xFFFFFFFF);
  static const Color _lightSurfaceHigh = Color(0xFFE7EFF3);
  static const Color _lightAccent = Color(0xFF0EA86A);
  static const Color _lightSecondaryAccent = Color(0xFF2563EB);
  static const Color _lightDivider = Color(0xFFD5E0E8);

  /// 標準のダークモード用 [ThemeData] を取得する。
  ///
  /// @return ダークモード用 [ThemeData]
  static ThemeData get darkTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _darkAccent,
      brightness: Brightness.dark,
    ).copyWith(
      primary: _darkAccent,
      onPrimary: const Color(0xFF042214),
      secondary: _darkSecondaryAccent,
      onSecondary: const Color(0xFF071A33),
      surface: _darkSurface,
      surfaceContainerHighest: _darkSurfaceHigh,
      outlineVariant: _darkDivider,
    );

    return _buildTheme(
      colorScheme: colorScheme,
      scaffoldBackgroundColor: _darkBackground,
      cardColor: _darkSurface,
      dividerColor: _darkDivider,
    );
  }

  /// ライトモード用 [ThemeData] を取得する。
  ///
  /// @return ライトモード用 [ThemeData]
  static ThemeData get lightTheme {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: _lightAccent,
      brightness: Brightness.light,
    ).copyWith(
      primary: _lightAccent,
      onPrimary: Colors.white,
      secondary: _lightSecondaryAccent,
      onSecondary: Colors.white,
      surface: _lightSurface,
      surfaceContainerHighest: _lightSurfaceHigh,
      outlineVariant: _lightDivider,
    );

    return _buildTheme(
      colorScheme: colorScheme,
      scaffoldBackgroundColor: _lightBackground,
      cardColor: _lightSurface,
      dividerColor: _lightDivider,
    );
  }

  static ThemeData _buildTheme({
    required ColorScheme colorScheme,
    required Color scaffoldBackgroundColor,
    required Color cardColor,
    required Color dividerColor,
  }) {
    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: scaffoldBackgroundColor,
      dividerColor: dividerColor,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBackgroundColor,
        foregroundColor: colorScheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: cardColor,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: dividerColor),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colorScheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 10,
        ),
      ),
      listTileTheme: const ListTileThemeData(
        dense: true,
        visualDensity: VisualDensity.compact,
      ),
      dividerTheme: DividerThemeData(
        color: dividerColor,
        thickness: 1,
        space: 1,
      ),
    );
  }
}

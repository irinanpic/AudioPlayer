import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/models/character_config.dart';

/// 選択中キャラクターの背景画像・グラデーションをプレイヤー背面に重ねるレイヤーウィジェット。
///
/// テーマの明暗に応じて必ず半透明の視認性保護オーバーレイ（ダーク時は黒系、ライト時は白系）を
/// 適用し、曲名やコントロールボタンのコントラストを維持する。
/// 完全省電力モードまたは設定OFF時は背景描画を一切行わず [child] のみを返す。
class CharacterBackgroundLayer extends StatelessWidget {
  /// 現在のキャラクター設定
  final CharacterConfig? character;

  /// キャラクター連動背景を有効にするかどうか
  final bool enabled;

  /// 完全省電力モードが有効かどうか
  final bool powerSavingMode;

  /// 背景の手前に描画する子ウィジェット
  final Widget child;

  /// [CharacterBackgroundLayer] を生成する。
  ///
  /// @param character キャラクター設定
  /// @param enabled 連動背景有効フラグ
  /// @param powerSavingMode 完全省電力モードフラグ
  /// @param child 前面ウィジェット
  const CharacterBackgroundLayer({
    super.key,
    required this.character,
    required this.enabled,
    required this.powerSavingMode,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final bgConfig = character?.background;
    if (powerSavingMode || !enabled || character == null || bgConfig == null) {
      return child;
    }

    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final imagePath = character!.resolveBackgroundImagePath();
    final parsedColors = _parseGradientColors(
      bgConfig.gradientColors,
      fallback: Theme.of(context).scaffoldBackgroundColor,
    );

    final overlayColor = isDark
        ? Colors.black.withValues(alpha: bgConfig.darkOverlayOpacity)
        : Colors.white.withValues(alpha: bgConfig.lightOverlayOpacity);

    final backdropKey = ValueKey(
      '${character!.id}_${imagePath ?? ''}_${bgConfig.gradientColors.join(',')}',
    );

    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 350),
            child: SizedBox.expand(
              key: backdropKey,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: parsedColors,
                  ),
                ),
                child: imagePath == null
                    ? null
                    : _buildBackgroundImage(
                        path: imagePath,
                        source: character!.assetSource,
                      ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: ColoredBox(color: overlayColor),
          ),
        ),
        child,
      ],
    );
  }

  Widget _buildBackgroundImage({
    required String path,
    required CharacterAssetSource source,
  }) {
    if (source == CharacterAssetSource.asset) {
      return Image.asset(
        path,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      );
    }
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  List<Color> _parseGradientColors(
    List<String> hexColors, {
    required Color fallback,
  }) {
    final colors = <Color>[];
    for (final raw in hexColors) {
      final parsed = _tryParseHexColor(raw);
      if (parsed != null) {
        colors.add(parsed);
      }
    }
    if (colors.length >= 2) {
      return colors;
    }
    if (colors.length == 1) {
      return [colors.first, fallback];
    }
    return [fallback, fallback];
  }

  Color? _tryParseHexColor(String raw) {
    final cleaned = raw.trim().replaceFirst('#', '');
    if (cleaned.length == 6) {
      final value = int.tryParse('FF$cleaned', radix: 16);
      return value != null ? Color(value) : null;
    }
    if (cleaned.length == 8) {
      final value = int.tryParse(cleaned, radix: 16);
      return value != null ? Color(value) : null;
    }
    return null;
  }
}

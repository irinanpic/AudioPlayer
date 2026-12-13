import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models/track.dart';
import '../../providers/library_providers.dart';

/// 楽曲のアルバムアートワークを遅延描画し、未設定時は音符プレースホルダーを表示するウィジェット。
///
/// [trackArtworkProvider] を通じて埋め込みジャケット画像またはフォルダ内カバー画像を取得する。
/// [showFormatBadge] が true の場合、楽曲のフォーマット／ビットレートバッジ（例: `MP3 320kbps`）を
/// 下部にピル表示する。
class TrackArtwork extends ConsumerWidget {
  /// 表示対象のトラック（未選択時は null）
  final Track? track;

  /// アートワークの表示サイズ（幅・高さ）
  final double size;

  /// 角丸半径
  final double borderRadius;

  /// 下部にファイル形式・ビットレートバッジを表示するかどうか
  final bool showFormatBadge;

  /// プレースホルダーアイコンのサイズ（省略時は [size] の約45%）
  final double? iconSize;

  /// [TrackArtwork] を生成する。
  ///
  /// @param track 表示対象の楽曲
  /// @param size 描画サイズ（論理ピクセル）
  /// @param borderRadius 角丸半径
  /// @param showFormatBadge フォーマットバッジ表示有無
  /// @param iconSize プレースホルダーアイコンサイズ
  const TrackArtwork({
    super.key,
    required this.track,
    required this.size,
    this.borderRadius = 14.0,
    this.showFormatBadge = false,
    this.iconSize,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentTrack = track;
    final colorScheme = Theme.of(context).colorScheme;
    final effectiveIconSize = iconSize ?? (size * 0.42).clamp(16.0, 76.0);

    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        color: colorScheme.surfaceContainerHighest,
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Center(
        child: Icon(
          currentTrack == null
              ? Icons.library_music_outlined
              : Icons.music_note_rounded,
          size: effectiveIconSize,
          color: colorScheme.primary.withValues(alpha: 0.85),
        ),
      ),
    );

    if (currentTrack == null) {
      return placeholder;
    }

    final artworkAsync = ref.watch(trackArtworkProvider(currentTrack));
    final bytes = artworkAsync.value;
    final badge = currentTrack.audioFormatBadge;

    Widget visual;
    if (bytes != null && bytes.isNotEmpty) {
      visual = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(
            color: colorScheme.outlineVariant.withValues(alpha: 0.4),
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          ),
        ),
      );
    } else {
      visual = placeholder;
    }

    if (!showFormatBadge || badge.isEmpty) {
      return visual;
    }

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          visual,
          Positioned(
            right: 8,
            bottom: 8,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: colorScheme.surface.withValues(alpha: 0.84),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: colorScheme.primary.withValues(alpha: 0.45),
                ),
              ),
              child: Text(
                badge,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: colorScheme.onSurface,
                      letterSpacing: 0.3,
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

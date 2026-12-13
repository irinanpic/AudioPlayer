import 'package:material_ui/material_ui.dart';

import '../../data/models/track.dart';
import 'track_artwork.dart';

/// 1ペイン構成時の画面下部に表示する省電力・ミニマルなミニプレイヤー。
///
/// 再生中の楽曲情報（カバーアート・タイトル・アーティスト）と再生／一時停止ボタンのみを表示し、
/// タップすることでフルプレイヤー画面へ遷移する。
class MiniPlayer extends StatelessWidget {
  /// 現在選択・再生中の楽曲（未選択時は null）
  final Track? track;

  /// 現在再生中かどうか
  final bool isPlaying;

  /// 再生／一時停止ボタン押下時のコールバック
  final VoidCallback onTogglePlay;

  /// ミニプレイヤー本体タップ時のコールバック（プレイヤー画面への切替等）
  final VoidCallback? onTap;

  /// [MiniPlayer] を生成する。
  ///
  /// @param track 現在のトラック
  /// @param isPlaying 再生中フラグ
  /// @param onTogglePlay 再生／一時停止コールバック
  /// @param onTap 本体タップコールバック
  const MiniPlayer({
    super.key,
    required this.track,
    required this.isPlaying,
    required this.onTogglePlay,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final currentTrack = track;
    if (currentTrack == null) {
      return const SizedBox.shrink();
    }

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Material(
      color: colorScheme.surfaceContainerHighest,
      elevation: 2,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
          ),
          child: Row(
            children: [
              TrackArtwork(
                track: currentTrack,
                size: 40,
                borderRadius: 8,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      currentTrack.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      currentTrack.displayArtist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onTogglePlay,
                tooltip: isPlaying ? '一時停止' : '再生',
                icon: Icon(
                  isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  size: 28,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

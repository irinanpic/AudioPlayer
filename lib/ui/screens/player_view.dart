import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/engines/audio_engine.dart';
import '../../data/models/app_settings.dart';
import '../../providers/audio_providers.dart';
import '../../providers/settings_providers.dart';
import '../widgets/character_background_layer.dart';
import '../widgets/rainbow_waveform_visualizer.dart';
import '../widgets/runner_seek_bar.dart';
import '../widgets/track_artwork.dart';

/// メインの音楽再生コントロール画面。
///
/// キャラクター連動背景、カバーアートワーク（フォーマットバッジ付き）、
/// 虹色波形ビジュアライザー、キャラクター付き [RunnerSeekBar]、
/// 発光エフェクト付き再生コントロール、および音量コントロールをレスポンシブに配置する。
class PlayerView extends ConsumerWidget {
  /// [PlayerView] を生成する。
  const PlayerView({super.key});

  /// [Duration] を `mm:ss` または `h:mm:ss` 形式へフォーマットする。
  ///
  /// @param duration フォーマット対象の時間
  /// @return 表示用の時間文字列
  static String formatDuration(Duration duration) {
    final safe = duration.isNegative ? Duration.zero : duration;
    final hours = safe.inHours;
    final minutes = safe.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = safe.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentTrack = ref.watch(currentTrackProvider).value;
    final isPlaying = ref.watch(isPlayingProvider).value ?? false;
    final position = ref.watch(positionProvider).value ?? Duration.zero;
    final playMode = ref.watch(playModeProvider).value ?? PlayMode.normal;
    final settings = ref.watch(settingsProvider).value ?? const AppSettings();
    final volume = ref.watch(volumeProvider).value ?? settings.volume;
    final isForeground = ref.watch(isAppForegroundProvider);
    final selectedCharacter = ref.watch(selectedCharacterProvider);
    final controller = ref.read(playbackControllerProvider);

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final totalDuration = currentTrack?.duration ?? Duration.zero;
    final clampedPos =
        (totalDuration > Duration.zero && position > totalDuration)
            ? totalDuration
            : position;

    return CharacterBackgroundLayer(
      character: selectedCharacter,
      enabled: settings.enableCharacterBackground,
      powerSavingMode: settings.powerSavingMode,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxH =
              constraints.maxHeight.isFinite ? constraints.maxHeight : 640.0;
          final artSize = (maxH * 0.30).clamp(116.0, 244.0);
          final compact = maxH < 560;

          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (maxH - 28).clamp(0.0, double.infinity),
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 500),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TrackArtwork(
                        track: currentTrack,
                        size: artSize,
                        borderRadius: 18,
                        showFormatBadge: true,
                      ),
                      SizedBox(height: compact ? 14 : 20),
                      Text(
                        currentTrack?.title ?? '再生中の曲はありません',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        currentTrack != null
                            ? currentTrack.displayArtist
                            : 'ライブラリから曲を選択してください',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (currentTrack != null &&
                          currentTrack.album.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            currentTrack.displayAlbum,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant
                                  .withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                      if (!settings.powerSavingMode &&
                          settings.showWaveformVisualizer) ...[
                        SizedBox(height: compact ? 10 : 14),
                        RainbowWaveformVisualizer(
                          isPlaying: isPlaying,
                          volume: volume,
                          trackSeed: currentTrack?.filePath.hashCode ?? 0,
                          enabled: settings.showWaveformVisualizer,
                          powerSavingMode: settings.powerSavingMode,
                          isAppForeground: isForeground,
                          height: compact ? 32 : 40,
                        ),
                      ],
                      SizedBox(height: compact ? 8 : 12),
                      RunnerSeekBar(
                        position: clampedPos,
                        duration: totalDuration,
                        onSeek: controller.seek,
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              formatDuration(clampedPos),
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                            Text(
                              _playModeLabel(playMode),
                              style: textTheme.labelSmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              formatDuration(totalDuration),
                              style: textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(height: compact ? 10 : 16),
                      _PlaybackControlsRow(
                        playMode: playMode,
                        isPlaying: isPlaying,
                        hasTrack: currentTrack != null,
                        onToggleShuffle: () async {
                          await controller.toggleShuffle();
                          await ref
                              .read(settingsProvider.notifier)
                              .setPlayMode(controller.currentPlayMode);
                        },
                        onPrevious: controller.skipToPrevious,
                        onTogglePlayPause: controller.togglePlayPause,
                        onNext: controller.skipToNext,
                        onCycleRepeat: () async {
                          await controller.cycleRepeatMode();
                          await ref
                              .read(settingsProvider.notifier)
                              .setPlayMode(controller.currentPlayMode);
                        },
                      ),
                      const SizedBox(height: 8),
                      _VolumeControlRow(
                        volume: volume,
                        onToggleMute: () async {
                          await controller.toggleMute();
                          await ref
                              .read(settingsProvider.notifier)
                              .setVolume(controller.currentVolume);
                        },
                        onVolumeChanged: controller.setVolume,
                        onVolumeChangeEnd: (value) {
                          ref.read(settingsProvider.notifier).setVolume(value);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _playModeLabel(PlayMode mode) {
    return switch (mode) {
      PlayMode.normal => '通常再生',
      PlayMode.repeatAll => '全曲リピート',
      PlayMode.repeatOne => '1曲リピート',
      PlayMode.shuffle => 'シャッフル再生',
    };
  }
}

class _PlaybackControlsRow extends StatelessWidget {
  final PlayMode playMode;
  final bool isPlaying;
  final bool hasTrack;
  final VoidCallback onToggleShuffle;
  final VoidCallback onPrevious;
  final VoidCallback onTogglePlayPause;
  final VoidCallback onNext;
  final VoidCallback onCycleRepeat;

  const _PlaybackControlsRow({
    required this.playMode,
    required this.isPlaying,
    required this.hasTrack,
    required this.onToggleShuffle,
    required this.onPrevious,
    required this.onTogglePlayPause,
    required this.onNext,
    required this.onCycleRepeat,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isShuffle = playMode == PlayMode.shuffle;
    final isRepeat =
        playMode == PlayMode.repeatAll || playMode == PlayMode.repeatOne;

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          onPressed: onToggleShuffle,
          tooltip: 'シャッフル',
          color: isShuffle ? colorScheme.primary : colorScheme.onSurfaceVariant,
          icon: const Icon(Icons.shuffle_rounded),
        ),
        const SizedBox(width: 8),
        IconButton(
          onPressed: hasTrack ? onPrevious : null,
          tooltip: '前の曲',
          iconSize: 32,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        const SizedBox(width: 14),
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: hasTrack
                ? [
                    BoxShadow(
                      color: colorScheme.primary.withValues(
                        alpha: isPlaying ? 0.55 : 0.30,
                      ),
                      blurRadius: isPlaying ? 22 : 12,
                      spreadRadius: isPlaying ? 2 : 0,
                    ),
                  ]
                : null,
          ),
          child: FilledButton(
            onPressed: hasTrack ? onTogglePlayPause : null,
            style: FilledButton.styleFrom(
              shape: const CircleBorder(),
              padding: const EdgeInsets.all(18),
            ),
            child: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 36,
            ),
          ),
        ),
        const SizedBox(width: 14),
        IconButton(
          onPressed: hasTrack ? onNext : null,
          tooltip: '次の曲',
          iconSize: 32,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        const SizedBox(width: 8),
        IconButton(
          onPressed: onCycleRepeat,
          tooltip: 'リピート切替',
          color: isRepeat ? colorScheme.primary : colorScheme.onSurfaceVariant,
          icon: Icon(
            playMode == PlayMode.repeatOne
                ? Icons.repeat_one_rounded
                : Icons.repeat_rounded,
          ),
        ),
      ],
    );
  }
}

class _VolumeControlRow extends StatelessWidget {
  final double volume;
  final VoidCallback onToggleMute;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<double> onVolumeChangeEnd;

  const _VolumeControlRow({
    required this.volume,
    required this.onToggleMute,
    required this.onVolumeChanged,
    required this.onVolumeChangeEnd,
  });

  @override
  Widget build(BuildContext context) {
    final safeVolume = volume.clamp(0.0, 1.0);
    final icon = safeVolume <= 0.001
        ? Icons.volume_off_rounded
        : (safeVolume < 0.5
            ? Icons.volume_down_rounded
            : Icons.volume_up_rounded);
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      children: [
        IconButton(
          onPressed: onToggleMute,
          tooltip: safeVolume <= 0.001 ? 'ミュート解除' : 'ミュート',
          icon: Icon(icon, size: 20, color: colorScheme.onSurfaceVariant),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3.0,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12.0),
            ),
            child: Slider(
              value: safeVolume,
              onChanged: onVolumeChanged,
              onChangeEnd: onVolumeChangeEnd,
            ),
          ),
        ),
        SizedBox(
          width: 42,
          child: Text(
            '${(safeVolume * 100).round()}%',
            textAlign: TextAlign.right,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
          ),
        ),
      ],
    );
  }
}

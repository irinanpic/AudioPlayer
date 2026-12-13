import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/app_constants.dart';
import '../../data/models/character_config.dart';
import '../../providers/runner_animation_controller.dart';
import '../../providers/settings_providers.dart';

/// 再生位置上をキャラクターが走るカスタムシークバーウィジェット。
///
/// 完全省電力モードが有効な場合は、キャラクター画像描画やアニメーション用
/// `Ticker` 接続を一切行わず、標準の [Slider] のみを描画する。
/// ドラッグ速度がしきい値を超えた場合は `on_seek_fast` イベントを発火する。
class RunnerSeekBar extends ConsumerStatefulWidget {
  /// 現在の再生位置
  final Duration position;

  /// 楽曲の総再生時間
  final Duration duration;

  /// シーク確定時（タップ／ドラッグ終了時）に呼び出されるコールバック
  final ValueChanged<Duration> onSeek;

  /// 高速ドラッグ判定時のコールバック（未指定時はプロバイダのコントローラへ通知）
  final VoidCallback? onSeekFast;

  /// 明示的に注入するアニメーション状態（テストおよびプレビュー用、通常は null）
  final RunnerAnimationState? animationState;

  /// 省電力モードの明示上書き（null の場合は [animationState] の値を使用）
  final bool? powerSavingMode;

  /// 高速ドラッグとみなす移動速度しきい値（px/秒）
  final double fastDragThresholdPxPerSec;

  /// キャラクターの描画サイズ（論理ピクセル、省略時は設定画面の選択サイズを使用）
  final double? characterSize;

  /// [RunnerSeekBar] を生成する。
  ///
  /// @param position 現在の再生位置
  /// @param duration 楽曲の総再生時間
  /// @param onSeek シーク確定コールバック
  /// @param onSeekFast 高速シーク通知コールバック
  /// @param animationState 明示注入するアニメーション状態
  /// @param powerSavingMode 省電力モード上書きフラグ
  /// @param fastDragThresholdPxPerSec 高速ドラッグ判定しきい値（px/秒）
  /// @param characterSize キャラクター表示サイズ（null 時は設定値を使用）
  const RunnerSeekBar({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    this.onSeekFast,
    this.animationState,
    this.powerSavingMode,
    this.fastDragThresholdPxPerSec = AppConstants.seekFastVelocityThreshold,
    this.characterSize,
  });

  @override
  ConsumerState<RunnerSeekBar> createState() => _RunnerSeekBarState();
}

class _RunnerSeekBarState extends ConsumerState<RunnerSeekBar>
    with SingleTickerProviderStateMixin {
  bool _isDragging = false;
  double _dragRatio = 0.0;
  DateTime? _lastDragTime;
  double _lastDragRatio = 0.0;
  RunnerAnimationController? _attachedController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncTickerAttachment();
    });
  }

  @override
  void didUpdateWidget(covariant RunnerSeekBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.powerSavingMode != widget.powerSavingMode ||
        oldWidget.animationState != widget.animationState) {
      _syncTickerAttachment();
    }
  }

  void _syncTickerAttachment() {
    if (widget.animationState != null) {
      // 外部から状態が注入されるテスト等の場合はプロバイダの Ticker へ干渉しない
      _detachFromController();
      return;
    }

    final controller = ref.read(runnerControllerInstanceProvider);
    final isPowerSaving =
        widget.powerSavingMode ?? controller.state.powerSavingMode;
    if (isPowerSaving) {
      _detachFromController();
      return;
    }

    if (!identical(_attachedController, controller)) {
      _detachFromController();
      _attachedController = controller;
      controller.attachTickerProvider(this);
    }
  }

  void _detachFromController() {
    if (_attachedController != null) {
      _attachedController!.detachTickerProvider(this);
      _attachedController = null;
    }
  }

  @override
  void dispose() {
    _detachFromController();
    super.dispose();
  }

  double _computeNormalizedProgress() {
    final totalMs = widget.duration.inMilliseconds;
    if (totalMs <= 0) return 0.0;
    if (_isDragging) {
      return _dragRatio.clamp(0.0, 1.0);
    }
    return (widget.position.inMilliseconds / totalMs).clamp(0.0, 1.0);
  }

  void _handleDragStart(double value) {
    setState(() {
      _isDragging = true;
      _dragRatio = value.clamp(0.0, 1.0);
      _lastDragRatio = _dragRatio;
      _lastDragTime = DateTime.now();
    });
  }

  void _handleDragUpdate(double value, double trackWidth) {
    final clamped = value.clamp(0.0, 1.0);
    final now = DateTime.now();

    if (_lastDragTime != null && trackWidth > 0) {
      final dtMs = now.difference(_lastDragTime!).inMilliseconds;
      if (dtMs > 0) {
        final dx = (clamped - _lastDragRatio).abs() * trackWidth;
        final velocityPxPerSec = dx / (dtMs / 1000.0);
        if (velocityPxPerSec >= widget.fastDragThresholdPxPerSec) {
          _triggerFastSeek();
        }
      }
    }

    setState(() {
      _dragRatio = clamped;
      _lastDragRatio = clamped;
      _lastDragTime = now;
    });
  }

  void _handleDragEnd(double value) {
    final clamped = value.clamp(0.0, 1.0);
    final totalMs = widget.duration.inMilliseconds;
    final targetDuration = Duration(
      milliseconds: (totalMs * clamped).round(),
    );

    setState(() {
      _isDragging = false;
      _dragRatio = clamped;
      _lastDragTime = null;
    });

    widget.onSeek(targetDuration);
  }

  void _triggerFastSeek() {
    if (widget.onSeekFast != null) {
      widget.onSeekFast!.call();
      return;
    }
    if (widget.animationState == null) {
      ref.read(runnerControllerInstanceProvider).onSeekFast();
    }
  }

  @override
  Widget build(BuildContext context) {
    final watchedAnimState = ref.watch(runnerAnimationProvider);
    final RunnerAnimationState effectiveAnimState =
        widget.animationState ?? watchedAnimState;
    final isPowerSaving =
        widget.powerSavingMode ?? effectiveAnimState.powerSavingMode;
    final settingsCharSize = ref.watch(
      settingsProvider.select(
        (async) => async.value?.characterSize ?? AppConstants.defaultCharacterSize,
      ),
    );
    final charSize = widget.characterSize ?? settingsCharSize;
    final progress = _computeNormalizedProgress();
    final isEnabled = widget.duration.inMilliseconds > 0;

    if (isPowerSaving) {
      // 完全省電力モード時は画像描画を一切行わず、標準スライダーのみを描画する
      return Slider(
        value: progress,
        onChanged: isEnabled ? (v) => _handleDragUpdate(v, 0) : null,
        onChangeStart: isEnabled ? _handleDragStart : null,
        onChangeEnd: isEnabled ? _handleDragEnd : null,
      );
    }

    final framePath = effectiveAnimState.currentFramePath;
    final assetSource = effectiveAnimState.assetSource;
    final shouldShowCharacter = framePath != null && assetSource != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 300.0;
        // Slider 内部の左右パディングを考慮したトラック実効幅
        const horizontalPadding = 16.0;
        final trackWidth = (totalWidth - horizontalPadding * 2).clamp(
          1.0,
          double.infinity,
        );
        final maxLeft = (totalWidth - charSize).clamp(0.0, double.infinity);
        final charLeft =
            (horizontalPadding + trackWidth * progress - charSize / 2)
                .clamp(0.0, maxLeft);

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (shouldShowCharacter)
              SizedBox(
                height: charSize + 4,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Positioned(
                      left: charLeft,
                      bottom: 0,
                      width: charSize,
                      height: charSize,
                      child: _CharacterFrameImage(
                        path: framePath,
                        source: assetSource,
                        size: charSize,
                      ),
                    ),
                  ],
                ),
              ),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 4.0,
                thumbShape: const RoundSliderThumbShape(
                  enabledThumbRadius: 6.5,
                ),
                overlayShape: const RoundSliderOverlayShape(
                  overlayRadius: 14.0,
                ),
              ),
              child: Slider(
                value: progress,
                onChanged:
                    isEnabled ? (v) => _handleDragUpdate(v, trackWidth) : null,
                onChangeStart: isEnabled ? _handleDragStart : null,
                onChangeEnd: isEnabled ? _handleDragEnd : null,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// アセットまたはローカルファイルからキャラクターの1コマを描画する内部ウィジェット。
///
/// コマ切り替え時のチラつきを防ぐため `gaplessPlayback: true` を指定する。
class _CharacterFrameImage extends StatelessWidget {
  final String path;
  final CharacterAssetSource source;
  final double size;

  const _CharacterFrameImage({
    required this.path,
    required this.source,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    final errorWidget = SizedBox(
      width: size,
      height: size,
      child: Icon(
        Icons.directions_run_rounded,
        size: size * 0.65,
        color: Theme.of(context).colorScheme.primary,
      ),
    );

    if (source == CharacterAssetSource.asset) {
      return Image.asset(
        path,
        width: size,
        height: size,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        errorBuilder: (_, _, _) => errorWidget,
      );
    }

    return Image.file(
      File(path),
      width: size,
      height: size,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
      errorBuilder: (_, _, _) => errorWidget,
    );
  }
}

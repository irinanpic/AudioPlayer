import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// 虹色グラデーションと2層発光グローを備えたオーディオ波形ビジュアライザー。
///
/// 再生状態（[isPlaying]）、音量（[volume]）、楽曲固有シード（[trackSeed]）に連動して
/// 滑らかなハーモニック波形を描画する。一時停止時は平坦な待機ラインへ減衰した上で
/// `Ticker` を停止し、完全省電力モード時・無効時・バックグラウンド停止時も
/// 描画および `Ticker` を完全に停止してバッテリー消費を抑える。
class RainbowWaveformVisualizer extends StatefulWidget {
  /// 現在音楽を再生中かどうか
  final bool isPlaying;

  /// 現在の音量（0.0〜1.0）
  final double volume;

  /// 曲ごとの波形パターン変化用シード値
  final int trackSeed;

  /// 波形ビジュアライザーを表示するかどうか
  final bool enabled;

  /// 完全省電力モードが有効かどうか
  final bool powerSavingMode;

  /// アプリがフォアグラウンド稼働中かどうか（false で Ticker 停止）
  final bool isAppForeground;

  /// ウィジェットの高さ（論理ピクセル）
  final double height;

  /// 描画する縦バー本数
  final int barCount;

  /// [RainbowWaveformVisualizer] を生成する。
  ///
  /// @param isPlaying 再生中フラグ
  /// @param volume 音量（0.0〜1.0）
  /// @param trackSeed 楽曲シード値
  /// @param enabled 表示有効フラグ
  /// @param powerSavingMode 完全省電力モードフラグ
  /// @param isAppForeground フォアグラウンド状態フラグ
  /// @param height 描画高さ
  /// @param barCount 波形バー本数
  const RainbowWaveformVisualizer({
    super.key,
    required this.isPlaying,
    required this.volume,
    required this.trackSeed,
    this.enabled = true,
    this.powerSavingMode = false,
    this.isAppForeground = true,
    this.height = 42.0,
    this.barCount = 36,
  });

  @override
  State<RainbowWaveformVisualizer> createState() =>
      _RainbowWaveformVisualizerState();
}

class _RainbowWaveformVisualizerState extends State<RainbowWaveformVisualizer>
    with SingleTickerProviderStateMixin {
  static const double _idleFloor = 0.08;

  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  double _phase = 0.0;
  double _colorShift = 0.0;
  double _amplitudeScale = _idleFloor;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    _amplitudeScale = widget.isPlaying ? 1.0 : _idleFloor;
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant RainbowWaveformVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  bool get _shouldAnimate {
    if (widget.powerSavingMode || !widget.enabled || !widget.isAppForeground) {
      return false;
    }
    if (widget.isPlaying) {
      return true;
    }
    // 一時停止中は平坦ラインへ減衰し切るまでだけ Ticker を回す
    return _amplitudeScale > _idleFloor + 0.005;
  }

  void _syncTicker() {
    if (_shouldAnimate) {
      if (!_ticker.isActive) {
        _lastElapsed = Duration.zero;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
      _lastElapsed = Duration.zero;
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    final dtMs = (elapsed - _lastElapsed).inMilliseconds;
    _lastElapsed = elapsed;
    if (dtMs <= 0) return;

    final dtSec = (dtMs / 1000.0).clamp(0.0, 0.1);
    final targetAmp = widget.isPlaying ? 1.0 : _idleFloor;
    final nextAmp = _amplitudeScale +
        (targetAmp - _amplitudeScale) * (dtSec * 8.0).clamp(0.0, 1.0);

    setState(() {
      _amplitudeScale = nextAmp;
      if (widget.isPlaying) {
        _phase = (_phase + dtSec * 3.6) % (math.pi * 200);
        _colorShift = (_colorShift + dtSec * 0.22) % 1.0;
      }
    });

    if (!widget.isPlaying && nextAmp <= _idleFloor + 0.005) {
      _amplitudeScale = _idleFloor;
      _syncTicker();
    }
  }

  @override
  void dispose() {
    _ticker.stop();
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.powerSavingMode || !widget.enabled) {
      return const SizedBox.shrink();
    }

    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _RainbowWaveformPainter(
            phase: _phase,
            colorShift: _colorShift,
            amplitudeScale: _amplitudeScale,
            volume: widget.volume.clamp(0.0, 1.0),
            trackSeed: widget.trackSeed,
            barCount: widget.barCount,
          ),
        ),
      ),
    );
  }
}

class _RainbowWaveformPainter extends CustomPainter {
  // 先頭と末尾を同じ赤で閉じることで TileMode.repeated のスクロール時に継ぎ目を無くす
  static const List<Color> _rainbowColors = [
    Color(0xFFFF2E4C),
    Color(0xFFFF8A00),
    Color(0xFFFFE600),
    Color(0xFF14E67B),
    Color(0xFF00E5FF),
    Color(0xFF3D6BFF),
    Color(0xFF9D4DFF),
    Color(0xFFFF3CC7),
    Color(0xFFFF2E4C),
  ];

  final double phase;
  final double colorShift;
  final double amplitudeScale;
  final double volume;
  final int trackSeed;
  final int barCount;

  const _RainbowWaveformPainter({
    required this.phase,
    required this.colorShift,
    required this.amplitudeScale,
    required this.volume,
    required this.trackSeed,
    required this.barCount,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0 || barCount <= 0) return;

    final shaderRect = Rect.fromLTWH(
      colorShift * size.width,
      0,
      size.width,
      size.height,
    );
    const gradient = LinearGradient(
      colors: _rainbowColors,
      tileMode: TileMode.repeated,
    );
    final shader = gradient.createShader(shaderRect);

    final glowPaint = Paint()
      ..shader = shader
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6.0)
      ..color = const Color(0x73FFFFFF);

    final barPaint = Paint()..shader = shader;

    final slotWidth = size.width / barCount;
    final barWidth = (slotWidth * 0.54).clamp(2.0, 8.0);
    final radius = Radius.circular(barWidth / 2);
    final centerY = size.height / 2;
    final maxBarHeight = size.height * 0.92;
    final minBarHeight = 4.0;
    final volumeFactor = volume <= 0.001 ? 0.12 : (0.28 + 0.72 * volume);

    // シード値から楽曲ごとに波形プロファイルを微妙に変化させる
    final seedPhaseA = ((trackSeed & 0xFF) / 255.0) * math.pi * 2;
    final seedPhaseB = (((trackSeed >> 8) & 0xFF) / 255.0) * math.pi * 2;

    for (var i = 0; i < barCount; i++) {
      final normX = barCount > 1 ? i / (barCount - 1) : 0.5;
      // 両端が自然に低くなるエンベロープ
      final envelope = math.sin(normX * math.pi).clamp(0.25, 1.0);
      final w1 = math.sin(phase * 1.3 + i * 0.42 + seedPhaseA);
      final w2 = math.cos(phase * 2.1 - i * 0.71 + seedPhaseB);
      final w3 = math.sin(phase * 0.7 + i * 0.19);
      final rawEnergy = ((w1 * 0.45 + w2 * 0.35 + w3 * 0.20) + 1.0) * 0.5;

      final activeEnergy =
          (0.15 + 0.85 * rawEnergy * envelope) * volumeFactor * amplitudeScale;
      final barHeight =
          (minBarHeight + maxBarHeight * activeEnergy).clamp(minBarHeight, maxBarHeight);

      final x = i * slotWidth + (slotWidth - barWidth) / 2;
      final top = centerY - barHeight / 2;
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, top, barWidth, barHeight),
        radius,
      );

      canvas.drawRRect(rrect, glowPaint);
      canvas.drawRRect(rrect, barPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _RainbowWaveformPainter oldDelegate) {
    return oldDelegate.phase != phase ||
        oldDelegate.colorShift != colorShift ||
        oldDelegate.amplitudeScale != amplitudeScale ||
        oldDelegate.volume != volume ||
        oldDelegate.trackSeed != trackSeed ||
        oldDelegate.barCount != barCount;
  }
}

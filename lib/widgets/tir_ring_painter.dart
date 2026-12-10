import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'motion_widgets.dart';

/// Smoothly animated Time-in-Range segmented ring wrapped in a `RepaintBoundary`
/// for jank-free 120 Hz entry and window transitions (`24h | 7d | 14d`).
class TirRingWidget extends StatefulWidget {
  final double? inRangePercent;
  final double? belowPercent;
  final double? abovePercent;
  final double size;
  final double strokeWidth;

  const TirRingWidget({
    super.key,
    required this.inRangePercent,
    required this.belowPercent,
    required this.abovePercent,
    this.size = 112,
    this.strokeWidth = 10.5,
  });

  @override
  State<TirRingWidget> createState() => _TirRingWidgetState();
}

class _TirRingWidgetState extends State<TirRingWidget>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late double _fromIn;
  late double _fromBelow;
  late double _fromAbove;
  late double _targetIn;
  late double _targetBelow;
  late double _targetAbove;

  @override
  void initState() {
    super.initState();
    _fromIn = 0;
    _fromBelow = 0;
    _fromAbove = 0;
    _targetIn = widget.inRangePercent ?? 0;
    _targetBelow = widget.belowPercent ?? 0;
    _targetAbove = widget.abovePercent ?? 0;

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 720),
    );
    if (widget.inRangePercent != null) {
      _controller.forward();
    }
  }

  @override
  void didUpdateWidget(covariant TirRingWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    final newIn = widget.inRangePercent ?? 0;
    final newBelow = widget.belowPercent ?? 0;
    final newAbove = widget.abovePercent ?? 0;

    if (newIn != _targetIn ||
        newBelow != _targetBelow ||
        newAbove != _targetAbove ||
        (oldWidget.inRangePercent == null) != (widget.inRangePercent == null)) {
      final t = Curves.easeOutCubic.transform(_controller.value);
      _fromIn = _lerp(_fromIn, _targetIn, t);
      _fromBelow = _lerp(_fromBelow, _targetBelow, t);
      _fromAbove = _lerp(_fromAbove, _targetAbove, t);
      _targetIn = newIn;
      _targetBelow = newBelow;
      _targetAbove = newAbove;
      _controller
        ..reset()
        ..forward();
    }
  }

  double _lerp(double a, double b, double t) => a + (b - a) * t;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final hasData = widget.inRangePercent != null;

    return RepaintBoundary(
      child: SizedBox(
        width: widget.size,
        height: widget.size,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final t = Curves.easeOutCubic.transform(_controller.value);
            final curIn = _lerp(_fromIn, _targetIn, t);
            final curBelow = _lerp(_fromBelow, _targetBelow, t);
            final curAbove = _lerp(_fromAbove, _targetAbove, t);
            final pctLabel = hasData ? '${curIn.round()}%' : '--%';

            return CustomPaint(
              painter: _TirArcPainter(
                inRangePercent: curIn,
                belowPercent: curBelow,
                abovePercent: curAbove,
                hasData: hasData,
                strokeWidth: widget.strokeWidth,
                trackColor: p.inRangeTrack,
                inRangeColor: p.inRangeColor,
                belowColor: p.hypoAlert,
                aboveColor: p.hyperAlert,
                revealProgress: hasData ? t : 0.0,
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedMetricNumber(
                      value: hasData ? widget.inRangePercent : null,
                      decimals: 0,
                      placeholder: '--',
                      suffix: '%',
                      duration: const Duration(milliseconds: 580),
                      style: tt.headlineMedium!.copyWith(
                        fontSize: widget.size * 0.20,
                        fontWeight: FontWeight.w600,
                        color: p.textPrimary,
                        height: 1.05,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      pctLabel == '--%' ? 'sem dados' : 'no alvo',
                      style: tt.labelSmall!.copyWith(
                        fontSize: 10.5,
                        color: p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _TirArcPainter extends CustomPainter {
  final double inRangePercent;
  final double belowPercent;
  final double abovePercent;
  final bool hasData;
  final double strokeWidth;
  final Color trackColor;
  final Color inRangeColor;
  final Color belowColor;
  final Color aboveColor;
  final double revealProgress;

  const _TirArcPainter({
    required this.inRangePercent,
    required this.belowPercent,
    required this.abovePercent,
    required this.hasData,
    required this.strokeWidth,
    required this.trackColor,
    required this.inRangeColor,
    required this.belowColor,
    required this.aboveColor,
    required this.revealProgress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) - strokeWidth) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final bgPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(center, radius, bgPaint);

    if (!hasData) return;

    final total = inRangePercent + belowPercent + abovePercent;
    if (total <= 0) return;

    final segments = <(double, Color)>[
      if (belowPercent > 0.2) (belowPercent, belowColor),
      if (inRangePercent > 0.2) (inRangePercent, inRangeColor),
      if (abovePercent > 0.2) (abovePercent, aboveColor),
    ];
    if (segments.isEmpty) return;

    final double maxSweep = (2 * math.pi) * revealProgress.clamp(0.05, 1.0);
    final double gapRad = segments.length > 1 ? 0.045 : 0.0;
    final double usableSweep = math.max(0.0, maxSweep - gapRad * segments.length);

    var cursor = -math.pi / 2;
    for (final (pct, color) in segments) {
      final sweep = (pct / total) * usableSweep;
      if (sweep > 0.015) {
        final paint = Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeCap = StrokeCap.round;
        canvas.drawArc(rect, cursor, sweep, false, paint);
      }
      cursor += sweep + gapRad;
    }
  }

  @override
  bool shouldRepaint(covariant _TirArcPainter oldDelegate) {
    return inRangePercent != oldDelegate.inRangePercent ||
        belowPercent != oldDelegate.belowPercent ||
        abovePercent != oldDelegate.abovePercent ||
        hasData != oldDelegate.hasData ||
        revealProgress != oldDelegate.revealProgress ||
        trackColor != oldDelegate.trackColor ||
        inRangeColor != oldDelegate.inRangeColor;
  }
}

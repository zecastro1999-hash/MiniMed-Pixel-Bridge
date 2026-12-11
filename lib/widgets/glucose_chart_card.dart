import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/pump_telemetry.dart';
import '../theme/app_theme.dart';
import 'motion_widgets.dart';

List<List<T>> _groupNearbyMarkers<T>(
  List<T> markers,
  DateTime Function(T marker) timestampOf,
) {
  const groupWindow = Duration(minutes: 20);
  final groups = <List<T>>[];
  for (final marker in markers) {
    if (groups.isEmpty ||
        timestampOf(marker).difference(timestampOf(groups.last.first)) >
            groupWindow) {
      groups.add([marker]);
    } else {
      groups.last.add(marker);
    }
  }
  return groups;
}

DateTime _groupMidpoint<T>(
  List<T> markers,
  DateTime Function(T marker) timestampOf,
) {
  final first = timestampOf(markers.first);
  final last = timestampOf(markers.last);
  return first.add(
    Duration(milliseconds: last.difference(first).inMilliseconds ~/ 2),
  );
}

/// 120 Hz optimized, gap-aware smooth glucose curve with progressive draw reveal,
/// subtle glow & gradient fill, manual fingerstick BG overlay, meal & bolus markers,
/// and exact-timestamp interactive tooltips.
class GlucoseChartCard extends StatefulWidget {
  static const Duration defaultGapThreshold = Duration(minutes: 15);

  final List<SgReading> sgHistory;
  final List<MealMarker> mealMarkers;
  final List<BolusMarker> bolusMarkers;
  final List<BgReadingMarker> bgMarkers;
  final int chartHours;
  final TargetRangeConfig targetRange;
  final DateTime asOf;
  final ValueChanged<int> onHoursChanged;

  const GlucoseChartCard({
    super.key,
    required this.sgHistory,
    required this.mealMarkers,
    this.bolusMarkers = const [],
    this.bgMarkers = const [],
    required this.chartHours,
    required this.targetRange,
    required this.asOf,
    required this.onHoursChanged,
  });

  /// Splits sorted valid readings into contiguous segments whenever the time
  /// gap between consecutive pump readings exceeds [maxGap], ensuring the chart
  /// NEVER draws interpolated values across missing periods or sensor failures.
  static List<List<SgReading>> splitIntoContiguousSegments(
    List<SgReading> readings, {
    Duration maxGap = defaultGapThreshold,
  }) {
    final valid =
        readings
            .where((r) => !r.hasSensorFault && r.sg >= 20 && r.sg <= 600)
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    if (valid.isEmpty) return const [];

    final segments = <List<SgReading>>[];
    var current = <SgReading>[valid.first];
    for (int i = 1; i < valid.length; i++) {
      final prev = valid[i - 1];
      final curr = valid[i];
      if (curr.timestamp.difference(prev.timestamp) > maxGap) {
        segments.add(current);
        current = <SgReading>[curr];
      } else {
        current.add(curr);
      }
    }
    if (current.isNotEmpty) {
      segments.add(current);
    }
    return segments;
  }

  @override
  State<GlucoseChartCard> createState() => _GlucoseChartCardState();
}

class _GlucoseChartCardState extends State<GlucoseChartCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _revealController;
  late final Animation<double> _revealCurve;
  int? _lastHapticKey;

  static const double _leftAxisReservedWidth = 36.0;

  @override
  void initState() {
    super.initState();
    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 760),
    );
    _revealCurve = CurvedAnimation(
      parent: _revealController,
      curve: Curves.easeOutQuart,
    );
    if (widget.sgHistory.isNotEmpty || widget.bgMarkers.isNotEmpty) {
      _revealController.forward();
    }
  }

  @override
  void didUpdateWidget(covariant GlucoseChartCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hadData =
        oldWidget.sgHistory.isNotEmpty || oldWidget.bgMarkers.isNotEmpty;
    final hasData = widget.sgHistory.isNotEmpty || widget.bgMarkers.isNotEmpty;
    final becameNonEmpty = !hadData && hasData;
    final windowChanged = oldWidget.chartHours != widget.chartHours;
    if ((becameNonEmpty || windowChanged) && hasData) {
      _revealController
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _revealController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final Color bgMeterColor = isDark
        ? const Color(0xFF56D8E6)
        : const Color(0xFF007A87);
    final Color bolusColor = isDark
        ? const Color(0xFFB39DDB)
        : const Color(0xFF5E35B1);

    final cutoff = widget.asOf.subtract(Duration(hours: widget.chartHours));
    final readings =
        widget.sgHistory
            .where(
              (r) =>
                  !r.hasSensorFault &&
                  r.sg >= 20 &&
                  r.sg <= 600 &&
                  !r.timestamp.isBefore(cutoff) &&
                  !r.timestamp.isAfter(
                    widget.asOf.add(const Duration(minutes: 2)),
                  ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    final segments = GlucoseChartCard.splitIntoContiguousSegments(readings);
    final bool hasGaps = segments.length > 1;

    final windowBgMarkers =
        widget.bgMarkers
            .where(
              (b) =>
                  b.bgValue >= 20 &&
                  b.bgValue <= 600 &&
                  !b.timestamp.isBefore(cutoff) &&
                  !b.timestamp.isAfter(
                    widget.asOf.add(const Duration(minutes: 2)),
                  ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    final windowMeals =
        widget.mealMarkers
            .where(
              (m) =>
                  m.carbsGrams > 0 &&
                  !m.timestamp.isBefore(cutoff) &&
                  !m.timestamp.isAfter(
                    widget.asOf.add(const Duration(minutes: 2)),
                  ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    final windowBoluses =
        widget.bolusMarkers
            .where(
              (b) =>
                  b.insulinUnits > 0 &&
                  !b.timestamp.isBefore(cutoff) &&
                  !b.timestamp.isAfter(
                    widget.asOf.add(const Duration(minutes: 2)),
                  ),
            )
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));

    // Prefer manual/meal boluses on vertical lines so chart never crowds with auto-corrections
    final chartBoluses = windowBoluses
        .where((b) => !b.isAutoCorrection)
        .toList();
    final visibleBolusLines = chartBoluses.isNotEmpty
        ? chartBoluses
        : windowBoluses.take(6).toList();
    final mealGroups = _groupNearbyMarkers(
      windowMeals,
      (marker) => marker.timestamp,
    );
    final bolusGroups = _groupNearbyMarkers(
      visibleBolusLines,
      (marker) => marker.timestamp,
    );

    final double maxX = widget.chartHours.toDouble();
    final bool hasAnyChartPoints =
        segments.isNotEmpty || windowBgMarkers.isNotEmpty;

    // Build exact lookup maps for tooltips so timestamps are 100% accurate
    final List<List<FlSpot>> segmentSpotLists = [];
    final List<List<SgReading>> segmentReadingLists = [];
    double maxPlotY = 240.0;
    double minPlotY = 55.0;

    for (final seg in segments) {
      final spots = <FlSpot>[];
      for (final r in seg) {
        final hoursFromStart =
            r.timestamp.difference(cutoff).inSeconds / 3600.0;
        final clampedY = r.sg.toDouble().clamp(40.0, 360.0);
        if (clampedY > maxPlotY) maxPlotY = clampedY;
        if (clampedY < minPlotY) minPlotY = clampedY;
        spots.add(FlSpot(hoursFromStart.clamp(0.0, maxX), clampedY));
      }
      segmentSpotLists.add(spots);
      segmentReadingLists.add(seg);
    }

    final List<FlSpot> bgSpots = [];
    for (final b in windowBgMarkers) {
      final hoursFromStart = b.timestamp.difference(cutoff).inSeconds / 3600.0;
      final clampedY = b.bgValue.toDouble().clamp(40.0, 360.0);
      if (clampedY > maxPlotY) maxPlotY = clampedY;
      if (clampedY < minPlotY) minPlotY = clampedY;
      bgSpots.add(FlSpot(hoursFromStart.clamp(0.0, maxX), clampedY));
    }

    final double chartMinY = minPlotY < 55 ? 30.0 : 40.0;
    // Always round chartMaxY up to a clean multiple of 60 with >=35 mg/dL headroom
    // so peaks above 240 mg/dL never crowd the top edge or collide Y-axis ticks.
    final double neededMaxY = math.max(
      math.max(240.0, widget.targetRange.highMgDl.toDouble() + 60.0),
      maxPlotY + 35.0,
    );
    final double chartMaxY = ((neededMaxY / 60.0).ceil() * 60.0).clamp(
      240.0,
      420.0,
    );

    final int lastSegmentIdx = segmentSpotLists.length - 1;
    final double lastSpotX =
        (lastSegmentIdx >= 0 && segmentSpotLists[lastSegmentIdx].isNotEmpty)
        ? segmentSpotLists[lastSegmentIdx].last.x
        : -1.0;

    // Build LineChartBarData list: one smooth bar per contiguous SG segment + optional BG overlay bar
    final List<LineChartBarData> lineBars = [];
    for (int sIdx = 0; sIdx < segmentSpotLists.length; sIdx++) {
      final spots = segmentSpotLists[sIdx];
      final isFinalSegment = sIdx == lastSegmentIdx;
      final bool isSinglePoint = spots.length == 1;

      lineBars.add(
        LineChartBarData(
          spots: spots,
          isCurved: spots.length > 2,
          curveSmoothness: 0.34,
          preventCurveOverShooting: true,
          color: p.chartLine,
          barWidth: 2.9,
          isStrokeCapRound: true,
          isStrokeJoinRound: true,
          shadow: Shadow(
            color: p.chartLine.withValues(alpha: isDark ? 0.32 : 0.18),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
          dotData: FlDotData(
            show: true,
            checkToShowDot: (spot, _) {
              if (isSinglePoint) return true;
              if (isFinalSegment && (spot.x - lastSpotX).abs() < 1e-6) {
                return true;
              }
              return readings.length <= 10;
            },
            getDotPainter: (spot, percent, bar, index) {
              final isLatest =
                  isFinalSegment && (spot.x - lastSpotX).abs() < 1e-6;
              if (isLatest) {
                return FlDotCirclePainter(
                  radius: 5.2,
                  color: p.chartLine,
                  strokeWidth: 3.0,
                  strokeColor: p.accent,
                );
              }
              return FlDotCirclePainter(
                radius: isSinglePoint ? 3.8 : 2.2,
                color: p.chartLine,
                strokeWidth: isSinglePoint ? 1.5 : 0,
                strokeColor: p.cardPrimary,
              );
            },
          ),
          belowBarData: BarAreaData(
            show: spots.length >= 2,
            gradient: LinearGradient(
              colors: [
                p.chartFillTop.withValues(alpha: isDark ? 0.38 : 0.24),
                p.chartFillTop.withValues(alpha: isDark ? 0.10 : 0.05),
                p.chartFillBottom,
              ],
              stops: const [0.0, 0.55, 1.0],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
        ),
      );
    }

    final int? bgBarIndex = bgSpots.isNotEmpty ? lineBars.length : null;
    if (bgSpots.isNotEmpty) {
      lineBars.add(
        LineChartBarData(
          spots: bgSpots,
          isCurved: false,
          color: Colors.transparent,
          barWidth: 0,
          dotData: FlDotData(
            show: true,
            getDotPainter: (spot, percent, bar, index) => FlDotCirclePainter(
              radius: 5.0,
              color: bgMeterColor,
              strokeWidth: 2.2,
              strokeColor: p.cardPrimary,
            ),
          ),
          belowBarData: BarAreaData(show: false),
        ),
      );
    }

    // Vertical lines for Meals (top label) and Boluses (bottom label)
    final verticalLines = <VerticalLine>[
      ...mealGroups.asMap().entries.map((entry) {
        final index = entry.key;
        final markers = entry.value;
        final timestamp = _groupMidpoint(markers, (marker) => marker.timestamp);
        final totalCarbs = markers.fold<double>(
          0,
          (total, marker) => total + marker.carbsGrams,
        );
        final x = (timestamp.difference(cutoff).inSeconds / 3600.0).clamp(
          0.0,
          maxX,
        );
        return VerticalLine(
          x: x,
          color: p.accent.withValues(alpha: 0.28),
          strokeWidth: 1.0,
          dashArray: [3, 5],
          label: VerticalLineLabel(
            show: true,
            alignment: x < maxX / 2 ? Alignment.topLeft : Alignment.topRight,
            padding: EdgeInsets.only(left: 4, top: 8 + (index.isOdd ? 14 : 0)),
            style: tt.labelSmall!.copyWith(
              color: p.accent.withValues(alpha: 0.9),
              fontSize: 10,
              fontWeight: FontWeight.w700,
            ),
            labelResolver: (_) => '${totalCarbs.round()}g',
          ),
        );
      }),
      ...bolusGroups.asMap().entries.map((entry) {
        final index = entry.key;
        final markers = entry.value;
        final timestamp = _groupMidpoint(markers, (marker) => marker.timestamp);
        final totalUnits = markers.fold<double>(
          0,
          (total, marker) => total + marker.insulinUnits,
        );
        final x = (timestamp.difference(cutoff).inSeconds / 3600.0).clamp(
          0.0,
          maxX,
        );
        final unitsStr = totalUnits
            .toStringAsFixed(totalUnits < 1 ? 2 : 1)
            .replaceAll('.', ',');
        return VerticalLine(
          x: x,
          color: bolusColor.withValues(alpha: 0.45),
          strokeWidth: 1.2,
          dashArray: [2, 3],
          label: VerticalLineLabel(
            show: true,
            alignment: x < maxX / 2
                ? Alignment.bottomLeft
                : Alignment.bottomRight,
            padding: EdgeInsets.only(
              left: 4,
              bottom: 8 + (index.isOdd ? 14 : 0),
            ),
            style: tt.labelSmall!.copyWith(
              color: bolusColor,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
            labelResolver: (_) => '${unitsStr}U',
          ),
        );
      }),
    ];

    return TactileCard(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Curva de glicose', style: tt.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      !hasAnyChartPoints
                          ? 'Sem registos nas últimas ${widget.chartHours}h'
                          : hasGaps
                          ? 'Últimas ${widget.chartHours}h · lacunas sem sensor omitidas'
                          : 'Últimas ${widget.chartHours}h · arrasta para inspecionar',
                      style: tt.labelSmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              AnimatedPillSelector<int>(
                options: const [3, 6, 12, 24],
                selected: widget.chartHours,
                labelBuilder: (h) => '${h}h',
                onSelected: widget.onHoursChanged,
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 204,
            child: !hasAnyChartPoints
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: p.cardSubtle,
                            shape: BoxShape.circle,
                            border: Border.all(color: p.borderSubtle),
                          ),
                          child: Icon(
                            Icons.show_chart_rounded,
                            color: p.textMuted,
                            size: 24,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Sem leituras da bomba neste período.',
                          style: tt.bodyMedium,
                        ),
                      ],
                    ),
                  )
                : RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _revealCurve,
                      builder: (context, chartChild) {
                        if (_revealCurve.value >= 0.999) {
                          return chartChild!;
                        }
                        return ClipRect(
                          clipper: _HorizontalPlotRevealClipper(
                            progress: _revealCurve.value,
                            alwaysVisibleLeftWidth: _leftAxisReservedWidth,
                          ),
                          child: chartChild,
                        );
                      },
                      child: LineChart(
                        duration: const Duration(milliseconds: 420),
                        curve: Curves.easeOutQuart,
                        LineChartData(
                          minX: 0,
                          maxX: maxX,
                          minY: chartMinY,
                          maxY: chartMaxY,
                          clipData: const FlClipData.all(),
                          gridData: FlGridData(
                            show: true,
                            drawVerticalLine: false,
                            horizontalInterval: 60,
                            getDrawingHorizontalLine: (_) => FlLine(
                              color: p.textSecondary.withValues(alpha: 0.10),
                              strokeWidth: 1,
                              dashArray: [3, 6],
                            ),
                          ),
                          borderData: FlBorderData(show: false),
                          lineTouchData: LineTouchData(
                            handleBuiltInTouches: true,
                            touchSpotThreshold: 18,
                            touchCallback: (event, response) {
                              final spots = response?.lineBarSpots;
                              if (spots != null && spots.isNotEmpty) {
                                final s = spots.first;
                                final key = s.barIndex * 10000 + s.spotIndex;
                                if (_lastHapticKey != key) {
                                  _lastHapticKey = key;
                                  HapticFeedback.selectionClick();
                                }
                              } else if (event is FlTapUpEvent ||
                                  event is FlPanEndEvent) {
                                _lastHapticKey = null;
                              }
                            },
                            getTouchedSpotIndicator: (barData, spotIndexes) {
                              final isBgBar =
                                  bgBarIndex != null &&
                                  lineBars.indexOf(barData) == bgBarIndex;
                              final dotColor = isBgBar
                                  ? bgMeterColor
                                  : p.chartLine;
                              return spotIndexes.map((idx) {
                                return TouchedSpotIndicatorData(
                                  FlLine(
                                    color: dotColor.withValues(alpha: 0.45),
                                    strokeWidth: 1.3,
                                    dashArray: [3, 3],
                                  ),
                                  FlDotData(
                                    show: true,
                                    getDotPainter:
                                        (spot, percent, bar, index) =>
                                            FlDotCirclePainter(
                                              radius: 6.2,
                                              color: dotColor,
                                              strokeWidth: 2.8,
                                              strokeColor: p.cardPrimary,
                                            ),
                                  ),
                                );
                              }).toList();
                            },
                            touchTooltipData: LineTouchTooltipData(
                              fitInsideHorizontally: true,
                              fitInsideVertically: true,
                              tooltipMargin: 10,
                              tooltipBorderRadius: BorderRadius.circular(16),
                              tooltipBorder: BorderSide(
                                color: p.borderSubtle,
                                width: 1,
                              ),
                              tooltipPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              getTooltipColor: (_) =>
                                  p.cardHero.withValues(alpha: 0.96),
                              getTooltipItems: (touchedSpots) {
                                return touchedSpots.map((barSpot) {
                                  if (bgBarIndex != null &&
                                      barSpot.barIndex == bgBarIndex &&
                                      barSpot.spotIndex <
                                          windowBgMarkers.length) {
                                    final bg =
                                        windowBgMarkers[barSpot.spotIndex];
                                    return LineTooltipItem(
                                      '${bg.bgValue} mg/dL\n',
                                      tt.labelLarge!.copyWith(
                                        color: bgMeterColor,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                      children: [
                                        TextSpan(
                                          text:
                                              '${bg.isCalibration ? "Calibração" : "Medidor (GS)"} · ${DateFormat('HH:mm').format(bg.timestamp.toLocal())}',
                                          style: tt.labelSmall!.copyWith(
                                            color: p.textSecondary,
                                          ),
                                        ),
                                      ],
                                    );
                                  }

                                  SgReading? exactReading;
                                  if (barSpot.barIndex <
                                          segmentReadingLists.length &&
                                      barSpot.spotIndex <
                                          segmentReadingLists[barSpot.barIndex]
                                              .length) {
                                    exactReading =
                                        segmentReadingLists[barSpot
                                            .barIndex][barSpot.spotIndex];
                                  }
                                  final sgVal =
                                      exactReading?.sg ?? barSpot.y.round();
                                  final exactTime =
                                      exactReading?.timestamp ??
                                      cutoff.add(
                                        Duration(
                                          minutes: (barSpot.x * 60).round(),
                                        ),
                                      );
                                  final Color sgTint =
                                      sgVal < widget.targetRange.lowMgDl
                                      ? p.hypoAlert
                                      : (sgVal > widget.targetRange.highMgDl
                                            ? p.hyperAlert
                                            : p.textPrimary);
                                  final String zoneLabel =
                                      sgVal < widget.targetRange.lowMgDl
                                      ? 'Abaixo'
                                      : (sgVal > widget.targetRange.highMgDl
                                            ? 'Acima'
                                            : 'No alvo');
                                  return LineTooltipItem(
                                    '$sgVal mg/dL\n',
                                    tt.labelLarge!.copyWith(
                                      color: sgTint,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                    children: [
                                      TextSpan(
                                        text:
                                            '${DateFormat('HH:mm').format(exactTime.toLocal())} · $zoneLabel',
                                        style: tt.labelSmall!.copyWith(
                                          color: p.textSecondary,
                                        ),
                                      ),
                                    ],
                                  );
                                }).toList();
                              },
                            ),
                          ),
                          rangeAnnotations: RangeAnnotations(
                            horizontalRangeAnnotations: [
                              HorizontalRangeAnnotation(
                                y1: widget.targetRange.lowMgDl.toDouble(),
                                y2: widget.targetRange.highMgDl.toDouble(),
                                color: p.inRangeColor.withValues(
                                  alpha: isDark ? 0.14 : 0.11,
                                ),
                              ),
                            ],
                          ),
                          extraLinesData: ExtraLinesData(
                            extraLinesOnTop: false,
                            horizontalLines: [
                              HorizontalLine(
                                y: widget.targetRange.highMgDl.toDouble(),
                                color: p.hyperAlert.withValues(alpha: 0.35),
                                strokeWidth: 1,
                                dashArray: [5, 5],
                              ),
                              HorizontalLine(
                                y: widget.targetRange.lowMgDl.toDouble(),
                                color: p.hypoAlert.withValues(alpha: 0.48),
                                strokeWidth: 1,
                                dashArray: [5, 5],
                              ),
                            ],
                            verticalLines: verticalLines,
                          ),
                          titlesData: FlTitlesData(
                            topTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            rightTitles: const AxisTitles(
                              sideTitles: SideTitles(showTitles: false),
                            ),
                            leftTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: _leftAxisReservedWidth,
                                interval: 60,
                                getTitlesWidget: (val, meta) {
                                  final intVal = val.toInt();
                                  // Render clean 60-step labels (60, 120, 180, 240, 300, 360)
                                  // without overlapping top/bottom bounds.
                                  if (intVal % 60 != 0) {
                                    return const SizedBox.shrink();
                                  }
                                  return Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: Text(
                                      intVal.toString(),
                                      textAlign: TextAlign.right,
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            bottomTitles: AxisTitles(
                              sideTitles: SideTitles(
                                showTitles: true,
                                reservedSize: 24,
                                interval: (widget.chartHours / 4).clamp(
                                  0.75,
                                  6.0,
                                ),
                                getTitlesWidget: (val, _) {
                                  final t = cutoff.add(
                                    Duration(minutes: (val * 60).round()),
                                  );
                                  return Padding(
                                    padding: const EdgeInsets.only(top: 6),
                                    child: Text(
                                      DateFormat('HH:mm').format(t.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          lineBarsData: lineBars,
                        ),
                      ),
                    ),
                  ),
          ),
          if (windowBgMarkers.isNotEmpty ||
              windowMeals.isNotEmpty ||
              visibleBolusLines.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                _LegendDot(color: p.chartLine, label: 'Sensor (SG)'),
                if (windowBgMarkers.isNotEmpty)
                  _LegendDot(color: bgMeterColor, label: 'Medidor (GS)'),
                if (windowMeals.isNotEmpty)
                  _LegendDot(color: p.accent, label: 'Hidratos (g)'),
                if (visibleBolusLines.isNotEmpty)
                  _LegendDot(color: bolusColor, label: 'Bólus (U)'),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _LegendDot extends StatelessWidget {
  final Color color;
  final String label;

  const _LegendDot({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 5),
        Text(label, style: tt.labelSmall),
      ],
    );
  }
}

class _HorizontalPlotRevealClipper extends CustomClipper<Rect> {
  final double progress;
  final double alwaysVisibleLeftWidth;

  const _HorizontalPlotRevealClipper({
    required this.progress,
    required this.alwaysVisibleLeftWidth,
  });

  @override
  Rect getClip(Size size) {
    final p = progress.clamp(0.0, 1.0);
    final plotWidth = math.max(0.0, size.width - alwaysVisibleLeftWidth);
    final revealX = alwaysVisibleLeftWidth + plotWidth * p;
    return Rect.fromLTRB(0, 0, revealX, size.height);
  }

  @override
  bool shouldReclip(covariant _HorizontalPlotRevealClipper oldClipper) {
    return progress != oldClipper.progress ||
        alwaysVisibleLeftWidth != oldClipper.alwaysVisibleLeftWidth;
  }
}

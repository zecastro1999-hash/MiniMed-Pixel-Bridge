import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/pump_telemetry.dart';
import '../../services/time_in_range_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/tir_ring_painter.dart';
import 'tab_shared_widgets.dart';

class MetricsTab extends StatelessWidget {
  final ValueListenable<DateTime> clockTick;
  final PumpTelemetry telemetry;
  final TargetRangeConfig targetRange;
  final TirPeriod selectedTirPeriod;
  final ValueChanged<TirPeriod> onPeriodSelected;
  final bool showAdvancedStats;
  final ValueChanged<bool> onToggleAdvancedStats;
  final Future<void> Function() onRefresh;

  const MetricsTab({
    super.key,
    required this.clockTick,
    required this.telemetry,
    required this.targetRange,
    required this.selectedTirPeriod,
    required this.onPeriodSelected,
    required this.showAdvancedStats,
    required this.onToggleAdvancedStats,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final Color bgMeterColor =
        isDark ? const Color(0xFF56D8E6) : const Color(0xFF007A87);
    final Color bolusColor =
        isDark ? const Color(0xFFB39DDB) : const Color(0xFF5E35B1);

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: onRefresh,
      child: ValueListenableBuilder<DateTime>(
        valueListenable: clockTick,
        builder: (context, now, _) {
          final summary = TimeInRangeService.computeWindowMetrics(
            readings: telemetry.sgHistory,
            period: selectedTirPeriod,
            range: targetRange,
            asOf: now,
          );
          final streak = TimeInRangeService.computeInRangeStreak(
            readings: telemetry.sgHistory,
            range: targetRange,
            asOf: now,
          );
          final periodMean = telemetry.meanGlucoseInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          // HbA1c estimada (GMI) lê SEMPRE os últimos 30 dias em qualquer circunstância!
          final estimatedA1c30d = telemetry.estimatedHbA1c30d(now: now);
          final sgCount30d = telemetry.sgCountInWindow(
            const Duration(days: 30),
            now: now,
          );
          final span30d = telemetry.sgSpanInWindow(
            const Duration(days: 30),
            now: now,
          );
          final spanDays30d = span30d.inHours >= 24
              ? '${(span30d.inHours / 24.0).toStringAsFixed(0)}d de dados'
              : (sgCount30d > 0 ? '${span30d.inHours}h de dados' : 'sem dados');

          final periodSd = telemetry.standardDeviationInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          final periodCv = telemetry.cvPercentInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          final periodBoluses = telemetry.bolusesInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          final periodMeals = telemetry.mealsInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          final periodBgs = telemetry.bgReadingsInWindow(
            selectedTirPeriod.duration,
            now: now,
          );
          final periodAutoBasals = telemetry.autoBasalsInWindow(
            selectedTirPeriod.duration,
            now: now,
          );

          final totalPeriodBolus = periodBoluses.fold<double>(
            0.0,
            (sum, b) => sum + b.insulinUnits,
          );
          final totalPeriodCarbs = periodMeals.fold<double>(
            0.0,
            (sum, m) => sum + m.carbsGrams,
          );
          final totalPeriodAutoBasal = periodAutoBasals.fold<double>(
            0.0,
            (sum, b) => sum + b.bolusAmount,
          );

          final tirPct = summary.inRangePercent;
          final tbrPct = summary.belowRangePercent;
          final tarPct = summary.aboveRangePercent;

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              AnimatedSectionEntrance(
                delayMs: 0,
                child: AnimatedPillSelector<TirPeriod>(
                  options: TirPeriod.values,
                  selected: selectedTirPeriod,
                  labelBuilder: (period) => period.shortLabel,
                  expandEqually: true,
                  onSelected: onPeriodSelected,
                ),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 45,
                child: TactileCard(
                  color: p.cardHero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          TirRingWidget(
                            inRangePercent: tirPct,
                            belowPercent: tbrPct,
                            abovePercent: tarPct,
                            size: 118,
                            strokeWidth: 11.5,
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        'Tempo no alvo ',
                                        style: tt.titleMedium,
                                      ),
                                    ),
                                    AnimatedMetricNumber(
                                      value: tirPct,
                                      decimals: 0,
                                      placeholder: '--',
                                      suffix: '%',
                                      style: tt.headlineMedium!.copyWith(
                                        color: p.accent,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Alvo ${targetRange.lowMgDl}–${targetRange.highMgDl} mg/dL · ${selectedTirPeriod.fullLabel}',
                                  style: tt.bodySmall,
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.cardSubtle.withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    streak.displayLabelPt,
                                    style: tt.labelMedium!.copyWith(
                                      color: p.accent,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      AnimatedTirRangeBar(
                        tbr: tbrPct,
                        tir: tirPct,
                        tar: tarPct,
                      ),
                      const SizedBox(height: 18),
                      InfoLine(
                        label:
                            'No alvo (${targetRange.lowMgDl}–${targetRange.highMgDl})',
                        value: summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.inRangeDuration)} (${formatPtNumber(tirPct ?? 0, 1)}%)'
                            : '--',
                        highlight: true,
                      ),
                      const SizedBox(height: 10),
                      InfoLine(
                        label: 'Abaixo (<${targetRange.lowMgDl})',
                        value: summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.belowRangeDuration)} (${formatPtNumber(tbrPct ?? 0, 1)}%)'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      InfoLine(
                        label: 'Acima (>${targetRange.highMgDl})',
                        value: summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.aboveRangeDuration)} (${formatPtNumber(tarPct ?? 0, 1)}%)'
                            : '--',
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: p.cardSubtle.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              summary.isPartialCoverage
                                  ? Icons.warning_amber_rounded
                                  : Icons.timeline_rounded,
                              size: 16,
                              color: summary.isPartialCoverage
                                  ? p.hyperAlert
                                  : p.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                summary.hasSufficientData
                                    ? 'Cobertura dos dados: ${summary.coveragePercent.round()}% (${TimeInRangeSummary.formatDurationPt(summary.coveredDuration)})${summary.isPartialCoverage ? " · dados parciais" : ""}'
                                    : 'Dados insuficientes para calcular o período selecionado.',
                                style: tt.labelSmall!.copyWith(
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 90,
                child: MetricGrid(items: [
                  MetricTileData(
                    label: 'Glicemia média (${selectedTirPeriod.shortLabel})',
                    value: periodMean != null
                        ? '${periodMean.round()} mg/dL'
                        : '--',
                    subtitle: 'Exclui falhas do sensor',
                  ),
                  MetricTileData(
                    label: 'HbA1c estimada (30d)',
                    value: estimatedA1c30d != null
                        ? '${formatPtNumber(estimatedA1c30d, 1)}%'
                        : '--',
                    subtitle: 'Sempre últimos 30 dias · $spanDays30d',
                    highlight: true,
                  ),
                ]),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 130,
                child: TactileCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Bólus, Hidratos e Medidor (${selectedTirPeriod.shortLabel})',
                        style: tt.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      InfoLine(
                        label: 'Bólus recentes',
                        value: periodBoluses.isEmpty
                            ? 'Nenhum no período'
                            : '${formatPtNumber(totalPeriodBolus, 2)} U (${periodBoluses.length})',
                        highlight: periodBoluses.isNotEmpty,
                      ),
                      const SizedBox(height: 8),
                      InfoLine(
                        label: 'Hidratos registados',
                        value: periodMeals.isEmpty
                            ? 'Nenhum no período'
                            : '${totalPeriodCarbs.round()} g (${periodMeals.length})',
                      ),
                      const SizedBox(height: 8),
                      InfoLine(
                        label: 'Medições manuais (GS)',
                        value: periodBgs.isEmpty
                            ? 'Nenhuma no período'
                            : '${periodBgs.first.bgValue} mg/dL (${periodBgs.length})',
                      ),
                      if (periodBoluses.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Text(
                          'Últimos bólus',
                          style: tt.labelMedium!.copyWith(
                            color: bolusColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodBoluses.take(5).map(
                              (b) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.vaccines_rounded,
                                        size: 13, color: bolusColor),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${formatPtNumber(b.insulinUnits, 2)} U · ${b.displayTypePt}',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateFormat('dd/MM HH:mm')
                                          .format(b.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                      if (periodMeals.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Refeições / Hidratos',
                          style: tt.labelMedium!.copyWith(
                            color: p.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodMeals.take(5).map(
                              (m) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.restaurant_rounded,
                                        size: 13, color: p.accent),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${m.carbsGrams.round()} g de hidratos',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      m.displayTime ??
                                          DateFormat('dd/MM HH:mm')
                                              .format(m.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                      if (periodBgs.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Medições com o medidor à mão (GS)',
                          style: tt.labelMedium!.copyWith(
                            color: bgMeterColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodBgs.take(5).map(
                              (bg) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.bloodtype_rounded,
                                        size: 13, color: bgMeterColor),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${bg.bgValue} mg/dL · ${bg.isCalibration ? "Calibração" : "Medidor"}',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateFormat('dd/MM HH:mm')
                                          .format(bg.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 170,
                child: ExpandableSectionCard(
                  title: 'Variabilidade e SmartGuard',
                  subtitle:
                      'Desvio-padrão, CV% e Auto-Basal (${selectedTirPeriod.shortLabel})',
                  expanded: showAdvancedStats,
                  onChanged: onToggleAdvancedStats,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      InfoLine(
                        label: 'Desvio-padrão',
                        value: periodSd != null
                            ? '${formatPtNumber(periodSd, 1)} mg/dL'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      InfoLine(
                        label: 'Coeficiente de variação (CV)',
                        value: periodCv != null
                            ? '${formatPtNumber(periodCv, 1)}%'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      InfoLine(
                        label: 'Auto-Basal SmartGuard',
                        value: periodAutoBasals.isEmpty
                            ? '--'
                            : '${formatPtNumber(totalPeriodAutoBasal, 2)} U (${periodAutoBasals.length})',
                      ),
                      const SizedBox(height: 10),
                      InfoLine(
                        label: 'Leituras válidas (30 dias)',
                        value: '$sgCount30d',
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

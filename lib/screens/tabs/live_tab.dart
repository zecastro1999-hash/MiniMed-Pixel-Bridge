import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/pump_telemetry.dart';
import '../../services/carelink_service.dart';
import '../../services/emergency_alert_service.dart';
import '../../services/gemini_assistant_service.dart';
import '../../services/glucose_prediction_service.dart';
import '../../services/sport_prediction_service.dart';
import '../../services/time_in_range_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/glucose_chart_card.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/tir_ring_painter.dart';
import 'tab_shared_widgets.dart';

class LiveTab extends StatelessWidget {
  final ValueListenable<DateTime> clockTick;
  final PumpTelemetry telemetry;
  final TargetRangeConfig targetRange;
  final CareLinkSessionStatus careLinkStatus;
  final EmergencyAlertConfig emergencyConfig;
  final SportEvaluationResult sportEval;
  final GlucosePredictionResult prediction30m;
  final ProactiveDropAssessment dropAssessment;
  final int chartHours;
  final ValueChanged<int> onChartHoursChanged;
  final Future<void> Function() onRefresh;
  final VoidCallback onOpenCareLinkSheet;
  final VoidCallback onNavigateToSport;
  final VoidCallback onNavigateToAssistant;
  final VoidCallback onNavigateToMetrics;

  const LiveTab({
    super.key,
    required this.clockTick,
    required this.telemetry,
    required this.targetRange,
    required this.careLinkStatus,
    required this.emergencyConfig,
    required this.sportEval,
    required this.prediction30m,
    required this.dropAssessment,
    required this.chartHours,
    required this.onChartHoursChanged,
    required this.onRefresh,
    required this.onOpenCareLinkSheet,
    required this.onNavigateToSport,
    required this.onNavigateToAssistant,
    required this.onNavigateToMetrics,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: onRefresh,
      child: ValueListenableBuilder<DateTime>(
        valueListenable: clockTick,
        builder: (context, now, _) {
          final tir24 = TimeInRangeService.computeWindowMetrics(
            readings: telemetry.sgHistory,
            period: TirPeriod.h24,
            range: targetRange,
            asOf: now,
          );
          final streak = TimeInRangeService.computeInRangeStreak(
            readings: telemetry.sgHistory,
            range: targetRange,
            asOf: now,
          );

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              if (careLinkStatus == CareLinkSessionStatus.reauthRequired) ...[
                AnimatedSectionEntrance(
                  delayMs: 0,
                  child: _buildActionableAlertBanner(
                    context,
                    text: 'Sessão CareLink expirada — necessária nova autenticação.',
                    actionLabel: 'Renovar',
                    onTap: onOpenCareLinkSheet,
                  ),
                ),
                const SizedBox(height: 14),
              ],

              if (telemetry.sensorAlerts.isNotEmpty) ...[
                for (int i = 0; i < telemetry.sensorAlerts.length; i++) ...[
                  AnimatedSectionEntrance(
                    delayMs: i * 45,
                    child: _buildSensorAlertCard(
                      context,
                      telemetry.sensorAlerts[i],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ],

              // 1. Glicose Atual + Seta + Idade + Nota subtil de previsão
              AnimatedSectionEntrance(
                delayMs: 25,
                child: _buildCurrentGlucoseHeroCard(
                  context,
                  now,
                  prediction30m,
                ),
              ),
              const SizedBox(height: 16),

              // 2. Gráfico de Glicose (120Hz draw reveal, gap-aware + eventos)
              AnimatedSectionEntrance(
                delayMs: 75,
                child: GlucoseChartCard(
                  sgHistory: telemetry.sgHistory,
                  mealMarkers: telemetry.mealMarkers,
                  bolusMarkers: telemetry.bolusMarkers,
                  bgMarkers: telemetry.bgMarkers,
                  chartHours: chartHours,
                  targetRange: targetRange,
                  asOf: now,
                  onHoursChanged: onChartHoursChanged,
                ),
              ),
              const SizedBox(height: 16),

              // 3. Previsão 30 minutos consolidada com aviso proativo de descida & HC
              AnimatedSectionEntrance(
                delayMs: 120,
                child: _buildPredictionCard(
                  context,
                  now,
                  prediction30m,
                  dropAssessment,
                ),
              ),
              const SizedBox(height: 16),

              // 4. Registos recentes: Medidor (GS), Hidratos e Bólus
              AnimatedSectionEntrance(
                delayMs: 160,
                child: _buildRecentPumpEventsCard(context, now),
              ),
              const SizedBox(height: 16),

              // 5. Tempo no Alvo + Cronómetro contínuo
              AnimatedSectionEntrance(
                delayMs: 195,
                child: _buildLiveTirCard(context, tir24, streak),
              ),
              const SizedBox(height: 16),

              // 6. Contexto de desporto apenas quando ativo ou em recuperação
              if (sportEval.isExerciseActiveOrRecovery) ...[
                AnimatedSectionEntrance(
                  delayMs: 225,
                  child: _buildActiveSportBanner(context, sportEval),
                ),
                const SizedBox(height: 16),
              ],

              // 7. Informações adicionais (IOB, Reservatório, Sensor, Bateria, Suspensão)
              AnimatedSectionEntrance(
                delayMs: 245,
                child: _buildAdditionalInfoCard(context, now),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSensorAlertCard(BuildContext context, SensorAlert alert) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    final Color bg;
    final Color border;
    final Color accent;
    final Color textColor;
    final IconData icon;

    switch (alert.severity) {
      case SensorAlertSeverity.critical:
        bg = p.hypoSurface;
        border = p.hypoAlert.withValues(alpha: 0.45);
        accent = p.hypoAlert;
        textColor = p.hypoText;
        icon = Icons.sensors_off_rounded;
        break;
      case SensorAlertSeverity.warning:
        bg = p.hyperSurface;
        border = p.hyperAlert.withValues(alpha: 0.45);
        accent = p.hyperAlert;
        textColor = p.hyperText;
        icon = Icons.sync_problem_rounded;
        break;
      case SensorAlertSeverity.info:
        bg = p.cardHero;
        border = p.accent.withValues(alpha: 0.35);
        accent = p.accent;
        textColor = p.textPrimary;
        icon = Icons.info_outline_rounded;
        break;
    }

    return TactileCard(
      color: bg,
      borderColor: border,
      glowColor: accent,
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        alert.titlePt,
                        style: tt.titleMedium!.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (alert.timestamp != null)
                      Text(
                        DateFormat('HH:mm').format(alert.timestamp!.toLocal()),
                        style: tt.labelSmall!.copyWith(
                          color: textColor.withValues(alpha: 0.78),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                if (alert.messagePt.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    alert.messagePt,
                    style: tt.bodySmall!.copyWith(color: textColor),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentPumpEventsCard(BuildContext context, DateTime now) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final Color bgMeterColor = isDark
        ? const Color(0xFF56D8E6)
        : const Color(0xFF007A87);
    final Color bolusColor = isDark
        ? const Color(0xFFB39DDB)
        : const Color(0xFF5E35B1);

    final recentBoluses = telemetry.bolusesInWindow(
      const Duration(hours: 24),
      now: now,
    );
    final recentMeals = telemetry.mealsInWindow(
      const Duration(hours: 24),
      now: now,
    );
    final recentBgs = telemetry.bgReadingsInWindow(
      const Duration(hours: 24),
      now: now,
    );

    final latestBolus = recentBoluses.isNotEmpty ? recentBoluses.first : null;
    final latestMeal = recentMeals.isNotEmpty ? recentMeals.first : null;
    final latestBg = recentBgs.isNotEmpty ? recentBgs.first : null;

    final totalBolus24h = recentBoluses.fold<double>(
      0.0,
      (sum, b) => sum + b.insulinUnits,
    );
    final totalCarbs24h = recentMeals.fold<double>(
      0.0,
      (sum, m) => sum + m.carbsGrams,
    );

    return TactileCard(
      onTap: () {
        HapticFeedback.selectionClick();
        onNavigateToMetrics();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Registos da bomba (24h)', style: tt.titleMedium),
              ),
              Text(
                'Ver detalhes',
                style: tt.labelSmall!.copyWith(
                  color: p.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 18, color: p.accent),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildEventPillTile(
                  context,
                  icon: Icons.vaccines_rounded,
                  tint: bolusColor,
                  label: 'Último bólus',
                  value: latestBolus != null
                      ? '${formatPtNumber(latestBolus.insulinUnits, 2)} U'
                      : '--',
                  subtitle: latestBolus != null
                      ? '${DateFormat('HH:mm').format(latestBolus.timestamp.toLocal())} · ${formatPtNumber(totalBolus24h, 1)}U/24h'
                      : 'Sem bólus 24h',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildEventPillTile(
                  context,
                  icon: Icons.restaurant_rounded,
                  tint: p.accent,
                  label: 'Hidratos',
                  value: latestMeal != null
                      ? '${latestMeal.carbsGrams.round()} g'
                      : '--',
                  subtitle: latestMeal != null
                      ? '${latestMeal.displayTime ?? DateFormat('HH:mm').format(latestMeal.timestamp.toLocal())} · ${totalCarbs24h.round()}g/24h'
                      : 'Sem refeições 24h',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildEventPillTile(
            context,
            icon: Icons.bloodtype_rounded,
            tint: bgMeterColor,
            label: 'Medição manual (Medidor / GS)',
            value: latestBg != null ? '${latestBg.bgValue} mg/dL' : '--',
            subtitle: latestBg != null
                ? '${latestBg.isCalibration ? "Calibração" : "Glicemia capilar"} às ${DateFormat('HH:mm').format(latestBg.timestamp.toLocal())}${recentBgs.length > 1 ? " · ${recentBgs.length} registos (24h)" : ""}'
                : 'Nenhuma medição capilar registada nas últimas 24h',
            fullWidth: true,
          ),
        ],
      ),
    );
  }

  Widget _buildEventPillTile(
    BuildContext context, {
    required IconData icon,
    required Color tint,
    required String label,
    required String value,
    required String subtitle,
    bool fullWidth = false,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Container(
      width: fullWidth ? double.infinity : null,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      decoration: BoxDecoration(
        color: p.cardSubtle,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: tint, size: 17),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: tt.labelSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: tt.titleMedium!.copyWith(
                    fontSize: 15.5,
                    color: value == '--' ? p.textSecondary : p.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: tt.labelSmall!.copyWith(
                    fontSize: 10.5,
                    color: p.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionableAlertBanner(
    BuildContext context, {
    required String text,
    required String actionLabel,
    required VoidCallback onTap,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return TactileCard(
      color: p.hypoSurface,
      borderColor: p.hypoAlert.withValues(alpha: 0.35),
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(Icons.lock_reset_rounded, color: p.hypoAlert, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: tt.bodySmall!.copyWith(
                color: p.hypoText,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: onTap,
            child: Text(
              actionLabel,
              style: tt.labelLarge!.copyWith(color: p.accent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentGlucoseHeroCard(
    BuildContext context,
    DateTime now,
    GlucosePredictionResult pred30,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    final hasSg = telemetry.sgValue != null;
    final hasSensorFault = telemetry.hasActiveSensorFault;
    final primaryAlert = telemetry.primarySensorAlert;
    final stale = telemetry.isReadingStaleAt(now);
    final ageLabel = telemetry.timeSinceReadingLabelAt(now);

    final Color sgColor = hasSensorFault && !hasSg
        ? p.hyperAlert
        : (!hasSg || stale
              ? p.textSecondary
              : (telemetry.sgValue! < targetRange.lowMgDl
                    ? p.hypoAlert
                    : (telemetry.sgValue! > targetRange.highMgDl
                          ? p.hyperAlert
                          : p.textPrimary)));

    final Color? cardGlow = !hasSg
        ? (hasSensorFault ? p.hyperAlert : null)
        : (stale
              ? null
              : (telemetry.sgValue! < targetRange.lowMgDl
                    ? p.hypoAlert
                    : (telemetry.sgValue! > targetRange.highMgDl
                          ? p.hyperAlert
                          : p.accent)));

    final String stateLabel = hasSensorFault && !hasSg
        ? (primaryAlert?.titlePt ?? 'Aviso do sensor')
        : (hasSg ? telemetry.glycemicStatePt(targetRange) : 'Sem leitura');

    final bool showHeroInlinePred =
        hasSg &&
        !stale &&
        !hasSensorFault &&
        pred30.hasNumericEstimate &&
        pred30.confidence != PredictionConfidence.low;

    return TactileCard(
      color: p.cardHero,
      glowColor: cardGlow,
      borderRadius: 28,
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: (stale && hasSg) || (hasSensorFault && !hasSg)
                      ? p.hypoSurface
                      : p.cardSubtle.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  stateLabel,
                  style: tt.labelMedium!.copyWith(
                    color: (stale && hasSg) || (hasSensorFault && !hasSg)
                        ? p.hypoAlert
                        : (telemetry.sgValue != null &&
                                  telemetry.sgValue! < targetRange.lowMgDl
                              ? p.hypoAlert
                              : p.accent),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: stale && hasSg
                      ? p.hypoSurface
                      : p.cardSubtle.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LivePulseIndicator(
                      color: !hasSg
                          ? (hasSensorFault ? p.hyperAlert : p.textMuted)
                          : (stale ? p.hypoAlert : p.okGreen),
                      pulse: hasSg && !stale && !hasSensorFault,
                      size: 6.5,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      hasSg
                          ? (stale ? '$ageLabel · antiga' : ageLabel)
                          : telemetry.dataSource,
                      style: tt.labelSmall!.copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: stale && hasSg ? p.hypoText : p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      AnimatedMetricNumber(
                        value: hasSg ? telemetry.sgValue!.toDouble() : null,
                        decimals: 0,
                        placeholder: '--',
                        duration: const Duration(milliseconds: 520),
                        style: tt.displayLarge!.copyWith(color: sgColor),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'mg/dL',
                        style: tt.titleMedium!.copyWith(
                          color: p.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (hasSg) ...[
                const SizedBox(width: 12),
                AnimatedTrendBadge(
                  arrow: telemetry.trendArrow,
                  trendCode: telemetry.sgTrend,
                  tintColor: sgColor == p.textPrimary ? p.accent : sgColor,
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                hasSensorFault && !hasSg
                    ? (primaryAlert?.messagePt ??
                          'Sensor temporariamente indisponível — média protegida.')
                    : (hasSg
                          ? '${telemetry.trendDescriptionPt()} · ${telemetry.dataSource}'
                          : 'A aguardar leitura real via CareLink ou MiniMed Mobile'),
                style: tt.bodyMedium,
              ),
              if (showHeroInlinePred)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: p.cardSubtle.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Text(
                    '30 min: ~${pred30.estimatedSg30m} mg/dL',
                    style: tt.labelSmall!.copyWith(
                      color: p.accent,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String? _activePriorityAlertText(DateTime now) {
    final primaryAlert = telemetry.primarySensorAlert;
    if (primaryAlert != null && primaryAlert.invalidatesCurrentSg) {
      return '⚠️ ${primaryAlert.titlePt}';
    }
    final sg = telemetry.sgValue;
    if (sg == null) return null;
    if (telemetry.isReadingStaleAt(now)) {
      return '⚠️ Leitura desatualizada (${telemetry.timeSinceReadingLabelAt(now)})';
    }
    if (sg < 54) {
      return '⚠️ Alerta crítico: hipoglicemia grave';
    }
    if (sg < targetRange.lowMgDl) {
      return '⚠️ Atenção: glicose abaixo do alvo';
    }
    if (telemetry.sgTrend == 'DOWN_DOUBLE' ||
        telemetry.sgTrend == 'DOUBLE_DOWN') {
      return '⚠️ Atenção: glicose a descer rapidamente';
    }
    if (sg > 250) {
      return '⚠️ Atenção: glicose muito elevada';
    }
    if (telemetry.sgTrend == 'UP_DOUBLE' || telemetry.sgTrend == 'DOUBLE_UP') {
      return '⚠️ Atenção: glicose a subir rapidamente';
    }
    return null;
  }

  Widget _buildPredictionCard(
    BuildContext context,
    DateTime now,
    GlucosePredictionResult pred,
    ProactiveDropAssessment dropAssessment,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final activeAlert = _activePriorityAlertText(now);
    final isAlertShown = activeAlert != null;
    final hasDropAdvice = dropAssessment.isNotable;
    final isUrgent = isAlertShown || dropAssessment.shouldWarn;
    final isEmergency = EmergencyAlertService.isEmergencyCondition(
      telemetry: telemetry,
      prediction30m: pred,
      config: emergencyConfig,
      asOf: now,
    );

    final Color cardBg = isUrgent
        ? p.hypoSurface
        : (hasDropAdvice ? p.hyperSurface : p.cardPrimary);
    final Color accentColor = isUrgent
        ? p.hypoAlert
        : (hasDropAdvice ? p.hyperAlert : p.accent);
    final Color bodyFg = isUrgent
        ? p.hypoText
        : (hasDropAdvice ? p.hyperText : p.textPrimary);

    final String headline = isAlertShown
        ? activeAlert
        : (pred.hasNumericEstimate
              ? '~ ${pred.estimatedSg30m} mg/dL'
              : (pred.isAvailable
                    ? 'Tendência ${pred.direction.phrasePt}'
                    : 'Previsão indisponível'));

    final String subline = isAlertShown
        ? (pred.hasNumericEstimate
              ? 'Previsão 30 min: ~${pred.estimatedSg30m} mg/dL (${pred.lowerBoundSg30m}–${pred.upperBoundSg30m}) · ${pred.direction.phrasePt}'
              : 'Alerta prioritário baseado na leitura atual medida pela bomba.')
        : pred.hasNumericEstimate
        ? 'Intervalo estimado: ${pred.lowerBoundSg30m}–${pred.upperBoundSg30m} mg/dL (${pred.direction.phrasePt})'
        : (pred.availability == PredictionAvailability.qualitativeOnly &&
                  dropAssessment.predicted30mSg != null
              ? 'Tendência ${pred.direction.phrasePt} · estimativa orientativa de risco'
              : pred.reason);

    String pillCategory(String value) {
      final separator = value.indexOf(':');
      return (separator < 0 ? value : value.substring(0, separator))
          .trim()
          .toLowerCase();
    }

    final seenPillCategories = <String>{};
    final pills = <String>[
      for (final pill in [
        ...dropAssessment.activeConditionsPt,
        ...pred.contextFactors,
      ])
        if (seenPillCategories.add(pillCategory(pill))) pill,
    ];

    return TactileCard(
      color: cardBg,
      borderColor: (isUrgent || hasDropAdvice)
          ? accentColor.withValues(alpha: 0.45)
          : p.borderSubtle,
      glowColor: (isUrgent || hasDropAdvice) ? accentColor : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isAlertShown
                      ? 'Previsão 30 min · Alerta prioritário'
                      : (hasDropAdvice
                            ? 'Daqui a 30 min · Assistente de descida'
                            : 'Daqui a 30 min'),
                  style: tt.titleMedium!.copyWith(
                    color: accentColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (!isAlertShown && pred.confidence != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: (hasDropAdvice
                        ? accentColor.withValues(alpha: 0.14)
                        : p.cardSubtle),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    pred.confidence!.labelPt,
                    style: tt.labelSmall!.copyWith(
                      color: bodyFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            child: Align(
              key: ValueKey(headline),
              alignment: Alignment.centerLeft,
              child: Text(
                headline,
                style: tt.headlineMedium!.copyWith(color: bodyFg),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subline,
            style: tt.bodyMedium!.copyWith(
              color: (isUrgent || hasDropAdvice)
                  ? bodyFg.withValues(alpha: 0.88)
                  : null,
            ),
          ),
          if (hasDropAdvice) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: accentColor.withValues(alpha: 0.28)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        dropAssessment.shouldWarn
                            ? Icons.warning_amber_rounded
                            : Icons.trending_down_rounded,
                        color: accentColor,
                        size: 18,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          dropAssessment.headlinePt,
                          style: tt.labelLarge!.copyWith(
                            color: accentColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (dropAssessment.suggestedFastCarbsGrams != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: accentColor,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            dropAssessment.includesSlowCarbFollowUp
                                ? '~${dropAssessment.suggestedFastCarbsGrams}g HC + lentos'
                                : '~${dropAssessment.suggestedFastCarbsGrams}g HC rápidos',
                            style: tt.labelSmall!.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    dropAssessment.summaryPt,
                    style: tt.bodySmall!.copyWith(color: bodyFg, height: 1.32),
                  ),
                ],
              ),
            ),
          ],
          if (pills.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: pills
                  .map(
                    (f) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (isUrgent || hasDropAdvice)
                            ? accentColor.withValues(alpha: 0.14)
                            : p.cardSubtle,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        f,
                        style: tt.labelSmall!.copyWith(
                          color: bodyFg,
                          fontWeight: (isUrgent || hasDropAdvice)
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          if (hasDropAdvice || isEmergency) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  HapticFeedback.selectionClick();
                  onNavigateToAssistant();
                },
                style: OutlinedButton.styleFrom(
                  foregroundColor: accentColor,
                  side: BorderSide(color: accentColor.withValues(alpha: 0.45)),
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                label: const Text('Abrir Assistente'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLiveTirCard(
    BuildContext context,
    TimeInRangeSummary tir24,
    InRangeStreakResult streak,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final pct = tir24.inRangePercent;

    return TactileCard(
      onTap: onNavigateToMetrics,
      child: Row(
        children: [
          TirRingWidget(
            inRangePercent: pct,
            belowPercent: tir24.belowRangePercent,
            abovePercent: tir24.aboveRangePercent,
            size: 88,
            strokeWidth: 9,
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('Tempo no alvo: ', style: tt.titleMedium),
                    AnimatedMetricNumber(
                      value: pct,
                      decimals: 0,
                      placeholder: '--',
                      suffix: '%',
                      style: tt.titleMedium!.copyWith(color: p.accent),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  streak.displayLabelPt,
                  style: tt.bodyMedium!.copyWith(
                    color: p.accent,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  tir24.hasSufficientData
                      ? 'Últimas 24h · Cobertura ${tir24.coveragePercent.round()}%'
                      : 'Dados insuficientes nas últimas 24h',
                  style: tt.bodySmall,
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textSecondary),
        ],
      ),
    );
  }

  Widget _buildActiveSportBanner(
    BuildContext context,
    SportEvaluationResult eval,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final workout = eval.activeOrRecoveryWorkout;

    return TactileCard(
      color: p.cardHero.withValues(alpha: 0.85),
      padding: const EdgeInsets.all(16),
      onTap: onNavigateToSport,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.cardSubtle,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              Icons.directions_run_rounded,
              color: p.accent,
              size: 20,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${eval.state.labelPt} · ${workout?.displayActivityName ?? "Exercício"}',
                  style: tt.labelLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  eval.riskLevel.labelPt,
                  style: tt.bodySmall!.copyWith(color: p.accent),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textSecondary),
        ],
      ),
    );
  }

  Widget _buildAdditionalInfoCard(BuildContext context, DateTime now) {
    final tt = Theme.of(context).textTheme;
    final iobStr = telemetry.activeInsulin != null
        ? '${formatPtNumber(telemetry.activeInsulin!, 2)} U'
        : '--';
    final resStr = telemetry.reservoirRemaining != null
        ? '${formatPtNumber(telemetry.reservoirRemaining!, 1)} U'
        : '--';
    final batteryStr = telemetry.pumpBatteryDisplay;
    final sensorStr = telemetry.sensorRemainingDisplay;

    final remCarbs = telemetry.estimatedRemainingCarbsAt(now);
    final showCarbs = remCarbs != null && remCarbs >= 1.0;

    return TactileCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Estado da bomba e insulina', style: tt.titleMedium),
          const SizedBox(height: 14),
          MetricGrid(
            items: [
              MetricTileData(
                label: 'Insulina ativa',
                value: iobStr,
                highlight: true,
              ),
              MetricTileData(label: 'Reservatório', value: resStr),
              MetricTileData(label: 'Estado do sensor', value: sensorStr),
              MetricTileData(label: 'Bateria da bomba', value: batteryStr),
            ],
          ),
          if (telemetry.isInsulinSuspended) ...[
            const SizedBox(height: 12),
            InfoLine(
              label: 'Suspensão SmartGuard',
              value: telemetry.suspensionReason ?? 'Insulina suspensa',
              highlight: true,
            ),
          ],
          if (showCarbs) ...[
            const SizedBox(height: 12),
            InfoLine(
              label: 'Hidratos em absorção (estimativa)',
              value: '~${remCarbs.round()} g',
            ),
          ],
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:health/health.dart';
import 'package:intl/intl.dart';
import '../../services/sport_prediction_service.dart';
import '../../services/telemetry_history_store.dart';
import '../../services/time_in_range_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion_widgets.dart';
import 'tab_shared_widgets.dart';

class SportTab extends StatelessWidget {
  final SportEvaluationResult sportEval;
  final FitbitHealthMetrics fitbitMetrics;
  final bool healthPermissionsGranted;
  final bool isRequestingHealthAuth;
  final ManualWorkoutSession? manualWorkout;
  final HealthWorkoutActivityType selectedManualSport;
  final ValueChanged<HealthWorkoutActivityType> onSelectManualSport;
  final VoidCallback onStartManualWorkout;
  final VoidCallback onStopManualWorkout;
  final VoidCallback onAuthorizeHealthConnect;
  final VoidCallback onRefreshFitbit;
  final Future<void> Function() onRefresh;

  const SportTab({
    super.key,
    required this.sportEval,
    required this.fitbitMetrics,
    required this.healthPermissionsGranted,
    required this.isRequestingHealthAuth,
    required this.manualWorkout,
    required this.selectedManualSport,
    required this.onSelectManualSport,
    required this.onStartManualWorkout,
    required this.onStopManualWorkout,
    required this.onAuthorizeHealthConnect,
    required this.onRefreshFitbit,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final eval = sportEval;
    final fitbit = fitbitMetrics;
    final workout = eval.activeOrRecoveryWorkout;
    final bool showAuthPrompt =
        !fitbit.authorized && !fitbit.hasAnyData && !healthPermissionsGranted;

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
        children: [
          // Sport State & Prudent Assessment Card
          TactileCard(
            color: p.cardHero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: eval.state == SportActivityState.active
                            ? p.accent
                            : (eval.state == SportActivityState.recovery
                                ? p.pillSurface
                                : p.cardSubtle),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        eval.state.labelPt,
                        style: tt.labelMedium!.copyWith(
                          fontWeight: FontWeight.w600,
                          color: eval.state == SportActivityState.none
                              ? p.textSecondary
                              : (eval.state == SportActivityState.recovery
                                  ? p.onPillSurface
                                  : p.onAccent),
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (eval.isExerciseActiveOrRecovery && workout != null)
                      Text(
                        workout.displayActivityName,
                        style: tt.labelLarge,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  eval.riskLevel.labelPt,
                  style: tt.headlineMedium!.copyWith(
                    color: eval.riskLevel == SportRiskLevel.falling
                        ? p.hypoAlert
                        : (eval.riskLevel == SportRiskLevel.elevatedDropRisk
                            ? p.hyperAlert
                            : p.textPrimary),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  eval.summaryTextPt,
                  style: tt.bodyLarge,
                ),
                if (eval.state == SportActivityState.active &&
                    workout != null) ...[
                  const SizedBox(height: 14),
                  MetricGrid(items: [
                    MetricTileData(
                      label: 'Duração decorrida',
                      value:
                          '${eval.activeElapsed?.inMinutes ?? workout.durationMinutes} min',
                      highlight: true,
                    ),
                    MetricTileData(
                      label: 'Freq. cardíaca',
                      value: eval.availableHeartRateBpm != null
                          ? '${eval.availableHeartRateBpm} bpm'
                          : 'Indisponível',
                    ),
                  ]),
                ] else if (eval.state == SportActivityState.recovery &&
                    workout != null) ...[
                  const SizedBox(height: 14),
                  MetricGrid(items: [
                    MetricTileData(
                      label: 'Último treino',
                      value: workout.displayActivityName,
                    ),
                    MetricTileData(
                      label: 'Terminou há',
                      value: TimeInRangeSummary.formatDurationPt(
                        eval.timeSinceWorkoutEnded ?? Duration.zero,
                      ),
                    ),
                  ]),
                ],
                if (eval.contributingFactors.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  ...eval.contributingFactors.map(
                    (f) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $f', style: tt.bodySmall),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  eval.experimentalDisclaimer,
                  style: tt.labelSmall!.copyWith(fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Manual Workout Controls
          TactileCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Controlo manual de treino', style: tt.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Útil quando a sincronização Health Connect do relógio apenas chega após terminar a atividade.',
                  style: tt.bodySmall,
                ),
                const SizedBox(height: 12),
                if (manualWorkout != null && manualWorkout!.isOngoing) ...[
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.hypoAlert,
                        foregroundColor: p.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      onPressed: onStopManualWorkout,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Terminar treino em curso'),
                    ),
                  ),
                ] else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children:
                        SportPredictionService.supportedManualTypes.map((type) {
                      final selected = selectedManualSport == type;
                      return ChoiceChip(
                        label: Text(
                          FitbitWorkoutSummary.workoutDisplayNamePt(type),
                        ),
                        selected: selected,
                        labelStyle: tt.labelMedium!.copyWith(
                          color: selected ? p.onAccent : p.textPrimary,
                        ),
                        selectedColor: p.accent,
                        backgroundColor: p.cardSubtle,
                        side: BorderSide(color: p.borderSubtle),
                        onSelected: (_) => onSelectManualSport(type),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.accent,
                        foregroundColor: p.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      onPressed: onStartManualWorkout,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(
                        'Iniciar ${FitbitWorkoutSummary.workoutDisplayNamePt(selectedManualSport)}',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Health Connect / Fitbit Overview
          TactileCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Atividade Fitbit · 24h (Health Connect)',
                        style: tt.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Atualizar Health Connect',
                      onPressed:
                          isRequestingHealthAuth ? null : onRefreshFitbit,
                      icon: Icon(Icons.refresh_rounded, color: p.accent),
                    ),
                  ],
                ),
                if (showAuthPrompt) ...[
                  Text(
                    fitbit.errorMessage ??
                        'Autoriza leituras de exercício, frequência cardíaca, calorias, passos e sono no Health Connect.',
                    style: tt.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: p.onAccent,
                    ),
                    onPressed:
                        isRequestingHealthAuth ? null : onAuthorizeHealthConnect,
                    icon: const Icon(Icons.favorite_rounded, size: 18),
                    label: Text(
                      isRequestingHealthAuth
                          ? 'A verificar permissões...'
                          : 'Autorizar leituras Fitbit',
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  MetricGrid(items: [
                    MetricTileData(
                      label: 'Passos (24h)',
                      value:
                          fitbit.steps24h != null ? '${fitbit.steps24h}' : '--',
                    ),
                    MetricTileData(
                      label: 'Calorias ativas',
                      value: fitbit.activeCalories24h != null
                          ? '${fitbit.activeCalories24h!.round()} kcal'
                          : '--',
                    ),
                    MetricTileData(
                      label: 'FC atual / repouso',
                      value:
                          '${fitbit.latestHeartRate ?? "--"} / ${fitbit.restingHeartRate ?? "--"} bpm',
                    ),
                    MetricTileData(
                      label: 'Sono (24h)',
                      value: fitbit.sleepFormatted,
                    ),
                  ]),
                ],
              ],
            ),
          ),

          if (fitbit.workouts24h.isNotEmpty) ...[
            const SizedBox(height: 16),
            TactileCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Treinos registados nas últimas 24h',
                    style: tt.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  ...fitbit.workouts24h.take(4).map((w) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${w.displayActivityName} · ${w.durationMinutes} min',
                            style: tt.labelLarge,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${DateFormat('HH:mm').format(w.startTime)}–${DateFormat('HH:mm').format(w.endTime)} · ${w.activeKcal.round()} kcal${w.avgHr > 0 ? " · ${w.avgHr.round()} bpm" : ""}',
                            style: tt.bodySmall,
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

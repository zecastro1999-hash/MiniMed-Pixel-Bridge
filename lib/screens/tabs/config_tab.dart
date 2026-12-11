import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../models/pump_telemetry.dart';
import '../../services/carelink_service.dart';
import '../../services/emergency_alert_service.dart';
import '../../services/health_connect_service.dart';
import '../../services/telemetry_history_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/motion_widgets.dart';

class ConfigTab extends StatelessWidget {
  final AppThemeController themeController;
  final CareLinkSessionStatus careLinkStatus;
  final CareLinkRefreshDiagnostics? refreshDiag;
  final SyncDiagnosticsSnapshot diagSnapshot;
  final HealthSyncResult? lastTestSyncResult;
  final TargetRangeConfig targetRange;
  final AlcoholContext? alcoholContext;
  final EmergencyAlertConfig emergencyConfig;
  final bool notifAccessGranted;
  final bool postNotifGranted;
  final bool accessibilityAccessGranted;
  final bool healthPermissionsGranted;
  final bool batteryOptIgnored;
  final bool hasGeminiKey;
  final bool smsPermissionGranted;
  final bool isTestingSync;
  final Future<void> Function() onRefresh;
  final VoidCallback onRunTestSync;
  final VoidCallback onOpenCareLinkSheet;
  final VoidCallback onOpenTargetRangeSheet;
  final VoidCallback onAuthorizeHealthConnect;
  final VoidCallback onRequestPostNotif;
  final VoidCallback onOpenAccessibilitySettings;
  final VoidCallback onOpenNotificationListenerSettings;
  final VoidCallback onOpenBatteryOptimizationSettings;
  final VoidCallback onPinWidget;
  final VoidCallback onOpenGeminiKeySheet;
  final VoidCallback onNavigateToAlcoholMode;
  final VoidCallback onOpenEmergencySettingsSheet;
  final VoidCallback onClearLocalCache;

  const ConfigTab({
    super.key,
    required this.themeController,
    required this.careLinkStatus,
    required this.refreshDiag,
    required this.diagSnapshot,
    required this.lastTestSyncResult,
    required this.targetRange,
    required this.alcoholContext,
    required this.emergencyConfig,
    required this.notifAccessGranted,
    required this.postNotifGranted,
    required this.accessibilityAccessGranted,
    required this.healthPermissionsGranted,
    required this.batteryOptIgnored,
    required this.hasGeminiKey,
    required this.smsPermissionGranted,
    required this.isTestingSync,
    required this.onRefresh,
    required this.onRunTestSync,
    required this.onOpenCareLinkSheet,
    required this.onOpenTargetRangeSheet,
    required this.onAuthorizeHealthConnect,
    required this.onRequestPostNotif,
    required this.onOpenAccessibilitySettings,
    required this.onOpenNotificationListenerSettings,
    required this.onOpenBatteryOptimizationSettings,
    required this.onPinWidget,
    required this.onOpenGeminiKeySheet,
    required this.onNavigateToAlcoholMode,
    required this.onOpenEmergencySettingsSheet,
    required this.onClearLocalCache,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool miniMedLocalActive =
        accessibilityAccessGranted || notifAccessGranted;
    final now = DateTime.now();

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: onRefresh,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
        children: [
          // 1. Aparência & Material You Preference
          _buildThemePreferenceCard(context),
          const SizedBox(height: 16),

          // 2. Estado da sincronização (Mandatory Diagnostics Card)
          TactileCard(
            color: p.cardHero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Estado da sincronização',
                  style: tt.titleMedium!.copyWith(color: p.accent),
                ),
                const SizedBox(height: 14),
                _buildDiagRow(
                  context,
                  'MiniMed (listeners locais)',
                  miniMedLocalActive ? 'Ligada' : 'Desligada',
                  ok: miniMedLocalActive,
                ),
                _buildDiagRow(
                  context,
                  'CareLink',
                  careLinkStatus.labelPt,
                  ok: careLinkStatus == CareLinkSessionStatus.connected ||
                      careLinkStatus == CareLinkSessionStatus.refreshing,
                ),
                _buildDiagRow(
                  context,
                  'Renovação automática OAuth2',
                  refreshDiag?.summaryPt ?? '--',
                  ok: refreshDiag?.isVerified ?? false,
                  isWarning: refreshDiag != null &&
                      (refreshDiag!.readiness ==
                              CareLinkRefreshReadiness.incomplete ||
                          refreshDiag!.readiness ==
                              CareLinkRefreshReadiness.failed),
                ),
                _buildDiagRow(
                  context,
                  'Health Connect',
                  diagSnapshot.healthConnectAvailable
                      ? (diagSnapshot.glucoseWriteGranted ||
                              diagSnapshot.fitbitReadGranted
                          ? 'Autorizado'
                          : 'Não autorizado')
                      : 'Indisponível',
                  ok: diagSnapshot.healthConnectAvailable &&
                      (diagSnapshot.glucoseWriteGranted ||
                          diagSnapshot.fitbitReadGranted),
                ),
                _buildDiagRow(
                  context,
                  'Permissão para escrever glicose',
                  diagSnapshot.glucoseWriteGranted ? 'Sim' : 'Não',
                  ok: diagSnapshot.glucoseWriteGranted,
                ),
                _buildDiagRow(
                  context,
                  'Permissão para escrever refeições',
                  diagSnapshot.nutritionWriteGranted ? 'Sim' : 'Não (opcional)',
                  ok: diagSnapshot.nutritionWriteGranted,
                ),
                _buildDiagRow(
                  context,
                  'Última glicemia recebida',
                  diagSnapshot.lastReceivedSg != null
                      ? '${diagSnapshot.lastReceivedSg} mg/dL (${_formatTimestamp(diagSnapshot.lastReceivedSgAt)})'
                      : '--',
                ),
                _buildDiagRow(
                  context,
                  'Última glicemia enviada com sucesso',
                  diagSnapshot.lastSyncedSg != null
                      ? '${diagSnapshot.lastSyncedSg} mg/dL (${_formatTimestamp(diagSnapshot.lastSyncedSgAt)})'
                      : '--',
                ),
                _buildDiagRow(
                  context,
                  'Registos pendentes',
                  '${diagSnapshot.pendingCount}',
                ),
                _buildDiagRow(
                  context,
                  'Último erro de sincronização',
                  diagSnapshot.lastError ?? 'Nenhum',
                  isWarning: diagSnapshot.lastError != null,
                ),
                const SizedBox(height: 12),
                Text(
                  'Nota: a tarefa em segundo plano (~15 min) depende da gestão de bateria do Android e não garante entrega instantânea.',
                  style: tt.labelSmall,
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
                    onPressed: isTestingSync ? null : onRunTestSync,
                    icon: isTestingSync
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: p.onAccent,
                            ),
                          )
                        : const Icon(Icons.play_circle_outline_rounded),
                    label: Text(
                      isTestingSync
                          ? 'A testar sincronização...'
                          : 'Testar sincronização',
                    ),
                  ),
                ),
                if (lastTestSyncResult != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Resultado: ${lastTestSyncResult!.status.labelPt} — ${lastTestSyncResult!.message}',
                    style: tt.bodySmall!.copyWith(color: p.textPrimary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 3. Quick Settings & Permissions Grid
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.cloud_sync_rounded,
                  title: 'CareLink / xDrip+',
                  subtitle: careLinkStatus.labelPt,
                  active: careLinkStatus == CareLinkSessionStatus.connected,
                  onTap: onOpenCareLinkSheet,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.track_changes_rounded,
                  title: 'Intervalo-alvo',
                  subtitle:
                      '${targetRange.lowMgDl}–${targetRange.highMgDl} mg/dL',
                  active: true,
                  onTap: onOpenTargetRangeSheet,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.favorite_rounded,
                  title: 'Health Connect',
                  subtitle: diagSnapshot.glucoseWriteGranted
                      ? 'Escrita ativa'
                      : 'Autorizar',
                  active: healthPermissionsGranted,
                  onTap: onAuthorizeHealthConnect,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.notifications_active_rounded,
                  title: 'Notif. contínua',
                  subtitle: postNotifGranted ? 'Ativa' : 'Autorizar',
                  active: postNotifGranted,
                  onTap: onRequestPostNotif,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.accessibility_new_rounded,
                  title: 'Leitor ecrã 780G',
                  subtitle: accessibilityAccessGranted ? 'Ativo' : 'Ativar',
                  active: accessibilityAccessGranted,
                  onTap: onOpenAccessibilitySettings,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.notifications_none_rounded,
                  title: 'Listener notif.',
                  subtitle: notifAccessGranted ? 'Ativo' : 'Opcional',
                  active: notifAccessGranted,
                  onTap: onOpenNotificationListenerSettings,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.battery_saver_rounded,
                  title: 'Bateria Pixel',
                  subtitle: batteryOptIgnored
                      ? 'Sem restrições'
                      : 'Otimizada (rever)',
                  active: batteryOptIgnored,
                  onTap: onOpenBatteryOptimizationSettings,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.widgets_rounded,
                  title: 'Widget Pixel',
                  subtitle: 'Fixar no ecrã',
                  active: true,
                  onTap: onPinWidget,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.auto_awesome_rounded,
                  title: 'Assistente Gemini',
                  subtitle: hasGeminiKey ? 'API configurada' : 'Configurar chave',
                  active: hasGeminiKey,
                  onTap: onOpenGeminiKeySheet,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  context,
                  icon: Icons.local_bar_rounded,
                  title: 'Modo Álcool',
                  subtitle: (alcoholContext != null &&
                          alcoholContext!.isActiveAt(now))
                      ? 'Ativo (${alcoholContext!.elapsedLabelPtAt(now)})'
                      : 'Desativado',
                  active:
                      alcoholContext != null && alcoholContext!.isActiveAt(now),
                  onTap: onNavigateToAlcoholMode,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Single consolidated Emergency SOS card (no duplicate SOS/112 tile)
          _buildHomeActionTile(
            context,
            icon: Icons.emergency_rounded,
            title: 'Emergência SOS',
            subtitle: emergencyConfig.activeContacts.isEmpty
                ? 'Configurar pais, permissões SMS/GPS e Voz IA 112'
                : 'SOS ≤ ${emergencyConfig.triggerThresholdMgDl} mg/dL · ${emergencyConfig.activeContacts.length} contactos · ${smsPermissionGranted ? "SMS ativo" : "Autorizar SMS"}',
            active: emergencyConfig.autoSmsEnabled &&
                smsPermissionGranted &&
                emergencyConfig.activeContacts.isNotEmpty,
            trailingChevron: true,
            onTap: onOpenEmergencySettingsSheet,
          ),
          const SizedBox(height: 18),

          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: p.textSecondary,
              side: BorderSide(color: p.borderSubtle),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
              ),
            ),
            onPressed: onClearLocalCache,
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Limpar histórico e cache locais'),
          ),
        ],
      ),
    );
  }

  Widget _buildThemePreferenceCard(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return AnimatedBuilder(
      animation: themeController,
      builder: (context, _) {
        final current = themeController.preset;
        return TactileCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.palette_outlined, color: p.accent, size: 19),
                  const SizedBox(width: 8),
                  Text('Aparência e cores', style: tt.titleMedium),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                current.descriptionPt,
                style: tt.bodySmall,
              ),
              const SizedBox(height: 12),
              AnimatedPillSelector<AppColorPreset>(
                options: AppColorPreset.values,
                selected: current,
                expandEqually: true,
                labelBuilder: (preset) => preset.labelPt,
                onSelected: (next) => themeController.setPreset(next),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDiagRow(
    BuildContext context,
    String label,
    String value, {
    bool? ok,
    bool isWarning = false,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final Color valueColor = isWarning
        ? p.hypoAlert
        : (ok == null
            ? p.textPrimary
            : (ok ? p.accent : p.hypoAlert));

    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 5,
            child: Text(label, style: tt.bodySmall),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 5,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: tt.labelMedium!.copyWith(
                fontWeight: FontWeight.w600,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatTimestamp(DateTime? dt) {
    if (dt == null) return '--';
    return DateFormat('HH:mm').format(dt.toLocal());
  }

  Widget _buildHomeActionTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required bool active,
    required VoidCallback onTap,
    bool trailingChevron = false,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return TactileCard(
      color: active ? p.cardHero : p.cardPrimary,
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color:
                  active ? p.accent.withValues(alpha: 0.16) : p.cardSubtle,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              icon,
              color: active ? p.accent : p.textSecondary,
              size: 19,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: tt.labelLarge!.copyWith(fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: tt.labelSmall,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (trailingChevron)
            Icon(
              Icons.chevron_right_rounded,
              color: p.textSecondary,
              size: 20,
            ),
        ],
      ),
    );
  }
}

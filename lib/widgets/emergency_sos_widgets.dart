import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/pump_telemetry.dart';
import '../services/emergency_alert_service.dart';
import '../services/glucose_prediction_service.dart';
import '../services/sport_prediction_service.dart';
import '../services/telemetry_history_store.dart';
import '../theme/app_theme.dart';
import 'motion_widgets.dart';

enum _SosFlowStage {
  preSmsConfirm, // Brief grace period on manual SOS before sending SMS
  waitingForResponse, // 10-minute escalation timer after alerting parents
  sirenWarning, // 15-second max-volume siren before launching 112
  ready112Voice, // 112 dialer opened + PT-PT AI Voice readout + bystander script
}

/// Full 3-stage severe hypoglycemia emergency escalation modal:
/// 1) Sends AI SMS report (+ GPS) to parents when sensor reads < 40 mg/dL (or manual SOS)
/// 2) Waits [config.escalationWaitMinutes] (default 10 min) for user to cancel if conscious
/// 3) Triggers [config.sirenWarningSeconds] (default 15s) MAX-VOLUME siren + vibration
/// 4) Sends urgent 112 escalation SMS to parents, opens 112 dialer (1-tap), and reads
///    the PSP/GNR -> INEM/CODU medical report + GPS aloud in PT-PT via Android TTS.
Future<EmergencyDispatchResult?> showEmergencyCountdownDialog({
  required BuildContext context,
  required EmergencyAlertService emergencyService,
  required EmergencyAlertConfig config,
  required PumpTelemetry telemetry,
  required GlucosePredictionResult prediction30m,
  required SportEvaluationResult sportEval,
  AlcoholContext? alcoholContext,
  bool manualSos = false,
}) async {
  HapticFeedback.heavyImpact();

  return showDialog<EmergencyDispatchResult?>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _EmergencyEscalationDialog(
      emergencyService: emergencyService,
      config: config,
      telemetry: telemetry,
      prediction30m: prediction30m,
      sportEval: sportEval,
      alcoholContext: alcoholContext,
      manualSos: manualSos,
    ),
  );
}

class _EmergencyEscalationDialog extends StatefulWidget {
  final EmergencyAlertService emergencyService;
  final EmergencyAlertConfig config;
  final PumpTelemetry telemetry;
  final GlucosePredictionResult prediction30m;
  final SportEvaluationResult sportEval;
  final AlcoholContext? alcoholContext;
  final bool manualSos;

  const _EmergencyEscalationDialog({
    required this.emergencyService,
    required this.config,
    required this.telemetry,
    required this.prediction30m,
    required this.sportEval,
    this.alcoholContext,
    required this.manualSos,
  });

  @override
  State<_EmergencyEscalationDialog> createState() =>
      _EmergencyEscalationDialogState();
}

class _EmergencyEscalationDialogState
    extends State<_EmergencyEscalationDialog> {
  late _SosFlowStage _stage;
  late int _secondsLeft;
  Timer? _timer;
  bool _isBusy = false;
  bool _isVoiceSpeaking = false;
  EmergencyLocation? _location;
  String? _preparedReport;
  bool _reportByGemini = false;
  EmergencyDispatchResult? _parentSmsResult;
  late String _voiceScript112;

  @override
  void initState() {
    super.initState();
    _voiceScript112 = EmergencyAlertService.build112VoiceScriptPt(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
    );
    _stage = _SosFlowStage.preSmsConfirm;
    _secondsLeft = widget.config.countdownSeconds;
    unawaited(widget.emergencyService.setKeepScreenOn(true));
    _bootstrapEmergency();
  }

  Future<void> _bootstrapEmergency() async {
    final loc = await widget.emergencyService.fetchEmergencyLocation();
    if (!mounted) return;
    _location = loc;
    _voiceScript112 = EmergencyAlertService.build112VoiceScriptPt(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
      location: loc,
    );
    final (text, byAi) =
        await widget.emergencyService.generateAiEmergencyReport(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
      location: loc,
      manualSos: widget.manualSos,
    );
    if (!mounted) return;
    setState(() {
      _preparedReport = text;
      _reportByGemini = byAi;
    });
    _startStageTimer();
  }

  void _startStageTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        timer.cancel();
        _advanceStage();
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  Future<void> _advanceStage() async {
    switch (_stage) {
      case _SosFlowStage.preSmsConfirm:
        await _sendParentSmsAndStart10MinWait();
        break;
      case _SosFlowStage.waitingForResponse:
        await _enterSirenStage();
        break;
      case _SosFlowStage.sirenWarning:
        await _enter112AndVoiceStage();
        break;
      case _SosFlowStage.ready112Voice:
        break;
    }
  }

  Future<void> _sendParentSmsAndStart10MinWait() async {
    if (_isBusy) return;
    _timer?.cancel();
    setState(() => _isBusy = true);

    final res = await widget.emergencyService.dispatchEmergencySms(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
      location: _location,
      manualSos: widget.manualSos,
      is112Escalation: false,
      preGeneratedReport: _preparedReport,
      preGeneratedByGemini: _reportByGemini,
    );
    if (!mounted) return;
    setState(() {
      _parentSmsResult = res;
      _isBusy = false;
      _stage = _SosFlowStage.waitingForResponse;
      _secondsLeft = widget.config.escalationWaitMinutes * 60;
    });
    _startStageTimer();
  }

  Future<void> _enterSirenStage() async {
    _timer?.cancel();
    HapticFeedback.heavyImpact();
    setState(() {
      _stage = _SosFlowStage.sirenWarning;
      _secondsLeft = widget.config.sirenWarningSeconds;
    });
    await widget.emergencyService.startEmergencySiren(
      durationSeconds: widget.config.sirenWarningSeconds,
    );
    if (!mounted) return;
    _startStageTimer();
  }

  Future<void> _enter112AndVoiceStage() async {
    _timer?.cancel();
    await widget.emergencyService.stopEmergencySiren();
    if (!mounted) return;

    setState(() {
      _stage = _SosFlowStage.ready112Voice;
      _secondsLeft = 0;
    });

    // Send 2nd urgent escalation SMS to parents so they can ALSO call 112 with GPS
    unawaited(widget.emergencyService.dispatchEmergencySms(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
      location: _location,
      manualSos: widget.manualSos,
      is112Escalation: true,
    ));

    // Speak the 112 Portugal (PSP/GNR -> INEM/CODU) script aloud on max speaker volume
    if (widget.config.enableAiVoice112) {
      setState(() => _isVoiceSpeaking = true);
      unawaited(widget.emergencyService.speakEmergencyVoice(_voiceScript112));
    }

    // Launch native 112 dialer (1-tap confirmation required by Android OS)
    await widget.emergencyService.dial112();
  }

  Future<void> _cancelAllAndClose() async {
    _timer?.cancel();
    await widget.emergencyService.stopEmergencySiren();
    await widget.emergencyService.stopEmergencyVoice();
    await widget.emergencyService.setKeepScreenOn(false);
    if (mounted) {
      Navigator.of(context).pop(_parentSmsResult);
    }
  }

  String _formatClock(int totalSec) {
    final m = totalSec ~/ 60;
    final s = totalSec % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(widget.emergencyService.stopEmergencySiren());
    unawaited(widget.emergencyService.stopEmergencyVoice());
    unawaited(widget.emergencyService.setKeepScreenOn(false));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final targetsLabel = widget.config.activeContacts.isEmpty
        ? 'Sem contactos'
        : widget.config.activeContacts.map((c) => c.name).join(' e ');

    final String headerTitle;
    final String headerSubtitle;
    switch (_stage) {
      case _SosFlowStage.preSmsConfirm:
        headerTitle = '${widget.config.patientName}, estás consciente?';
        headerSubtitle =
            'SMS com GPS para $targetsLabel em ${_secondsLeft}s (depois espera ${widget.config.escalationWaitMinutes} min até 112)';
        break;
      case _SosFlowStage.waitingForResponse:
        headerTitle = 'Pais avisados · Espera 112';
        headerSubtitle =
            'Sem resposta em ${_formatClock(_secondsLeft)} → Sirene ${widget.config.sirenWarningSeconds}s + 112';
        break;
      case _SosFlowStage.sirenWarning:
        headerTitle = 'SIRENE MÁXIMA (${_secondsLeft}s)';
        headerSubtitle =
            'A avisar à tua volta antes de abrir o 112 e ativar a Voz IA!';
        break;
      case _SosFlowStage.ready112Voice:
        headerTitle = 'EMERGÊNCIA 112 ATIVA';
        headerSubtitle =
            'PSP/GNR → Encaminhar para INEM / CODU (Hipoglicemia severa)';
        break;
    }

    return Dialog(
      backgroundColor: p.hypoSurface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(
          color: p.hypoAlert.withValues(
            alpha: _stage == _SosFlowStage.sirenWarning ? 1.0 : 0.65,
          ),
          width: _stage == _SosFlowStage.sirenWarning ? 2.5 : 1.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.hypoAlert.withValues(alpha: 0.22),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _stage == _SosFlowStage.sirenWarning
                          ? Icons.campaign_rounded
                          : Icons.emergency_rounded,
                      color: p.hypoAlert,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          headerTitle,
                          style: tt.titleLarge!.copyWith(color: p.hypoAlert),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          headerSubtitle,
                          style: tt.bodySmall!.copyWith(
                            color: p.hypoText,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Big Countdown Display for Stages 1, 2, 3
              if (_stage != _SosFlowStage.ready112Voice) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: p.hypoAlert.withValues(
                      alpha: _stage == _SosFlowStage.sirenWarning ? 0.26 : 0.14,
                    ),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    children: [
                      Text(
                        _stage == _SosFlowStage.waitingForResponse
                            ? _formatClock(_secondsLeft)
                            : '${_secondsLeft}s',
                        style: tt.displayMedium!.copyWith(
                          color: p.hypoAlert,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _stage == _SosFlowStage.preSmsConfirm
                            ? 'Envio de SMS automático para $targetsLabel'
                            : (_stage == _SosFlowStage.waitingForResponse
                                ? 'Tempo restante até tocar sirene (${widget.config.sirenWarningSeconds}s) e abrir 112'
                                : 'SIRENE NO VOLUME MÁXIMO — Toca em Cancelar se estás bem!'),
                        textAlign: TextAlign.center,
                        style: tt.labelSmall!.copyWith(
                          color: p.hypoText,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],

              // Parent SMS delivery confirmation banner once sent
              if (_parentSmsResult != null) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: p.cardPrimary.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: _parentSmsResult!.anySent
                          ? p.okGreen.withValues(alpha: 0.5)
                          : p.hypoAlert.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _parentSmsResult!.anySent
                            ? Icons.check_circle_rounded
                            : Icons.error_outline_rounded,
                        color: _parentSmsResult!.anySent
                            ? p.okGreen
                            : p.hypoAlert,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _parentSmsResult!.anySent
                              ? 'SMS enviado para ${_parentSmsResult!.recipientNames.join(" e ")}${_location != null ? " (com GPS)" : ""}'
                              : (_parentSmsResult!.errorMessage ??
                                  'Falha no envio de SMS'),
                          style: tt.labelSmall!.copyWith(
                            color: p.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
              ],

              // Stage 4: Bystander / 112 Operator Script Card (PSP/GNR -> INEM/CODU)
              if (_stage == _SosFlowStage.ready112Voice) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.cardPrimary,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: p.hypoAlert, width: 1.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '🗣️ GUIÃO PARA O 112 (PSP/GNR → INEM/CODU)',
                        style: tt.labelMedium!.copyWith(
                          color: p.hypoAlert,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _voiceScript112,
                        style: tt.bodySmall!.copyWith(
                          color: p.textPrimary,
                          height: 1.4,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ] else ...[
                // Preview of SMS report + GPS
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.cardPrimary.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 14,
                            color: p.accent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            _reportByGemini
                                ? 'Relatório IA (Gemini) + GPS'
                                : 'Relatório de emergência + GPS',
                            style: tt.labelSmall!.copyWith(
                              color: p.accent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _preparedReport ?? 'A preparar relatório e GPS...',
                        style: tt.bodySmall!.copyWith(
                          color: p.textPrimary,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // Primary Cancel / Safe button (always prominent!)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _cancelAllAndClose,
                  style: FilledButton.styleFrom(
                    backgroundColor: p.okGreen,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: const Icon(Icons.check_circle_rounded),
                  label: Text(
                    _stage == _SosFlowStage.sirenWarning
                        ? 'PARAR SIRENE — ESTOU BEM'
                        : 'Estou bem — Cancelar tudo',
                    style: tt.labelLarge!.copyWith(
                      color: Colors.black,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 112 Dialer button (1-tap)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () async {
                    await widget.emergencyService.stopEmergencySiren();
                    await widget.emergencyService.dial112();
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: p.hypoAlert,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: const Icon(Icons.phone_in_talk_rounded),
                  label: const Text('Ligar 112 agora (INEM / CODU)'),
                ),
              ),
              const SizedBox(height: 8),

              // Contextual secondary actions
              if (_stage == _SosFlowStage.preSmsConfirm) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _isBusy ? null : _sendParentSmsAndStart10MinWait,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.hypoText,
                      side: BorderSide(
                        color: p.hypoAlert.withValues(alpha: 0.55),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    icon: const Icon(Icons.sms_rounded, size: 18),
                    label: Text(
                      _isBusy
                          ? 'A enviar SMS...'
                          : 'Enviar SMS aos pais AGORA',
                    ),
                  ),
                ),
              ] else if (_stage == _SosFlowStage.waitingForResponse) ...[
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _enterSirenStage,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.hypoText,
                          side: BorderSide(
                            color: p.hypoAlert.withValues(alpha: 0.5),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.campaign_rounded, size: 17),
                        label: const Text('Sirene 15s já'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          setState(() => _isVoiceSpeaking = true);
                          widget.emergencyService
                              .speakEmergencyVoice(_voiceScript112);
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: p.hypoText,
                          side: BorderSide(
                            color: p.hypoAlert.withValues(alpha: 0.5),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.record_voice_over_rounded,
                            size: 17),
                        label: const Text('Falar Voz IA'),
                      ),
                    ),
                  ],
                ),
              ] else if (_stage == _SosFlowStage.ready112Voice) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      if (_isVoiceSpeaking) {
                        await widget.emergencyService.stopEmergencyVoice();
                        if (mounted) setState(() => _isVoiceSpeaking = false);
                      } else {
                        if (mounted) setState(() => _isVoiceSpeaking = true);
                        await widget.emergencyService
                            .speakEmergencyVoice(_voiceScript112);
                      }
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: p.hypoText,
                      side: BorderSide(
                        color: p.hypoAlert.withValues(alpha: 0.55),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    icon: Icon(
                      _isVoiceSpeaking
                          ? Icons.volume_off_rounded
                          : Icons.record_voice_over_rounded,
                    ),
                    label: Text(
                      _isVoiceSpeaking
                          ? 'Parar Voz IA em Alta Voz'
                          : 'Repetir Voz IA (112 em Alta Voz)',
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Configuration modal for Emergency SOS contacts (Mãe / Pai), <40 threshold,
/// 10-minute escalation timer, 15s siren test, PT-PT AI Voice test, GPS & SMS permissions.
Future<void> showEmergencySettingsSheet({
  required BuildContext context,
  required EmergencyAlertService emergencyService,
  required EmergencyAlertConfig currentConfig,
  required PumpTelemetry telemetry,
  required GlucosePredictionResult prediction30m,
  required SportEvaluationResult sportEval,
  AlcoholContext? alcoholContext,
  required Future<void> Function(EmergencyAlertConfig updated) onSaved,
  required VoidCallback onTriggerManualSos,
}) async {
  var config = currentConfig;
  var smsGranted = await emergencyService.isSendSmsPermissionGranted();
  var locGranted = await emergencyService.isLocationPermissionGranted();
  String? previewReport;
  bool isGeneratingPreview = false;

  if (!context.mounted) return;
  final rootPalette = AppPalette.of(context);

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: rootPalette.cardPrimary,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (ctx) {
      final p = AppPalette.of(ctx);
      final tt = Theme.of(ctx).textTheme;
      final nameCtrl = TextEditingController(text: config.patientName);

      return StatefulBuilder(
        builder: (ctx, setModalState) {
          Future<void> addOrEditContact({int? index}) async {
            final existing = index != null ? config.contacts[index] : null;
            final cNameCtrl = TextEditingController(text: existing?.name ?? '');
            final cPhoneCtrl =
                TextEditingController(text: existing?.phone ?? '+351 ');

            await showDialog<void>(
              context: ctx,
              builder: (dCtx) => AlertDialog(
                backgroundColor: p.cardPrimary,
                title: Text(
                  existing == null ? 'Adicionar contacto' : 'Editar contacto',
                  style: tt.titleMedium,
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: cNameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nome (ex.: Mãe, Pai)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: cPhoneCtrl,
                      keyboardType: TextInputType.phone,
                      decoration: const InputDecoration(
                        labelText: 'Telemóvel (+351 ...)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                ),
                actions: [
                  if (index != null)
                    TextButton(
                      onPressed: () {
                        final list = List<EmergencyContact>.from(config.contacts)
                          ..removeAt(index);
                        setModalState(
                          () => config = config.copyWith(contacts: list),
                        );
                        Navigator.of(dCtx).pop();
                      },
                      child: Text(
                        'Remover',
                        style: TextStyle(color: p.hypoAlert),
                      ),
                    ),
                  TextButton(
                    onPressed: () => Navigator.of(dCtx).pop(),
                    child: const Text('Cancelar'),
                  ),
                  FilledButton(
                    onPressed: () {
                      final n = cNameCtrl.text.trim();
                      final ph = cPhoneCtrl.text.trim();
                      if (ph.isEmpty) return;
                      final list = List<EmergencyContact>.from(config.contacts);
                      final entry = EmergencyContact(
                        name: n.isEmpty ? 'Contacto' : n,
                        phone: ph,
                        enabled: existing?.enabled ?? true,
                      );
                      if (index != null) {
                        list[index] = entry;
                      } else {
                        list.add(entry);
                      }
                      setModalState(
                        () => config = config.copyWith(contacts: list),
                      );
                      Navigator.of(dCtx).pop();
                    },
                    child: const Text('Guardar'),
                  ),
                ],
              ),
            );
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                20,
                16,
                20,
                MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: p.textMuted.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Icon(
                          Icons.emergency_rounded,
                          color: p.hypoAlert,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Emergência SOS (SMS, Sirene & 112)',
                            style: tt.titleLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Fluxo automático abaixo de ${config.triggerThresholdMgDl} mg/dL (LOW): envia SMS IA com GPS aos pais → se não responderes em ${config.escalationWaitMinutes} min, toca sirene no máximo (${config.sirenWarningSeconds}s) → abre 112 e lê o relatório em PT-PT (PSP/GNR → INEM/CODU).',
                      style: tt.bodySmall,
                    ),
                    const SizedBox(height: 14),

                    // SMS + GPS Permissions Row
                    Row(
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(11),
                            decoration: BoxDecoration(
                              color: smsGranted
                                  ? p.cardSubtle
                                  : p.hypoSurface,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: smsGranted
                                    ? p.borderSubtle
                                    : p.hypoAlert.withValues(alpha: 0.5),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      smsGranted
                                          ? Icons.sms_rounded
                                          : Icons.sms_failed_rounded,
                                      size: 16,
                                      color: smsGranted
                                          ? p.okGreen
                                          : p.hypoAlert,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'SMS',
                                      style: tt.labelLarge,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  smsGranted ? 'Autorizado' : 'Falta autorizar',
                                  style: tt.labelSmall,
                                ),
                                if (!smsGranted) ...[
                                  const SizedBox(height: 6),
                                  FilledButton(
                                    onPressed: () async {
                                      await emergencyService
                                          .requestSendSmsPermission();
                                      await Future<void>.delayed(
                                        const Duration(milliseconds: 500),
                                      );
                                      final ok = await emergencyService
                                          .isSendSmsPermissionGranted();
                                      setModalState(() => smsGranted = ok);
                                    },
                                    style: FilledButton.styleFrom(
                                      backgroundColor: p.hypoAlert,
                                      foregroundColor: Colors.white,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    child: const Text('Autorizar'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(11),
                            decoration: BoxDecoration(
                              color: locGranted
                                  ? p.cardSubtle
                                  : p.hyperSurface,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: locGranted
                                    ? p.borderSubtle
                                    : p.hyperAlert.withValues(alpha: 0.5),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(
                                      locGranted
                                          ? Icons.location_on_rounded
                                          : Icons.location_off_rounded,
                                      size: 16,
                                      color: locGranted
                                          ? p.okGreen
                                          : p.hyperAlert,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'GPS',
                                      style: tt.labelLarge,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  locGranted
                                      ? 'Ativo p/ SMS & 112'
                                      : 'Autorizar GPS',
                                  style: tt.labelSmall,
                                ),
                                if (!locGranted) ...[
                                  const SizedBox(height: 6),
                                  FilledButton(
                                    onPressed: () async {
                                      await emergencyService
                                          .requestLocationPermission();
                                      await Future<void>.delayed(
                                        const Duration(milliseconds: 500),
                                      );
                                      final ok = await emergencyService
                                          .isLocationPermissionGranted();
                                      setModalState(() => locGranted = ok);
                                    },
                                    style: FilledButton.styleFrom(
                                      backgroundColor: p.accent,
                                      foregroundColor: p.onAccent,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    child: const Text('Autorizar'),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Alerta automático em hipoglicemia severa',
                        style: tt.labelLarge,
                      ),
                      subtitle: Text(
                        'Avisa os pais por SMS se ler ≤ ${config.triggerThresholdMgDl} mg/dL (LOW) e escala para 112 se não responderes',
                        style: tt.labelSmall,
                      ),
                      value: config.autoSmsEnabled,
                      onChanged: (v) => setModalState(
                        () => config = config.copyWith(autoSmsEnabled: v),
                      ),
                    ),

                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Voz IA em alta voz para o 112 (PT-PT)',
                        style: tt.labelLarge,
                      ),
                      subtitle: Text(
                        'Lê em volume máximo os dados clínicos, GPS e pedido de transferência PSP/GNR → INEM/CODU',
                        style: tt.labelSmall,
                      ),
                      value: config.enableAiVoice112,
                      onChanged: (v) => setModalState(
                        () => config = config.copyWith(enableAiVoice112: v),
                      ),
                    ),
                    const SizedBox(height: 8),

                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Nome na mensagem e voz',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => config = config.copyWith(
                        patientName: v.trim().isEmpty ? 'Zé' : v.trim(),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Threshold slider (20..70 mg/dL, default 40)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('Disparar abaixo de', style: tt.labelLarge),
                        Text(
                          '≤ ${config.triggerThresholdMgDl} mg/dL (ou LOW)',
                          style: tt.labelLarge!.copyWith(color: p.hypoAlert),
                        ),
                      ],
                    ),
                    Slider(
                      value: config.triggerThresholdMgDl.toDouble(),
                      min: 20,
                      max: 70,
                      divisions: 25,
                      activeColor: p.hypoAlert,
                      label: '${config.triggerThresholdMgDl} mg/dL',
                      onChanged: (v) => setModalState(
                        () => config = config.copyWith(
                          triggerThresholdMgDl: v.round(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),

                    Text('Espera sem resposta até sirene + 112',
                        style: tt.labelLarge),
                    const SizedBox(height: 6),
                    AnimatedPillSelector<int>(
                      options: const [1, 5, 10, 15],
                      selected: const [1, 5, 10, 15]
                              .contains(config.escalationWaitMinutes)
                          ? config.escalationWaitMinutes
                          : 10,
                      expandEqually: true,
                      labelBuilder: (m) => m == 1 ? '1m (teste)' : '$m min',
                      onSelected: (m) => setModalState(
                        () => config = config.copyWith(escalationWaitMinutes: m),
                      ),
                    ),
                    const SizedBox(height: 12),

                    Text('Duração da sirene altíssima antes do 112',
                        style: tt.labelLarge),
                    const SizedBox(height: 6),
                    AnimatedPillSelector<int>(
                      options: const [10, 15, 20],
                      selected: const [10, 15, 20]
                              .contains(config.sirenWarningSeconds)
                          ? config.sirenWarningSeconds
                          : 15,
                      expandEqually: true,
                      labelBuilder: (s) => '${s}s',
                      onSelected: (s) => setModalState(
                        () => config = config.copyWith(sirenWarningSeconds: s),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Contacts list
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Contactos de emergência (SMS)',
                            style: tt.titleMedium,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => addOrEditContact(),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Adicionar'),
                        ),
                      ],
                    ),
                    if (config.contacts.isEmpty)
                      Text(
                        'Nenhum contacto configurado.',
                        style: tt.bodySmall,
                      )
                    else
                      ...config.contacts.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final c = entry.value;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          decoration: BoxDecoration(
                            color: p.cardSubtle,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: p.borderSubtle),
                          ),
                          child: ListTile(
                            dense: true,
                            leading: Checkbox(
                              value: c.enabled,
                              activeColor: p.accent,
                              onChanged: (v) {
                                final list =
                                    List<EmergencyContact>.from(config.contacts);
                                list[idx] = c.copyWith(enabled: v ?? true);
                                setModalState(
                                  () => config = config.copyWith(contacts: list),
                                );
                              },
                            ),
                            title: Text(c.name, style: tt.labelLarge),
                            subtitle: Text(c.phone, style: tt.bodySmall),
                            trailing: IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              onPressed: () => addOrEditContact(index: idx),
                            ),
                          ),
                        );
                      }),

                    const SizedBox(height: 10),
                    // Quick Audio Tests (Siren 3s & PT-PT Voice 112)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              await emergencyService.startEmergencySiren(
                                durationSeconds: 3,
                              );
                            },
                            icon: const Icon(Icons.campaign_rounded, size: 17),
                            label: const Text('Testar Sirene (3s)'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final loc = await emergencyService
                                  .fetchEmergencyLocation();
                              final script =
                                  EmergencyAlertService.build112VoiceScriptPt(
                                config: config,
                                telemetry: telemetry,
                                prediction30m: prediction30m,
                                sportEval: sportEval,
                                alcoholContext: alcoholContext,
                                location: loc,
                              );
                              await emergencyService
                                  .speakEmergencyVoice(script);
                            },
                            icon: const Icon(Icons.record_voice_over_rounded,
                                size: 17),
                            label: const Text('Testar Voz 112'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),

                    // Preview AI SMS + Manual SOS buttons
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: isGeneratingPreview
                                ? null
                                : () async {
                                    setModalState(
                                      () => isGeneratingPreview = true,
                                    );
                                    final loc = await emergencyService
                                        .fetchEmergencyLocation();
                                    final (rep, _) = await emergencyService
                                        .generateAiEmergencyReport(
                                      config: config,
                                      telemetry: telemetry,
                                      prediction30m: prediction30m,
                                      sportEval: sportEval,
                                      alcoholContext: alcoholContext,
                                      location: loc,
                                      manualSos: false,
                                    );
                                    setModalState(() {
                                      previewReport = rep;
                                      isGeneratingPreview = false;
                                    });
                                  },
                            icon: const Icon(Icons.auto_awesome_rounded,
                                size: 17),
                            label: Text(
                              isGeneratingPreview
                                  ? 'A gerar...'
                                  : 'Pré-ver SMS',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              onTriggerManualSos();
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: p.hypoAlert,
                              side: BorderSide(
                                color: p.hypoAlert.withValues(alpha: 0.55),
                              ),
                            ),
                            icon: const Icon(Icons.emergency_rounded, size: 17),
                            label: const Text('Abrir SOS / 112'),
                          ),
                        ),
                      ],
                    ),

                    if (previewReport != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: p.cardSubtle,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: p.borderSubtle),
                        ),
                        child: Text(
                          previewReport!,
                          style: tt.bodySmall!.copyWith(
                            color: p.textPrimary,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),

                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: () async {
                          await emergencyService.stopEmergencySiren();
                          await emergencyService.stopEmergencyVoice();
                          final finalCfg = config.copyWith(
                            patientName: nameCtrl.text.trim().isEmpty
                                ? 'Zé'
                                : nameCtrl.text.trim(),
                          );
                          await onSaved(finalCfg);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: p.accent,
                          foregroundColor: p.onAccent,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: const Text('Guardar definições SOS'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}

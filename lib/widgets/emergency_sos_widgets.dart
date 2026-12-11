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

/// Clean linear 4-stage emergency state machine:
/// 1. [preWarning15s]: "Zé, estás consciente?" (15s) -> "ESTOU BEM — CANCELAR" | "Avisar pais agora"
/// 2. [waitingParents10m]: Sends 1st SMS (+ GPS) to parents -> 10:00 countdown -> "ESTOU BEM — CANCELAR"
/// 3. [siren15s]: 100% STREAM_ALARM siren + vibration (15s) -> "PARAR SIRENE — ESTOU BEM"
/// 4. [escalated112Voice]: Sends 2nd urgent SMS (+ GPS), opens 112 dialer, speaks PT-PT AI Voice + giant script
enum _SosStage {
  preWarning15s,
  waitingParents10m,
  siren15s,
  escalated112Voice,
}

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
  _SosStage _stage = _SosStage.preWarning15s;
  late int _secondsLeft;
  Timer? _timer;
  bool _isSendingSms = false;
  bool _isVoiceSpeaking = false;
  EmergencyLocation? _location;
  String? _preparedReport;
  bool _reportByGemini = false;
  EmergencyDispatchResult? _parentSmsResult;
  late String _voiceScript112;

  @override
  void initState() {
    super.initState();
    _secondsLeft = widget.config.countdownSeconds;
    _voiceScript112 = EmergencyAlertService.build112VoiceScriptPt(
      config: widget.config,
      telemetry: widget.telemetry,
      prediction30m: widget.prediction30m,
      sportEval: widget.sportEval,
      alcoholContext: widget.alcoholContext,
    );
    unawaited(widget.emergencyService.setKeepScreenOn(true));
    _startTimer();
    _prepareReportAndLocation();
  }

  Future<void> _prepareReportAndLocation() async {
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
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        timer.cancel();
        _onTimerExpired();
      } else {
        setState(() => _secondsLeft--);
      }
    });
  }

  Future<void> _onTimerExpired() async {
    switch (_stage) {
      case _SosStage.preWarning15s:
        await _notifyParentsAndStart10mWait();
        break;
      case _SosStage.waitingParents10m:
        await _startSiren15s();
        break;
      case _SosStage.siren15s:
        await _escalateTo112AndVoice();
        break;
      case _SosStage.escalated112Voice:
        break;
    }
  }

  Future<void> _notifyParentsAndStart10mWait() async {
    if (_isSendingSms) return;
    _timer?.cancel();
    setState(() => _isSendingSms = true);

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
      _isSendingSms = false;
      _stage = _SosStage.waitingParents10m;
      _secondsLeft = widget.config.escalationWaitMinutes * 60;
    });
    _startTimer();
  }

  Future<void> _startSiren15s() async {
    _timer?.cancel();
    HapticFeedback.heavyImpact();
    setState(() {
      _stage = _SosStage.siren15s;
      _secondsLeft = widget.config.sirenWarningSeconds;
    });
    await widget.emergencyService.startEmergencySiren(
      durationSeconds: widget.config.sirenWarningSeconds,
    );
    if (!mounted) return;
    _startTimer();
  }

  Future<void> _escalateTo112AndVoice() async {
    _timer?.cancel();
    await widget.emergencyService.stopEmergencySiren();
    if (!mounted) return;

    setState(() {
      _stage = _SosStage.escalated112Voice;
      _secondsLeft = 0;
    });

    // 2nd urgent SMS with GPS to parents so they can call 112 remotely too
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

    if (widget.config.enableAiVoice112) {
      setState(() => _isVoiceSpeaking = true);
      unawaited(widget.emergencyService.speakEmergencyVoice(_voiceScript112));
    }

    await widget.emergencyService.dial112();
  }

  Future<void> _cancelAndClose() async {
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
    final contactsStr = widget.config.activeContacts.isEmpty
        ? 'Sem contactos'
        : widget.config.activeContacts.map((c) => c.name).join(' e ');

    final String titleText;
    final String subtitleText;
    switch (_stage) {
      case _SosStage.preWarning15s:
        titleText = '${widget.config.patientName}, estás consciente?';
        subtitleText = 'SMS com GPS para $contactsStr em ${_secondsLeft}s';
        break;
      case _SosStage.waitingParents10m:
        titleText = 'Pais avisados · Espera 112';
        subtitleText =
            'Sem resposta em ${_formatClock(_secondsLeft)} → Sirene ${widget.config.sirenWarningSeconds}s + 112';
        break;
      case _SosStage.siren15s:
        titleText = 'SIRENE MÁXIMA (${_secondsLeft}s)';
        subtitleText = 'A preparar chamada ao 112 e Voz IA em alta voz!';
        break;
      case _SosStage.escalated112Voice:
        titleText = 'EMERGÊNCIA 112 — INEM / CODU';
        subtitleText = widget.config.patientMedicalProfile;
        break;
    }

    return Dialog(
      backgroundColor: p.hypoSurface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(
          color: p.hypoAlert.withValues(
            alpha: _stage == _SosStage.siren15s ? 1.0 : 0.65,
          ),
          width: _stage == _SosStage.siren15s ? 2.5 : 1.5,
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
                      _stage == _SosStage.siren15s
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
                          titleText,
                          style: tt.titleLarge!.copyWith(color: p.hypoAlert),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitleText,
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

              // Big Countdown Box (Stages 1, 2, 3)
              if (_stage != _SosStage.escalated112Voice) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    color: p.hypoAlert.withValues(
                      alpha: _stage == _SosStage.siren15s ? 0.26 : 0.14,
                    ),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    children: [
                      Text(
                        _stage == _SosStage.waitingParents10m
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
                        _stage == _SosStage.preWarning15s
                            ? 'A enviar SMS automático com GPS para $contactsStr'
                            : (_stage == _SosStage.waitingParents10m
                                ? 'Tempo até sirene altíssima (${widget.config.sirenWarningSeconds}s) e 112'
                                : 'VOLUME 100% — Toca abaixo se estás consciente!'),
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

              // SMS Delivery Status Banner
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

              // Stage 4: Giant Bystander / 112 Script Card
              if (_stage == _SosStage.escalated112Voice) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: p.cardPrimary,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: p.hypoAlert, width: 1.8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '🗣️ GUIÃO 112 (PSP/GNR → INEM / CODU)',
                        style: tt.labelMedium!.copyWith(
                          color: p.hypoAlert,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        _voiceScript112,
                        style: tt.bodyMedium!.copyWith(
                          color: p.textPrimary,
                          height: 1.42,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
              ] else ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.cardPrimary.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Text(
                    _preparedReport ?? 'A obter localização GPS e relatório...',
                    style: tt.bodySmall!.copyWith(
                      color: p.textPrimary,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // Giant Green Safe / Cancel Button (Always Primary)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _cancelAndClose,
                  style: FilledButton.styleFrom(
                    backgroundColor: p.okGreen,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: const Icon(Icons.check_circle_rounded),
                  label: Text(
                    _stage == _SosStage.siren15s
                        ? 'PARAR SIRENE — ESTOU BEM'
                        : 'ESTOU BEM — CANCELAR',
                    style: tt.labelLarge!.copyWith(
                      color: Colors.black,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // Secondary Stage-Specific Action
              if (_stage == _SosStage.preWarning15s) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed:
                        _isSendingSms ? null : _notifyParentsAndStart10mWait,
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
                      _isSendingSms ? 'A enviar SMS...' : 'Avisar pais agora',
                    ),
                  ),
                ),
              ] else if (_stage == _SosStage.waitingParents10m) ...[
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _startSiren15s,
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
                    icon: const Icon(Icons.campaign_rounded, size: 18),
                    label: const Text('Avançar para sirene + 112 agora'),
                  ),
                ),
              ] else if (_stage == _SosStage.escalated112Voice) ...[
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => widget.emergencyService.dial112(),
                        style: FilledButton.styleFrom(
                          backgroundColor: p.hypoAlert,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        icon: const Icon(Icons.phone_in_talk_rounded, size: 18),
                        label: const Text('Ligar 112'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () async {
                          if (_isVoiceSpeaking) {
                            await widget.emergencyService.stopEmergencyVoice();
                            if (mounted) {
                              setState(() => _isVoiceSpeaking = false);
                            }
                          } else {
                            if (mounted) {
                              setState(() => _isVoiceSpeaking = true);
                            }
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
                          size: 18,
                        ),
                        label: Text(
                          _isVoiceSpeaking ? 'Parar Voz' : 'Repetir Voz IA',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Simplified Config -> Emergência SOS modal:
/// Top: SOS Automático switch, SMS & GPS permission pills, Contacts (Mãe & Pai),
/// editable Medical Profile, and 3 safe test buttons (Sirene, Voz 112, Pré-ver SMS).
/// Collapsible "Avançado": threshold & timing sliders/pills.
Future<void> showEmergencySettingsSheet({
  required BuildContext context,
  required EmergencyAlertService emergencyService,
  required EmergencyAlertConfig currentConfig,
  required PumpTelemetry telemetry,
  required GlucosePredictionResult prediction30m,
  required SportEvaluationResult sportEval,
  AlcoholContext? alcoholContext,
  required Future<void> Function(EmergencyAlertConfig updated) onSaved,
}) async {
  var config = currentConfig;
  var smsGranted = await emergencyService.isSendSmsPermissionGranted();
  var locGranted = await emergencyService.isLocationPermissionGranted();
  String? previewReport;
  bool isGeneratingPreview = false;
  bool showAdvanced = false;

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
      final profileCtrl =
          TextEditingController(text: config.patientMedicalProfile);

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
                            'Emergência SOS',
                            style: tt.titleLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),

                    // 1. SOS Automático Switch
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'SOS Automático (≤ ${config.triggerThresholdMgDl} mg/dL / LOW)',
                        style: tt.labelLarge,
                      ),
                      subtitle: Text(
                        '${config.countdownSeconds}s pré-aviso → SMS pais (+GPS) → ${config.escalationWaitMinutes} min → sirene ${config.sirenWarningSeconds}s → 112 + Voz IA',
                        style: tt.labelSmall,
                      ),
                      value: config.autoSmsEnabled,
                      onChanged: (v) => setModalState(
                        () => config = config.copyWith(autoSmsEnabled: v),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // 2. Permissions Status (SMS & GPS)
                    Row(
                      children: [
                        Expanded(
                          child: _PermissionStatusBox(
                            icon: smsGranted
                                ? Icons.sms_rounded
                                : Icons.sms_failed_rounded,
                            label: 'SMS',
                            granted: smsGranted,
                            onAuthorize: () async {
                              await emergencyService.requestSendSmsPermission();
                              await Future<void>.delayed(
                                const Duration(milliseconds: 500),
                              );
                              final ok = await emergencyService
                                  .isSendSmsPermissionGranted();
                              setModalState(() => smsGranted = ok);
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _PermissionStatusBox(
                            icon: locGranted
                                ? Icons.location_on_rounded
                                : Icons.location_off_rounded,
                            label: 'GPS',
                            granted: locGranted,
                            onAuthorize: () async {
                              await emergencyService
                                  .requestLocationPermission();
                              await Future<void>.delayed(
                                const Duration(milliseconds: 500),
                              );
                              final ok = await emergencyService
                                  .isLocationPermissionGranted();
                              setModalState(() => locGranted = ok);
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),

                    // 3. Contacts (Mãe & Pai)
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Contactos (SMS + GPS)',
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
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          'Nenhum contacto configurado.',
                          style: tt.bodySmall,
                        ),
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
                    const SizedBox(height: 8),

                    // 4. Editable Medical Profile (112 Script)
                    TextField(
                      controller: profileCtrl,
                      maxLines: 2,
                      decoration: const InputDecoration(
                        labelText: 'Perfil médico (guião 112 / INEM)',
                        hintText:
                            'Homem de 18 anos, diabético tipo 1 e celíaco',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (v) => config = config.copyWith(
                        patientMedicalProfile: v.trim().isEmpty
                            ? EmergencyAlertConfig.defaultMedicalProfilePt
                            : v.trim(),
                      ),
                    ),
                    const SizedBox(height: 12),

                    // 5. Three Safe Test Buttons (Sirene, Voz 112, Pré-ver SMS)
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => emergencyService
                                .startEmergencySiren(durationSeconds: 3),
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            child: const Text(
                              'Testar Sirene',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () async {
                              final loc = await emergencyService
                                  .fetchEmergencyLocation();
                              final script =
                                  EmergencyAlertService.build112VoiceScriptPt(
                                config: config.copyWith(
                                  patientMedicalProfile:
                                      profileCtrl.text.trim().isEmpty
                                          ? config.patientMedicalProfile
                                          : profileCtrl.text.trim(),
                                ),
                                telemetry: telemetry,
                                prediction30m: prediction30m,
                                sportEval: sportEval,
                                alcoholContext: alcoholContext,
                                location: loc,
                              );
                              await emergencyService
                                  .speakEmergencyVoice(script);
                            },
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            child: const Text(
                              'Testar Voz 112',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: OutlinedButton(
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
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                            ),
                            child: Text(
                              isGeneratingPreview ? 'A gerar...' : 'Pré-ver SMS',
                              style: const TextStyle(fontSize: 12),
                            ),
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
                    const SizedBox(height: 10),

                    // 6. Collapsible "Avançado" Section
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () =>
                          setModalState(() => showAdvanced = !showAdvanced),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Icon(
                              Icons.tune_rounded,
                              size: 17,
                              color: p.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Avançado (tempos e limiar)',
                                style: tt.labelLarge!.copyWith(
                                  color: p.textSecondary,
                                ),
                              ),
                            ),
                            Icon(
                              showAdvanced
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              color: p.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (showAdvanced) ...[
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
                      const SizedBox(height: 10),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          'Voz IA em alta voz (PT-PT)',
                          style: tt.labelMedium,
                        ),
                        value: config.enableAiVoice112,
                        onChanged: (v) => setModalState(
                          () => config = config.copyWith(enableAiVoice112: v),
                        ),
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Limiar de disparo', style: tt.labelMedium),
                          Text(
                            '≤ ${config.triggerThresholdMgDl} mg/dL (ou LOW)',
                            style: tt.labelMedium!.copyWith(color: p.hypoAlert),
                          ),
                        ],
                      ),
                      Slider(
                        value: config.triggerThresholdMgDl.toDouble(),
                        min: 20,
                        max: 70,
                        divisions: 25,
                        activeColor: p.hypoAlert,
                        onChanged: (v) => setModalState(
                          () => config = config.copyWith(
                            triggerThresholdMgDl: v.round(),
                          ),
                        ),
                      ),
                      Text('Espera até sirene + 112', style: tt.labelMedium),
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
                          () =>
                              config = config.copyWith(escalationWaitMinutes: m),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text('Duração da sirene', style: tt.labelMedium),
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
                            patientMedicalProfile: profileCtrl.text.trim().isEmpty
                                ? EmergencyAlertConfig.defaultMedicalProfilePt
                                : profileCtrl.text.trim(),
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

class _PermissionStatusBox extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool granted;
  final VoidCallback onAuthorize;

  const _PermissionStatusBox({
    required this.icon,
    required this.label,
    required this.granted,
    required this.onAuthorize,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: granted ? p.cardSubtle : p.hypoSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: granted ? p.borderSubtle : p.hypoAlert.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        children: [
          Icon(
            icon,
            size: 16,
            color: granted ? p.okGreen : p.hypoAlert,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              granted ? '$label ativo' : '$label pendente',
              style: tt.labelSmall!.copyWith(
                color: p.textPrimary,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (!granted)
            InkWell(
              onTap: onAuthorize,
              child: Text(
                'Ativar',
                style: tt.labelSmall!.copyWith(
                  color: p.accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

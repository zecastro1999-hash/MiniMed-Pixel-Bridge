import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pump_telemetry.dart';
import 'gemini_assistant_service.dart';
import 'glucose_prediction_service.dart';
import 'sport_prediction_service.dart';
import 'telemetry_history_store.dart';

class EmergencyLocation {
  final double latitude;
  final double longitude;
  final double? accuracyMeters;
  final String? address;
  final String mapsUrl;

  const EmergencyLocation({
    required this.latitude,
    required this.longitude,
    this.accuracyMeters,
    this.address,
    required this.mapsUrl,
  });

  String get coordsShort =>
      '${latitude.toStringAsFixed(5)}, ${longitude.toStringAsFixed(5)}';

  String get smsSnippetPt {
    if (address != null && address!.trim().isNotEmpty) {
      return '${address!.trim()} ($mapsUrl)';
    }
    return '$coordsShort ($mapsUrl)';
  }

  String get spokenPt {
    if (address != null && address!.trim().isNotEmpty) {
      return address!.trim();
    }
    return 'latitude ${latitude.toStringAsFixed(4)}, longitude ${longitude.toStringAsFixed(4)}';
  }
}

class EmergencyContact {
  final String name;
  final String phone;
  final bool enabled;

  const EmergencyContact({
    required this.name,
    required this.phone,
    this.enabled = true,
  });

  EmergencyContact copyWith({
    String? name,
    String? phone,
    bool? enabled,
  }) {
    return EmergencyContact(
      name: name ?? this.name,
      phone: phone ?? this.phone,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'phone': phone,
        'enabled': enabled,
      };

  factory EmergencyContact.fromJson(Map<String, dynamic> json) =>
      EmergencyContact(
        name: json['name']?.toString() ?? 'Contacto',
        phone: json['phone']?.toString() ?? '',
        enabled: json['enabled'] != false,
      );
}

class EmergencyAlertConfig {
  static const String defaultMedicalProfilePt =
      'Homem de 18 anos, diabético tipo 1 e celíaco';

  final String patientName;
  final String patientMedicalProfile;
  final bool autoSmsEnabled;
  final int triggerThresholdMgDl;
  final int countdownSeconds;
  final int escalationWaitMinutes;
  final int sirenWarningSeconds;
  final bool enableAiVoice112;
  final List<EmergencyContact> contacts;

  const EmergencyAlertConfig({
    this.patientName = 'Zé',
    this.patientMedicalProfile = defaultMedicalProfilePt,
    this.autoSmsEnabled = true,
    this.triggerThresholdMgDl = 40,
    this.countdownSeconds = 15,
    this.escalationWaitMinutes = 10,
    this.sirenWarningSeconds = 15,
    this.enableAiVoice112 = true,
    this.contacts = const [],
  });

  List<EmergencyContact> get activeContacts => contacts
      .where((c) => c.enabled && c.phone.trim().isNotEmpty)
      .toList();

  EmergencyAlertConfig copyWith({
    String? patientName,
    String? patientMedicalProfile,
    bool? autoSmsEnabled,
    int? triggerThresholdMgDl,
    int? countdownSeconds,
    int? escalationWaitMinutes,
    int? sirenWarningSeconds,
    bool? enableAiVoice112,
    List<EmergencyContact>? contacts,
  }) {
    return EmergencyAlertConfig(
      patientName: patientName ?? this.patientName,
      patientMedicalProfile:
          patientMedicalProfile ?? this.patientMedicalProfile,
      autoSmsEnabled: autoSmsEnabled ?? this.autoSmsEnabled,
      triggerThresholdMgDl:
          (triggerThresholdMgDl ?? this.triggerThresholdMgDl).clamp(20, 75),
      countdownSeconds:
          (countdownSeconds ?? this.countdownSeconds).clamp(5, 180),
      escalationWaitMinutes:
          (escalationWaitMinutes ?? this.escalationWaitMinutes).clamp(1, 20),
      sirenWarningSeconds:
          (sirenWarningSeconds ?? this.sirenWarningSeconds).clamp(5, 30),
      enableAiVoice112: enableAiVoice112 ?? this.enableAiVoice112,
      contacts: contacts ?? this.contacts,
    );
  }

  Map<String, dynamic> toJson() => {
        'patientName': patientName,
        'patientMedicalProfile': patientMedicalProfile,
        'autoSmsEnabled': autoSmsEnabled,
        'triggerThresholdMgDl': triggerThresholdMgDl,
        'countdownSeconds': countdownSeconds,
        'escalationWaitMinutes': escalationWaitMinutes,
        'sirenWarningSeconds': sirenWarningSeconds,
        'enableAiVoice112': enableAiVoice112,
        'contacts': contacts.map((c) => c.toJson()).toList(),
      };

  factory EmergencyAlertConfig.fromJson(Map<String, dynamic> json) =>
      EmergencyAlertConfig(
        patientName: (json['patientName']?.toString().trim().isNotEmpty == true)
            ? json['patientName'].toString().trim()
            : 'Zé',
        patientMedicalProfile:
            (json['patientMedicalProfile']?.toString().trim().isNotEmpty == true)
                ? json['patientMedicalProfile'].toString().trim()
                : defaultMedicalProfilePt,
        autoSmsEnabled: json['autoSmsEnabled'] != false,
        triggerThresholdMgDl:
            ((json['triggerThresholdMgDl'] as num?)?.toInt() ?? 40)
                .clamp(20, 75),
        countdownSeconds:
            ((json['countdownSeconds'] as num?)?.toInt() ?? 15).clamp(5, 180),
        escalationWaitMinutes:
            ((json['escalationWaitMinutes'] as num?)?.toInt() ?? 10)
                .clamp(1, 20),
        sirenWarningSeconds:
            ((json['sirenWarningSeconds'] as num?)?.toInt() ?? 15)
                .clamp(5, 30),
        enableAiVoice112: json['enableAiVoice112'] != false,
        contacts: (json['contacts'] as List<dynamic>? ?? [])
            .whereType<Map>()
            .map((e) => EmergencyContact.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class EmergencyDispatchResult {
  final bool anySent;
  final int sentCount;
  final int failedCount;
  final String reportText;
  final bool poweredByGemini;
  final List<String> recipientNames;
  final EmergencyLocation? location;
  final String? errorMessage;

  const EmergencyDispatchResult({
    required this.anySent,
    required this.sentCount,
    required this.failedCount,
    required this.reportText,
    required this.poweredByGemini,
    this.recipientNames = const [],
    this.location,
    this.errorMessage,
  });
}

/// Abstract platform gateway for SMS, 112 dialer, GPS location, alarm siren,
/// and PT-PT TextToSpeech so EmergencyAlertService can be thoroughly unit-tested.
abstract class EmergencyDispatchGateway {
  Future<List<EmergencyContact>> getBundledDefaultContacts();
  Future<bool> isSendSmsPermissionGranted();
  Future<void> requestSendSmsPermission();
  Future<bool> isLocationPermissionGranted();
  Future<void> requestLocationPermission();
  Future<EmergencyLocation?> getCurrentLocation();
  Future<bool> sendSms({required String phone, required String message});
  Future<bool> dial112();
  Future<void> startEmergencySiren({int durationSeconds = 15});
  Future<void> stopEmergencySiren();
  Future<void> speakEmergencyVoice(String text);
  Future<void> stopEmergencyVoice();
  Future<void> setKeepScreenOn(bool enable);
  Future<void> showEmergencyNotification({
    required String title,
    required String body,
  });
}

class MethodChannelEmergencyGateway implements EmergencyDispatchGateway {
  static const MethodChannel _channel =
      MethodChannel('com.minimed.bridge/notifications');

  @override
  Future<List<EmergencyContact>> getBundledDefaultContacts() async {
    try {
      final raw = await _channel
          .invokeListMethod<dynamic>('getDefaultEmergencyContacts');
      if (raw == null) return const [];
      return raw
          .whereType<Map>()
          .map((m) => EmergencyContact(
                name: m['name']?.toString() ?? 'Contacto',
                phone: m['phone']?.toString() ?? '',
                enabled: true,
              ))
          .where((c) => c.phone.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<bool> isSendSmsPermissionGranted() async {
    try {
      final ok = await _channel.invokeMethod<bool>('isSendSmsPermissionGranted');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> requestSendSmsPermission() async {
    try {
      await _channel.invokeMethod('requestSendSmsPermission');
    } catch (_) {}
  }

  @override
  Future<bool> isLocationPermissionGranted() async {
    try {
      final ok =
          await _channel.invokeMethod<bool>('isLocationPermissionGranted');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> requestLocationPermission() async {
    try {
      await _channel.invokeMethod('requestLocationPermission');
    } catch (_) {}
  }

  @override
  Future<EmergencyLocation?> getCurrentLocation() async {
    try {
      final raw = await _channel
          .invokeMapMethod<dynamic, dynamic>('getEmergencyLocation')
          .timeout(const Duration(seconds: 4));
      if (raw == null) return null;
      final lat = (raw['latitude'] as num?)?.toDouble();
      final lon = (raw['longitude'] as num?)?.toDouble();
      if (lat == null || lon == null) return null;
      return EmergencyLocation(
        latitude: lat,
        longitude: lon,
        accuracyMeters: (raw['accuracyMeters'] as num?)?.toDouble(),
        address: raw['address']?.toString(),
        mapsUrl: raw['mapsUrl']?.toString() ??
            'https://maps.google.com/?q=${lat.toStringAsFixed(6)},${lon.toStringAsFixed(6)}',
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> sendSms({
    required String phone,
    required String message,
  }) async {
    try {
      final ok = await _channel.invokeMethod<bool>('sendEmergencySms', {
        'phone': phone,
        'message': message,
      });
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> dial112() async {
    try {
      final ok = await _channel.invokeMethod<bool>('dialEmergency112');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> startEmergencySiren({int durationSeconds = 15}) async {
    try {
      await _channel.invokeMethod('startEmergencySiren', {
        'durationSeconds': durationSeconds,
      });
    } catch (_) {}
  }

  @override
  Future<void> stopEmergencySiren() async {
    try {
      await _channel.invokeMethod('stopEmergencySiren');
    } catch (_) {}
  }

  @override
  Future<void> speakEmergencyVoice(String text) async {
    try {
      await _channel.invokeMethod('speakEmergencyVoice', {
        'text': text,
      });
    } catch (_) {}
  }

  @override
  Future<void> stopEmergencyVoice() async {
    try {
      await _channel.invokeMethod('stopEmergencyVoice');
    } catch (_) {}
  }

  @override
  Future<void> setKeepScreenOn(bool enable) async {
    try {
      await _channel.invokeMethod('setKeepScreenOn', {
        'enable': enable,
      });
    } catch (_) {}
  }

  @override
  Future<void> showEmergencyNotification({
    required String title,
    required String body,
  }) async {
    try {
      await _channel.invokeMethod('showEmergencyAlarmNotification', {
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }
}

class EmergencyAlertService {
  static const String prefKeyEmergencyConfig = 'emergency_sos_config_v1';
  static const String prefKeyLastEmergencySmsMs = 'emergency_last_sms_ts_ms';
  static const String prefKeyLastEmergencyReport = 'emergency_last_report_text';
  static const Duration autoDispatchCooldown = Duration(minutes: 20);

  final EmergencyDispatchGateway _gateway;
  final GeminiAssistantService _geminiService;
  final Future<SharedPreferences?> Function() _prefsProvider;
  final DateTime Function() _nowProvider;
  final Future<bool> Function()? _pendingAutoSosConsumer;

  EmergencyAlertService({
    EmergencyDispatchGateway? gateway,
    GeminiAssistantService? geminiService,
    Future<SharedPreferences?> Function()? prefsProvider,
    DateTime Function()? nowProvider,
    this._pendingAutoSosConsumer,
  })  : _gateway = gateway ?? MethodChannelEmergencyGateway(),
        _geminiService = geminiService ?? GeminiAssistantService(),
        _prefsProvider = prefsProvider ?? _defaultPrefs,
        _nowProvider = nowProvider ?? DateTime.now;

  static Future<SharedPreferences?> _defaultPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<EmergencyAlertConfig> loadConfig() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyEmergencyConfig);
    if (raw != null && raw.isNotEmpty) {
      try {
        final parsed = EmergencyAlertConfig.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
        // Respect any explicitly saved configuration (never overwrite with
        // bundled defaults even if the user intentionally cleared contacts).
        return parsed;
      } catch (_) {}
    }

    // Seed default contacts from gitignored local BuildConfig ONLY on first launch
    final bundled = await _gateway.getBundledDefaultContacts();
    final initial = EmergencyAlertConfig(contacts: bundled);
    if (bundled.isNotEmpty) {
      await saveConfig(initial);
    }
    return initial;
  }

  Future<void> saveConfig(EmergencyAlertConfig config) async {
    final prefs = await _prefsProvider();
    if (prefs != null) {
      await prefs.setString(
        prefKeyEmergencyConfig,
        jsonEncode(config.toJson()),
      );
    }
    try {
      await HomeWidget.saveWidgetData<String>(
        'sos_auto_enabled',
        config.autoSmsEnabled ? 'true' : 'false',
      );
      await HomeWidget.saveWidgetData<String>(
        'sos_threshold_mgdl',
        config.triggerThresholdMgDl.toString(),
      );
    } catch (_) {}
  }

  Future<bool> isSendSmsPermissionGranted() =>
      _gateway.isSendSmsPermissionGranted();

  Future<void> requestSendSmsPermission() =>
      _gateway.requestSendSmsPermission();

  Future<bool> isLocationPermissionGranted() =>
      _gateway.isLocationPermissionGranted();

  Future<void> requestLocationPermission() =>
      _gateway.requestLocationPermission();

  Future<EmergencyLocation?> fetchEmergencyLocation() =>
      _gateway.getCurrentLocation();

  Future<bool> dial112() => _gateway.dial112();

  Future<void> startEmergencySiren({int durationSeconds = 15}) =>
      _gateway.startEmergencySiren(durationSeconds: durationSeconds);

  Future<void> stopEmergencySiren() => _gateway.stopEmergencySiren();

  Future<void> speakEmergencyVoice(String text) =>
      _gateway.speakEmergencyVoice(text);

  Future<void> stopEmergencyVoice() => _gateway.stopEmergencyVoice();

  Future<void> setKeepScreenOn(bool enable) =>
      _gateway.setKeepScreenOn(enable);

  /// Consumes any pending `auto_open_sos` flag captured by `MainActivity` when
  /// the user taps a native background Emergency SOS notification.
  Future<bool> consumePendingAutoSos() async {
    if (_pendingAutoSosConsumer != null) {
      return _pendingAutoSosConsumer();
    }
    try {
      const channel = MethodChannel('com.minimed.bridge/notifications');
      final pending = await channel.invokeMethod<bool>('consumePendingAutoSos');
      return pending ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> loadLastEmergencyReport() async {
    final prefs = await _prefsProvider();
    return prefs?.getString(prefKeyLastEmergencyReport);
  }

  /// Single strict emergency trigger rule:
  /// Fires automatically ONLY when:
  /// 1) A non-stale `SEVERE_LOW_SG` (< 40 / LOW) pump/sensor alert is active, OR
  /// 2) The actual non-stale sensor reading is `<= config.triggerThresholdMgDl` (default 40).
  /// Never fires from 30-minute predictions and never fires on stale cached data.
  static bool isEmergencyCondition({
    required PumpTelemetry telemetry,
    GlucosePredictionResult? prediction30m,
    required EmergencyAlertConfig config,
    DateTime? asOf,
  }) {
    final now = asOf ?? DateTime.now();

    // 1. Check SEVERE_LOW_SG (<40 mg/dL / LOW) ONLY if its timestamp is fresh!
    for (final alert in telemetry.sensorAlerts) {
      if (alert.code == 'SEVERE_LOW_SG') {
        final alertTs = alert.timestamp ?? telemetry.sgDateTime;
        if (alertTs != null) {
          final age = now.difference(alertTs);
          final isFresh = !age.isNegative
              ? age <= PumpTelemetry.staleThreshold
              : age.abs() <= const Duration(minutes: 2);
          if (isFresh) return true;
        }
      }
    }

    // 2. Check actual measured sensor glucose (must exist and not be stale)
    final sg = telemetry.sgValue;
    if (sg == null || telemetry.isReadingStaleAt(now)) {
      return false;
    }

    return sg <= config.triggerThresholdMgDl;
  }

  Future<bool> isWithinCooldown() async {
    final prefs = await _prefsProvider();
    final lastMs = prefs?.getInt(prefKeyLastEmergencySmsMs) ?? 0;
    if (lastMs <= 0) return false;
    final elapsed = _nowProvider().millisecondsSinceEpoch - lastMs;
    return elapsed >= 0 && elapsed < autoDispatchCooldown.inMilliseconds;
  }

  /// Builds the structured European Portuguese voice script specifically crafted
  /// for 112 Portugal (PSP/GNR first-line -> immediate transfer to INEM / CODU)
  /// to be spoken at maximum loudspeaker volume via Android TextToSpeech.
  static String build112VoiceScriptPt({
    required EmergencyAlertConfig config,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    AlcoholContext? alcoholContext,
    EmergencyLocation? location,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final isAlcohol = alcoholContext != null && alcoholContext.isActiveAt(ref);
    final sgSpoken = telemetry.sgValue != null
        ? (telemetry.sgValue! <= 40
            ? 'abaixo de 40 miligramas por decilitro'
            : '${telemetry.sgValue} miligramas por decilitro')
        : 'abaixo de 40 miligramas por decilitro';
    final iobSpoken = telemetry.activeInsulin != null
        ? 'Insulina ativa na bomba: ${telemetry.activeInsulin!.toStringAsFixed(1).replaceAll('.', ' vírgula ')} unidades. '
        : '';
    final suspSpoken = telemetry.isPumpSuspended
        ? 'A bomba já suspendeu a administração de insulina. '
        : '';
    final extraFactors = <String>[
      if (sportEval.isExerciseActiveOrRecovery) 'exercício físico recente',
      if (isAlcohol) 'consumo de álcool recente',
    ];
    final extraSpoken = extraFactors.isNotEmpty
        ? 'Fatores de risco ativos: ${extraFactors.join(" e ")}. '
        : '';
    final locSpoken = location != null
        ? 'Localização atual: ${location.spokenPt}. '
        : 'Localização GPS enviada por SMS aos familiares. ';

    final profile = config.patientMedicalProfile.trim().isNotEmpty
        ? config.patientMedicalProfile.trim()
        : EmergencyAlertConfig.defaultMedicalProfilePt;
    final celiacNote = profile.toLowerCase().contains('celíac') ||
            profile.toLowerCase().contains('celiac')
        ? 'Atenção: é celíaco, não administrar alimentos com glúten. '
        : '';

    return 'Atenção 112. Por favor encaminhe esta chamada imediatamente para os serviços médicos, INEM, CODU. '
        'Trata-se de uma emergência médica: $profile, em hipoglicemia severa e possivelmente inconsciente. '
        'Nome: ${config.patientName}. Usa bomba de insulina Medtronic MiniMed 780G. '
        '$celiacNote'
        'Glicemia atual: $sgSpoken. $iobSpoken$suspSpoken$extraSpoken$locSpoken'
        'Repito: encaminhe imediatamente para os serviços médicos, INEM, $profile, em hipoglicemia severa. Por favor envie uma ambulância.';
  }

  /// Builds a concise Portuguese emergency SMS report using Gemini AI with an
  /// instant deterministic offline fallback, including GPS location & escalation status.
  Future<(String, bool)> generateAiEmergencyReport({
    required EmergencyAlertConfig config,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    AlcoholContext? alcoholContext,
    EmergencyLocation? location,
    bool manualSos = false,
    bool is112Escalation = false,
  }) async {
    final now = _nowProvider();
    final fallback = buildDeterministicFallbackReport(
      config: config,
      telemetry: telemetry,
      prediction30m: prediction30m,
      sportEval: sportEval,
      alcoholContext: alcoholContext,
      location: location,
      manualSos: manualSos,
      is112Escalation: is112Escalation,
      now: now,
    );

    final isAlcohol = alcoholContext != null && alcoholContext.isActiveAt(now);
    final recentMeals =
        telemetry.mealsInWindow(const Duration(hours: 4), now: now);
    final recentBoluses =
        telemetry.bolusesInWindow(const Duration(hours: 4), now: now);

    final systemInstruction =
        'Rediges uma mensagem SMS de emergência médica em Português de Portugal '
        'para os pais do ${config.patientName} (${config.patientMedicalProfile}, bomba Medtronic MiniMed 780G). '
        'A mensagem DEVE começar exatamente por: '
        '"ATENÇÃO: Mensagem automatizada da app MiniMed 780G do ${config.patientName}." '
        'Inclui num único parágrafo curto e direto (máximo 420 caracteres, sem markdown nem asteriscos): '
        '1) Motivo (${is112Escalation ? "passaram ${config.escalationWaitMinutes} minutos sem resposta após hipoglicemia severa — URGENTE ligar 112 e pedir encaminhamento PSP/GNR para INEM/CODU" : "hipoglicemia severa (<40 mg/dL) ou SOS manual"}), '
        '2) Glicose atual, tendência e previsão 30 min, '
        '3) Suspensão da bomba, insulina ativa (IOB) e fatores (exercício/álcool se ativos), '
        '4) Localização GPS exata (se fornecida) e aviso de que ${is112Escalation ? "a sirene de 15s tocou e a app abriu o 112 — liguem também 112 já!" : "se não responder em ${config.escalationWaitMinutes} min a app toca sirene de ${config.sirenWarningSeconds}s e prepara chamada ao 112."}.';

    final prompt = '''
Etapa: ${is112Escalation ? "ESCALADA 112 (${config.escalationWaitMinutes} min SEM RESPOSTA)" : (manualSos ? "Botão SOS ativado manualmente" : "Sensor leu hipoglicemia severa (<= ${config.triggerThresholdMgDl} mg/dL / LOW)")}
Hora: ${DateFormat('HH:mm').format(now.toLocal())}
Glicose atual: ${telemetry.sgValue != null ? "${telemetry.sgValue} mg/dL (${telemetry.trendArrow})" : "LOW / <40 mg/dL"}
Previsão 30 min: ${prediction30m.estimatedSg30m != null ? "~${prediction30m.estimatedSg30m} mg/dL" : "em queda / indisponível"}
Bomba 780G: ${telemetry.isPumpSuspended ? "Insulina SUSPENSA (${telemetry.suspensionDisplayPt})" : "Ativa"}
Insulina ativa (IOB): ${telemetry.activeInsulin != null ? "${telemetry.activeInsulin!.toStringAsFixed(2)} U" : "Desconhecida"}
Exercício: ${sportEval.isExerciseActiveOrRecovery ? "${sportEval.state.labelPt} (${sportEval.activeOrRecoveryWorkout?.displayActivityName ?? "atividade"})" : "Não"}
Álcool recente: ${isAlcohol ? "SIM (${alcoholContext.elapsedLabelPtAt(now)})" : "Não"}
Localização GPS: ${location != null ? location.smsSnippetPt : "Não disponível (permissão GPS não concedida)"}
Bólus últimos 4h: ${recentBoluses.isEmpty ? "Nenhum" : recentBoluses.take(2).map((b) => "${b.insulinUnits.toStringAsFixed(1)}U").join(", ")}
Hidratos últimos 4h: ${recentMeals.isEmpty ? "Nenhum" : recentMeals.take(2).map((m) => "${m.carbsGrams.round()}g").join(", ")}
''';

    final (aiText, ok) = await _geminiService.generateFocusedReport(
      systemInstruction: systemInstruction,
      prompt: prompt,
      timeout: const Duration(seconds: 7),
    );

    if (ok && aiText != null && aiText.trim().isNotEmpty) {
      var clean = aiText.replaceAll('**', '').replaceAll('*', '').trim();
      if (!clean.toUpperCase().startsWith('ATENÇÃO')) {
        clean =
            'ATENÇÃO: Mensagem automatizada da app MiniMed 780G do ${config.patientName}. $clean';
      }
      if (location != null && !clean.contains('maps.google.com')) {
        clean = '$clean Localização: ${location.smsSnippetPt}';
      }
      return (clean, true);
    }

    return (fallback, false);
  }

  static String buildDeterministicFallbackReport({
    required EmergencyAlertConfig config,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    AlcoholContext? alcoholContext,
    EmergencyLocation? location,
    bool manualSos = false,
    bool is112Escalation = false,
    DateTime? now,
  }) {
    final ref = now ?? DateTime.now();
    final isAlcohol = alcoholContext != null && alcoholContext.isActiveAt(ref);
    final clock = DateFormat('HH:mm').format(ref.toLocal());
    final sgText = telemetry.sgValue != null
        ? '${telemetry.sgValue} mg/dL ${telemetry.trendArrow}'
        : 'LOW (<40 mg/dL)';
    final predText = prediction30m.estimatedSg30m != null
        ? ' Previsão 30m: ~${prediction30m.estimatedSg30m} mg/dL.'
        : '';
    final iobText = telemetry.activeInsulin != null
        ? ' IOB: ${telemetry.activeInsulin!.toStringAsFixed(2).replaceAll('.', ',')} U.'
        : '';
    final suspText =
        telemetry.isPumpSuspended ? ' Bomba 780G suspendeu insulina.' : '';
    final extraFactors = <String>[
      if (sportEval.isExerciseActiveOrRecovery) sportEval.state.labelPt,
      if (isAlcohol) 'Álcool recente (${alcoholContext.elapsedLabelPtAt(ref)})',
    ];
    final extraText = extraFactors.isNotEmpty
        ? ' Fatores: ${extraFactors.join(", ")}.'
        : '';
    final locText = location != null
        ? ' Localização: ${location.smsSnippetPt}.'
        : '';

    if (is112Escalation) {
      return 'ATENÇÃO: Mensagem automatizada da app MiniMed 780G ($clock) — URGENTE 112: '
          'Passaram ${config.escalationWaitMinutes} min SEM RESPOSTA do ${config.patientName} após hipoglicemia severa ($sgText).$iobText$locText '
          'A sirene de ${config.sirenWarningSeconds}s tocou. Liga JÁ 112 e pede encaminhamento da PSP/GNR para INEM/CODU (hipoglicemia severa)!';
    }

    final causeText = manualSos
        ? 'o ${config.patientName} ativou o alerta SOS por risco de hipoglicemia severa/desmaio'
        : 'o sensor do ${config.patientName} detetou hipoglicemia severa ($sgText)';

    return 'ATENÇÃO: Mensagem automatizada da app MiniMed 780G ($clock): '
        '$causeText.$predText$suspText$iobText$extraText$locText '
        'Contacta o ${config.patientName} já; se não responder em ${config.escalationWaitMinutes} min, a app toca sirene de ${config.sirenWarningSeconds}s e prepara ligação ao 112 (INEM/CODU).';
  }

  /// Dispatches the AI-generated emergency SMS report (with GPS location) to all
  /// active contacts (Mãe, Pai) and raises a high-priority Android alarm notification.
  Future<EmergencyDispatchResult> dispatchEmergencySms({
    required EmergencyAlertConfig config,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    AlcoholContext? alcoholContext,
    EmergencyLocation? location,
    bool manualSos = false,
    bool is112Escalation = false,
    String? preGeneratedReport,
    bool preGeneratedByGemini = false,
  }) async {
    final targets = config.activeContacts;
    final resolvedLocation = location ?? await fetchEmergencyLocation();
    final (reportText, byGemini) = preGeneratedReport != null
        ? (preGeneratedReport, preGeneratedByGemini)
        : await generateAiEmergencyReport(
            config: config,
            telemetry: telemetry,
            prediction30m: prediction30m,
            sportEval: sportEval,
            alcoholContext: alcoholContext,
            location: resolvedLocation,
            manualSos: manualSos,
            is112Escalation: is112Escalation,
          );

    await _gateway.showEmergencyNotification(
      title: is112Escalation
          ? '🚨 112 URGENTE — ${config.patientName} SEM RESPOSTA'
          : '🚨 HIPOGLICEMIA SEVERA — ${config.patientName}',
      body: reportText,
    );

    if (targets.isEmpty) {
      return EmergencyDispatchResult(
        anySent: false,
        sentCount: 0,
        failedCount: 0,
        reportText: reportText,
        poweredByGemini: byGemini,
        location: resolvedLocation,
        errorMessage: 'Nenhum contacto de emergência ativo configurado.',
      );
    }

    final smsGranted = await _gateway.isSendSmsPermissionGranted();
    if (!smsGranted) {
      return EmergencyDispatchResult(
        anySent: false,
        sentCount: 0,
        failedCount: targets.length,
        reportText: reportText,
        poweredByGemini: byGemini,
        location: resolvedLocation,
        errorMessage:
            'Permissão de envio de SMS (SEND_SMS) não concedida no Android.',
      );
    }

    int sent = 0;
    int failed = 0;
    final recipients = <String>[];
    for (final contact in targets) {
      final ok = await _gateway.sendSms(
        phone: contact.phone,
        message: reportText,
      );
      if (ok) {
        sent++;
        recipients.add(contact.name);
      } else {
        failed++;
      }
    }

    final prefs = await _prefsProvider();
    if (sent > 0 && !is112Escalation) {
      await prefs?.setInt(
        prefKeyLastEmergencySmsMs,
        _nowProvider().millisecondsSinceEpoch,
      );
    }
    await prefs?.setString(prefKeyLastEmergencyReport, reportText);

    return EmergencyDispatchResult(
      anySent: sent > 0,
      sentCount: sent,
      failedCount: failed,
      reportText: reportText,
      poweredByGemini: byGemini,
      recipientNames: recipients,
      location: resolvedLocation,
      errorMessage: sent == 0
          ? 'Não foi possível enviar SMS (verifica rede móvel e permissão SMS).'
          : null,
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pump_telemetry.dart';
import 'credential_store.dart';
import 'glucose_prediction_service.dart';
import 'sport_prediction_service.dart';
import 'telemetry_history_store.dart';

enum DropAlertUrgency {
  none('Estável'),
  watch('Atenção à descida'),
  actionRecommended('Ação recomendada'),
  critical('Alerta prioritário de descida');

  final String labelPt;
  const DropAlertUrgency(this.labelPt);
}

class ProactiveDropAssessment {
  final DropAlertUrgency urgency;
  final bool pumpCannotStopDropAlone;
  final int? currentSg;
  final int? predicted30mSg;
  final int? predictedLowBound;
  final int? predictedHighBound;
  final int? suggestedFastCarbsGrams;
  final bool includesSlowCarbFollowUp;
  final String headlinePt;
  final String summaryPt;
  final List<String> activeConditionsPt;
  final String fallbackMessagePt;

  const ProactiveDropAssessment({
    required this.urgency,
    required this.pumpCannotStopDropAlone,
    this.currentSg,
    this.predicted30mSg,
    this.predictedLowBound,
    this.predictedHighBound,
    this.suggestedFastCarbsGrams,
    this.includesSlowCarbFollowUp = false,
    required this.headlinePt,
    required this.summaryPt,
    this.activeConditionsPt = const [],
    required this.fallbackMessagePt,
  });

  bool get shouldWarn =>
      urgency == DropAlertUrgency.actionRecommended ||
      urgency == DropAlertUrgency.critical;

  bool get isNotable => urgency != DropAlertUrgency.none;

  String get fingerprint =>
      '${urgency.name}_${currentSg ?? 0}_${predicted30mSg ?? 0}_${suggestedFastCarbsGrams ?? 0}_${pumpCannotStopDropAlone ? 1 : 0}';
}

class AssistantChatMessage {
  final String id;
  final String text;
  final bool isUser;
  final bool isProactiveAlert;
  final DateTime timestamp;
  final int? suggestedCarbsGrams;
  final int? predicted30mSg;
  final bool poweredByGemini;

  const AssistantChatMessage({
    required this.id,
    required this.text,
    required this.isUser,
    this.isProactiveAlert = false,
    required this.timestamp,
    this.suggestedCarbsGrams,
    this.predicted30mSg,
    this.poweredByGemini = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'isUser': isUser,
        'isProactiveAlert': isProactiveAlert,
        'timestamp': timestamp.toUtc().toIso8601String(),
        if (suggestedCarbsGrams != null)
          'suggestedCarbsGrams': suggestedCarbsGrams,
        if (predicted30mSg != null) 'predicted30mSg': predicted30mSg,
        'poweredByGemini': poweredByGemini,
      };

  factory AssistantChatMessage.fromJson(Map<String, dynamic> json) =>
      AssistantChatMessage(
        id: json['id']?.toString() ??
            DateTime.now().microsecondsSinceEpoch.toString(),
        text: json['text']?.toString() ?? '',
        isUser: json['isUser'] == true,
        isProactiveAlert: json['isProactiveAlert'] == true,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.now(),
        suggestedCarbsGrams: (json['suggestedCarbsGrams'] as num?)?.toInt(),
        predicted30mSg: (json['predicted30mSg'] as num?)?.toInt(),
        poweredByGemini: json['poweredByGemini'] == true,
      );
}

class GeminiApiDiagnostics {
  final int? lastHttpStatus;
  final String? activeModel;
  final String? lastErrorReason;
  final DateTime? checkedAt;

  const GeminiApiDiagnostics({
    this.lastHttpStatus,
    this.activeModel,
    this.lastErrorReason,
    this.checkedAt,
  });

  bool get isOk =>
      lastHttpStatus == 200 &&
      (lastErrorReason == null || lastErrorReason!.isEmpty);

  Map<String, dynamic> toJson() => {
        if (lastHttpStatus != null) 'lastHttpStatus': lastHttpStatus,
        if (activeModel != null) 'activeModel': activeModel,
        if (lastErrorReason != null)
          'lastErrorReason': GeminiAssistantService.sanitizeError(
            lastErrorReason!,
          ),
        if (checkedAt != null) 'checkedAt': checkedAt!.toUtc().toIso8601String(),
      };

  factory GeminiApiDiagnostics.fromJson(Map<String, dynamic> json) {
    final rawErr = json['lastErrorReason']?.toString();
    return GeminiApiDiagnostics(
      lastHttpStatus: (json['lastHttpStatus'] as num?)?.toInt(),
      activeModel: json['activeModel']?.toString(),
      lastErrorReason:
          rawErr != null ? GeminiAssistantService.sanitizeError(rawErr) : null,
      checkedAt: DateTime.tryParse(json['checkedAt']?.toString() ?? ''),
    );
  }
}

class GeminiAssistantService {
  static const String secureKeyGeminiApiKey = 'gemini_api_key_secure_v1';
  static const String prefKeyChatHistory = 'assistant_chat_history_v1';
  static const String prefKeyLastProactiveTs = 'assistant_last_proactive_ts_ms';
  static const String prefKeyLastProactiveFp = 'assistant_last_proactive_fp';
  static const String prefKeyKeyOrigin = 'assistant_key_origin_v1';
  static const String prefKeyBundledKeyFp = 'assistant_bundled_key_fp_v1';
  static const String prefKeyApiDiagnostics = 'assistant_gemini_diag_v1';

  /// Primary model matches the official quickstart cURL (`gemini-flash-latest`),
  /// with automatic fallback to `gemini-flash-lite-latest` on temporary 503 load spikes.
  static const List<String> modelChain = [
    'gemini-flash-latest',
    'gemini-flash-lite-latest',
  ];

  static const MethodChannel _bridgeChannel =
      MethodChannel('com.minimed.bridge/notifications');

  static const String _envApiKey =
      String.fromEnvironment('GEMINI_API_KEY', defaultValue: '');

  final http.Client _httpClient;
  final CredentialStore _credentialStore;
  final Future<SharedPreferences?> Function() _prefsProvider;
  final DateTime Function() _nowProvider;
  final Future<String?> Function()? bundledKeyProvider;

  GeminiAssistantService({
    http.Client? httpClient,
    CredentialStore? credentialStore,
    Future<SharedPreferences?> Function()? prefsProvider,
    DateTime Function()? nowProvider,
    this.bundledKeyProvider,
  })  : _httpClient = httpClient ?? http.Client(),
        _credentialStore = credentialStore ?? SecureCredentialStore(),
        _prefsProvider = prefsProvider ?? _defaultPrefs,
        _nowProvider = nowProvider ?? DateTime.now;

  static Future<SharedPreferences?> _defaultPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  static String sanitizeError(String raw) {
    return raw
        .replaceAll(
          RegExp(r'key=[A-Za-z0-9\-._~+/]+=*', caseSensitive: false),
          'key=[REDACTED]',
        )
        .replaceAll(
          RegExp(r'(AQ\.|AIza)[A-Za-z0-9\-._~+/]+'),
          '[API_KEY_REDACTED]',
        );
  }

  static String _fingerprintKey(String key) {
    // Non-reversible FNV-1a 32-bit fingerprint used purely to detect bundled key rotation.
    int hash = 0x811c9dc5;
    for (final unit in key.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return '${key.length}:${hash.toRadixString(16)}';
  }

  Future<String?> _resolveBundledOrEnvKey() async {
    if (_envApiKey.trim().isNotEmpty) {
      return _envApiKey.trim();
    }
    try {
      final bundled = bundledKeyProvider != null
          ? await bundledKeyProvider!()
          : await _bridgeChannel.invokeMethod<String>('getBundledGeminiApiKey');
      final clean = bundled?.trim();
      if (clean != null && clean.isNotEmpty) return clean;
    } catch (_) {}
    return null;
  }

  /// Resolves the Gemini API key securely:
  /// 1. Automatically rotates `FlutterSecureStorage` when the local gitignored
  ///    `android/local.properties` (`BuildConfig`) key changes (unless the user
  ///    explicitly saved a manual override in the app UI).
  /// 2. Encrypted Android Keystore ([CredentialStore])
  /// 3. `--dart-define=GEMINI_API_KEY` or `android/local.properties`
  Future<String?> loadApiKey() async {
    final prefs = await _prefsProvider();
    final origin = prefs?.getString(prefKeyKeyOrigin);
    final stored = (await _credentialStore.read(secureKeyGeminiApiKey))?.trim();
    final bundledClean = await _resolveBundledOrEnvKey();

    if (bundledClean != null && bundledClean.isNotEmpty && origin != 'manual') {
      final currentFp = _fingerprintKey(bundledClean);
      final lastFp = prefs?.getString(prefKeyBundledKeyFp);
      if (stored == null || stored.isEmpty || lastFp != currentFp) {
        await _credentialStore.write(secureKeyGeminiApiKey, bundledClean);
        await prefs?.setString(prefKeyBundledKeyFp, currentFp);
        await prefs?.setString(prefKeyKeyOrigin, 'bundled');
        return bundledClean;
      }
    }

    if (stored != null && stored.isNotEmpty) return stored;

    if (bundledClean != null && bundledClean.isNotEmpty) {
      await _credentialStore.write(secureKeyGeminiApiKey, bundledClean);
      await prefs?.setString(
        prefKeyBundledKeyFp,
        _fingerprintKey(bundledClean),
      );
      await prefs?.setString(prefKeyKeyOrigin, 'bundled');
      return bundledClean;
    }

    return null;
  }

  Future<void> saveApiKey(String rawKey) async {
    final clean = rawKey.trim();
    final prefs = await _prefsProvider();
    if (clean.isEmpty) {
      await _credentialStore.delete(secureKeyGeminiApiKey);
      await prefs?.remove(prefKeyKeyOrigin);
    } else {
      await _credentialStore.write(secureKeyGeminiApiKey, clean);
      await prefs?.setString(prefKeyKeyOrigin, 'manual');
    }
  }

  Future<void> clearApiKey() async {
    final prefs = await _prefsProvider();
    await _credentialStore.delete(secureKeyGeminiApiKey);
    await prefs?.setString(prefKeyKeyOrigin, 'manual');
    await prefs?.remove(prefKeyApiDiagnostics);
  }

  Future<GeminiApiDiagnostics?> loadDiagnostics() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyApiDiagnostics);
    if (raw == null || raw.isEmpty) return null;
    try {
      return GeminiApiDiagnostics.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveDiagnostics(GeminiApiDiagnostics diag) async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(prefKeyApiDiagnostics, jsonEncode(diag.toJson()));
  }

  static String _extractSanitizedApiError(int statusCode, String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final err = decoded['error'] as Map;
        final status = err['status']?.toString();
        final msg = err['message']?.toString();
        if (msg != null && msg.trim().isNotEmpty) {
          final prefix =
              (status != null && status.isNotEmpty) ? '$status: ' : '';
          final full = sanitizeError('$prefix${msg.trim()}');
          return full.length > 180 ? '${full.substring(0, 180)}…' : full;
        }
      }
    } catch (_) {}
    return 'Falha HTTP $statusCode ao contactar a API Gemini.';
  }

  /// Sends a `generateContent` request using the exact `generativelanguage.googleapis.com`
  /// v1beta endpoint and `X-goog-api-key` header (never embedding the key in the URL),
  /// recording sanitized HTTP status/reason diagnostics on every call.
  Future<(String?, bool)> _executeGeminiGenerate({
    required String payloadJson,
    required Duration perAttemptTimeout,
  }) async {
    final apiKey = await loadApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      await _saveDiagnostics(GeminiApiDiagnostics(
        lastHttpStatus: null,
        lastErrorReason: 'Nenhuma chave API configurada.',
        checkedAt: _nowProvider(),
      ));
      return (null, false);
    }

    int? lastStatus;
    String? lastReason;

    for (final model in modelChain) {
      final uri = Uri.parse(
        'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent',
      );
      try {
        final resp = await _httpClient
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'X-goog-api-key': apiKey,
              },
              body: payloadJson,
            )
            .timeout(perAttemptTimeout);

        if (resp.statusCode == 200) {
          final decoded = jsonDecode(resp.body);
          final text = _extractGeminiText(decoded);
          if (text != null && text.trim().isNotEmpty) {
            await _saveDiagnostics(GeminiApiDiagnostics(
              lastHttpStatus: 200,
              activeModel: model,
              checkedAt: _nowProvider(),
            ));
            return (text.trim(), true);
          }
          lastStatus = 200;
          lastReason = 'Resposta vazia recebida do modelo $model.';
        } else {
          lastStatus = resp.statusCode;
          lastReason = _extractSanitizedApiError(resp.statusCode, resp.body);
          if (resp.statusCode == 401 || resp.statusCode == 403) {
            break;
          }
        }
      } on TimeoutException {
        lastReason = 'Tempo limite esgotado ($model).';
      } catch (e) {
        lastReason = sanitizeError('Erro de rede (${e.runtimeType}).');
      }
    }

    await _saveDiagnostics(GeminiApiDiagnostics(
      lastHttpStatus: lastStatus,
      lastErrorReason:
          sanitizeError(lastReason ?? 'Falha ao contactar a API Gemini.'),
      checkedAt: _nowProvider(),
    ));
    return (null, false);
  }

  /// Performs an explicit live health check against the Gemini API and returns
  /// sanitized HTTP status/model diagnostics for display in the key settings modal.
  Future<GeminiApiDiagnostics> testApiConnection() async {
    final payload = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': 'Responde apenas com: OK PT-PT'},
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.1,
        'maxOutputTokens': 32,
      },
    });
    await _executeGeminiGenerate(
      payloadJson: payload,
      perAttemptTimeout: const Duration(seconds: 6),
    );
    return (await loadDiagnostics()) ??
        GeminiApiDiagnostics(
          lastErrorReason: 'Sem diagnóstico disponível.',
          checkedAt: _nowProvider(),
        );
  }

  Future<bool> hasApiKey() async {
    final key = await loadApiKey();
    return key != null && key.isNotEmpty;
  }

  Future<List<AssistantChatMessage>> loadChatHistory() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyChatHistory);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      return decoded
          .whereType<Map>()
          .map((m) => AssistantChatMessage.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveChatHistory(List<AssistantChatMessage> messages) async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    final trimmed =
        messages.length > 60 ? messages.sublist(messages.length - 60) : messages;
    await prefs.setString(
      prefKeyChatHistory,
      jsonEncode(trimmed.map((m) => m.toJson()).toList()),
    );
  }

  Future<void> clearChatHistory() async {
    final prefs = await _prefsProvider();
    await prefs?.remove(prefKeyChatHistory);
    await prefs?.remove(prefKeyLastProactiveTs);
    await prefs?.remove(prefKeyLastProactiveFp);
  }

  /// Evaluates whether glucose is falling and whether the MiniMed 780G pump
  /// (even with insulin suspended) cannot stop the drop alone due to IOB,
  /// physical exercise, or recent alcohol consumption.
  static ProactiveDropAssessment assessDropRisk({
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    AlcoholContext? alcoholContext,
    TargetRangeConfig targetRange = TargetRangeConfig.defaultRange,
    DateTime? asOf,
  }) {
    final now = asOf ?? DateTime.now();
    final sg = telemetry.sgValue;

    if (sg == null || telemetry.isReadingStaleAt(now) || telemetry.hasActiveSensorFault) {
      return const ProactiveDropAssessment(
        urgency: DropAlertUrgency.none,
        pumpCannotStopDropAlone: false,
        headlinePt: 'Sem alerta de descida ativo',
        summaryPt: 'A aguardar leitura recente e válida do sensor.',
        fallbackMessagePt:
            'Neste momento não há leitura recente válida para calcular uma previsão de descida.',
      );
    }

    final bool isAlcoholActive =
        alcoholContext != null && alcoholContext.isActiveAt(now);
    final bool isExerciseActive = sportEval.state == SportActivityState.active;
    final bool isExerciseRecovery =
        sportEval.state == SportActivityState.recovery;
    final bool isSuspended = telemetry.isPumpSuspended;
    final double iob = telemetry.activeInsulin ?? 0.0;
    final double? slope =
        prediction30m.slopeMgDlPerMin ?? telemetry.sgVelocityPerMin;

    final bool isRapidDrop = telemetry.sgTrend == 'DOWN_DOUBLE' ||
        telemetry.sgTrend == 'DOUBLE_DOWN' ||
        prediction30m.direction == EstimatedTrendDirection.fallingFast ||
        (slope != null && slope <= -1.8);

    final bool isFalling = isRapidDrop ||
        telemetry.sgTrend == 'DOWN' ||
        prediction30m.direction == EstimatedTrendDirection.falling ||
        (slope != null && slope <= -0.45);

    // Estimate 30-min value cleanly (prefer validated prediction, fallback to damped velocity)
    int? est30 = prediction30m.estimatedSg30m;
    int? lowBound = prediction30m.lowerBoundSg30m;
    int? highBound = prediction30m.upperBoundSg30m;

    if (est30 == null && slope != null && slope < -0.3) {
      final projected = (sg + slope.clamp(-3.5, 0.0) * 30.0 * 0.78)
          .round()
          .clamp(40, 400);
      est30 = projected;
      lowBound = math.max(35, projected - 18);
      highBound = math.min(400, projected + 18);
    } else if (est30 == null && isRapidDrop) {
      est30 = (sg - 45).clamp(40, 400);
      lowBound = math.max(35, est30 - 15);
      highBound = math.min(400, est30 + 15);
    } else if (est30 == null && telemetry.sgTrend == 'DOWN') {
      est30 = (sg - 25).clamp(40, 400);
      lowBound = math.max(35, est30 - 15);
      highBound = math.min(400, est30 + 15);
    }

    // Dynamic safety floor raised prudently during alcohol or exercise
    int safetyFloor = targetRange.lowMgDl;
    if (isAlcoholActive) safetyFloor += 15;
    if (isExerciseActive) {
      safetyFloor += 15;
    } else if (isExerciseRecovery) {
      safetyFloor += 10;
    }
    safetyFloor = safetyFloor.clamp(70, 110);

    final conditions = <String>[];
    if (isSuspended) {
      conditions.add(telemetry.suspensionDisplayPt);
    }
    if (iob >= 0.3) {
      conditions.add(
        'Insulina ativa: ${iob.toStringAsFixed(2).replaceAll('.', ',')} U',
      );
    }
    if (isExerciseActive) {
      final name =
          sportEval.activeOrRecoveryWorkout?.displayActivityName ?? 'Exercício';
      conditions.add('Treino em curso ($name)');
    } else if (isExerciseRecovery) {
      final name =
          sportEval.activeOrRecoveryWorkout?.displayActivityName ?? 'Exercício';
      conditions.add('Recuperação pós-treino ($name)');
    }
    if (isAlcoholActive) {
      conditions.add(
        'Álcool recente (${alcoholContext.elapsedLabelPtAt(now)})',
      );
    }

    // Determine whether the pump cannot stop the drop on its own
    final bool predictedBelowFloor = est30 != null && est30 < safetyFloor;
    final bool predictedBelowClinicalLow =
        est30 != null && est30 < targetRange.lowMgDl;
    final bool alreadyLow = sg < targetRange.lowMgDl;
    final bool severeLow = sg < 54 || (est30 != null && est30 < 58);

    final bool pumpCannotStopAlone = (isSuspended && (isFalling || alreadyLow)) ||
        (alreadyLow && (isFalling || iob >= 0.5 || isAlcoholActive || isExerciseActive)) ||
        (isFalling &&
            predictedBelowFloor &&
            (iob >= 0.8 || isExerciseActive || isAlcoholActive || isRapidDrop));

    DropAlertUrgency urgency = DropAlertUrgency.none;
    if (severeLow && (isFalling || alreadyLow)) {
      urgency = DropAlertUrgency.critical;
    } else if (alreadyLow ||
        (isFalling && (predictedBelowClinicalLow || pumpCannotStopAlone))) {
      urgency = (isRapidDrop ||
              sg < 65 ||
              (isSuspended && isFalling && (est30 ?? sg) < safetyFloor) ||
              (isAlcoholActive && predictedBelowClinicalLow))
          ? DropAlertUrgency.critical
          : DropAlertUrgency.actionRecommended;
    } else if (isFalling &&
        (predictedBelowFloor ||
            isSuspended ||
            (isExerciseActive && sg < 130) ||
            (isAlcoholActive && sg < 120))) {
      urgency = DropAlertUrgency.watch;
    }

    int? suggestedFastCarbs;
    bool slowCarbFollowUp = false;

    if (urgency == DropAlertUrgency.actionRecommended ||
        urgency == DropAlertUrgency.critical) {
      int carbs = 15;
      if (isRapidDrop || sg < 60 || (est30 != null && est30 < 58)) {
        carbs += 5;
      }
      if (iob >= 2.0 || (isExerciseActive && iob >= 1.0)) {
        carbs += 5;
      }
      if (isAlcoholActive) {
        carbs += 5;
        slowCarbFollowUp = true;
      }
      if (isExerciseActive || isExerciseRecovery) {
        slowCarbFollowUp = true;
      }
      suggestedFastCarbs = carbs.clamp(15, 30);
    }

    final String predText = est30 != null
        ? '~$est30 mg/dL${lowBound != null && highBound != null ? " ($lowBound–$highBound)" : ""}'
        : 'em queda';

    final String headline;
    final String summary;

    if (urgency == DropAlertUrgency.none) {
      headline = 'Glicemia controlada';
      summary = 'Sem sinal de descida crítica neste momento ($sg mg/dL ${telemetry.trendArrow}).';
    } else if (urgency == DropAlertUrgency.watch) {
      headline = 'Descida detetada — vigiar evolução';
      summary =
          'Atual: $sg mg/dL ${telemetry.trendArrow} · Previsão 30 min: $predText.';
    } else {
      headline = pumpCannotStopAlone
          ? 'A bomba não trava esta descida sozinha'
          : 'Glicose a descer — atenção aos hidratos';
      summary =
          'Atual: $sg mg/dL ${telemetry.trendArrow} · Previsão 30 min: $predText${suggestedFastCarbs != null ? " · Sugestão orientativa: ~${suggestedFastCarbs}g HC rápidos" : ""}.';
    }

    final fallbackBuf = StringBuffer();
    if (urgency == DropAlertUrgency.none) {
      fallbackBuf.write(
        'A tua glicemia atual é **$sg mg/dL ${telemetry.trendArrow}**'
        '${est30 != null ? ' (previsão em 30 min: **$predText**)' : ''}. '
        'Não há indicação de descida urgente agora.',
      );
    } else {
      fallbackBuf.writeln('⚠️ **$headline**');
      fallbackBuf.writeln(
        '• **Agora:** $sg mg/dL ${telemetry.trendArrow}${est30 != null ? ' → **Em 30 min:** $predText' : ''}',
      );
      if (conditions.isNotEmpty) {
        fallbackBuf.writeln('• **Fatores ativos:** ${conditions.join(" · ")}');
      }
      if (isSuspended && isFalling) {
        fallbackBuf.writeln(
          '• A MiniMed 780G já **suspendeu a insulina**, mas a descida continua devido aos fatores acima.',
        );
      }
      if (suggestedFastCarbs != null) {
        fallbackBuf.writeln(
          '• **Hidratos orientativos:** considera cerca de **$suggestedFastCarbs g de hidratos de absorção rápida** (ex.: sumo, açúcar ou glicose) e reavalia passados 15 minutos.',
        );
      }
      if (slowCarbFollowUp) {
        if (isAlcoholActive) {
          fallbackBuf.writeln(
            '• **Atenção ao álcool:** o álcool reduz a libertação de glicose pelo fígado durante horas — após estabilizar, considera um pequeno snack com hidratos lentos e vigia o sensor/medidor.',
          );
        } else {
          fallbackBuf.writeln(
            '• **Atenção ao exercício:** a sensibilidade à insulina aumenta durante e após o treino — acompanha de perto e considera reforço de hidratos se continuares ativo.',
          );
        }
      }
      fallbackBuf.write(
        '_Nota: estimativa orientativa. Confirma com glicemia capilar (GS) se os sintomas não coincidirem e segue o plano da tua equipa médica._',
      );
    }

    return ProactiveDropAssessment(
      urgency: urgency,
      pumpCannotStopDropAlone: pumpCannotStopAlone,
      currentSg: sg,
      predicted30mSg: est30,
      predictedLowBound: lowBound,
      predictedHighBound: highBound,
      suggestedFastCarbsGrams: suggestedFastCarbs,
      includesSlowCarbFollowUp: slowCarbFollowUp,
      headlinePt: headline,
      summaryPt: summary,
      activeConditionsPt: conditions,
      fallbackMessagePt: fallbackBuf.toString().trim(),
    );
  }

  /// Checks cooldown (default 15 minutes) so proactive warnings don't spam.
  Future<bool> shouldEmitProactiveWarning(
    ProactiveDropAssessment assessment, {
    Duration cooldown = const Duration(minutes: 15),
  }) async {
    if (!assessment.shouldWarn) return false;
    final prefs = await _prefsProvider();
    final nowMs = _nowProvider().millisecondsSinceEpoch;
    final lastTs = prefs?.getInt(prefKeyLastProactiveTs) ?? 0;
    final lastFp = prefs?.getString(prefKeyLastProactiveFp) ?? '';

    if (lastTs > 0 && (nowMs - lastTs) < cooldown.inMilliseconds) {
      // Allow immediate upgrade from actionRecommended -> critical even inside cooldown
      final upgradedToCritical =
          assessment.urgency == DropAlertUrgency.critical &&
              !lastFp.startsWith('critical_');
      if (!upgradedToCritical) return false;
    }

    await prefs?.setInt(prefKeyLastProactiveTs, nowMs);
    await prefs?.setString(prefKeyLastProactiveFp, assessment.fingerprint);
    return true;
  }

  /// Generates a proactive assistant warning message (using Gemini if reachable,
  /// otherwise seamlessly falling back to the local deterministic message).
  Future<AssistantChatMessage> generateProactiveWarning({
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    required ProactiveDropAssessment assessment,
    AlcoholContext? alcoholContext,
    TargetRangeConfig targetRange = TargetRangeConfig.defaultRange,
  }) async {
    final prompt =
        'Gera uma mensagem curta, clara e empática de aviso imediato em português de Portugal '
        'porque a glicose está a descer agora. Indica a glicose atual, a previsão para 30 minutos, '
        'se a bomba já suspendeu insulina e os fatores ativos (insulina ativa, exercício, álcool). '
        'Inclui a sugestão orientativa de hidratos rápidos calculada (~${assessment.suggestedFastCarbsGrams ?? 15}g) '
        'e, se houver álcool ou exercício, lembra os cuidados específicos. Máximo 5 linhas curtas.';

    final reply = await _callGeminiWithContext(
      userMessage: prompt,
      history: const [],
      telemetry: telemetry,
      prediction30m: prediction30m,
      sportEval: sportEval,
      assessment: assessment,
      alcoholContext: alcoholContext,
      targetRange: targetRange,
    );

    return AssistantChatMessage(
      id: 'proactive_${_nowProvider().microsecondsSinceEpoch}',
      text: reply.$1 ?? assessment.fallbackMessagePt,
      isUser: false,
      isProactiveAlert: true,
      timestamp: _nowProvider(),
      suggestedCarbsGrams: assessment.suggestedFastCarbsGrams,
      predicted30mSg: assessment.predicted30mSg,
      poweredByGemini: reply.$2,
    );
  }

  /// Generates a focused single-turn Gemini response (used e.g. for automated
  /// emergency SMS clinical situation reports) with a tight timeout so alerts
  /// never stall when mobile internet is slow or offline.
  Future<(String?, bool)> generateFocusedReport({
    required String systemInstruction,
    required String prompt,
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final payload = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': systemInstruction},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt},
          ],
        },
      ],
      'generationConfig': {
        'temperature': 0.2,
        'maxOutputTokens': 280,
      },
    });

    return _executeGeminiGenerate(
      payloadJson: payload,
      perAttemptTimeout: timeout,
    );
  }

  /// Sends a conversational user message to Gemini enriched with full live
  /// MiniMed 780G, Fitbit/Sport, SmartGuard suspension, and Alcohol context.
  Future<AssistantChatMessage> sendUserMessage({
    required String userText,
    required List<AssistantChatMessage> history,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    required ProactiveDropAssessment assessment,
    AlcoholContext? alcoholContext,
    TargetRangeConfig targetRange = TargetRangeConfig.defaultRange,
  }) async {
    final reply = await _callGeminiWithContext(
      userMessage: userText,
      history: history,
      telemetry: telemetry,
      prediction30m: prediction30m,
      sportEval: sportEval,
      assessment: assessment,
      alcoholContext: alcoholContext,
      targetRange: targetRange,
    );

    final String responseText = reply.$1 ??
        _buildOfflineConversationalFallback(
          userText: userText,
          telemetry: telemetry,
          prediction30m: prediction30m,
          sportEval: sportEval,
          assessment: assessment,
          alcoholContext: alcoholContext,
        );

    return AssistantChatMessage(
      id: 'bot_${_nowProvider().microsecondsSinceEpoch}',
      text: responseText,
      isUser: false,
      isProactiveAlert: false,
      timestamp: _nowProvider(),
      suggestedCarbsGrams: assessment.suggestedFastCarbsGrams,
      predicted30mSg: assessment.predicted30mSg,
      poweredByGemini: reply.$2,
    );
  }

  String _buildLiveTelemetryContextBlock({
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    required ProactiveDropAssessment assessment,
    AlcoholContext? alcoholContext,
    required TargetRangeConfig targetRange,
  }) {
    final now = _nowProvider();
    final isAlcoholActive =
        alcoholContext != null && alcoholContext.isActiveAt(now);
    final recentMeals =
        telemetry.mealsInWindow(const Duration(hours: 6), now: now);
    final recentBoluses =
        telemetry.bolusesInWindow(const Duration(hours: 6), now: now);
    final recentBgs =
        telemetry.bgReadingsInWindow(const Duration(hours: 6), now: now);

    return '''
DADOS EM TEMPO REAL DA MINIMED 780G:
- Glicose atual (SG): ${telemetry.sgValue != null ? "${telemetry.sgValue} mg/dL (${telemetry.trendArrow} - ${telemetry.trendDescriptionPt()})" : "Indisponível"}
- Idade da leitura: ${telemetry.timeSinceReadingLabelAt(now)}
- Intervalo-alvo: ${targetRange.lowMgDl}–${targetRange.highMgDl} mg/dL
- Previsão 30 min: ${assessment.predicted30mSg != null ? "~${assessment.predicted30mSg} mg/dL (intervalo ${assessment.predictedLowBound ?? "?"}–${assessment.predictedHighBound ?? "?"})" : prediction30m.reason}
- Estado SmartGuard / Bomba: ${telemetry.isPumpSuspended ? "INSULINA SUSPENSA (${telemetry.suspensionDisplayPt})" : "Administração ativa"}
- Insulina ativa (IOB): ${telemetry.activeInsulin != null ? "${telemetry.activeInsulin!.toStringAsFixed(2)} U" : "Desconhecida"}
- Reservatório: ${telemetry.reservoirRemaining != null ? "${telemetry.reservoirRemaining!.toStringAsFixed(1)} U" : "--"}
- Avisos do sensor ativos: ${telemetry.sensorAlerts.isEmpty ? "Nenhum" : telemetry.sensorAlerts.map((a) => a.titlePt).join(", ")}
- Exercício / Fitbit: ${sportEval.state.labelPt}${sportEval.activeOrRecoveryWorkout != null ? " (${sportEval.activeOrRecoveryWorkout!.displayActivityName})" : ""}${sportEval.availableHeartRateBpm != null ? " · FC ${sportEval.availableHeartRateBpm} bpm" : ""}
- Álcool recente: ${isAlcoholActive ? "SIM (${alcoholContext.elapsedLabelPtAt(now)}, ~${alcoholContext.estimatedDrinks} bebida(s))" : "Não reportado"}
- Refeições últimas 6h: ${recentMeals.isEmpty ? "Nenhuma" : recentMeals.take(3).map((m) => "${m.carbsGrams.round()}g").join(", ")}
- Bólus últimas 6h: ${recentBoluses.isEmpty ? "Nenhum" : recentBoluses.take(3).map((b) => "${b.insulinUnits.toStringAsFixed(2)}U (${b.displayTypePt})").join(", ")}
- Medições manuais (GS) últimas 6h: ${recentBgs.isEmpty ? "Nenhuma" : recentBgs.take(2).map((b) => "${b.bgValue} mg/dL").join(", ")}
- Avaliação de risco de descida: ${assessment.urgency.labelPt} | Bomba consegue travar sozinha? ${assessment.pumpCannotStopDropAlone ? "NÃO (descida ativa com IOB/suspensão/exercício/álcool)" : "Sim/Estável"} | Sugestão orientativa hidratos rápidos: ${assessment.suggestedFastCarbsGrams != null ? "~${assessment.suggestedFastCarbsGrams}g" : "Nenhuma necessária agora"} | Hidratos lentos após estabilizar? ${assessment.includesSlowCarbFollowUp ? "Sim" : "Não"}
''';
  }

  /// Calls Gemini API (trying both Google AI Studio & Vertex Express endpoints
  /// cleanly depending on key prefix) and returns `(text, poweredByGemini)`.
  Future<(String?, bool)> _callGeminiWithContext({
    required String userMessage,
    required List<AssistantChatMessage> history,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    required ProactiveDropAssessment assessment,
    AlcoholContext? alcoholContext,
    required TargetRangeConfig targetRange,
  }) async {
    final apiKey = await loadApiKey();
    if (apiKey == null || apiKey.isEmpty) {
      return (null, false);
    }

    final contextBlock = _buildLiveTelemetryContextBlock(
      telemetry: telemetry,
      prediction30m: prediction30m,
      sportEval: sportEval,
      assessment: assessment,
      alcoholContext: alcoholContext,
      targetRange: targetRange,
    );

    final systemInstruction = '''
És o Assistente Inteligente da app MiniMed Pixel Bridge (bomba Medtronic MiniMed 780G).
Responde SEMPRE em Português de Portugal (PT-PT), de forma clara, calma, direta e concisa.
Regras obrigatórias:
1. Usa os dados em tempo real fornecidos abaixo para contextualizar a resposta (glicose atual, previsão 30 min, suspensão da bomba, IOB, exercício Fitbit/manual, álcool e avisos do sensor).
2. Se a glicose estiver a descer e a bomba já suspendeu a insulina (ou tem IOB, exercício ou álcool ativos que impedem a bomba de travar sozinha), avisa explicitamente, refere a previsão de 30 min e dá uma sugestão orientativa prática de hidratos rápidos (ex. 15–30g de açúcar/sumo/glicose) consistente com a avaliação de risco, lembrando de reavaliar em 15 minutos.
3. Quando o utilizador reportou álcool recente, alerta sobre o risco de hipoglicemia tardia (bloqueio hepático), sugere confirmar com medidor capilar (GS) e combinar com hidratos lentos após estabilizar.
4. Quando o utilizador está em exercício ou recuperação, adapta o conselho à maior sensibilidade à insulina.
5. NUNCA recomendes doses de insulina nem digas para ignorar alertas da bomba 780G. Mantém uma breve nota de segurança clínica quando sugerires hidratos.

$contextBlock
''';

    final recentHistory =
        history.length > 8 ? history.sublist(history.length - 8) : history;
    final contents = <Map<String, dynamic>>[
      for (final msg in recentHistory)
        {
          'role': msg.isUser ? 'user' : 'model',
          'parts': [
            {'text': msg.text},
          ],
        },
      {
        'role': 'user',
        'parts': [
          {'text': userMessage},
        ],
      },
    ];

    final payload = jsonEncode({
      'systemInstruction': {
        'parts': [
          {'text': systemInstruction},
        ],
      },
      'contents': contents,
      'generationConfig': {
        'temperature': 0.35,
        'maxOutputTokens': 420,
      },
    });

    return _executeGeminiGenerate(
      payloadJson: payload,
      perAttemptTimeout: const Duration(seconds: 6),
    );
  }

  static String? _extractGeminiText(Object? decoded) {
    if (decoded is! Map) return null;
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map) return null;
    final content = first['content'];
    if (content is! Map) return null;
    final parts = content['parts'];
    if (parts is! List) return null;
    final buf = StringBuffer();
    for (final p in parts) {
      if (p is Map && p['text'] != null) {
        buf.write(p['text'].toString());
      }
    }
    final result = buf.toString().trim();
    return result.isEmpty ? null : result;
  }

  String _buildOfflineConversationalFallback({
    required String userText,
    required PumpTelemetry telemetry,
    required GlucosePredictionResult prediction30m,
    required SportEvaluationResult sportEval,
    required ProactiveDropAssessment assessment,
    AlcoholContext? alcoholContext,
  }) {
    final lower = userText.toLowerCase();
    final now = _nowProvider();
    final isAlcoholActive =
        alcoholContext != null && alcoholContext.isActiveAt(now);

    if (lower.contains('álcool') ||
        lower.contains('alcool') ||
        lower.contains('bebi') ||
        lower.contains('beber')) {
      return '🍷 **Cuidados com álcool (modo local):**\n'
          'O álcool inibe a libertação de glicose pelo fígado durante várias horas, aumentando o risco de hipoglicemia tardia mesmo quando a 780G suspende a insulina.\n'
          '• Glicose atual: ${telemetry.sgValue != null ? "${telemetry.sgValue} mg/dL ${telemetry.trendArrow}" : "--"}\n'
          '• ${isAlcoholActive ? "Modo álcool já ativo (${alcoholContext.elapsedLabelPtAt(now)}) — o limiar de alerta foi elevado." : "Ativa o botão Álcool recente acima para eu baixar o limiar de alerta e avisar-te mais cedo se começares a descer."}\n'
          '• Confirma com medidor capilar (GS) antes de dormir e considera um pequeno snack de hidratos lentos se a glicose estiver abaixo de 120 mg/dL.';
    }

    if (lower.contains('exerc') ||
        lower.contains('treino') ||
        lower.contains('desporto') ||
        lower.contains('correr')) {
      return '🏃 **Contexto de exercício (modo local):**\n'
          '• Estado atual: **${sportEval.state.labelPt}** (${sportEval.riskLevel.labelPt}).\n'
          '• Glicose: ${telemetry.sgValue != null ? "${telemetry.sgValue} mg/dL ${telemetry.trendArrow}" : "--"}${assessment.predicted30mSg != null ? " → Previsão 30 min: ~${assessment.predicted30mSg} mg/dL" : ""}.\n'
          '• Insulina ativa: ${telemetry.activeInsulin != null ? "${telemetry.activeInsulin!.toStringAsFixed(2).replaceAll('.', ',')} U" : "--"}.\n'
          '${assessment.suggestedFastCarbsGrams != null ? "• Sugestão orientativa agora: ~${assessment.suggestedFastCarbsGrams}g de hidratos rápidos e vigiar o sensor nos próximos 15 min." : "• Mantém hidratos de ação rápida por perto durante o treino e nas 6h seguintes."}';
    }

    return assessment.fallbackMessagePt;
  }
}

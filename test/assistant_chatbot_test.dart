import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:health/health.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minimed_pixel_bridge/models/pump_telemetry.dart';
import 'package:minimed_pixel_bridge/services/credential_store.dart';
import 'package:minimed_pixel_bridge/services/gemini_assistant_service.dart';
import 'package:minimed_pixel_bridge/services/glucose_prediction_service.dart';
import 'package:minimed_pixel_bridge/services/sport_prediction_service.dart';
import 'package:minimed_pixel_bridge/services/telemetry_history_store.dart';
import 'package:minimed_pixel_bridge/theme/app_theme.dart';
import 'package:minimed_pixel_bridge/widgets/assistant_chat_tab.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Detects falling glucose with suspended pump, IOB, exercise, and alcohol and suggests fast + slow carbs', () {
    final now = DateTime.utc(2026, 11, 18, 22, 0);
    final history = [
      SgReading(sg: 122, timestamp: now.subtract(const Duration(minutes: 20))),
      SgReading(sg: 112, timestamp: now.subtract(const Duration(minutes: 15))),
      SgReading(sg: 102, timestamp: now.subtract(const Duration(minutes: 10))),
      SgReading(sg: 92, timestamp: now.subtract(const Duration(minutes: 5))),
      SgReading(sg: 82, timestamp: now),
    ];

    final telemetry = PumpTelemetry(
      sgValue: 82,
      sgDateTime: now,
      sgTrend: 'DOWN_DOUBLE',
      activeInsulin: 2.2,
      reservoirRemaining: 110,
      pumpBatteryPercent: 75,
      isInsulinSuspended: true,
      suspensionReason: 'Suspensão antes de baixa (SmartGuard)',
      sgHistory: history,
      mealMarkers: const [],
      bolusMarkers: const [],
      dataSource: 'CareLink EU',
    );

    final sportEval = SportPredictionService.evaluate(
      telemetry: telemetry,
      manualSession: ManualWorkoutSession(
        activityTypeName: HealthWorkoutActivityType.RUNNING.name,
        startTime: now.subtract(const Duration(minutes: 30)),
      ),
      asOf: now,
    );

    final pred30 = GlucosePredictionService.predict(
      telemetry: telemetry,
      asOf: now,
      isExerciseActiveOrRecovery: sportEval.isExerciseActiveOrRecovery,
    );

    final alcohol = AlcoholContext(
      consumedAt: now.subtract(const Duration(hours: 2)),
      estimatedDrinks: 2,
    );

    final assessment = GeminiAssistantService.assessDropRisk(
      telemetry: telemetry,
      prediction30m: pred30,
      sportEval: sportEval,
      alcoholContext: alcohol,
      asOf: now,
    );

    expect(assessment.shouldWarn, isTrue);
    expect(assessment.urgency, DropAlertUrgency.critical);
    expect(assessment.pumpCannotStopDropAlone, isTrue);
    expect(assessment.predicted30mSg, isNotNull);
    expect(assessment.predicted30mSg!, lessThan(70));
    expect(assessment.suggestedFastCarbsGrams, isNotNull);
    expect(assessment.suggestedFastCarbsGrams!, greaterThanOrEqualTo(20));
    expect(assessment.includesSlowCarbFollowUp, isTrue);
    expect(assessment.activeConditionsPt.any((c) => c.contains('Suspensão')), isTrue);
    expect(assessment.activeConditionsPt.any((c) => c.contains('Álcool')), isTrue);
    expect(assessment.activeConditionsPt.any((c) => c.contains('Treino')), isTrue);
  });

  test('GeminiAssistantService uses X-goog-api-key header, auto-rotates bundled key, and records sanitized HTTP diagnostics', () async {
    final now = DateTime.utc(2026, 11, 18, 22, 0);
    String? requestedUrl;
    String? headerApiKey;
    int statusCodeToReturn = 200;

    final mockClient = MockClient((req) async {
      requestedUrl = req.url.toString();
      headerApiKey =
          req.headers['X-goog-api-key'] ?? req.headers['x-goog-api-key'];
      if (statusCodeToReturn != 200) {
        return http.Response(
          jsonEncode({
            'error': {
              'code': statusCodeToReturn,
              'status': 'PERMISSION_DENIED',
              'message':
                  'API key AQ.ROTATED_KEY_SAMPLE_99999 rejected for project',
            },
          }),
          statusCodeToReturn,
        );
      }
      return http.Response(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'Glicose a 88 mg/dL em queda. Considera 15g de hidratos rápidos.'},
                ],
              },
            },
          ],
        }),
        200,
      );
    });

    final store = InMemoryCredentialStore();
    // Pre-seed old bundled key in keystore to verify automatic rotation
    await store.write(
      GeminiAssistantService.secureKeyGeminiApiKey,
      'AQ.OLD_STALE_KEY_00000',
    );
    var activeBundledKey = 'AQ.TEST_KEY_SAMPLE_12345';

    final service = GeminiAssistantService(
      httpClient: mockClient,
      credentialStore: store,
      nowProvider: () => now,
      bundledKeyProvider: () async => activeBundledKey,
    );

    final telemetry = PumpTelemetry(
      sgValue: 88,
      sgDateTime: now,
      sgTrend: 'DOWN',
      activeInsulin: 1.5,
      reservoirRemaining: 100,
      pumpBatteryPercent: 80,
      isInsulinSuspended: true,
      sgHistory: [
        SgReading(sg: 105, timestamp: now.subtract(const Duration(minutes: 15))),
        SgReading(sg: 96, timestamp: now.subtract(const Duration(minutes: 10))),
        SgReading(sg: 88, timestamp: now),
      ],
      mealMarkers: const [],
      bolusMarkers: const [],
      dataSource: 'CareLink EU',
    );

    final sportEval = SportPredictionService.evaluate(telemetry: telemetry, asOf: now);
    final pred = GlucosePredictionService.predict(telemetry: telemetry, asOf: now);
    final assessment = GeminiAssistantService.assessDropRisk(
      telemetry: telemetry,
      prediction30m: pred,
      sportEval: sportEval,
      asOf: now,
    );

    final reply = await service.sendUserMessage(
      userText: 'Quantos hidratos devo comer?',
      history: const [],
      telemetry: telemetry,
      prediction30m: pred,
      sportEval: sportEval,
      assessment: assessment,
    );

    expect(
      requestedUrl,
      'https://generativelanguage.googleapis.com/v1beta/models/gemini-flash-latest:generateContent',
    );
    expect(requestedUrl!.contains('key='), isFalse);
    expect(headerApiKey, 'AQ.TEST_KEY_SAMPLE_12345');
    expect(reply.poweredByGemini, isTrue);
    expect(reply.text, contains('15g'));

    final okDiag = await service.loadDiagnostics();
    expect(okDiag, isNotNull);
    expect(okDiag!.isOk, isTrue);
    expect(okDiag.lastHttpStatus, 200);
    expect(okDiag.activeModel, 'gemini-flash-latest');

    // Rotate bundled key and simulate HTTP 403 -> verify auto-rotation + sanitized diagnostic
    activeBundledKey = 'AQ.ROTATED_KEY_SAMPLE_99999';
    statusCodeToReturn = 403;
    final failDiag = await service.testApiConnection();
    expect(headerApiKey, 'AQ.ROTATED_KEY_SAMPLE_99999');
    expect(failDiag.isOk, isFalse);
    expect(failDiag.lastHttpStatus, 403);
    expect(failDiag.lastErrorReason, contains('PERMISSION_DENIED'));
    expect(
      failDiag.lastErrorReason!.contains('ROTATED_KEY_SAMPLE_99999'),
      isFalse,
    );
  });

  test('Proactive warning enforces cooldown but immediately escalates to critical', () async {
    var currentNow = DateTime.utc(2026, 11, 18, 22, 0);
    final service = GeminiAssistantService(
      credentialStore: InMemoryCredentialStore(),
      nowProvider: () => currentNow,
    );

    const actionNeeded = ProactiveDropAssessment(
      urgency: DropAlertUrgency.actionRecommended,
      pumpCannotStopDropAlone: true,
      currentSg: 86,
      predicted30mSg: 68,
      suggestedFastCarbsGrams: 15,
      headlinePt: 'Descida',
      summaryPt: 'Resumo',
      fallbackMessagePt: 'Msg',
    );

    const critical = ProactiveDropAssessment(
      urgency: DropAlertUrgency.critical,
      pumpCannotStopDropAlone: true,
      currentSg: 62,
      predicted30mSg: 48,
      suggestedFastCarbsGrams: 25,
      headlinePt: 'Descida crítica',
      summaryPt: 'Resumo crítico',
      fallbackMessagePt: 'Msg crítica',
    );

    expect(await service.shouldEmitProactiveWarning(actionNeeded), isTrue);
    // Repeated same-level alert within 3 minutes -> suppressed by cooldown
    currentNow = currentNow.add(const Duration(minutes: 3));
    expect(await service.shouldEmitProactiveWarning(actionNeeded), isFalse);
    // Escalation to critical inside cooldown -> allowed immediately!
    expect(await service.shouldEmitProactiveWarning(critical), isTrue);
  });

  testWidgets('AssistantChatTab renders context badges, alcohol button, and alert strip', (tester) async {
    final now = DateTime.utc(2026, 11, 18, 22, 0);
    final telemetry = PumpTelemetry(
      sgValue: 84,
      sgDateTime: now,
      sgTrend: 'DOWN',
      activeInsulin: 1.8,
      reservoirRemaining: 95,
      pumpBatteryPercent: 70,
      isInsulinSuspended: true,
      sgHistory: const [],
      mealMarkers: const [],
      bolusMarkers: const [],
      dataSource: 'CareLink EU',
    );
    const pred = GlucosePredictionResult(
      availability: PredictionAvailability.available,
      direction: EstimatedTrendDirection.falling,
      confidence: PredictionConfidence.moderate,
      estimatedSg30m: 62,
      lowerBoundSg30m: 50,
      upperBoundSg30m: 74,
      reason: 'Confiança moderada',
    );
    final sportEval = SportPredictionService.evaluate(telemetry: telemetry, asOf: now);
    final assessment = GeminiAssistantService.assessDropRisk(
      telemetry: telemetry,
      prediction30m: pred,
      sportEval: sportEval,
      asOf: now,
    );

    String? sentText;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.buildTheme(
          preset: AppColorPreset.espresso,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          body: AssistantChatTab(
            telemetry: telemetry,
            prediction30m: pred,
            sportEval: sportEval,
            dropAssessment: assessment,
            alcoholContext: null,
            messages: const [],
            isSending: false,
            hasGeminiKey: true,
            onSendMessage: (t) => sentText = t,
            onAlcoholChanged: (_) {},
            onOpenApiKeySettings: () {},
            onClearChat: () {},
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('Assistente MiniMed 780G'), findsOneWidget);
    expect(find.text('Bomba suspensa'), findsOneWidget);
    expect(find.text('+ Avisar álcool'), findsOneWidget);

    await tester.tap(find.text('Quantos hidratos devo comer agora?'));
    await tester.pump();
    expect(sentText, 'Quantos hidratos devo comer agora?');
  });
}

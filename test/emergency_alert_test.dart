import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:minimed_pixel_bridge/models/pump_telemetry.dart';
import 'package:minimed_pixel_bridge/services/credential_store.dart';
import 'package:minimed_pixel_bridge/services/emergency_alert_service.dart';
import 'package:minimed_pixel_bridge/services/gemini_assistant_service.dart';
import 'package:minimed_pixel_bridge/services/glucose_prediction_service.dart';
import 'package:minimed_pixel_bridge/services/sport_prediction_service.dart';
import 'package:minimed_pixel_bridge/services/telemetry_history_store.dart';
import 'package:minimed_pixel_bridge/theme/app_theme.dart';
import 'package:minimed_pixel_bridge/widgets/emergency_sos_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeEmergencyGateway implements EmergencyDispatchGateway {
  final List<EmergencyContact> bundledContacts;
  bool smsPermissionGranted;
  bool locationPermissionGranted = true;
  final EmergencyLocation mockLocation = const EmergencyLocation(
    latitude: 41.15794,
    longitude: -8.62910,
    accuracyMeters: 12.0,
    address: 'Rua de Santa Catarina, Porto',
    mapsUrl: 'https://maps.google.com/?q=41.157940,-8.629100',
  );
  final List<(String phone, String message)> sentSms = [];
  int dial112Calls = 0;
  int sirenStartCalls = 0;
  int sirenStopCalls = 0;
  final List<String> spokenTexts = [];
  final List<(String title, String body)> notifications = [];

  _FakeEmergencyGateway({
    this.smsPermissionGranted = true,
  }) : bundledContacts = const [
          EmergencyContact(name: 'Mãe', phone: 'test-contact-1'),
          EmergencyContact(name: 'Pai', phone: 'test-contact-2'),
        ];

  @override
  Future<List<EmergencyContact>> getBundledDefaultContacts() async =>
      bundledContacts;

  @override
  Future<bool> isSendSmsPermissionGranted() async => smsPermissionGranted;

  @override
  Future<void> requestSendSmsPermission() async {
    smsPermissionGranted = true;
  }

  @override
  Future<bool> isLocationPermissionGranted() async => locationPermissionGranted;

  @override
  Future<void> requestLocationPermission() async {
    locationPermissionGranted = true;
  }

  @override
  Future<EmergencyLocation?> getCurrentLocation() async =>
      locationPermissionGranted ? mockLocation : null;

  @override
  Future<bool> sendSms({
    required String phone,
    required String message,
  }) async {
    sentSms.add((phone, message));
    return true;
  }

  @override
  Future<bool> dial112() async {
    dial112Calls++;
    return true;
  }

  @override
  Future<void> startEmergencySiren({int durationSeconds = 15}) async {
    sirenStartCalls++;
  }

  @override
  Future<void> stopEmergencySiren() async {
    sirenStopCalls++;
  }

  @override
  Future<void> speakEmergencyVoice(String text) async {
    spokenTexts.add(text);
  }

  @override
  Future<void> stopEmergencyVoice() async {}

  @override
  Future<void> setKeepScreenOn(bool enable) async {}

  @override
  Future<void> showEmergencyNotification({
    required String title,
    required String body,
  }) async {
    notifications.add((title, body));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('EmergencyAlertService.isEmergencyCondition', () {
    final now = DateTime.utc(2026, 5, 10, 14, 0);

    test('triggers when glucose is <= 40 (default) and on SEVERE_LOW_SG (<40 / LOW)',
        () {
      final low39 = PumpTelemetry.empty().copyWith(
        sgValue: 39,
        sgDateTime: now.subtract(const Duration(minutes: 2)),
        sgTrend: 'DOWN_DOUBLE',
      );
      final sensorLowAlert = PumpTelemetry.empty().copyWith(
        sensorAlerts: [
          SensorAlert.fromCareLinkCode('BELOW_40', timestamp: now)!,
        ],
      );
      const config = EmergencyAlertConfig();
      expect(config.triggerThresholdMgDl, 40);
      expect(config.escalationWaitMinutes, 10);
      expect(config.sirenWarningSeconds, 15);

      final pred = GlucosePredictionService.predict(
        telemetry: low39,
        asOf: now,
      );

      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: low39,
          prediction30m: pred,
          config: config,
          asOf: now,
        ),
        isTrue,
      );
      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: sensorLowAlert,
          prediction30m: pred,
          config: config,
          asOf: now,
        ),
        isTrue,
      );
    });

    test(
        'does NOT trigger from 30m prediction <= 40 when actual sensor reading is still above 40',
        () {
      final telemetry = PumpTelemetry.empty().copyWith(
        sgValue: 50,
        sgDateTime: now.subtract(const Duration(minutes: 2)),
        sgTrend: 'DOWN_DOUBLE',
        isInsulinSuspended: true,
        suspensionReason: 'Suspensão antes de baixa',
      );
      const pred = GlucosePredictionResult(
        availability: PredictionAvailability.available,
        estimatedSg30m: 38,
        lowerBoundSg30m: 30,
        upperBoundSg30m: 46,
        direction: EstimatedTrendDirection.fallingFast,
        confidence: PredictionConfidence.high,
        reason: 'Queda rápida',
      );

      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: telemetry,
          prediction30m: pred,
          config: const EmergencyAlertConfig(),
          asOf: now,
        ),
        isFalse,
      );
    });

    test('does not trigger on safe glucose, stale reading, or stale SEVERE_LOW_SG alert', () {
      final safe = PumpTelemetry.empty().copyWith(
        sgValue: 112,
        sgDateTime: now.subtract(const Duration(minutes: 2)),
        sgTrend: 'NONE',
      );
      final staleLow = PumpTelemetry.empty().copyWith(
        sgValue: 38,
        sgDateTime: now.subtract(const Duration(minutes: 35)),
        sgTrend: 'DOWN',
      );
      final staleSevereLowAlert = PumpTelemetry.empty().copyWith(
        sgValue: 115,
        sgDateTime: now.subtract(const Duration(minutes: 2)),
        sensorAlerts: [
          SensorAlert.fromCareLinkCode(
            'BELOW_40',
            timestamp: now.subtract(const Duration(minutes: 25)),
          )!,
        ],
      );
      final staleSevereLowAlertFallbackClock = PumpTelemetry.empty().copyWith(
        sgValue: 39,
        sgDateTime: now.subtract(const Duration(minutes: 25)),
        sensorAlerts: [
          SensorAlert.fromCareLinkCode('BELOW_40')!,
        ],
      );
      final pred = GlucosePredictionService.predict(telemetry: safe, asOf: now);

      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: safe,
          prediction30m: pred,
          config: const EmergencyAlertConfig(),
          asOf: now,
        ),
        isFalse,
      );
      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: staleLow,
          prediction30m: pred,
          config: const EmergencyAlertConfig(),
          asOf: now,
        ),
        isFalse,
      );
      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: staleSevereLowAlert,
          prediction30m: pred,
          config: const EmergencyAlertConfig(),
          asOf: now,
        ),
        isFalse,
      );
      expect(
        EmergencyAlertService.isEmergencyCondition(
          telemetry: staleSevereLowAlertFallbackClock,
          prediction30m: pred,
          config: const EmergencyAlertConfig(),
          asOf: now,
        ),
        isFalse,
      );
    });

    test('loadConfig respects explicitly saved config and never overwrites user-edited contacts',
        () async {
      final fakeGateway = _FakeEmergencyGateway();
      final service = EmergencyAlertService(
        gateway: fakeGateway,
        geminiService: GeminiAssistantService(
          credentialStore: InMemoryCredentialStore(),
          bundledKeyProvider: () async => null,
        ),
      );

      // User explicitly saves custom config with empty contacts & custom medical profile
      const customSaved = EmergencyAlertConfig(
        patientName: 'Zé',
        patientMedicalProfile: 'Perfil personalizado sem contactos',
        autoSmsEnabled: false,
        contacts: [],
      );
      await service.saveConfig(customSaved);

      final reloaded = await service.loadConfig();
      expect(reloaded.contacts, isEmpty);
      expect(reloaded.autoSmsEnabled, isFalse);
      expect(
        reloaded.patientMedicalProfile,
        'Perfil personalizado sem contactos',
      );
    });
  });

  group('EmergencyAlertService AI report, GPS, 112 voice script & SMS dispatch',
      () {
    final now = DateTime.utc(2026, 5, 10, 21, 30);

    test(
        'includes GPS in AI SMS to Mãe & Pai, enforces cooldown, and builds PT-PT 112 INEM/CODU voice script',
        () async {
      final fakeGateway = _FakeEmergencyGateway();
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {
                      'text':
                          'ATENÇÃO: Mensagem automatizada da app MiniMed 780G do Zé. '
                              'Hipoglicemia severa (<40 mg/dL). Bomba suspensa, IOB 1,80 U. '
                              'Se não responder em 10 min toca sirene 15s e abre 112.',
                    }
                  ],
                },
              }
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final creds = InMemoryCredentialStore();
      await creds.write(
        GeminiAssistantService.secureKeyGeminiApiKey,
        'AIzaTestKey123',
      );
      final gemini = GeminiAssistantService(
        httpClient: mockClient,
        credentialStore: creds,
        bundledKeyProvider: () async => null,
        nowProvider: () => now,
      );
      final service = EmergencyAlertService(
        gateway: fakeGateway,
        geminiService: gemini,
        nowProvider: () => now,
      );

      final config = await service.loadConfig();
      expect(config.activeContacts.length, 2);

      final telemetry = PumpTelemetry.empty().copyWith(
        sgValue: 39,
        sgDateTime: now.subtract(const Duration(minutes: 2)),
        sgTrend: 'DOWN',
        isInsulinSuspended: true,
        suspensionReason: 'Suspensão por baixa',
        activeInsulin: 1.8,
      );
      const pred = GlucosePredictionResult(
        availability: PredictionAvailability.available,
        estimatedSg30m: 32,
        lowerBoundSg30m: 26,
        upperBoundSg30m: 40,
        direction: EstimatedTrendDirection.fallingFast,
        confidence: PredictionConfidence.high,
        reason: 'Queda rápida',
      );
      final sportEval = SportPredictionService.evaluate(
        telemetry: telemetry,
        fitbitMetrics: const FitbitHealthMetrics(),
        asOf: now,
      );
      final alcohol = AlcoholContext(
        consumedAt: now.subtract(const Duration(hours: 2)),
        estimatedDrinks: 2,
      );

      final result = await service.dispatchEmergencySms(
        config: config,
        telemetry: telemetry,
        prediction30m: pred,
        sportEval: sportEval,
        alcoholContext: alcohol,
      );

      expect(result.anySent, isTrue);
      expect(result.poweredByGemini, isTrue);
      expect(result.sentCount, 2);
      expect(result.recipientNames, ['Mãe', 'Pai']);
      expect(result.reportText, contains('ATENÇÃO: Mensagem automatizada'));
      expect(result.reportText, contains('maps.google.com'));
      expect(fakeGateway.sentSms.length, 2);
      expect(await service.isWithinCooldown(), isTrue);

      final voiceScript = EmergencyAlertService.build112VoiceScriptPt(
        config: config,
        telemetry: telemetry,
        prediction30m: pred,
        sportEval: sportEval,
        alcoholContext: alcohol,
        location: result.location,
        now: now,
      );
      expect(voiceScript, contains('serviços médicos'));
      expect(voiceScript, contains('INEM'));
      expect(voiceScript, contains('Homem de 18 anos'));
      expect(voiceScript, contains('celíaco'));
      expect(voiceScript, contains('glúten'));
      expect(voiceScript, contains('hipoglicemia severa'));
      expect(voiceScript, contains('Rua de Santa Catarina, Porto'));
    });

    test(
        'falls back deterministically when offline and reports missing SMS permission',
        () async {
      final fakeGateway = _FakeEmergencyGateway(smsPermissionGranted: false);
      final failingGemini = GeminiAssistantService(
        httpClient: MockClient((_) async => http.Response('offline', 503)),
        credentialStore: InMemoryCredentialStore(),
        bundledKeyProvider: () async => null,
        nowProvider: () => now,
      );
      final service = EmergencyAlertService(
        gateway: fakeGateway,
        geminiService: failingGemini,
        nowProvider: () => now,
      );

      final config = await service.loadConfig();
      final telemetry = PumpTelemetry.empty().copyWith(
        sgValue: 38,
        sgDateTime: now.subtract(const Duration(minutes: 1)),
        sgTrend: 'DOWN_DOUBLE',
        isInsulinSuspended: true,
      );
      final pred = GlucosePredictionService.predict(
        telemetry: telemetry,
        asOf: now,
      );
      final sportEval = SportPredictionService.evaluate(
        telemetry: telemetry,
        fitbitMetrics: const FitbitHealthMetrics(),
        asOf: now,
      );

      final result = await service.dispatchEmergencySms(
        config: config,
        telemetry: telemetry,
        prediction30m: pred,
        sportEval: sportEval,
      );

      expect(result.anySent, isFalse);
      expect(result.poweredByGemini, isFalse);
      expect(result.reportText, contains('ATENÇÃO: Mensagem automatizada'));
      expect(result.reportText, contains('38 mg/dL'));
      expect(result.reportText, contains('112'));
      expect(result.reportText, contains('maps.google.com'));
      expect(result.errorMessage, contains('SEND_SMS'));
    });
  });

  group('showEmergencyCountdownDialog 3-stage escalation widget', () {
    testWidgets(
        'cancelling stops SMS; sending SMS enters 10m timer; siren & 112 AI voice work',
        (tester) async {
      final now = DateTime.utc(2026, 5, 10, 22, 0);
      final fakeGateway = _FakeEmergencyGateway();
      final gemini = GeminiAssistantService(
        credentialStore: InMemoryCredentialStore(),
        bundledKeyProvider: () async => null,
        nowProvider: () => now,
      );
      final service = EmergencyAlertService(
        gateway: fakeGateway,
        geminiService: gemini,
        nowProvider: () => now,
      );
      const config = EmergencyAlertConfig(
        contacts: [
          EmergencyContact(name: 'Mãe', phone: 'test-contact-1'),
          EmergencyContact(name: 'Pai', phone: 'test-contact-2'),
        ],
      );
      final telemetry = PumpTelemetry.empty().copyWith(
        sgValue: 39,
        sgDateTime: now.subtract(const Duration(minutes: 1)),
        sgTrend: 'DOWN',
        isInsulinSuspended: true,
      );
      final pred = GlucosePredictionService.predict(
        telemetry: telemetry,
        asOf: now,
      );
      final sportEval = SportPredictionService.evaluate(
        telemetry: telemetry,
        fitbitMetrics: const FitbitHealthMetrics(),
        asOf: now,
      );

      tester.view.physicalSize = const Size(1200, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeFactory.buildTheme(
            preset: AppColorPreset.espresso,
            brightness: Brightness.dark,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showEmergencyCountdownDialog(
                  context: context,
                  emergencyService: service,
                  config: config,
                  telemetry: telemetry,
                  prediction30m: pred,
                  sportEval: sportEval,
                ),
                child: const Text('Open SOS'),
              ),
            ),
          ),
        ),
      );
      // 1. Stage 1 (15s pre-warning): cancel immediately -> zero SMS sent
      await tester.tap(find.text('Open SOS'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Zé, estás consciente?'), findsOneWidget);
      await tester.tap(find.text('ESTOU BEM — CANCELAR'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(fakeGateway.sentSms, isEmpty);

      // 2. Stage 1 -> Stage 2 (1st SMS + 10:00 wait) -> Stage 3 (15s Siren) -> Cancel Siren
      await tester.tap(find.text('Open SOS'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.text('Avisar pais agora'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(fakeGateway.sentSms.length, 2);
      expect(find.text('Pais avisados · Espera 112'), findsOneWidget);
      expect(find.textContaining('SMS enviado para Mãe e Pai'), findsOneWidget);

      await tester.pump();
      await tester.tap(find.text('Avançar para sirene + 112 agora'));
      await tester.pump();
      expect(fakeGateway.sirenStartCalls, 1);
      expect(find.text('PARAR SIRENE — ESTOU BEM'), findsOneWidget);

      await tester.pump();
      await tester.tap(find.text('PARAR SIRENE — ESTOU BEM'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(fakeGateway.sirenStopCalls, greaterThanOrEqualTo(1));
    });
  });
}

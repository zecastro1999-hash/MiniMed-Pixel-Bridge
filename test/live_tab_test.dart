import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:minimed_pixel_bridge/models/pump_telemetry.dart';
import 'package:minimed_pixel_bridge/screens/tabs/live_tab.dart';
import 'package:minimed_pixel_bridge/services/carelink_service.dart';
import 'package:minimed_pixel_bridge/services/emergency_alert_service.dart';
import 'package:minimed_pixel_bridge/services/gemini_assistant_service.dart';
import 'package:minimed_pixel_bridge/services/glucose_prediction_service.dart';
import 'package:minimed_pixel_bridge/services/sport_prediction_service.dart';
import 'package:minimed_pixel_bridge/theme/app_theme.dart';

void main() {
  testWidgets(
    'LiveTab deduplicates insulin pills and qualifies qualitative risk estimates',
    (tester) async {
      final now = DateTime.utc(2026, 11, 18, 10);
      final clockTick = ValueNotifier(now);
      addTearDown(clockTick.dispose);
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final telemetry = PumpTelemetry.empty().copyWith(
        sgValue: 100,
        sgDateTime: now,
        sgTrend: 'DOWN',
        activeInsulin: 2.4,
      );
      const prediction = GlucosePredictionResult(
        availability: PredictionAvailability.qualitativeOnly,
        direction: EstimatedTrendDirection.fallingFast,
        confidence: PredictionConfidence.low,
        reason: 'Incerteza elevada — mostrada apenas tendência qualitativa.',
        contextFactors: ['Insulina ativa: 2,4 U'],
      );
      const dropAssessment = ProactiveDropAssessment(
        urgency: DropAlertUrgency.watch,
        pumpCannotStopDropAlone: false,
        currentSg: 100,
        predicted30mSg: 40,
        predictedLowBound: 35,
        predictedHighBound: 58,
        headlinePt: 'Descida detetada — vigiar evolução',
        summaryPt: 'Previsão 30 min: ~40 mg/dL (35–58).',
        activeConditionsPt: ['Insulina ativa: 2,40 U'],
        fallbackMessagePt: 'Estimativa orientativa.',
      );
      const sportEval = SportEvaluationResult(
        state: SportActivityState.none,
        riskLevel: SportRiskLevel.insufficientData,
        bucket: SportBucket.none,
        summaryTextPt: 'Sem treino.',
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeFactory.buildTheme(
            preset: AppColorPreset.espresso,
            brightness: Brightness.dark,
          ),
          home: Scaffold(
            body: LiveTab(
              clockTick: clockTick,
              telemetry: telemetry,
              targetRange: TargetRangeConfig.defaultRange,
              careLinkStatus: CareLinkSessionStatus.offline,
              emergencyConfig: const EmergencyAlertConfig(),
              sportEval: sportEval,
              prediction30m: prediction,
              dropAssessment: dropAssessment,
              chartHours: 6,
              onChartHoursChanged: (_) {},
              onRefresh: () async {},
              onOpenCareLinkSheet: () {},
              onNavigateToSport: () {},
              onNavigateToAssistant: () {},
              onNavigateToMetrics: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));

      expect(find.text('Insulina ativa: 2,40 U'), findsOneWidget);
      expect(find.text('Insulina ativa: 2,4 U'), findsNothing);
      expect(
        find.text(
          'Tendência a descer rapidamente · estimativa orientativa de risco',
        ),
        findsOneWidget,
      );
      expect(find.text(prediction.reason), findsNothing);
      expect(
        find.textContaining('Previsão 30 min: ~40 mg/dL (35–58)'),
        findsOneWidget,
      );
    },
  );
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:minimed_pixel_bridge/models/pump_telemetry.dart';
import 'package:minimed_pixel_bridge/services/carelink_service.dart';
import 'package:minimed_pixel_bridge/services/telemetry_history_store.dart';
import 'package:minimed_pixel_bridge/theme/app_theme.dart';
import 'package:minimed_pixel_bridge/widgets/glucose_chart_card.dart';
import 'package:minimed_pixel_bridge/widgets/motion_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('HbA1c estimada always computes over the last 30 days and excludes sensor faults', () {
    final now = DateTime.utc(2026, 11, 18, 12, 0);
    final history = [
      // Older than 30 days -> must be excluded from 30d HbA1c
      SgReading(sg: 300, timestamp: now.subtract(const Duration(days: 35))),
      // Within 30 days (20 days ago) -> MUST be included in 30d HbA1c even if 24h view is selected
      SgReading(sg: 200, timestamp: now.subtract(const Duration(days: 20))),
      // Sensor failure point inside 30 days -> MUST be excluded from average and HbA1c!
      SgReading(
        sg: 390,
        timestamp: now.subtract(const Duration(hours: 4)),
        sensorState: 'SENSOR_ERROR',
      ),
      SgReading(
        sg: 45,
        timestamp: now.subtract(const Duration(hours: 3)),
        isSensorError: true,
      ),
      // Recent 24h reading
      SgReading(sg: 100, timestamp: now.subtract(const Duration(hours: 1))),
    ];

    final telemetry = PumpTelemetry(
      sgValue: 100,
      sgDateTime: now.subtract(const Duration(hours: 1)),
      sgTrend: 'NONE',
      activeInsulin: 1.0,
      reservoirRemaining: 120,
      pumpBatteryPercent: 80,
      sgHistory: history,
      mealMarkers: const [],
      bolusMarkers: const [],
      dataSource: 'CareLink EU',
    );

    // 24h mean sees ONLY the valid 100 mg/dL reading (sensor errors 390 & 45 excluded!)
    expect(
      telemetry.meanGlucoseInWindow(const Duration(hours: 24), now: now),
      closeTo(100.0, 0.01),
    );

    // 30-day mean sees 200 (20d ago) and 100 (1h ago) => mean = 150.0 (35d ago & sensor errors excluded!)
    expect(
      telemetry.meanGlucoseInWindow(const Duration(days: 30), now: now),
      closeTo(150.0, 0.01),
    );

    // HbA1c (30d) = 3.31 + 0.02392 * 150 = 6.898%
    expect(
      telemetry.estimatedHbA1c30d(now: now),
      closeTo(3.31 + 0.02392 * 150.0, 0.001),
    );
  });

  test('CareLink parser extracts boluses, carbs, manual BG readings, sensor warnings, and drops sensor-error SGs', () {
    final now = DateTime.utc(2026, 11, 18, 15, 0);
    final service = CareLinkService(nowProvider: () => now);

    final sampleJson = {
      'patientData': {
        'sensorState': 'SENSOR_UPDATING',
        'systemStatusMessage': 'CHANGE_SENSOR',
        'lastMedicalDeviceDataUpdateServerTime': now.millisecondsSinceEpoch,
        'lastSG': {
          'sg': 40,
          'sensorState': 'SENSOR_UPDATING',
          'datetime': now.toIso8601String(),
        },
        'sgs': [
          {
            'sg': 130,
            'sensorState': 'NO_ERROR_MESSAGE',
            'datetime': now
                .subtract(const Duration(minutes: 20))
                .toIso8601String(),
          },
          {
            'sg': 380,
            'sensorState': 'SENSOR_ERROR',
            'datetime': now
                .subtract(const Duration(minutes: 15))
                .toIso8601String(),
          },
          {
            'sg': 55,
            'sensorState': 'WARM_UP',
            'datetime': now
                .subtract(const Duration(minutes: 10))
                .toIso8601String(),
          },
          {
            'sg': 135,
            'sensorState': 'NO_ERROR_MESSAGE',
            'datetime': now
                .subtract(const Duration(minutes: 5))
                .toIso8601String(),
          },
        ],
        'markers': [
          {
            'type': 'INSULIN',
            'index': 10,
            'dateTime': now
                .subtract(const Duration(minutes: 45))
                .toIso8601String(),
            'deliveredFastAmount': 4.5,
            'deliveredExtendedAmount': 0.5,
            'activationType': 'RECOMMENDED',
            'carbInput': 55,
          },
          {
            'type': 'BOLUS',
            'index': 11,
            'timestamp': now
                .subtract(const Duration(minutes: 25))
                .millisecondsSinceEpoch,
            'amount': '1,25',
            'bolusType': 'AUTOCORRECTION',
          },
          {
            'type': 'MEAL',
            'index': 12,
            'dateTime': now
                .subtract(const Duration(hours: 2))
                .toIso8601String(),
            'amount': 35,
          },
          {
            'type': 'BG_READING',
            'index': 13,
            'dateTime': now
                .subtract(const Duration(minutes: 30))
                .toIso8601String(),
            'value': 142,
          },
          {
            'type': 'CALIBRATION',
            'index': 14,
            'dateTime': now
                .subtract(const Duration(hours: 3))
                .toIso8601String(),
            'value': 128,
            'calibrationSuccess': true,
          },
        ],
      },
    };

    final t = service.parseCareLinkMessageJson(sampleJson);

    // Sensor fault invalidates current SG and surfaces Portuguese sensor alerts
    expect(t.sgValue, isNull);
    expect(t.hasActiveSensorFault, isTrue);
    expect(
      t.sensorAlerts.map((a) => a.titlePt),
      containsAll(['Atualizar sensor', 'Mudar sensor']),
    );

    // Sensor-error SG entries (380 SENSOR_ERROR, 55 WARM_UP) MUST NOT enter sgHistory or meanGlucose
    expect(t.sgHistory.length, 2);
    expect(t.sgHistory.map((r) => r.sg), equals([130, 135]));
    expect(t.meanGlucose, closeTo(132.5, 0.01));

    // Boluses parsed cleanly (including deliveredFast+Extended and string comma amounts)
    expect(t.bolusMarkers.length, 2);
    expect(t.bolusMarkers[0].insulinUnits, closeTo(5.0, 0.001));
    expect(t.bolusMarkers[1].insulinUnits, closeTo(1.25, 0.001));

    // Meals parsed cleanly (both explicit MEAL and embedded carbInput on INSULIN marker)
    expect(t.mealMarkers.length, 2);
    expect(
      t.mealMarkers.map((m) => m.carbsGrams.round()),
      containsAll([55, 35]),
    );

    // Manual fingerstick BG readings & calibrations parsed cleanly
    expect(t.bgMarkers.length, 2);
    expect(t.bgMarkers[0].bgValue, 142);
    expect(t.bgMarkers[0].isCalibration, isFalse);
    expect(t.bgMarkers[1].bgValue, 128);
    expect(t.bgMarkers[1].isCalibration, isTrue);
  });

  test('TelemetryHistoryStore retains 30-day SG history and persists boluses and manual BG readings', () async {
    final now = DateTime.utc(2026, 11, 18, 12, 0);
    final store = TelemetryHistoryStore(nowProvider: () => now);

    final savedSgs = await store.mergeAndSaveSgHistory([
      SgReading(sg: 140, timestamp: now.subtract(const Duration(days: 28))),
      SgReading(sg: 120, timestamp: now.subtract(const Duration(hours: 2))),
      SgReading(
        sg: 350,
        timestamp: now.subtract(const Duration(hours: 1)),
        sensorState: 'SENSOR_ERROR',
      ),
      SgReading(sg: 190, timestamp: now.subtract(const Duration(days: 35))),
    ]);
    expect(savedSgs.length, 2);
    expect(savedSgs.map((r) => r.sg), equals([140, 120]));

    final savedBoluses = await store.mergeAndSaveBoluses([
      BolusMarker(
        insulinUnits: 4.2,
        timestamp: now.subtract(const Duration(hours: 2)),
        bolusType: 'MANUAL',
      ),
    ]);
    expect(savedBoluses.length, 1);

    final savedBgs = await store.mergeAndSaveBgReadings([
      BgReadingMarker(
        bgValue: 136,
        timestamp: now.subtract(const Duration(hours: 1)),
      ),
    ]);
    expect(savedBgs.length, 1);

    final storeReloaded = TelemetryHistoryStore(nowProvider: () => now);
    expect((await storeReloaded.loadSgHistory()).length, 2);
    expect(
      (await storeReloaded.loadBoluses()).single.insulinUnits,
      closeTo(4.2, 0.001),
    );
    expect((await storeReloaded.loadBgReadings()).single.bgValue, 136);
  });

  test(
    'GlucoseChartCard splits gaps cleanly without bridging missing pump data',
    () {
      final t0 = DateTime.utc(2026, 11, 18, 10, 0);
      final readings = [
        SgReading(sg: 120, timestamp: t0),
        SgReading(sg: 125, timestamp: t0.add(const Duration(minutes: 5))),
        // 45-minute gap where pump/sensor had no readings!
        SgReading(sg: 140, timestamp: t0.add(const Duration(minutes: 50))),
        SgReading(sg: 145, timestamp: t0.add(const Duration(minutes: 55))),
        // Sensor error point should be ignored
        SgReading(
          sg: 300,
          timestamp: t0.add(const Duration(minutes: 60)),
          isSensorError: true,
        ),
      ];

      final segments = GlucoseChartCard.splitIntoContiguousSegments(readings);
      expect(segments.length, 2);
      expect(segments[0].map((r) => r.sg), equals([120, 125]));
      expect(segments[1].map((r) => r.sg), equals([140, 145]));
    },
  );

  testWidgets(
    'Smooth gap-aware GlucoseChartCard renders BG meter, carbs, and bolus legends cleanly',
    (tester) async {
      final now = DateTime.utc(2026, 11, 18, 17, 0);
      final readings = [
        SgReading(sg: 130, timestamp: now.subtract(const Duration(hours: 2))),
        SgReading(
          sg: 134,
          timestamp: now.subtract(const Duration(hours: 1, minutes: 55)),
        ),
        // Gap > 15m
        SgReading(
          sg: 120,
          timestamp: now.subtract(const Duration(minutes: 10)),
        ),
        SgReading(sg: 124, timestamp: now.subtract(const Duration(minutes: 5))),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeFactory.buildTheme(
            preset: AppColorPreset.espresso,
            brightness: Brightness.dark,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              child: GlucoseChartCard(
                sgHistory: readings,
                mealMarkers: [
                  MealMarker(
                    carbsGrams: 45,
                    timestamp: now.subtract(const Duration(hours: 1)),
                  ),
                ],
                bolusMarkers: [
                  BolusMarker(
                    insulinUnits: 3.5,
                    timestamp: now.subtract(const Duration(hours: 1)),
                    bolusType: 'MANUAL',
                  ),
                ],
                bgMarkers: [
                  BgReadingMarker(
                    bgValue: 128,
                    timestamp: now.subtract(const Duration(minutes: 30)),
                  ),
                ],
                chartHours: 6,
                targetRange: TargetRangeConfig.defaultRange,
                asOf: now,
                onHoursChanged: (_) {},
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('Medidor (GS)'), findsOneWidget);
      expect(find.text('Hidratos (g)'), findsOneWidget);
      expect(find.text('Bólus (U)'), findsOneWidget);
      expect(
        find.textContaining('lacunas sem sensor omitidas'),
        findsOneWidget,
      );
    },
  );

  testWidgets('GlucoseChartCard groups nearby meal and bolus labels', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 11, 18, 10, 0);
    final eventTime = now.subtract(const Duration(hours: 2));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeFactory.buildTheme(
          preset: AppColorPreset.espresso,
          brightness: Brightness.dark,
        ),
        home: Scaffold(
          body: GlucoseChartCard(
            sgHistory: [
              SgReading(
                sg: 120,
                timestamp: now.subtract(const Duration(minutes: 30)),
              ),
              SgReading(
                sg: 125,
                timestamp: now.subtract(const Duration(minutes: 20)),
              ),
            ],
            mealMarkers: [
              MealMarker(carbsGrams: 40, timestamp: eventTime),
              MealMarker(
                carbsGrams: 10,
                timestamp: eventTime.add(const Duration(minutes: 12)),
              ),
            ],
            bolusMarkers: [
              BolusMarker(
                insulinUnits: 6.7,
                timestamp: eventTime,
                bolusType: 'MANUAL',
              ),
              BolusMarker(
                insulinUnits: 1.8,
                timestamp: eventTime.add(const Duration(minutes: 10)),
                bolusType: 'MANUAL',
              ),
              BolusMarker(
                insulinUnits: 0.7,
                timestamp: eventTime.add(const Duration(minutes: 35)),
                bolusType: 'MANUAL',
              ),
            ],
            chartHours: 6,
            targetRange: TargetRangeConfig.defaultRange,
            asOf: now,
            onHoursChanged: (_) {},
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    final chartData = tester.widget<LineChart>(find.byType(LineChart)).data;
    final verticalLines = chartData.extraLinesData.verticalLines;
    final labels = verticalLines
        .map((line) => line.label.labelResolver(line))
        .toList();
    expect(labels, containsAll(['50g', '8,5U', '0,70U']));
    expect(labels.where((label) => label.endsWith('g')).length, 1);
    expect(labels.where((label) => label.endsWith('U')).length, 2);

    final mealLabel = verticalLines.firstWhere(
      (line) => line.label.labelResolver(line).endsWith('g'),
    );
    expect(
      mealLabel.label.padding.resolve(TextDirection.ltr).top,
      greaterThanOrEqualTo(8),
    );
  });

  testWidgets(
    'DashboardSkeletonView and AnimatedSyncShimmerBar render smoothly',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeFactory.buildTheme(
            preset: AppColorPreset.espresso,
            brightness: Brightness.dark,
          ),
          home: const Scaffold(
            body: Column(
              children: [
                AnimatedSyncShimmerBar(active: true),
                Expanded(child: DashboardSkeletonView()),
              ],
            ),
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('A sincronizar MiniMed 780G'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test('CareLink v13 nested data/dataValues markers extract 1g carbs, boluses, BG, and auto-basal', () {
    final now = DateTime.utc(2026, 12, 10, 20, 30);
    final service = CareLinkService(nowProvider: () => now);

    final payload = <String, dynamic>{
      'patientData': {
        'lastMedicalDeviceDataUpdateServerTime': now.millisecondsSinceEpoch,
        'lastSG': {'sg': 106, 'timestamp': now.toIso8601String()},
        'sgs': [
          {'sg': 106, 'timestamp': now.toIso8601String()},
        ],
        'markers': [
          {
            'type': 'MEAL',
            'index': 101,
            'dateTime': now
                .subtract(const Duration(minutes: 5))
                .toIso8601String(),
            'data': {
              'dataValues': {'amount': 1},
            },
          },
          {
            'type': 'INSULIN',
            'index': 102,
            'dateTime': now
                .subtract(const Duration(minutes: 10))
                .toIso8601String(),
            'data': {
              'dataValues': {
                'activationType': 'RECOMMENDED',
                'deliveredFastAmount': 2.4,
              },
            },
          },
          {
            'type': 'BG_READING',
            'index': 103,
            'dateTime': now
                .subtract(const Duration(minutes: 15))
                .toIso8601String(),
            'dataValues': {'value': 112},
          },
          {
            'type': 'AUTO_BASAL_DELIVERY',
            'index': 104,
            'dateTime': now
                .subtract(const Duration(minutes: 20))
                .toIso8601String(),
            'dataValues': {'bolusAmount': 0.15},
          },
        ],
      },
    };

    final parsed = service.parseCareLinkMessageJson(payload);
    expect(parsed.mealMarkers.length, 1);
    expect(parsed.mealMarkers.first.carbsGrams, 1.0);
    expect(parsed.bolusMarkers.length, 1);
    expect(parsed.bolusMarkers.first.insulinUnits, closeTo(2.4, 0.01));
    expect(parsed.bgMarkers.length, 1);
    expect(parsed.bgMarkers.first.bgValue, 112);
    expect(parsed.autoBasalMarkers.length, 1);
    expect(parsed.autoBasalMarkers.first.bolusAmount, closeTo(0.15, 0.001));
  });

  test('TelemetryHistoryStore merges 5000+ readings in O(N) compact format without stalling', () async {
    final now = DateTime.utc(2026, 12, 10, 20, 30);
    final store = TelemetryHistoryStore(nowProvider: () => now);
    final readings = List.generate(
      5000,
      (i) => SgReading(
        sg: 90 + (i % 60),
        timestamp: now.subtract(Duration(minutes: (5000 - i) * 5)),
        origin: i % 2 == 0
            ? TelemetryOrigin.carelink
            : TelemetryOrigin.healthConnect,
      ),
    );

    final sw = Stopwatch()..start();
    final saved = await store.mergeAndSaveSgHistory(readings);
    final reloaded = await store.loadSgHistory();
    sw.stop();

    expect(saved.length, 5000);
    expect(reloaded.length, 5000);
    expect(reloaded.last.sg, readings.last.sg);
    expect(sw.elapsedMilliseconds, lessThan(2000));
  });
}

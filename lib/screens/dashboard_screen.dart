import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:health/health.dart';
import '../models/pump_telemetry.dart';
import '../services/carelink_service.dart';
import '../services/emergency_alert_service.dart';
import '../services/gemini_assistant_service.dart';
import '../services/glucose_prediction_service.dart';
import '../services/health_connect_service.dart';
import '../services/notification_service.dart';
import '../services/sport_prediction_service.dart';
import '../services/telemetry_history_store.dart';
import '../services/time_in_range_service.dart';
import '../services/widget_service.dart';
import '../theme/app_theme.dart';
import '../widgets/assistant_chat_tab.dart';
import '../widgets/emergency_sos_widgets.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/settings_modals.dart';
import 'tabs/config_tab.dart';
import 'tabs/live_tab.dart';
import 'tabs/metrics_tab.dart';
import 'tabs/sport_tab.dart';

class DashboardScreen extends StatefulWidget {
  final AppThemeController? themeController;

  const DashboardScreen({super.key, this.themeController});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with WidgetsBindingObserver {
  late final AppThemeController _themeController;
  late final CareLinkService _careLinkService;
  final HealthConnectService _healthConnectService = HealthConnectService();
  final NotificationService _notificationService = NotificationService();
  final TelemetryHistoryStore _historyStore = TelemetryHistoryStore();
  final GeminiAssistantService _assistantService = GeminiAssistantService();
  late final EmergencyAlertService _emergencyService;

  int _selectedTabIndex = 0;
  int _chartHours = 6;
  TirPeriod _selectedTirPeriod = TirPeriod.h24;
  HealthWorkoutActivityType _selectedManualSport =
      HealthWorkoutActivityType.RUNNING;

  PumpTelemetry _telemetry = PumpTelemetry.empty();
  FitbitHealthMetrics _fitbitMetrics = const FitbitHealthMetrics();
  TargetRangeConfig _targetRange = TargetRangeConfig.defaultRange;
  ManualWorkoutSession? _manualWorkout;
  AlcoholContext? _alcoholContext;

  // Memoized derived evaluations — recomputed ONLY when input telemetry, Fitbit,
  // manual workout, alcohol context, or target range change (never inside build!).
  late SportEvaluationResult _sportEval;
  late GlucosePredictionResult _prediction30m;
  late ProactiveDropAssessment _dropAssessment;

  List<AssistantChatMessage> _chatMessages = const [];
  bool _isSendingChat = false;
  bool _hasGeminiKey = false;
  EmergencyAlertConfig _emergencyConfig = const EmergencyAlertConfig();
  bool _smsPermissionGranted = false;
  bool _isEmergencyDialogOpen = false;
  CareLinkSessionStatus _careLinkStatus = CareLinkSessionStatus.unconfigured;
  CareLinkRefreshDiagnostics? _refreshDiag;
  SyncDiagnosticsSnapshot _diagSnapshot = const SyncDiagnosticsSnapshot();
  HealthSyncResult? _lastTestSyncResult;

  bool _isLoading = true;
  bool _isSyncing = false;
  bool _isTestingSync = false;
  bool _isRefreshingLocal = false;
  bool _isRequestingHealthAuth = false;
  bool _notifAccessGranted = false;
  bool _postNotifGranted = false;
  bool _accessibilityAccessGranted = false;
  bool _healthPermissionsGranted = false;
  bool _batteryOptIgnored = false;
  bool _showAdvancedStats = false;

  StreamSubscription<InterceptedSgNotification>? _notifSub;
  Timer? _clockTimer;
  final ValueNotifier<DateTime> _clockTick = ValueNotifier(DateTime.now());

  @override
  void initState() {
    super.initState();
    _themeController = widget.themeController ?? AppThemeController();
    _emergencyService =
        EmergencyAlertService(geminiService: _assistantService);
    _careLinkService = CareLinkService(
      onStatusChanged: (status) {
        if (mounted && _careLinkStatus != status) {
          setState(() => _careLinkStatus = status);
        }
      },
    );
    _recomputeDerivedState();
    WidgetsBinding.instance.addObserver(this);
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      final now = DateTime.now();
      _clockTick.value = now;
      final prevWarn = _dropAssessment.shouldWarn;
      final prevPred = _prediction30m.estimatedSg30m;
      final prevAvail = _prediction30m.isAvailable;
      _recomputeDerivedState(now: now);
      if (_dropAssessment.shouldWarn != prevWarn ||
          _prediction30m.estimatedSg30m != prevPred ||
          _prediction30m.isAvailable != prevAvail) {
        setState(() {});
      }
    });
    _initializeBridge();
  }

  void _recomputeDerivedState({DateTime? now}) {
    _sportEval = SportPredictionService.evaluate(
      telemetry: _telemetry,
      fitbitMetrics: _fitbitMetrics,
      manualSession: _manualWorkout,
      asOf: now,
    );
    _prediction30m = GlucosePredictionService.predict(
      telemetry: _telemetry,
      isExerciseActiveOrRecovery: _sportEval.isExerciseActiveOrRecovery,
      asOf: now,
    );
    _dropAssessment = GeminiAssistantService.assessDropRisk(
      telemetry: _telemetry,
      prediction30m: _prediction30m,
      sportEval: _sportEval,
      alcoholContext: _alcoholContext,
      targetRange: _targetRange,
      asOf: now,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _clockTick.dispose();
    _notifSub?.cancel();
    _notificationService.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_isRequestingHealthAuth) {
      unawaited(_checkPendingAutoSosLaunch());
      _refreshLocalStateAndPermissions();
    }
  }

  Future<void> _checkPendingAutoSosLaunch() async {
    final shouldOpen = await _emergencyService.consumePendingAutoSos();
    if (shouldOpen && mounted && !_isEmergencyDialogOpen) {
      await _openEmergencyCountdown(
        telemetry: _telemetry,
        fitbit: _fitbitMetrics,
        manualSos: false,
      );
    }
  }

  Future<void> _initializeBridge() async {
    setState(() => _isLoading = true);

    _notificationService.startListening();
    _notifSub = _notificationService.onSgIntercepted.listen((event) async {
      await _handleIncomingNativeEvent(event);
    });

    // PHASE 1: Instant parallel local cache & 30-day persisted history hydration
    final localResults = await Future.wait<dynamic>([
      _historyStore.loadTargetRange(),
      _historyStore.loadManualWorkout(),
      _historyStore.loadSgHistory(),
      _historyStore.loadMeals(),
      _historyStore.loadBoluses(),
      _historyStore.loadBgReadings(),
      _historyStore.loadAutoBasals(),
      _careLinkService.getCachedTelemetry(),
      _healthConnectService.loadCachedFitbitMetrics(),
      _notificationService.getLocalBridgeState(),
      _careLinkService.getSessionStatus(),
      _careLinkService.inspectStoredRefresh(),
      _historyStore.loadAlcoholContext(),
      _assistantService.loadChatHistory(),
      _assistantService.hasApiKey(),
      _emergencyService.loadConfig(),
      _emergencyService.isSendSmsPermissionGranted(),
    ]);

    _targetRange = localResults[0] as TargetRangeConfig;
    _manualWorkout = localResults[1] as ManualWorkoutSession?;
    final persistedHistory = localResults[2] as List<SgReading>;
    final persistedMeals = localResults[3] as List<MealMarker>;
    final persistedBoluses = localResults[4] as List<BolusMarker>;
    final persistedBg = localResults[5] as List<BgReadingMarker>;
    final persistedAutoBasals = localResults[6] as List<AutoBasalMarker>;
    final cachedTelemetry = localResults[7] as PumpTelemetry?;
    final cachedFitbit = localResults[8] as FitbitHealthMetrics?;
    final localState = localResults[9] as Map<String, dynamic>?;
    final cachedStatus = localResults[10] as CareLinkSessionStatus;
    final cachedRefreshDiag = localResults[11] as CareLinkRefreshDiagnostics;
    final loadedAlcohol = localResults[12] as AlcoholContext?;
    final loadedChat = localResults[13] as List<AssistantChatMessage>;
    final hasKey = localResults[14] as bool;
    final loadedEmergencyConfig = localResults[15] as EmergencyAlertConfig;
    final smsGranted = localResults[16] as bool;

    var initialTelemetry = cachedTelemetry ?? PumpTelemetry.empty();
    initialTelemetry =
        NotificationService.mergeLocalBridgeState(initialTelemetry, localState);

    final combinedSg =
        _mergeSgLists(persistedHistory, initialTelemetry.sgHistory);
    final combinedMeals =
        _mergeMealLists(persistedMeals, initialTelemetry.mealMarkers);
    final combinedBoluses =
        _mergeBolusLists(persistedBoluses, initialTelemetry.bolusMarkers);
    final combinedBg = _mergeBgLists(persistedBg, initialTelemetry.bgMarkers);
    final combinedAutoBasals = _mergeAutoBasalLists(
      persistedAutoBasals,
      initialTelemetry.autoBasalMarkers,
    );

    initialTelemetry = initialTelemetry.copyWith(
      sgHistory: combinedSg,
      mealMarkers: combinedMeals,
      bolusMarkers: combinedBoluses,
      bgMarkers: combinedBg,
      autoBasalMarkers: combinedAutoBasals,
    );

    if (initialTelemetry.sgValue == null &&
        !initialTelemetry.hasActiveSensorFault &&
        combinedSg.isNotEmpty) {
      final last = combinedSg.last;
      initialTelemetry = initialTelemetry.copyWith(
        sgValue: last.sg,
        sgDateTime: last.timestamp,
        sgOrigin: last.origin,
      );
    }

    if (mounted) {
      setState(() {
        _telemetry = initialTelemetry;
        if (cachedFitbit != null) {
          _fitbitMetrics = cachedFitbit;
          if (cachedFitbit.authorized) _healthPermissionsGranted = true;
        }
        _alcoholContext = loadedAlcohol;
        _chatMessages = loadedChat;
        _hasGeminiKey = hasKey;
        _emergencyConfig = loadedEmergencyConfig;
        _smsPermissionGranted = smsGranted;
        _careLinkStatus = cachedStatus;
        _refreshDiag = cachedRefreshDiag;
        _recomputeDerivedState();
        _isLoading = false;
      });
    }

    unawaited(_checkPendingAutoSosLaunch());

    // PHASE 2: Non-blocking live network, Health Connect & permissions sync
    unawaited(_hydrateLiveInBackground());
  }

  List<SgReading> _mergeSgLists(List<SgReading> a, List<SgReading> b) {
    final now = DateTime.now();
    final map = <int, SgReading>{};
    for (final r in [...a, ...b]) {
      if (r.hasSensorFault || !r.isValidAt(now)) continue;
      map[r.utcEpochMinute] = r;
    }
    final list = map.values.toList()
      ..sort((x, y) => x.timestamp.compareTo(y.timestamp));
    return list;
  }

  List<MealMarker> _mergeMealLists(List<MealMarker> a, List<MealMarker> b) {
    final out = List<MealMarker>.from(a);
    for (final m in b) {
      final exists = out.any(
        (x) =>
            (x.carbsGrams - m.carbsGrams).abs() < 0.5 &&
            x.timestamp.difference(m.timestamp).inMinutes.abs() <= 2,
      );
      if (!exists) out.add(m);
    }
    out.sort((x, y) => x.timestamp.compareTo(y.timestamp));
    return out;
  }

  List<BolusMarker> _mergeBolusLists(List<BolusMarker> a, List<BolusMarker> b) {
    final out = List<BolusMarker>.from(a);
    for (final item in b) {
      final exists = out.any(
        (x) =>
            (x.insulinUnits - item.insulinUnits).abs() < 0.05 &&
            x.timestamp.difference(item.timestamp).inMinutes.abs() <= 2,
      );
      if (!exists) out.add(item);
    }
    out.sort((x, y) => x.timestamp.compareTo(y.timestamp));
    return out;
  }

  List<BgReadingMarker> _mergeBgLists(
    List<BgReadingMarker> a,
    List<BgReadingMarker> b,
  ) {
    final out = List<BgReadingMarker>.from(a);
    for (final item in b) {
      final exists = out.any(
        (x) =>
            (x.bgValue - item.bgValue).abs() <= 1 &&
            x.timestamp.difference(item.timestamp).inMinutes.abs() <= 2,
      );
      if (!exists) out.add(item);
    }
    out.sort((x, y) => x.timestamp.compareTo(y.timestamp));
    return out;
  }

  List<AutoBasalMarker> _mergeAutoBasalLists(
    List<AutoBasalMarker> a,
    List<AutoBasalMarker> b,
  ) {
    final out = List<AutoBasalMarker>.from(a);
    for (final item in b) {
      final exists = out.any(
        (x) =>
            (x.bolusAmount - item.bolusAmount).abs() < 0.005 &&
            x.timestamp.difference(item.timestamp).inSeconds.abs() < 60,
      );
      if (!exists) out.add(item);
    }
    out.sort((x, y) => x.timestamp.compareTo(y.timestamp));
    return out;
  }

  Future<void> _hydrateLiveInBackground() async {
    if (_isSyncing) return;
    if (mounted) setState(() => _isSyncing = true);

    try {
      // STAGE 1 (Fast ~0.5s): CareLink + Local Bridge -> update UI & Widget immediately!
      await _notificationService.scanActiveNotifications();
      final stage1 = await Future.wait<dynamic>([
        _checkSystemPermissions(),
        _notificationService.getLocalBridgeState(),
        _careLinkService.fetchLatestTelemetry(),
      ]);

      final localState = stage1[1] as Map<String, dynamic>?;
      var latest = stage1[2] as PumpTelemetry;
      latest = NotificationService.mergeLocalBridgeState(latest, localState);

      final mergedHistory =
          await _historyStore.mergeAndSaveSgHistory(latest.sgHistory);
      final mergedMeals =
          await _historyStore.mergeAndSaveMeals(latest.mealMarkers);
      final mergedBoluses =
          await _historyStore.mergeAndSaveBoluses(latest.bolusMarkers);
      final mergedBg =
          await _historyStore.mergeAndSaveBgReadings(latest.bgMarkers);
      final mergedAutoBasals =
          await _historyStore.mergeAndSaveAutoBasals(latest.autoBasalMarkers);

      latest = latest.copyWith(
        sgHistory: mergedHistory,
        mealMarkers: mergedMeals,
        bolusMarkers: mergedBoluses,
        bgMarkers: mergedBg,
        autoBasalMarkers: mergedAutoBasals,
      );

      if (latest.sgValue == null &&
          !latest.hasActiveSensorFault &&
          mergedHistory.isNotEmpty) {
        final last = mergedHistory.last;
        latest = latest.copyWith(
          sgValue: last.sg,
          sgDateTime: last.timestamp,
          sgOrigin: last.origin,
        );
      }

      await _careLinkService.cacheTelemetry(latest);

      final metaResults = await Future.wait<dynamic>([
        _careLinkService.getSessionStatus(),
        _careLinkService.inspectStoredRefresh(),
        _healthConnectService.loadDiagnosticsSnapshot(),
      ]);
      final status = metaResults[0] as CareLinkSessionStatus;
      final refreshDiag = metaResults[1] as CareLinkRefreshDiagnostics;
      final diag = metaResults[2] as SyncDiagnosticsSnapshot;

      if (mounted) {
        setState(() {
          _telemetry = latest;
          if (diag.glucoseWriteGranted) {
            _healthPermissionsGranted = true;
          }
          _careLinkStatus = status;
          _refreshDiag = refreshDiag;
          _diagSnapshot = diag;
          _recomputeDerivedState();
          _isSyncing = false;
        });
      }

      // Immediately push Stage 1 CareLink data to Pixel widget & ongoing notification
      // without waiting for Health Connect!
      unawaited(_pushWidgetAndNotification(
        telemetry: latest,
        fitbit: _fitbitMetrics,
        careLinkReauthRequired: status == CareLinkSessionStatus.reauthRequired,
      ));

      // STAGE 2 (Non-blocking): Health Connect & Fitbit run without blocking UI
      unawaited(_syncHealthAndAlertsDeferred(
        telemetry: latest,
        status: status,
        minFitbitCacheAge: const Duration(minutes: 3),
      ));
    } catch (_) {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _syncHealthAndAlertsDeferred({
    required PumpTelemetry telemetry,
    required CareLinkSessionStatus status,
    Duration minFitbitCacheAge = const Duration(minutes: 3),
  }) async {
    try {
      final results = await Future.wait<dynamic>([
        _healthConnectService.fetchFitbitMetrics24h(
          requestPermissionIfMissing: false,
          minCacheAge: minFitbitCacheAge,
        ),
        _healthConnectService.fetchGlucoseHistory30d(),
      ]);
      final fitbit = results[0] as FitbitHealthMetrics;
      final hc30dHistory = results[1] as List<SgReading>;

      var updated = telemetry;
      if (hc30dHistory.isNotEmpty) {
        final mergedHistory =
            await _historyStore.mergeAndSaveSgHistory(hc30dHistory);
        updated = updated.copyWith(sgHistory: mergedHistory);
      }

      await _healthConnectService.syncTelemetryToHealthConnect(
        updated,
        requestPermissionIfMissing: false,
      );
      final diag = await _healthConnectService.loadDiagnosticsSnapshot();

      await _pushWidgetAndNotification(
        telemetry: updated,
        fitbit: fitbit,
        careLinkReauthRequired: status == CareLinkSessionStatus.reauthRequired,
      );
      unawaited(_maybeTriggerProactiveDropAlert(
        telemetry: updated,
        fitbit: fitbit,
      ));
      unawaited(_maybeTriggerEmergencyCountdown(
        telemetry: updated,
        fitbit: fitbit,
      ));

      if (mounted) {
        setState(() {
          if (hc30dHistory.isNotEmpty) _telemetry = updated;
          _fitbitMetrics = fitbit;
          if (fitbit.authorized || diag.glucoseWriteGranted) {
            _healthPermissionsGranted = true;
          }
          _diagSnapshot = diag;
          _recomputeDerivedState();
        });
      }
    } catch (_) {}
  }

  Future<void> _handleIncomingNativeEvent(
    InterceptedSgNotification event,
  ) async {
    final now = DateTime.now();
    var incomingHistory = List<SgReading>.from(_telemetry.sgHistory);
    final origin = event.eventType == 'accessibility'
        ? TelemetryOrigin.accessibility
        : TelemetryOrigin.notification;

    final bool invalidatesSg = event.sensorAlert?.invalidatesCurrentSg == true;

    if (!invalidatesSg && event.sgValue != null) {
      final candidate = SgReading(
        sg: event.sgValue!,
        timestamp: event.timestamp,
        origin: origin,
      );
      if (candidate.isValidAt(now)) {
        incomingHistory = await _historyStore.mergeAndSaveSgHistory([
          ...incomingHistory,
          candidate,
        ]);
      }
    }

    var updatedMeals = List<MealMarker>.from(_telemetry.mealMarkers);
    if (event.carbsGrams != null && event.carbsGrams! > 0) {
      final meal = MealMarker(
        carbsGrams: event.carbsGrams!,
        timestamp: event.timestamp,
        displayTime: event.carbsTime,
        origin: origin,
      );
      if (meal.isValidAt(now)) {
        updatedMeals = await _historyStore.mergeAndSaveMeals([
          ...updatedMeals,
          meal,
        ]);
      }
    }

    var updatedBoluses = List<BolusMarker>.from(_telemetry.bolusMarkers);
    if (event.bolusUnits != null && event.bolusUnits! > 0) {
      final bolus = BolusMarker(
        insulinUnits: event.bolusUnits!,
        timestamp: event.timestamp,
        bolusType: event.bolusType ?? 'MANUAL',
        origin: origin,
      );
      if (bolus.isValidAt(now)) {
        updatedBoluses = await _historyStore.mergeAndSaveBoluses([
          ...updatedBoluses,
          bolus,
        ]);
      }
    }

    var updatedBg = List<BgReadingMarker>.from(_telemetry.bgMarkers);
    if (event.manualBgValue != null &&
        event.manualBgValue! >= 20 &&
        event.manualBgValue! <= 600) {
      final bg = BgReadingMarker(
        bgValue: event.manualBgValue!,
        timestamp: event.timestamp,
        isCalibration: event.manualBgIsCalibration,
        origin: origin,
      );
      if (bg.isValidAt(now)) {
        updatedBg = await _historyStore.mergeAndSaveBgReadings([
          ...updatedBg,
          bg,
        ]);
      }
    }

    final updatedAlerts = List<SensorAlert>.from(_telemetry.sensorAlerts);
    if (event.sensorAlert != null) {
      updatedAlerts.removeWhere((a) => a.code == event.sensorAlert!.code);
      updatedAlerts.insert(0, event.sensorAlert!);
    } else if (event.sgValue != null) {
      updatedAlerts.removeWhere((a) => a.invalidatesCurrentSg);
    }

    if (event.isInsulinSuspended == false) {
      updatedAlerts.removeWhere(
        (a) => a.code == 'SUSPENDED_BEFORE_LOW' || a.code == 'SUSPENDED_ON_LOW',
      );
    }

    final bool resolvedSuspended =
        event.isInsulinSuspended ?? _telemetry.isInsulinSuspended;
    final String? resolvedSuspensionReason = event.isInsulinSuspended == false
        ? null
        : (event.suspensionReason ?? _telemetry.suspensionReason);

    final sourceLabel =
        event.eventType == 'accessibility' ? 'MiniMed Ecrã' : 'MiniMed Notif.';

    final updated = _telemetry.copyWith(
      sgValue: invalidatesSg ? null : (event.sgValue ?? _telemetry.sgValue),
      clearSgValue: invalidatesSg,
      sgDateTime: (!invalidatesSg && event.sgValue != null)
          ? event.timestamp
          : _telemetry.sgDateTime,
      sgTrend: (!invalidatesSg && event.sgValue != null)
          ? event.trend
          : _telemetry.sgTrend,
      sgOrigin: (!invalidatesSg && event.sgValue != null)
          ? origin
          : _telemetry.sgOrigin,
      activeInsulin: event.activeInsulin ?? _telemetry.activeInsulin,
      reservoirRemaining:
          event.reservoirRemaining ?? _telemetry.reservoirRemaining,
      pumpBatteryPercent: event.pumpBatteryPercent,
      clearPumpBatteryPercent:
          event.pumpBatteryPercent == null && event.pumpBatteryLabel != null,
      pumpBatteryLabel: event.pumpBatteryLabel ?? _telemetry.pumpBatteryLabel,
      sensorBatteryLabel:
          event.sensorBatteryLabel ?? _telemetry.sensorBatteryLabel,
      sensorDaysRemaining:
          event.sensorDaysRemaining ?? _telemetry.sensorDaysRemaining,
      isInsulinSuspended: resolvedSuspended,
      suspensionReason: resolvedSuspensionReason,
      clearSuspensionReason: event.isInsulinSuspended == false,
      sensorAlerts: updatedAlerts,
      sgHistory: incomingHistory,
      mealMarkers: updatedMeals,
      bolusMarkers: updatedBoluses,
      bgMarkers: updatedBg,
      dataSource: sourceLabel,
    );

    if (mounted) {
      setState(() {
        _telemetry = updated;
        _recomputeDerivedState(now: now);
      });
    }

    await _careLinkService.cacheTelemetry(updated);
    await _healthConnectService.syncTelemetryToHealthConnect(
      updated,
      requestPermissionIfMissing: false,
    );
    await _pushWidgetAndNotification(
      telemetry: updated,
      fitbit: _fitbitMetrics,
    );
    unawaited(_maybeTriggerProactiveDropAlert(
      telemetry: updated,
      fitbit: _fitbitMetrics,
    ));
    unawaited(_maybeTriggerEmergencyCountdown(
      telemetry: updated,
      fitbit: _fitbitMetrics,
    ));
  }

  Future<void> _pushWidgetAndNotification({
    required PumpTelemetry telemetry,
    required FitbitHealthMetrics fitbit,
    bool? careLinkReauthRequired,
  }) async {
    final tir24 = TimeInRangeService.computeWindowMetrics(
      readings: telemetry.sgHistory,
      period: TirPeriod.h24,
      range: _targetRange,
    );
    final sportEval = SportPredictionService.evaluate(
      telemetry: telemetry,
      fitbitMetrics: fitbit,
      manualSession: _manualWorkout,
    );
    final pred30 = GlucosePredictionService.predict(
      telemetry: telemetry,
      isExerciseActiveOrRecovery: sportEval.isExerciseActiveOrRecovery,
    );

    await WidgetService.syncWidgetWithTelemetry(
      telemetry,
      tir24h: tir24,
      prediction30m: pred30,
      sportEvaluation: sportEval,
      range: _targetRange,
      careLinkReauthRequired: careLinkReauthRequired ??
          (_careLinkStatus == CareLinkSessionStatus.reauthRequired),
    );
  }

  Future<void> _refreshLocalStateAndPermissions() async {
    if (_isRefreshingLocal || _isRequestingHealthAuth) return;
    _isRefreshingLocal = true;
    try {
      await _checkSystemPermissions();
      await _notificationService.scanActiveNotifications();
      final localState = await _notificationService.getLocalBridgeState();
      var merged =
          NotificationService.mergeLocalBridgeState(_telemetry, localState);

      final persistedHistory =
          await _historyStore.mergeAndSaveSgHistory(merged.sgHistory);
      merged = merged.copyWith(sgHistory: persistedHistory);

      final fitbit = await _healthConnectService.fetchFitbitMetrics24h(
        requestPermissionIfMissing: false,
        minCacheAge: const Duration(minutes: 3),
      );
      final diag = await _healthConnectService.loadDiagnosticsSnapshot();
      final status = await _careLinkService.getSessionStatus();

      if (mounted) {
        setState(() {
          _telemetry = merged;
          _fitbitMetrics = fitbit;
          _diagSnapshot = diag;
          _careLinkStatus = status;
          if (fitbit.authorized) _healthPermissionsGranted = true;
          _recomputeDerivedState();
        });
      }

      await _pushWidgetAndNotification(
        telemetry: merged,
        fitbit: fitbit,
      );
    } finally {
      _isRefreshingLocal = false;
    }
  }

  Future<void> _authorizeHealthConnect() async {
    if (_isRequestingHealthAuth) return;
    setState(() => _isRequestingHealthAuth = true);
    try {
      await _healthConnectService.requestPermissions();
      await _checkSystemPermissions();
      final metrics = await _healthConnectService.fetchFitbitMetrics24h(
        requestPermissionIfMissing: false,
      );
      final diag = await _healthConnectService.loadDiagnosticsSnapshot();
      if (!mounted) return;
      setState(() {
        _fitbitMetrics = metrics;
        _diagSnapshot = diag;
        if (metrics.authorized || diag.glucoseWriteGranted) {
          _healthPermissionsGranted = true;
        }
        _recomputeDerivedState();
      });
      await _pushWidgetAndNotification(
        telemetry: _telemetry,
        fitbit: metrics,
      );
    } finally {
      if (mounted) {
        setState(() => _isRequestingHealthAuth = false);
      } else {
        _isRequestingHealthAuth = false;
      }
    }
  }

  Future<void> _checkSystemPermissions() async {
    final res = await Future.wait<dynamic>([
      _notificationService.isNotificationAccessGranted(),
      _notificationService.isPostNotificationsGranted(),
      _notificationService.isAccessibilityAccessGranted(),
      _notificationService.isIgnoringBatteryOptimizations(),
      _healthConnectService.getCachedFitbitAuthorized(),
      _healthConnectService.loadDiagnosticsSnapshot(),
      _emergencyService.isSendSmsPermissionGranted(),
    ]);

    final notifOk = res[0] as bool;
    final postOk = res[1] as bool;
    final accessOk = res[2] as bool;
    final battOk = res[3] as bool;
    final cachedFitbitAuth = res[4] as bool;
    final diag = res[5] as SyncDiagnosticsSnapshot;
    final smsOk = res[6] as bool;

    final hcOk =
        diag.fitbitReadGranted || diag.glucoseWriteGranted || cachedFitbitAuth;
    if (mounted) {
      setState(() {
        _notifAccessGranted = notifOk;
        _postNotifGranted = postOk;
        _accessibilityAccessGranted = accessOk;
        _batteryOptIgnored = battOk;
        _healthPermissionsGranted = hcOk;
        _diagSnapshot = diag;
        _smsPermissionGranted = smsOk;
      });
    }
  }

  Future<void> _forceSyncAll() async {
    if (_isSyncing) return;
    HapticFeedback.lightImpact();
    setState(() => _isSyncing = true);

    try {
      // STAGE 1 (Fast & responsive): CareLink + Local Bridge immediately!
      await _notificationService.scanActiveNotifications();
      final res = await Future.wait<dynamic>([
        _notificationService.getLocalBridgeState(),
        _careLinkService.fetchLatestTelemetry(),
      ]);

      final localState = res[0] as Map<String, dynamic>?;
      var telemetry = res[1] as PumpTelemetry;
      telemetry =
          NotificationService.mergeLocalBridgeState(telemetry, localState);

      final mergedHistory =
          await _historyStore.mergeAndSaveSgHistory(telemetry.sgHistory);
      final mergedMeals =
          await _historyStore.mergeAndSaveMeals(telemetry.mealMarkers);
      final mergedBoluses =
          await _historyStore.mergeAndSaveBoluses(telemetry.bolusMarkers);
      final mergedBg =
          await _historyStore.mergeAndSaveBgReadings(telemetry.bgMarkers);
      final mergedAutoBasals =
          await _historyStore.mergeAndSaveAutoBasals(telemetry.autoBasalMarkers);

      telemetry = telemetry.copyWith(
        sgHistory: mergedHistory,
        mealMarkers: mergedMeals,
        bolusMarkers: mergedBoluses,
        bgMarkers: mergedBg,
        autoBasalMarkers: mergedAutoBasals,
      );
      await _careLinkService.cacheTelemetry(telemetry);

      final meta = await Future.wait<dynamic>([
        _checkSystemPermissions(),
        _careLinkService.getSessionStatus(),
        _careLinkService.inspectStoredRefresh(),
        _healthConnectService.loadDiagnosticsSnapshot(),
      ]);
      final status = meta[1] as CareLinkSessionStatus;
      final refreshDiag = meta[2] as CareLinkRefreshDiagnostics;
      final diag = meta[3] as SyncDiagnosticsSnapshot;

      if (mounted) {
        setState(() {
          _telemetry = telemetry;
          _careLinkStatus = status;
          _refreshDiag = refreshDiag;
          _diagSnapshot = diag;
          _recomputeDerivedState();
          _isSyncing = false;
        });
      }

      // Immediately push Stage 1 CareLink data to Pixel widget & ongoing notification
      // without waiting for Health Connect!
      unawaited(_pushWidgetAndNotification(
        telemetry: telemetry,
        fitbit: _fitbitMetrics,
        careLinkReauthRequired: status == CareLinkSessionStatus.reauthRequired,
      ));

      // STAGE 2 (Non-blocking background): Health Connect & Fitbit refresh
      unawaited(_syncHealthAndAlertsDeferred(
        telemetry: telemetry,
        status: status,
        minFitbitCacheAge: const Duration(minutes: 2),
      ));
    } catch (_) {
      if (mounted) {
        setState(() => _isSyncing = false);
      }
    }
  }

  Future<void> _runTestSyncDiagnostic() async {
    if (_isTestingSync) return;
    setState(() => _isTestingSync = true);
    try {
      final result = await _healthConnectService.testSynchronization(
        currentTelemetry: _telemetry,
      );
      final diag = await _healthConnectService.loadDiagnosticsSnapshot();
      if (!mounted) return;
      setState(() {
        _lastTestSyncResult = result;
        _diagSnapshot = diag;
        _isTestingSync = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${result.status.labelPt}: ${result.message}')),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _isTestingSync = false);
      }
    }
  }

  Future<void> _startManualWorkout() async {
    final session = ManualWorkoutSession(
      activityTypeName: _selectedManualSport.name,
      startTime: DateTime.now().toUtc(),
    );
    await _historyStore.saveManualWorkout(session);
    if (mounted) {
      setState(() {
        _manualWorkout = session;
        _recomputeDerivedState();
      });
    }
    await _pushWidgetAndNotification(
      telemetry: _telemetry,
      fitbit: _fitbitMetrics,
    );
  }

  Future<void> _stopManualWorkout() async {
    final current = _manualWorkout;
    if (current == null || !current.isOngoing) return;
    final ended = ManualWorkoutSession(
      activityTypeName: current.activityTypeName,
      startTime: current.startTime,
      endTime: DateTime.now().toUtc(),
    );
    await _historyStore.saveManualWorkout(ended);
    if (mounted) {
      setState(() {
        _manualWorkout = ended;
        _recomputeDerivedState();
      });
    }
    await _pushWidgetAndNotification(
      telemetry: _telemetry,
      fitbit: _fitbitMetrics,
    );
  }

  Future<void> _setAlcoholContext(AlcoholContext? next) async {
    if (next == null) {
      await _historyStore.clearAlcoholContext();
    } else {
      await _historyStore.saveAlcoholContext(next);
    }
    if (mounted) {
      setState(() {
        _alcoholContext = next;
        _recomputeDerivedState();
      });
    }
    if (next != null) {
      unawaited(_maybeTriggerProactiveDropAlert(
        telemetry: _telemetry,
        fitbit: _fitbitMetrics,
      ));
    }
  }

  Future<void> _maybeTriggerProactiveDropAlert({
    required PumpTelemetry telemetry,
    required FitbitHealthMetrics fitbit,
  }) async {
    final sportEval = SportPredictionService.evaluate(
      telemetry: telemetry,
      fitbitMetrics: fitbit,
      manualSession: _manualWorkout,
    );
    final pred30 = GlucosePredictionService.predict(
      telemetry: telemetry,
      isExerciseActiveOrRecovery: sportEval.isExerciseActiveOrRecovery,
    );
    final assessment = GeminiAssistantService.assessDropRisk(
      telemetry: telemetry,
      prediction30m: pred30,
      sportEval: sportEval,
      alcoholContext: _alcoholContext,
      targetRange: _targetRange,
    );
    if (!await _assistantService.shouldEmitProactiveWarning(assessment)) {
      return;
    }
    final warningMsg = await _assistantService.generateProactiveWarning(
      telemetry: telemetry,
      prediction30m: pred30,
      sportEval: sportEval,
      assessment: assessment,
      alcoholContext: _alcoholContext,
      targetRange: _targetRange,
    );
    final nextMessages = [..._chatMessages, warningMsg];
    await _assistantService.saveChatHistory(nextMessages);
    if (mounted) {
      setState(() => _chatMessages = nextMessages);
    }
    await _notificationService.showProactiveDropAlert(
      title: '⚠️ ${assessment.headlinePt}',
      body: assessment.summaryPt,
    );
  }

  Future<void> _openEmergencyCountdown({
    required PumpTelemetry telemetry,
    required FitbitHealthMetrics fitbit,
    required bool manualSos,
  }) async {
    if (_isEmergencyDialogOpen || !mounted) return;
    final sportEval = SportPredictionService.evaluate(
      telemetry: telemetry,
      fitbitMetrics: fitbit,
      manualSession: _manualWorkout,
    );
    final pred30 = GlucosePredictionService.predict(
      telemetry: telemetry,
      isExerciseActiveOrRecovery: sportEval.isExerciseActiveOrRecovery,
    );

    _isEmergencyDialogOpen = true;
    EmergencyDispatchResult? result;
    try {
      result = await showEmergencyCountdownDialog(
        context: context,
        emergencyService: _emergencyService,
        config: _emergencyConfig,
        telemetry: telemetry,
        prediction30m: pred30,
        sportEval: sportEval,
        alcoholContext: _alcoholContext,
        manualSos: manualSos,
      );
    } finally {
      _isEmergencyDialogOpen = false;
    }

    if (result != null && mounted) {
      final msg = result.anySent
          ? 'SMS SOS enviado para ${result.recipientNames.join(" e ")}.'
          : (result.errorMessage ?? 'Envio de SMS não concluído.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg)),
      );
    }
  }

  Future<void> _openManualSos() async {
    await _openEmergencyCountdown(
      telemetry: _telemetry,
      fitbit: _fitbitMetrics,
      manualSos: true,
    );
  }

  Future<void> _maybeTriggerEmergencyCountdown({
    required PumpTelemetry telemetry,
    required FitbitHealthMetrics fitbit,
  }) async {
    if (!_emergencyConfig.autoSmsEnabled || _isEmergencyDialogOpen || !mounted) {
      return;
    }
    final sportEval = SportPredictionService.evaluate(
      telemetry: telemetry,
      fitbitMetrics: fitbit,
      manualSession: _manualWorkout,
    );
    final pred30 = GlucosePredictionService.predict(
      telemetry: telemetry,
      isExerciseActiveOrRecovery: sportEval.isExerciseActiveOrRecovery,
    );
    if (!EmergencyAlertService.isEmergencyCondition(
      telemetry: telemetry,
      prediction30m: pred30,
      config: _emergencyConfig,
    )) {
      return;
    }
    if (await _emergencyService.isWithinCooldown()) return;
    if (!mounted || _isEmergencyDialogOpen) return;

    await _openEmergencyCountdown(
      telemetry: telemetry,
      fitbit: fitbit,
      manualSos: false,
    );
  }

  Future<void> _handleSendChatMessage(String text) async {
    if (_isSendingChat) return;
    final userMsg = AssistantChatMessage(
      id: 'user_${DateTime.now().microsecondsSinceEpoch}',
      text: text,
      isUser: true,
      timestamp: DateTime.now(),
    );
    final withUser = [..._chatMessages, userMsg];
    setState(() {
      _chatMessages = withUser;
      _isSendingChat = true;
    });
    await _assistantService.saveChatHistory(withUser);

    final reply = await _assistantService.sendUserMessage(
      userText: text,
      history: _chatMessages,
      telemetry: _telemetry,
      prediction30m: _prediction30m,
      sportEval: _sportEval,
      assessment: _dropAssessment,
      alcoholContext: _alcoholContext,
      targetRange: _targetRange,
    );

    final updated = [...withUser, reply];
    await _assistantService.saveChatHistory(updated);
    if (mounted) {
      setState(() {
        _chatMessages = updated;
        _isSendingChat = false;
      });
    }
  }

  void _openCareLinkSheet() {
    showCareLinkSourceSheet(
      context: context,
      careLinkService: _careLinkService,
      notificationService: _notificationService,
      onUpdated: _forceSyncAll,
    );
  }

  void _openGeminiKeySheet() {
    showGeminiApiKeySheet(
      context: context,
      assistantService: _assistantService,
      onUpdated: () async {
        final ok = await _assistantService.hasApiKey();
        if (mounted) setState(() => _hasGeminiKey = ok);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: p.brightness,
      systemNavigationBarColor: p.cardPrimary,
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: Scaffold(
        backgroundColor: p.scaffoldBg,
        appBar: AppBar(
          backgroundColor: p.scaffoldBg,
          surfaceTintColor: Colors.transparent,
          titleSpacing: 16,
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: p.cardHero,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: p.borderSubtle),
                ),
                child: Icon(
                  Icons.water_drop_rounded,
                  color: p.accent,
                  size: 19,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'MiniMed 780G',
                      style: tt.titleLarge,
                      overflow: TextOverflow.ellipsis,
                    ),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: Text(
                        _careLinkStatus.labelPt,
                        key: ValueKey(_careLinkStatus),
                        style: tt.labelSmall!.copyWith(
                          fontSize: 11.5,
                          color: _careLinkStatus ==
                                  CareLinkSessionStatus.reauthRequired
                              ? p.hypoAlert
                              : p.textSecondary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: TextButton.icon(
                onPressed: _openManualSos,
                style: TextButton.styleFrom(
                  foregroundColor: p.hypoAlert,
                  backgroundColor: p.hypoSurface,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  minimumSize: const Size(0, 34),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: p.hypoAlert.withValues(alpha: 0.42)),
                  ),
                ),
                icon: const Icon(Icons.emergency_rounded, size: 16),
                label: Text(
                  'SOS',
                  style: tt.labelMedium!.copyWith(
                    color: p.hypoAlert,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: IconButton(
                tooltip: 'Sincronizar agora',
                onPressed: _isSyncing ? null : _forceSyncAll,
                icon: SpinningSyncIcon(
                  spinning: _isSyncing,
                  color: _isSyncing ? p.accent : p.textPrimary,
                ),
              ),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3.5),
            child: AnimatedSyncShimmerBar(active: _isSyncing && !_isLoading),
          ),
        ),
        body: AnimatedSwitcher(
          duration: const Duration(milliseconds: 380),
          switchInCurve: Curves.easeOutQuart,
          switchOutCurve: Curves.easeInCubic,
          transitionBuilder: (child, anim) {
            return FadeTransition(
              opacity: anim,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.975, end: 1.0).animate(anim),
                child: child,
              ),
            );
          },
          child: _isLoading
              ? const DashboardSkeletonView(key: ValueKey('skeleton'))
              : _SmoothIndexedStack(
                  key: const ValueKey('tabs_loaded'),
                  index: _selectedTabIndex,
                  children: [
                    LiveTab(
                      clockTick: _clockTick,
                      telemetry: _telemetry,
                      targetRange: _targetRange,
                      careLinkStatus: _careLinkStatus,
                      emergencyConfig: _emergencyConfig,
                      sportEval: _sportEval,
                      prediction30m: _prediction30m,
                      dropAssessment: _dropAssessment,
                      chartHours: _chartHours,
                      onChartHoursChanged: (h) {
                        if (_chartHours != h) {
                          setState(() => _chartHours = h);
                        }
                      },
                      onRefresh: _forceSyncAll,
                      onOpenCareLinkSheet: _openCareLinkSheet,
                      onNavigateToSport: () =>
                          setState(() => _selectedTabIndex = 1),
                      onNavigateToAssistant: () =>
                          setState(() => _selectedTabIndex = 2),
                      onNavigateToMetrics: () =>
                          setState(() => _selectedTabIndex = 3),
                    ),
                    SportTab(
                      sportEval: _sportEval,
                      fitbitMetrics: _fitbitMetrics,
                      healthPermissionsGranted: _healthPermissionsGranted,
                      isRequestingHealthAuth: _isRequestingHealthAuth,
                      manualWorkout: _manualWorkout,
                      selectedManualSport: _selectedManualSport,
                      onSelectManualSport: (type) =>
                          setState(() => _selectedManualSport = type),
                      onStartManualWorkout: _startManualWorkout,
                      onStopManualWorkout: _stopManualWorkout,
                      onAuthorizeHealthConnect: _authorizeHealthConnect,
                      onRefreshFitbit: () async {
                        final metrics = await _healthConnectService
                            .fetchFitbitMetrics24h(
                          requestPermissionIfMissing: false,
                        );
                        if (!mounted) return;
                        setState(() {
                          _fitbitMetrics = metrics;
                          if (metrics.authorized) {
                            _healthPermissionsGranted = true;
                          }
                          _recomputeDerivedState();
                        });
                      },
                      onRefresh: _forceSyncAll,
                    ),
                    AssistantChatTab(
                      telemetry: _telemetry,
                      prediction30m: _prediction30m,
                      sportEval: _sportEval,
                      dropAssessment: _dropAssessment,
                      alcoholContext: _alcoholContext,
                      messages: _chatMessages,
                      isSending: _isSendingChat,
                      hasGeminiKey: _hasGeminiKey,
                      onSendMessage: _handleSendChatMessage,
                      onAlcoholChanged: _setAlcoholContext,
                      onOpenApiKeySettings: _openGeminiKeySheet,
                      onClearChat: () async {
                        await _assistantService.clearChatHistory();
                        if (mounted) setState(() => _chatMessages = const []);
                      },
                    ),
                    MetricsTab(
                      clockTick: _clockTick,
                      telemetry: _telemetry,
                      targetRange: _targetRange,
                      selectedTirPeriod: _selectedTirPeriod,
                      onPeriodSelected: (period) {
                        if (_selectedTirPeriod != period) {
                          setState(() => _selectedTirPeriod = period);
                        }
                      },
                      showAdvancedStats: _showAdvancedStats,
                      onToggleAdvancedStats: (v) =>
                          setState(() => _showAdvancedStats = v),
                      onRefresh: _forceSyncAll,
                    ),
                    ConfigTab(
                      themeController: _themeController,
                      careLinkStatus: _careLinkStatus,
                      refreshDiag: _refreshDiag,
                      diagSnapshot: _diagSnapshot,
                      lastTestSyncResult: _lastTestSyncResult,
                      targetRange: _targetRange,
                      alcoholContext: _alcoholContext,
                      emergencyConfig: _emergencyConfig,
                      notifAccessGranted: _notifAccessGranted,
                      postNotifGranted: _postNotifGranted,
                      accessibilityAccessGranted: _accessibilityAccessGranted,
                      healthPermissionsGranted: _healthPermissionsGranted,
                      batteryOptIgnored: _batteryOptIgnored,
                      hasGeminiKey: _hasGeminiKey,
                      smsPermissionGranted: _smsPermissionGranted,
                      isTestingSync: _isTestingSync,
                      onRefresh: _forceSyncAll,
                      onRunTestSync: _runTestSyncDiagnostic,
                      onOpenCareLinkSheet: _openCareLinkSheet,
                      onOpenTargetRangeSheet: () => showTargetRangeSheet(
                        context: context,
                        currentRange: _targetRange,
                        onSaved: (newRange) async {
                          await _historyStore.saveTargetRange(newRange);
                          setState(() {
                            _targetRange = newRange;
                            _recomputeDerivedState();
                          });
                          await _pushWidgetAndNotification(
                            telemetry: _telemetry,
                            fitbit: _fitbitMetrics,
                          );
                        },
                      ),
                      onAuthorizeHealthConnect: _authorizeHealthConnect,
                      onRequestPostNotif: () async {
                        await _notificationService
                            .requestPostNotificationsPermission();
                        await _checkSystemPermissions();
                        await _notificationService.refreshRichNotification();
                      },
                      onOpenAccessibilitySettings:
                          _notificationService.openAccessibilitySettings,
                      onOpenNotificationListenerSettings:
                          _notificationService.openNotificationAccessSettings,
                      onOpenBatteryOptimizationSettings:
                          _notificationService.openBatteryOptimizationSettings,
                      onPinWidget: WidgetService.requestPinToHomeScreen,
                      onOpenGeminiKeySheet: _openGeminiKeySheet,
                      onNavigateToAlcoholMode: () =>
                          setState(() => _selectedTabIndex = 2),
                      onOpenEmergencySettingsSheet: () =>
                          showEmergencySettingsSheet(
                        context: context,
                        emergencyService: _emergencyService,
                        currentConfig: _emergencyConfig,
                        telemetry: _telemetry,
                        prediction30m: _prediction30m,
                        sportEval: _sportEval,
                        alcoholContext: _alcoholContext,
                        onSaved: (updated) async {
                          await _emergencyService.saveConfig(updated);
                          final smsOk = await _emergencyService
                              .isSendSmsPermissionGranted();
                          if (!context.mounted) return;
                          setState(() {
                            _emergencyConfig = updated;
                            _smsPermissionGranted = smsOk;
                          });
                        },
                      ),
                      onClearLocalCache: () async {
                        await _notificationService.clearBridgeState();
                        await _historyStore.clearAllHistory();
                        await _careLinkService
                            .cacheTelemetry(PumpTelemetry.empty());
                        if (!context.mounted) return;
                        setState(() {
                          _telemetry = PumpTelemetry.empty();
                          _manualWorkout = null;
                          _recomputeDerivedState();
                        });
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Histórico e cache locais limpos.'),
                          ),
                        );
                      },
                    ),
                  ],
                ),
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _selectedTabIndex,
          backgroundColor: p.cardPrimary,
          indicatorColor: p.cardHero,
          surfaceTintColor: Colors.transparent,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          animationDuration: const Duration(milliseconds: 380),
          onDestinationSelected: (index) {
            if (index != _selectedTabIndex) {
              HapticFeedback.selectionClick();
              setState(() => _selectedTabIndex = index);
            }
          },
          destinations: [
            NavigationDestination(
              icon: Icon(Icons.sensors_outlined, color: p.textSecondary),
              selectedIcon: Icon(Icons.sensors_rounded, color: p.accent),
              label: 'Live',
            ),
            NavigationDestination(
              icon: Icon(Icons.fitness_center_outlined, color: p.textSecondary),
              selectedIcon: Icon(Icons.fitness_center_rounded, color: p.accent),
              label: 'Desporto',
            ),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: _dropAssessment.shouldWarn,
                backgroundColor: p.hypoAlert,
                child: Icon(Icons.auto_awesome_outlined, color: p.textSecondary),
              ),
              selectedIcon: Badge(
                isLabelVisible: _dropAssessment.shouldWarn,
                backgroundColor: p.hypoAlert,
                child: Icon(Icons.auto_awesome_rounded, color: p.accent),
              ),
              label: 'Assistente',
            ),
            NavigationDestination(
              icon: Icon(Icons.analytics_outlined, color: p.textSecondary),
              selectedIcon: Icon(Icons.analytics_rounded, color: p.accent),
              label: 'Métricas',
            ),
            NavigationDestination(
              icon: Icon(Icons.tune_outlined, color: p.textSecondary),
              selectedIcon: Icon(Icons.tune_rounded, color: p.accent),
              label: 'Config',
            ),
          ],
        ),
      ),
    );
  }
}

/// Preserves scroll position and state via [IndexedStack] while adding a fluid,
/// 120 Hz directional slide + subtle scale + fade transition on tab switches.
class _SmoothIndexedStack extends StatefulWidget {
  final int index;
  final List<Widget> children;

  const _SmoothIndexedStack({
    super.key,
    required this.index,
    required this.children,
  });

  @override
  State<_SmoothIndexedStack> createState() => _SmoothIndexedStackState();
}

class _SmoothIndexedStackState extends State<_SmoothIndexedStack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<double> _scale;
  double _direction = 1.0;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    )..value = 1.0;
    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutQuart,
    );
    _fade = Tween<double>(begin: 0.45, end: 1.0).animate(curved);
    _scale = Tween<double>(begin: 0.975, end: 1.0).animate(curved);
  }

  @override
  void didUpdateWidget(covariant _SmoothIndexedStack oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index) {
      _direction = widget.index > oldWidget.index ? 1.0 : -1.0;
      _controller
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slideAnim = Tween<Offset>(
      begin: Offset(_direction * 0.045, 0.008),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeOutQuart),
    );

    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(
        position: slideAnim,
        child: ScaleTransition(
          scale: _scale,
          child: IndexedStack(
            index: widget.index,
            children: widget.children,
          ),
        ),
      ),
    );
  }
}

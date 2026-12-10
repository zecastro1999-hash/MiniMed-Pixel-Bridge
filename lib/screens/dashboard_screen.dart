import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:health/health.dart';
import 'package:intl/intl.dart';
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
import '../widgets/glucose_chart_card.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/settings_modals.dart';
import '../widgets/tir_ring_painter.dart';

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
    WidgetsBinding.instance.addObserver(this);
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) _clockTick.value = DateTime.now();
    });
    _initializeBridge();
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
      _refreshLocalStateAndPermissions();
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

    final combinedSg = _mergeSgLists(persistedHistory, initialTelemetry.sgHistory);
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
        _isLoading = false;
      });
    }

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
      // STAGE 1 (Fast ~0.5s): CareLink + Local Bridge -> update UI immediately!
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
          _isSyncing = false;
        });
      }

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

    final sourceLabel =
        event.eventType == 'accessibility' ? 'MiniMed Ecrã' : 'MiniMed Notif.';

    final updated = _telemetry.copyWith(
      sgValue: invalidatesSg ? null : (event.sgValue ?? _telemetry.sgValue),
      clearSgValue: invalidatesSg,
      sgDateTime:
          (!invalidatesSg && event.sgValue != null) ? event.timestamp : _telemetry.sgDateTime,
      sgTrend: (!invalidatesSg && event.sgValue != null) ? event.trend : _telemetry.sgTrend,
      sgOrigin: (!invalidatesSg && event.sgValue != null) ? origin : _telemetry.sgOrigin,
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
          _isSyncing = false;
        });
      }

      // STAGE 2 (Non-blocking background): Health Connect & Fitbit refresh
      unawaited(_syncHealthAndAlertsDeferred(
        telemetry: telemetry,
        status: status,
        minFitbitCacheAge: const Duration(minutes: 2),
      ));
    } catch (e) {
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
    } catch (e) {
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
      setState(() => _manualWorkout = session);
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
      setState(() => _manualWorkout = ended);
    }
    await _pushWidgetAndNotification(
      telemetry: _telemetry,
      fitbit: _fitbitMetrics,
    );
  }

  String _formatPtNumber(double value, int decimals) {
    return value.toStringAsFixed(decimals).replaceAll('.', ',');
  }

  SportEvaluationResult get _currentSportEval => SportPredictionService.evaluate(
        telemetry: _telemetry,
        fitbitMetrics: _fitbitMetrics,
        manualSession: _manualWorkout,
      );

  GlucosePredictionResult get _currentPrediction30m =>
      GlucosePredictionService.predict(
        telemetry: _telemetry,
        isExerciseActiveOrRecovery: _currentSportEval.isExerciseActiveOrRecovery,
      );

  ProactiveDropAssessment get _currentDropAssessment =>
      GeminiAssistantService.assessDropRisk(
        telemetry: _telemetry,
        prediction30m: _currentPrediction30m,
        sportEval: _currentSportEval,
        alcoholContext: _alcoholContext,
        targetRange: _targetRange,
      );

  Future<void> _setAlcoholContext(AlcoholContext? next) async {
    if (next == null) {
      await _historyStore.clearAlcoholContext();
    } else {
      await _historyStore.saveAlcoholContext(next);
    }
    if (mounted) {
      setState(() => _alcoholContext = next);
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

    final sportEval = _currentSportEval;
    final pred30 = _currentPrediction30m;
    final assessment = _currentDropAssessment;

    final reply = await _assistantService.sendUserMessage(
      userText: text,
      history: _chatMessages,
      telemetry: _telemetry,
      prediction30m: pred30,
      sportEval: sportEval,
      assessment: assessment,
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
                        color:
                            _careLinkStatus == CareLinkSessionStatus.reauthRequired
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
                  _buildLiveTab(),
                  _buildSportTab(),
                  _buildAssistantTab(),
                  _buildMetricsTab(),
                  _buildConfigTab(),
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
              isLabelVisible: _currentDropAssessment.shouldWarn,
              backgroundColor: p.hypoAlert,
              child: Icon(Icons.auto_awesome_outlined, color: p.textSecondary),
            ),
            selectedIcon: Badge(
              isLabelVisible: _currentDropAssessment.shouldWarn,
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

  // =========================================================================
  // TAB 1: LIVE (Refined Medical Hierarchy & 120Hz Motion)
  // =========================================================================

  Widget _buildLiveTab() {
    final p = AppPalette.of(context);
    final sportEval = _currentSportEval;
    final pred30 = _currentPrediction30m;

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: _forceSyncAll,
      child: ValueListenableBuilder<DateTime>(
        valueListenable: _clockTick,
        builder: (context, now, _) {
          final tir24 = TimeInRangeService.computeWindowMetrics(
            readings: _telemetry.sgHistory,
            period: TirPeriod.h24,
            range: _targetRange,
            asOf: now,
          );
          final streak = TimeInRangeService.computeInRangeStreak(
            readings: _telemetry.sgHistory,
            range: _targetRange,
            asOf: now,
          );

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              if (_careLinkStatus == CareLinkSessionStatus.reauthRequired) ...[
                AnimatedSectionEntrance(
                  delayMs: 0,
                  child: _buildActionableAlertBanner(
                    text: 'Sessão CareLink expirada — necessária nova autenticação.',
                    actionLabel: 'Renovar',
                    onTap: () => showCareLinkSourceSheet(
                      context: context,
                      careLinkService: _careLinkService,
                      notificationService: _notificationService,
                      onUpdated: _forceSyncAll,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],

              // Avisos de sensor ativos ("Atualizar sensor", "Mudar sensor", etc.)
              if (_telemetry.sensorAlerts.isNotEmpty) ...[
                for (int i = 0; i < _telemetry.sensorAlerts.length; i++) ...[
                  AnimatedSectionEntrance(
                    delayMs: i * 45,
                    child: _buildSensorAlertCard(_telemetry.sensorAlerts[i]),
                  ),
                  const SizedBox(height: 12),
                ],
              ],

              // 1. Glicose Atual + Seta + Idade + Nota subtil de previsão
              AnimatedSectionEntrance(
                delayMs: 25,
                child: _buildCurrentGlucoseHeroCard(now, pred30),
              ),
              const SizedBox(height: 16),

              // 2. Gráfico de Glicose (120Hz draw reveal, gap-aware + eventos)
              AnimatedSectionEntrance(
                delayMs: 75,
                child: GlucoseChartCard(
                  sgHistory: _telemetry.sgHistory,
                  mealMarkers: _telemetry.mealMarkers,
                  bolusMarkers: _telemetry.bolusMarkers,
                  bgMarkers: _telemetry.bgMarkers,
                  chartHours: _chartHours,
                  targetRange: _targetRange,
                  asOf: now,
                  onHoursChanged: (h) {
                    if (_chartHours != h) {
                      setState(() => _chartHours = h);
                    }
                  },
                ),
              ),
              const SizedBox(height: 16),

              // 3. Previsão 30 minutos consolidada com aviso proativo de descida & HC
              AnimatedSectionEntrance(
                delayMs: 120,
                child: _buildPredictionCard(
                  now,
                  pred30,
                  _currentDropAssessment,
                ),
              ),
              const SizedBox(height: 16),

              // 4. Registos recentes: Medidor (GS), Hidratos e Bólus
              AnimatedSectionEntrance(
                delayMs: 160,
                child: _buildRecentPumpEventsCard(now),
              ),
              const SizedBox(height: 16),

              // 5. Tempo no Alvo + Cronómetro contínuo
              AnimatedSectionEntrance(
                delayMs: 195,
                child: _buildLiveTirCard(tir24, streak),
              ),
              const SizedBox(height: 16),

              // 6. Contexto de desporto apenas quando ativo ou em recuperação
              if (sportEval.isExerciseActiveOrRecovery) ...[
                AnimatedSectionEntrance(
                  delayMs: 225,
                  child: _buildActiveSportBanner(sportEval),
                ),
                const SizedBox(height: 16),
              ],

              // 7. Informações adicionais (IOB, Reservatório, Sensor, Bateria)
              AnimatedSectionEntrance(
                delayMs: 245,
                child: _buildAdditionalInfoCard(now),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSensorAlertCard(SensorAlert alert) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    final Color bg;
    final Color border;
    final Color accent;
    final Color textColor;
    final IconData icon;

    switch (alert.severity) {
      case SensorAlertSeverity.critical:
        bg = p.hypoSurface;
        border = p.hypoAlert.withValues(alpha: 0.45);
        accent = p.hypoAlert;
        textColor = p.hypoText;
        icon = Icons.sensors_off_rounded;
        break;
      case SensorAlertSeverity.warning:
        bg = p.hyperSurface;
        border = p.hyperAlert.withValues(alpha: 0.45);
        accent = p.hyperAlert;
        textColor = p.hyperText;
        icon = Icons.sync_problem_rounded;
        break;
      case SensorAlertSeverity.info:
        bg = p.cardHero;
        border = p.accent.withValues(alpha: 0.35);
        accent = p.accent;
        textColor = p.textPrimary;
        icon = Icons.info_outline_rounded;
        break;
    }

    return TactileCard(
      color: bg,
      borderColor: border,
      glowColor: accent,
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: accent, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        alert.titlePt,
                        style: tt.titleMedium!.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (alert.timestamp != null)
                      Text(
                        DateFormat('HH:mm').format(alert.timestamp!.toLocal()),
                        style: tt.labelSmall!.copyWith(
                          color: textColor.withValues(alpha: 0.78),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
                if (alert.messagePt.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    alert.messagePt,
                    style: tt.bodySmall!.copyWith(color: textColor),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentPumpEventsCard(DateTime now) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final Color bgMeterColor =
        isDark ? const Color(0xFF56D8E6) : const Color(0xFF007A87);
    final Color bolusColor =
        isDark ? const Color(0xFFB39DDB) : const Color(0xFF5E35B1);

    final recentBoluses =
        _telemetry.bolusesInWindow(const Duration(hours: 24), now: now);
    final recentMeals =
        _telemetry.mealsInWindow(const Duration(hours: 24), now: now);
    final recentBgs =
        _telemetry.bgReadingsInWindow(const Duration(hours: 24), now: now);

    final latestBolus = recentBoluses.isNotEmpty ? recentBoluses.first : null;
    final latestMeal = recentMeals.isNotEmpty ? recentMeals.first : null;
    final latestBg = recentBgs.isNotEmpty ? recentBgs.first : null;

    final totalBolus24h = recentBoluses.fold<double>(
      0.0,
      (sum, b) => sum + b.insulinUnits,
    );
    final totalCarbs24h = recentMeals.fold<double>(
      0.0,
      (sum, m) => sum + m.carbsGrams,
    );

    return TactileCard(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() => _selectedTabIndex = 3);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Registos da bomba (24h)',
                  style: tt.titleMedium,
                ),
              ),
              Text(
                'Ver detalhes',
                style: tt.labelSmall!.copyWith(
                  color: p.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              Icon(Icons.chevron_right_rounded, size: 18, color: p.accent),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _buildEventPillTile(
                  icon: Icons.vaccines_rounded,
                  tint: bolusColor,
                  label: 'Último bólus',
                  value: latestBolus != null
                      ? '${_formatPtNumber(latestBolus.insulinUnits, 2)} U'
                      : '--',
                  subtitle: latestBolus != null
                      ? '${DateFormat('HH:mm').format(latestBolus.timestamp.toLocal())} · ${_formatPtNumber(totalBolus24h, 1)}U/24h'
                      : 'Sem bólus 24h',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildEventPillTile(
                  icon: Icons.restaurant_rounded,
                  tint: p.accent,
                  label: 'Hidratos',
                  value: latestMeal != null
                      ? '${latestMeal.carbsGrams.round()} g'
                      : '--',
                  subtitle: latestMeal != null
                      ? '${latestMeal.displayTime ?? DateFormat('HH:mm').format(latestMeal.timestamp.toLocal())} · ${totalCarbs24h.round()}g/24h'
                      : 'Sem refeições 24h',
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildEventPillTile(
            icon: Icons.bloodtype_rounded,
            tint: bgMeterColor,
            label: 'Medição manual (Medidor / GS)',
            value: latestBg != null ? '${latestBg.bgValue} mg/dL' : '--',
            subtitle: latestBg != null
                ? '${latestBg.isCalibration ? "Calibração" : "Glicemia capilar"} às ${DateFormat('HH:mm').format(latestBg.timestamp.toLocal())}${recentBgs.length > 1 ? " · ${recentBgs.length} registos (24h)" : ""}'
                : 'Nenhuma medição capilar registada nas últimas 24h',
            fullWidth: true,
          ),
        ],
      ),
    );
  }

  Widget _buildEventPillTile({
    required IconData icon,
    required Color tint,
    required String label,
    required String value,
    required String subtitle,
    bool fullWidth = false,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Container(
      width: fullWidth ? double.infinity : null,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
      decoration: BoxDecoration(
        color: p.cardSubtle,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: tint, size: 17),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: tt.labelSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: tt.titleMedium!.copyWith(
                    fontSize: 15.5,
                    color: value == '--' ? p.textSecondary : p.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: tt.labelSmall!.copyWith(
                    fontSize: 10.5,
                    color: p.textMuted,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionableAlertBanner({
    required String text,
    required String actionLabel,
    required VoidCallback onTap,
  }) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return TactileCard(
      color: p.hypoSurface,
      borderColor: p.hypoAlert.withValues(alpha: 0.35),
      borderRadius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(
            Icons.lock_reset_rounded,
            color: p.hypoAlert,
            size: 20,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: tt.bodySmall!.copyWith(
                color: p.hypoText,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: onTap,
            child: Text(
              actionLabel,
              style: tt.labelLarge!.copyWith(color: p.accent),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentGlucoseHeroCard(
    DateTime now,
    GlucosePredictionResult pred30,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    final hasSg = _telemetry.sgValue != null;
    final hasSensorFault = _telemetry.hasActiveSensorFault;
    final primaryAlert = _telemetry.primarySensorAlert;
    final stale = _telemetry.isReadingStaleAt(now);
    final ageLabel = _telemetry.timeSinceReadingLabelAt(now);

    final Color sgColor = hasSensorFault && !hasSg
        ? p.hyperAlert
        : (!hasSg || stale
            ? p.textSecondary
            : (_telemetry.sgValue! < _targetRange.lowMgDl
                ? p.hypoAlert
                : (_telemetry.sgValue! > _targetRange.highMgDl
                    ? p.hyperAlert
                    : p.textPrimary)));

    final Color? cardGlow = !hasSg
        ? (hasSensorFault ? p.hyperAlert : null)
        : (stale
            ? null
            : (_telemetry.sgValue! < _targetRange.lowMgDl
                ? p.hypoAlert
                : (_telemetry.sgValue! > _targetRange.highMgDl
                    ? p.hyperAlert
                    : p.accent)));

    final String stateLabel = hasSensorFault && !hasSg
        ? (primaryAlert?.titlePt ?? 'Aviso do sensor')
        : (hasSg ? _telemetry.glycemicStatePt(_targetRange) : 'Sem leitura');

    final bool showHeroInlinePred = hasSg &&
        !stale &&
        !hasSensorFault &&
        pred30.hasNumericEstimate &&
        pred30.confidence != PredictionConfidence.low;

    return TactileCard(
      color: p.cardHero,
      glowColor: cardGlow,
      borderRadius: 28,
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Top status & freshness pills
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: (stale && hasSg) || (hasSensorFault && !hasSg)
                      ? p.hypoSurface
                      : p.cardSubtle.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  stateLabel,
                  style: tt.labelMedium!.copyWith(
                    color: (stale && hasSg) || (hasSensorFault && !hasSg)
                        ? p.hypoAlert
                        : (_telemetry.sgValue != null &&
                                _telemetry.sgValue! < _targetRange.lowMgDl
                            ? p.hypoAlert
                            : p.accent),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: stale && hasSg
                      ? p.hypoSurface
                      : p.cardSubtle.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LivePulseIndicator(
                      color: !hasSg
                          ? (hasSensorFault ? p.hyperAlert : p.textMuted)
                          : (stale ? p.hypoAlert : p.okGreen),
                      pulse: hasSg && !stale && !hasSensorFault,
                      size: 6.5,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      hasSg
                          ? (stale ? '$ageLabel · antiga' : ageLabel)
                          : _telemetry.dataSource,
                      style: tt.labelSmall!.copyWith(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: stale && hasSg ? p.hypoText : p.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Primary Glucose Value + Animated Trend Arrow Badge
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      AnimatedMetricNumber(
                        value: hasSg ? _telemetry.sgValue!.toDouble() : null,
                        decimals: 0,
                        placeholder: '--',
                        duration: const Duration(milliseconds: 520),
                        style: tt.displayLarge!.copyWith(color: sgColor),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'mg/dL',
                        style: tt.titleMedium!.copyWith(
                          color: p.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (hasSg) ...[
                const SizedBox(width: 12),
                AnimatedTrendBadge(
                  arrow: _telemetry.trendArrow,
                  trendCode: _telemetry.sgTrend,
                  tintColor: sgColor == p.textPrimary ? p.accent : sgColor,
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),

          // Subtitle + non-competing subtle 30m pill
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                hasSensorFault && !hasSg
                    ? (primaryAlert?.messagePt ??
                        'Sensor temporariamente indisponível — média protegida.')
                    : (hasSg
                        ? '${_telemetry.trendDescriptionPt()} · ${_telemetry.dataSource}'
                        : 'A aguardar leitura real via CareLink ou MiniMed Mobile'),
                style: tt.bodyMedium,
              ),
              if (showHeroInlinePred)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: p.cardSubtle.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.borderSubtle),
                  ),
                  child: Text(
                    '30 min: ~${pred30.estimatedSg30m} mg/dL',
                    style: tt.labelSmall!.copyWith(
                      color: p.accent,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String? _activePriorityAlertText(DateTime now) {
    final primaryAlert = _telemetry.primarySensorAlert;
    if (primaryAlert != null && primaryAlert.invalidatesCurrentSg) {
      return '⚠️ ${primaryAlert.titlePt}';
    }
    final sg = _telemetry.sgValue;
    if (sg == null) return null;
    if (_telemetry.isReadingStaleAt(now)) {
      return '⚠️ Leitura desatualizada (${_telemetry.timeSinceReadingLabelAt(now)})';
    }
    if (sg < 54) {
      return '⚠️ Alerta crítico: hipoglicemia grave';
    }
    if (sg < _targetRange.lowMgDl) {
      return '⚠️ Atenção: glicose abaixo do alvo';
    }
    if (_telemetry.sgTrend == 'DOWN_DOUBLE' ||
        _telemetry.sgTrend == 'DOUBLE_DOWN') {
      return '⚠️ Atenção: glicose a descer rapidamente';
    }
    if (sg > 250) {
      return '⚠️ Atenção: glicose muito elevada';
    }
    if (_telemetry.sgTrend == 'UP_DOUBLE' || _telemetry.sgTrend == 'DOUBLE_UP') {
      return '⚠️ Atenção: glicose a subir rapidamente';
    }
    return null;
  }

  Widget _buildPredictionCard(
    DateTime now,
    GlucosePredictionResult pred,
    ProactiveDropAssessment dropAssessment,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final activeAlert = _activePriorityAlertText(now);
    final isAlertShown = activeAlert != null;
    final hasDropAdvice = dropAssessment.isNotable;
    final isUrgent = isAlertShown || dropAssessment.shouldWarn;
    final isEmergency = EmergencyAlertService.isEmergencyCondition(
      telemetry: _telemetry,
      prediction30m: pred,
      config: _emergencyConfig,
      asOf: now,
    );

    final Color cardBg = isUrgent
        ? p.hypoSurface
        : (hasDropAdvice ? p.hyperSurface : p.cardPrimary);
    final Color accentColor = isUrgent
        ? p.hypoAlert
        : (hasDropAdvice ? p.hyperAlert : p.accent);
    final Color bodyFg = isUrgent
        ? p.hypoText
        : (hasDropAdvice ? p.hyperText : p.textPrimary);

    final String headline = isAlertShown
        ? activeAlert
        : (pred.hasNumericEstimate
            ? '~ ${pred.estimatedSg30m} mg/dL'
            : (pred.isAvailable
                ? 'Tendência ${pred.direction.phrasePt}'
                : 'Previsão indisponível'));

    final String subline = isAlertShown
        ? (pred.hasNumericEstimate
            ? 'Previsão 30 min: ~${pred.estimatedSg30m} mg/dL (${pred.lowerBoundSg30m}–${pred.upperBoundSg30m}) · ${pred.direction.phrasePt}'
            : 'Alerta prioritário baseado na leitura atual medida pela bomba.')
        : pred.hasNumericEstimate
            ? 'Intervalo estimado: ${pred.lowerBoundSg30m}–${pred.upperBoundSg30m} mg/dL (${pred.direction.phrasePt})'
            : pred.reason;

    final List<String> pills = <String>[
      ...dropAssessment.activeConditionsPt,
      for (final f in pred.contextFactors)
        if (!dropAssessment.activeConditionsPt.any(
          (c) => c.toLowerCase().contains(f.toLowerCase()),
        ))
          f,
    ];

    return TactileCard(
      color: cardBg,
      borderColor: (isUrgent || hasDropAdvice)
          ? accentColor.withValues(alpha: 0.45)
          : p.borderSubtle,
      glowColor: (isUrgent || hasDropAdvice) ? accentColor : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isAlertShown
                      ? 'Previsão 30 min · Alerta prioritário'
                      : (hasDropAdvice
                          ? 'Daqui a 30 min · Assistente de descida'
                          : 'Daqui a 30 min'),
                  style: tt.titleMedium!.copyWith(
                    color: accentColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (!isAlertShown && pred.confidence != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: (hasDropAdvice
                            ? accentColor.withValues(alpha: 0.14)
                            : p.cardSubtle),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    pred.confidence!.labelPt,
                    style: tt.labelSmall!.copyWith(
                      color: bodyFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 280),
            switchInCurve: Curves.easeOutCubic,
            child: Align(
              key: ValueKey(headline),
              alignment: Alignment.centerLeft,
              child: Text(
                headline,
                style: tt.headlineMedium!.copyWith(
                  color: bodyFg,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subline,
            style: tt.bodyMedium!.copyWith(
              color: (isUrgent || hasDropAdvice)
                  ? bodyFg.withValues(alpha: 0.88)
                  : null,
            ),
          ),
          if (hasDropAdvice) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: accentColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: accentColor.withValues(alpha: 0.28),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        dropAssessment.shouldWarn
                            ? Icons.warning_amber_rounded
                            : Icons.trending_down_rounded,
                        color: accentColor,
                        size: 18,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          dropAssessment.headlinePt,
                          style: tt.labelLarge!.copyWith(
                            color: accentColor,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (dropAssessment.suggestedFastCarbsGrams != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: accentColor,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            dropAssessment.includesSlowCarbFollowUp
                                ? '~${dropAssessment.suggestedFastCarbsGrams}g HC + lentos'
                                : '~${dropAssessment.suggestedFastCarbsGrams}g HC rápidos',
                            style: tt.labelSmall!.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    dropAssessment.summaryPt,
                    style: tt.bodySmall!.copyWith(
                      color: bodyFg,
                      height: 1.32,
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (pills.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: pills
                  .map(
                    (f) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: (isUrgent || hasDropAdvice)
                            ? accentColor.withValues(alpha: 0.14)
                            : p.cardSubtle,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        f,
                        style: tt.labelSmall!.copyWith(
                          color: bodyFg,
                          fontWeight: (isUrgent || hasDropAdvice)
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
          if (hasDropAdvice || isEmergency) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      setState(() => _selectedTabIndex = 2);
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: accentColor,
                      side: BorderSide(
                        color: accentColor.withValues(alpha: 0.45),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                    label: const Text('Abrir Assistente'),
                  ),
                ),
                if (isEmergency ||
                    dropAssessment.urgency == DropAlertUrgency.critical) ...[
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _openManualSos,
                    style: FilledButton.styleFrom(
                      backgroundColor: p.hypoAlert,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 9,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.emergency_rounded, size: 16),
                    label: const Text('SOS / 112'),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildLiveTirCard(
    TimeInRangeSummary tir24,
    InRangeStreakResult streak,
  ) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final pct = tir24.inRangePercent;

    return TactileCard(
      onTap: () => setState(() => _selectedTabIndex = 3),
      child: Row(
        children: [
          TirRingWidget(
            inRangePercent: pct,
            belowPercent: tir24.belowRangePercent,
            abovePercent: tir24.aboveRangePercent,
            size: 88,
            strokeWidth: 9,
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text('Tempo no alvo: ', style: tt.titleMedium),
                    AnimatedMetricNumber(
                      value: pct,
                      decimals: 0,
                      placeholder: '--',
                      suffix: '%',
                      style: tt.titleMedium!.copyWith(color: p.accent),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  streak.displayLabelPt,
                  style: tt.bodyMedium!.copyWith(
                    color: p.accent,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  tir24.hasSufficientData
                      ? 'Últimas 24h · Cobertura ${tir24.coveragePercent.round()}%'
                      : 'Dados insuficientes nas últimas 24h',
                  style: tt.bodySmall,
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            color: p.textSecondary,
          ),
        ],
      ),
    );
  }

  Widget _buildActiveSportBanner(SportEvaluationResult eval) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final workout = eval.activeOrRecoveryWorkout;

    return TactileCard(
      color: p.cardHero.withValues(alpha: 0.85),
      padding: const EdgeInsets.all(16),
      onTap: () => setState(() => _selectedTabIndex = 1),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: p.cardSubtle,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              Icons.directions_run_rounded,
              color: p.accent,
              size: 20,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${eval.state.labelPt} · ${workout?.displayActivityName ?? "Exercício"}',
                  style: tt.labelLarge,
                ),
                const SizedBox(height: 2),
                Text(
                  eval.riskLevel.labelPt,
                  style: tt.bodySmall!.copyWith(color: p.accent),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: p.textSecondary),
        ],
      ),
    );
  }

  Widget _buildAdditionalInfoCard(DateTime now) {
    final tt = Theme.of(context).textTheme;
    final iobStr = _telemetry.activeInsulin != null
        ? '${_formatPtNumber(_telemetry.activeInsulin!, 2)} U'
        : '--';
    final resStr = _telemetry.reservoirRemaining != null
        ? '${_formatPtNumber(_telemetry.reservoirRemaining!, 1)} U'
        : '--';
    final batteryStr = _telemetry.pumpBatteryDisplay;
    final sensorStr = _telemetry.sensorRemainingDisplay;

    final remCarbs = _telemetry.estimatedRemainingCarbsAt(now);
    final showCarbs = remCarbs != null && remCarbs >= 1.0;

    return TactileCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Estado da bomba e insulina', style: tt.titleMedium),
          const SizedBox(height: 14),
          _buildMetricGrid([
            _MetricTileData(
              label: 'Insulina ativa',
              value: iobStr,
              highlight: true,
            ),
            _MetricTileData(
              label: 'Reservatório',
              value: resStr,
            ),
            _MetricTileData(
              label: 'Estado do sensor',
              value: sensorStr,
            ),
            _MetricTileData(
              label: 'Bateria da bomba',
              value: batteryStr,
            ),
          ]),
          if (showCarbs) ...[
            const SizedBox(height: 12),
            _buildInfoLine(
              'Hidratos em absorção (estimativa)',
              '~${remCarbs.round()} g',
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInfoLine(String label, String value, {bool highlight = false}) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: tt.bodyMedium,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: tt.labelLarge!.copyWith(
            color: highlight ? p.accent : p.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  // =========================================================================
  // TAB 2: DESPORTO (Smart Sport Mode + Fitbit Health Connect)
  // =========================================================================

  Widget _buildSportTab() {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final eval = _currentSportEval;
    final fitbit = _fitbitMetrics;
    final workout = eval.activeOrRecoveryWorkout;
    final bool showAuthPrompt =
        !fitbit.authorized && !fitbit.hasAnyData && !_healthPermissionsGranted;

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: _forceSyncAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
        children: [
          // Sport State & Prudent Assessment Card
          TactileCard(
            color: p.cardHero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: eval.state == SportActivityState.active
                            ? p.accent
                            : (eval.state == SportActivityState.recovery
                                ? p.pillSurface
                                : p.cardSubtle),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Text(
                        eval.state.labelPt,
                        style: tt.labelMedium!.copyWith(
                          fontWeight: FontWeight.w600,
                          color: eval.state == SportActivityState.none
                              ? p.textSecondary
                              : (eval.state == SportActivityState.recovery
                                  ? p.onPillSurface
                                  : p.onAccent),
                        ),
                      ),
                    ),
                    const Spacer(),
                    if (eval.isExerciseActiveOrRecovery && workout != null)
                      Text(
                        workout.displayActivityName,
                        style: tt.labelLarge,
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  eval.riskLevel.labelPt,
                  style: tt.headlineMedium!.copyWith(
                    color: eval.riskLevel == SportRiskLevel.falling
                        ? p.hypoAlert
                        : (eval.riskLevel == SportRiskLevel.elevatedDropRisk
                            ? p.hyperAlert
                            : p.textPrimary),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  eval.summaryTextPt,
                  style: tt.bodyLarge,
                ),
                if (eval.state == SportActivityState.active &&
                    workout != null) ...[
                  const SizedBox(height: 14),
                  _buildMetricGrid([
                    _MetricTileData(
                      label: 'Duração decorrida',
                      value:
                          '${eval.activeElapsed?.inMinutes ?? workout.durationMinutes} min',
                      highlight: true,
                    ),
                    _MetricTileData(
                      label: 'Freq. cardíaca',
                      value: eval.availableHeartRateBpm != null
                          ? '${eval.availableHeartRateBpm} bpm'
                          : 'Indisponível',
                    ),
                  ]),
                ] else if (eval.state == SportActivityState.recovery &&
                    workout != null) ...[
                  const SizedBox(height: 14),
                  _buildMetricGrid([
                    _MetricTileData(
                      label: 'Último treino',
                      value: workout.displayActivityName,
                    ),
                    _MetricTileData(
                      label: 'Terminou há',
                      value: TimeInRangeSummary.formatDurationPt(
                        eval.timeSinceWorkoutEnded ?? Duration.zero,
                      ),
                    ),
                  ]),
                ],
                if (eval.contributingFactors.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  ...eval.contributingFactors.map(
                    (f) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text('• $f', style: tt.bodySmall),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Text(
                  eval.experimentalDisclaimer,
                  style: tt.labelSmall!.copyWith(fontStyle: FontStyle.italic),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Manual Workout Controls
          TactileCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Controlo manual de treino', style: tt.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Útil quando a sincronização Health Connect do relógio apenas chega após terminar a atividade.',
                  style: tt.bodySmall,
                ),
                const SizedBox(height: 12),
                if (_manualWorkout != null && _manualWorkout!.isOngoing) ...[
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: p.hypoAlert,
                        foregroundColor: p.onAccent,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                      onPressed: _stopManualWorkout,
                      icon: const Icon(Icons.stop_circle_outlined),
                      label: const Text('Terminar treino em curso'),
                    ),
                  ),
                ] else ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children:
                        SportPredictionService.supportedManualTypes.map((type) {
                      final selected = _selectedManualSport == type;
                      return ChoiceChip(
                        label: Text(
                          FitbitWorkoutSummary.workoutDisplayNamePt(type),
                        ),
                        selected: selected,
                        labelStyle: tt.labelMedium!.copyWith(
                          color: selected ? p.onAccent : p.textPrimary,
                        ),
                        selectedColor: p.accent,
                        backgroundColor: p.cardSubtle,
                        side: BorderSide(color: p.borderSubtle),
                        onSelected: (_) =>
                            setState(() => _selectedManualSport = type),
                      );
                    }).toList(),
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
                      onPressed: _startManualWorkout,
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(
                        'Iniciar ${FitbitWorkoutSummary.workoutDisplayNamePt(_selectedManualSport)}',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // Health Connect / Fitbit Overview
          TactileCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Atividade Fitbit · 24h (Health Connect)',
                        style: tt.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Atualizar Health Connect',
                      onPressed: _isRequestingHealthAuth
                          ? null
                          : () async {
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
                              });
                            },
                      icon: Icon(Icons.refresh_rounded, color: p.accent),
                    ),
                  ],
                ),
                if (showAuthPrompt) ...[
                  Text(
                    fitbit.errorMessage ??
                        'Autoriza leituras de exercício, frequência cardíaca, calorias, passos e sono no Health Connect.',
                    style: tt.bodyMedium,
                  ),
                  const SizedBox(height: 12),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: p.accent,
                      foregroundColor: p.onAccent,
                    ),
                    onPressed:
                        _isRequestingHealthAuth ? null : _authorizeHealthConnect,
                    icon: const Icon(Icons.favorite_rounded, size: 18),
                    label: Text(
                      _isRequestingHealthAuth
                          ? 'A verificar permissões...'
                          : 'Autorizar leituras Fitbit',
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  _buildMetricGrid([
                    _MetricTileData(
                      label: 'Passos (24h)',
                      value:
                          fitbit.steps24h != null ? '${fitbit.steps24h}' : '--',
                    ),
                    _MetricTileData(
                      label: 'Calorias ativas',
                      value: fitbit.activeCalories24h != null
                          ? '${fitbit.activeCalories24h!.round()} kcal'
                          : '--',
                    ),
                    _MetricTileData(
                      label: 'FC atual / repouso',
                      value:
                          '${fitbit.latestHeartRate ?? "--"} / ${fitbit.restingHeartRate ?? "--"} bpm',
                    ),
                    _MetricTileData(
                      label: 'Sono (24h)',
                      value: fitbit.sleepFormatted,
                    ),
                  ]),
                ],
              ],
            ),
          ),

          if (fitbit.workouts24h.isNotEmpty) ...[
            const SizedBox(height: 16),
            TactileCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Treinos registados nas últimas 24h', style: tt.titleMedium),
                  const SizedBox(height: 10),
                  ...fitbit.workouts24h.take(4).map((w) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${w.displayActivityName} · ${w.durationMinutes} min',
                            style: tt.labelLarge,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${DateFormat('HH:mm').format(w.startTime)}–${DateFormat('HH:mm').format(w.endTime)} · ${w.activeKcal.round()} kcal${w.avgHr > 0 ? " · ${w.avgHr.round()} bpm" : ""}',
                            style: tt.bodySmall,
                          ),
                        ],
                      ),
                    );
                  }),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // =========================================================================
  // TAB 3: ASSISTENTE (Chatbot Gemini + Aviso Proativo de Descidas)
  // =========================================================================

  Widget _buildAssistantTab() {
    return AssistantChatTab(
      telemetry: _telemetry,
      prediction30m: _currentPrediction30m,
      sportEval: _currentSportEval,
      dropAssessment: _currentDropAssessment,
      alcoholContext: _alcoholContext,
      messages: _chatMessages,
      isSending: _isSendingChat,
      hasGeminiKey: _hasGeminiKey,
      onSendMessage: _handleSendChatMessage,
      onAlcoholChanged: _setAlcoholContext,
      onOpenApiKeySettings: () => showGeminiApiKeySheet(
        context: context,
        assistantService: _assistantService,
        onUpdated: () async {
          final ok = await _assistantService.hasApiKey();
          if (mounted) setState(() => _hasGeminiKey = ok);
        },
      ),
      onClearChat: () async {
        await _assistantService.clearChatHistory();
        if (mounted) setState(() => _chatMessages = const []);
      },
    );
  }

  // =========================================================================
  // TAB 4: MÉTRICAS (Time-weighted TIR + Coverage + Smooth Ring & Bar)
  // =========================================================================

  Widget _buildMetricsTab() {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool isDark = p.brightness == Brightness.dark;
    final Color bgMeterColor =
        isDark ? const Color(0xFF56D8E6) : const Color(0xFF007A87);
    final Color bolusColor =
        isDark ? const Color(0xFFB39DDB) : const Color(0xFF5E35B1);

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: _forceSyncAll,
      child: ValueListenableBuilder<DateTime>(
        valueListenable: _clockTick,
        builder: (context, now, _) {
          final summary = TimeInRangeService.computeWindowMetrics(
            readings: _telemetry.sgHistory,
            period: _selectedTirPeriod,
            range: _targetRange,
            asOf: now,
          );
          final streak = TimeInRangeService.computeInRangeStreak(
            readings: _telemetry.sgHistory,
            range: _targetRange,
            asOf: now,
          );
          final periodMean = _telemetry.meanGlucoseInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          // HbA1c estimada (GMI) lê SEMPRE os últimos 30 dias em qualquer circunstância!
          final estimatedA1c30d = _telemetry.estimatedHbA1c30d(now: now);
          final sgCount30d = _telemetry.sgCountInWindow(
            const Duration(days: 30),
            now: now,
          );
          final span30d = _telemetry.sgSpanInWindow(
            const Duration(days: 30),
            now: now,
          );
          final spanDays30d = span30d.inHours >= 24
              ? '${(span30d.inHours / 24.0).toStringAsFixed(0)}d de dados'
              : (sgCount30d > 0 ? '${span30d.inHours}h de dados' : 'sem dados');

          final periodSd = _telemetry.standardDeviationInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          final periodCv = _telemetry.cvPercentInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          final periodBoluses = _telemetry.bolusesInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          final periodMeals = _telemetry.mealsInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          final periodBgs = _telemetry.bgReadingsInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );
          final periodAutoBasals = _telemetry.autoBasalsInWindow(
            _selectedTirPeriod.duration,
            now: now,
          );

          final totalPeriodBolus = periodBoluses.fold<double>(
            0.0,
            (sum, b) => sum + b.insulinUnits,
          );
          final totalPeriodCarbs = periodMeals.fold<double>(
            0.0,
            (sum, m) => sum + m.carbsGrams,
          );
          final totalPeriodAutoBasal = periodAutoBasals.fold<double>(
            0.0,
            (sum, b) => sum + b.bolusAmount,
          );

          final tirPct = summary.inRangePercent;
          final tbrPct = summary.belowRangePercent;
          final tarPct = summary.aboveRangePercent;

          return ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
            children: [
              // Animated Period Switcher: 24h | 7d | 14d
              AnimatedSectionEntrance(
                delayMs: 0,
                child: AnimatedPillSelector<TirPeriod>(
                  options: TirPeriod.values,
                  selected: _selectedTirPeriod,
                  labelBuilder: (period) => period.shortLabel,
                  expandEqually: true,
                  onSelected: (period) {
                    if (_selectedTirPeriod != period) {
                      setState(() => _selectedTirPeriod = period);
                    }
                  },
                ),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 45,
                child: TactileCard(
                  color: p.cardHero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          TirRingWidget(
                            inRangePercent: tirPct,
                            belowPercent: tbrPct,
                            abovePercent: tarPct,
                            size: 118,
                            strokeWidth: 11.5,
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        'Tempo no alvo ',
                                        style: tt.titleMedium,
                                      ),
                                    ),
                                    AnimatedMetricNumber(
                                      value: tirPct,
                                      decimals: 0,
                                      placeholder: '--',
                                      suffix: '%',
                                      style: tt.headlineMedium!.copyWith(
                                        color: p.accent,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Alvo ${_targetRange.lowMgDl}–${_targetRange.highMgDl} mg/dL · ${_selectedTirPeriod.fullLabel}',
                                  style: tt.bodySmall,
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: p.cardSubtle.withValues(alpha: 0.72),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    streak.displayLabelPt,
                                    style: tt.labelMedium!.copyWith(
                                      color: p.accent,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      AnimatedTirRangeBar(
                        tbr: tbrPct,
                        tir: tirPct,
                        tar: tarPct,
                      ),
                      const SizedBox(height: 18),
                      _buildInfoLine(
                        'No alvo (${_targetRange.lowMgDl}–${_targetRange.highMgDl})',
                        summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.inRangeDuration)} (${_formatPtNumber(tirPct ?? 0, 1)}%)'
                            : '--',
                        highlight: true,
                      ),
                      const SizedBox(height: 10),
                      _buildInfoLine(
                        'Abaixo (<${_targetRange.lowMgDl})',
                        summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.belowRangeDuration)} (${_formatPtNumber(tbrPct ?? 0, 1)}%)'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      _buildInfoLine(
                        'Acima (>${_targetRange.highMgDl})',
                        summary.hasSufficientData
                            ? '${TimeInRangeSummary.formatDurationPt(summary.aboveRangeDuration)} (${_formatPtNumber(tarPct ?? 0, 1)}%)'
                            : '--',
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: p.cardSubtle.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              summary.isPartialCoverage
                                  ? Icons.warning_amber_rounded
                                  : Icons.timeline_rounded,
                              size: 16,
                              color: summary.isPartialCoverage
                                  ? p.hyperAlert
                                  : p.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                summary.hasSufficientData
                                    ? 'Cobertura dos dados: ${summary.coveragePercent.round()}% (${TimeInRangeSummary.formatDurationPt(summary.coveredDuration)})${summary.isPartialCoverage ? " · dados parciais" : ""}'
                                    : 'Dados insuficientes para calcular o período selecionado.',
                                style: tt.labelSmall!.copyWith(
                                  color: p.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              AnimatedSectionEntrance(
                delayMs: 90,
                child: _buildMetricGrid([
                  _MetricTileData(
                    label: 'Glicemia média (${_selectedTirPeriod.shortLabel})',
                    value: periodMean != null
                        ? '${periodMean.round()} mg/dL'
                        : '--',
                    subtitle: 'Exclui falhas do sensor',
                  ),
                  _MetricTileData(
                    label: 'HbA1c estimada (30d)',
                    value: estimatedA1c30d != null
                        ? '${_formatPtNumber(estimatedA1c30d, 1)}%'
                        : '--',
                    subtitle: 'Sempre últimos 30 dias · $spanDays30d',
                    highlight: true,
                  ),
                ]),
              ),
              const SizedBox(height: 16),

              // Dedicated visible card for Boluses, Carbs & Manual Fingerstick BG
              AnimatedSectionEntrance(
                delayMs: 130,
                child: TactileCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Bólus, Hidratos e Medidor (${_selectedTirPeriod.shortLabel})',
                        style: tt.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      _buildInfoLine(
                        'Bólus recentes',
                        periodBoluses.isEmpty
                            ? 'Nenhum no período'
                            : '${_formatPtNumber(totalPeriodBolus, 2)} U (${periodBoluses.length})',
                        highlight: periodBoluses.isNotEmpty,
                      ),
                      const SizedBox(height: 8),
                      _buildInfoLine(
                        'Hidratos registados',
                        periodMeals.isEmpty
                            ? 'Nenhum no período'
                            : '${totalPeriodCarbs.round()} g (${periodMeals.length})',
                      ),
                      const SizedBox(height: 8),
                      _buildInfoLine(
                        'Medições manuais (GS)',
                        periodBgs.isEmpty
                            ? 'Nenhuma no período'
                            : '${periodBgs.first.bgValue} mg/dL (${periodBgs.length})',
                      ),
                      if (periodBoluses.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Text(
                          'Últimos bólus',
                          style: tt.labelMedium!.copyWith(
                            color: bolusColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodBoluses.take(5).map(
                              (b) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.vaccines_rounded,
                                        size: 13, color: bolusColor),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${_formatPtNumber(b.insulinUnits, 2)} U · ${b.displayTypePt}',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateFormat('dd/MM HH:mm')
                                          .format(b.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                      if (periodMeals.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Refeições / Hidratos',
                          style: tt.labelMedium!.copyWith(
                            color: p.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodMeals.take(5).map(
                              (m) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.restaurant_rounded,
                                        size: 13, color: p.accent),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${m.carbsGrams.round()} g de hidratos',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      m.displayTime ??
                                          DateFormat('dd/MM HH:mm')
                                              .format(m.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                      if (periodBgs.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Medições com o medidor à mão (GS)',
                          style: tt.labelMedium!.copyWith(
                            color: bgMeterColor,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...periodBgs.take(5).map(
                              (bg) => Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Row(
                                  children: [
                                    Icon(Icons.bloodtype_rounded,
                                        size: 13, color: bgMeterColor),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        '${bg.bgValue} mg/dL · ${bg.isCalibration ? "Calibração" : "Medidor"}',
                                        style: tt.bodySmall!.copyWith(
                                          color: p.textPrimary,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateFormat('dd/MM HH:mm')
                                          .format(bg.timestamp.toLocal()),
                                      style: tt.labelSmall!.copyWith(
                                        fontFeatures: const [
                                          FontFeature.tabularFigures()
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),

              // Smooth Collapsible Advanced Details
              AnimatedSectionEntrance(
                delayMs: 170,
                child: ExpandableSectionCard(
                  title: 'Variabilidade e SmartGuard',
                  subtitle: 'Desvio-padrão, CV% e Auto-Basal (${_selectedTirPeriod.shortLabel})',
                  expanded: _showAdvancedStats,
                  onChanged: (v) => setState(() => _showAdvancedStats = v),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildInfoLine(
                        'Desvio-padrão',
                        periodSd != null
                            ? '${_formatPtNumber(periodSd, 1)} mg/dL'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      _buildInfoLine(
                        'Coeficiente de variação (CV)',
                        periodCv != null
                            ? '${_formatPtNumber(periodCv, 1)}%'
                            : '--',
                      ),
                      const SizedBox(height: 10),
                      _buildInfoLine(
                        'Auto-Basal SmartGuard',
                        periodAutoBasals.isEmpty
                            ? '--'
                            : '${_formatPtNumber(totalPeriodAutoBasal, 2)} U (${periodAutoBasals.length})',
                      ),
                      const SizedBox(height: 10),
                      _buildInfoLine(
                        'Leituras válidas (30 dias)',
                        '$sgCount30d',
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMetricGrid(List<_MetricTileData> items) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final double tileWidth = ((constraints.maxWidth - 10) / 2).clamp(
          110.0,
          double.infinity,
        );
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: items.map((item) {
            return SizedBox(
              width: tileWidth,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  color: item.highlight ? p.cardHero : p.cardSubtle,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: item.highlight
                        ? p.accent.withValues(alpha: 0.35)
                        : p.borderSubtle,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: tt.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleMedium!.copyWith(
                        fontSize: 17,
                        color: item.highlight ? p.accent : p.textPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (item.subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        item.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelSmall!.copyWith(
                          fontSize: 10.5,
                          color: p.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }

  // =========================================================================
  // TAB 4: CONFIGURAÇÕES (Appearance + Diagnostics + CareLink + Permissions)
  // =========================================================================

  Widget _buildConfigTab() {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;
    final bool miniMedLocalActive =
        _accessibilityAccessGranted || _notifAccessGranted;

    return RefreshIndicator(
      color: p.accent,
      backgroundColor: p.cardHero,
      onRefresh: _forceSyncAll,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
        children: [
          // 1. Aparência & Material You Preference
          _buildThemePreferenceCard(),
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
                  'MiniMed (listeners locais)',
                  miniMedLocalActive ? 'Ligada' : 'Desligada',
                  ok: miniMedLocalActive,
                ),
                _buildDiagRow(
                  'CareLink',
                  _careLinkStatus.labelPt,
                  ok: _careLinkStatus == CareLinkSessionStatus.connected ||
                      _careLinkStatus == CareLinkSessionStatus.refreshing,
                ),
                _buildDiagRow(
                  'Renovação automática OAuth2',
                  _refreshDiag?.summaryPt ?? '--',
                  ok: _refreshDiag?.isVerified ?? false,
                  isWarning: _refreshDiag != null &&
                      (_refreshDiag!.readiness ==
                              CareLinkRefreshReadiness.incomplete ||
                          _refreshDiag!.readiness ==
                              CareLinkRefreshReadiness.failed),
                ),
                _buildDiagRow(
                  'Health Connect',
                  _diagSnapshot.healthConnectAvailable
                      ? (_diagSnapshot.glucoseWriteGranted ||
                              _diagSnapshot.fitbitReadGranted
                          ? 'Autorizado'
                          : 'Não autorizado')
                      : 'Indisponível',
                  ok: _diagSnapshot.healthConnectAvailable &&
                      (_diagSnapshot.glucoseWriteGranted ||
                          _diagSnapshot.fitbitReadGranted),
                ),
                _buildDiagRow(
                  'Permissão para escrever glicose',
                  _diagSnapshot.glucoseWriteGranted ? 'Sim' : 'Não',
                  ok: _diagSnapshot.glucoseWriteGranted,
                ),
                _buildDiagRow(
                  'Permissão para escrever refeições',
                  _diagSnapshot.nutritionWriteGranted ? 'Sim' : 'Não (opcional)',
                  ok: _diagSnapshot.nutritionWriteGranted,
                ),
                _buildDiagRow(
                  'Última glicemia recebida',
                  _diagSnapshot.lastReceivedSg != null
                      ? '${_diagSnapshot.lastReceivedSg} mg/dL (${_formatTimestamp(_diagSnapshot.lastReceivedSgAt)})'
                      : '--',
                ),
                _buildDiagRow(
                  'Última glicemia enviada com sucesso',
                  _diagSnapshot.lastSyncedSg != null
                      ? '${_diagSnapshot.lastSyncedSg} mg/dL (${_formatTimestamp(_diagSnapshot.lastSyncedSgAt)})'
                      : '--',
                ),
                _buildDiagRow(
                  'Registos pendentes',
                  '${_diagSnapshot.pendingCount}',
                ),
                _buildDiagRow(
                  'Último erro de sincronização',
                  _diagSnapshot.lastError ?? 'Nenhum',
                  isWarning: _diagSnapshot.lastError != null,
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
                    onPressed: _isTestingSync ? null : _runTestSyncDiagnostic,
                    icon: _isTestingSync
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
                      _isTestingSync
                          ? 'A testar sincronização...'
                          : 'Testar sincronização',
                    ),
                  ),
                ),
                if (_lastTestSyncResult != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Resultado: ${_lastTestSyncResult!.status.labelPt} — ${_lastTestSyncResult!.message}',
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
                  icon: Icons.cloud_sync_rounded,
                  title: 'CareLink / xDrip+',
                  subtitle: _careLinkStatus.labelPt,
                  active: _careLinkStatus == CareLinkSessionStatus.connected,
                  onTap: () => showCareLinkSourceSheet(
                    context: context,
                    careLinkService: _careLinkService,
                    notificationService: _notificationService,
                    onUpdated: _forceSyncAll,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.track_changes_rounded,
                  title: 'Intervalo-alvo',
                  subtitle:
                      '${_targetRange.lowMgDl}–${_targetRange.highMgDl} mg/dL',
                  active: true,
                  onTap: () => showTargetRangeSheet(
                    context: context,
                    currentRange: _targetRange,
                    onSaved: (newRange) async {
                      await _historyStore.saveTargetRange(newRange);
                      setState(() => _targetRange = newRange);
                      await _pushWidgetAndNotification(
                        telemetry: _telemetry,
                        fitbit: _fitbitMetrics,
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.favorite_rounded,
                  title: 'Health Connect',
                  subtitle: _diagSnapshot.glucoseWriteGranted
                      ? 'Escrita ativa'
                      : 'Autorizar',
                  active: _healthPermissionsGranted,
                  onTap: _authorizeHealthConnect,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.notifications_active_rounded,
                  title: 'Notif. contínua',
                  subtitle: _postNotifGranted ? 'Ativa' : 'Autorizar',
                  active: _postNotifGranted,
                  onTap: () async {
                    await _notificationService
                        .requestPostNotificationsPermission();
                    await _checkSystemPermissions();
                    await _notificationService.refreshRichNotification();
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.accessibility_new_rounded,
                  title: 'Leitor ecrã 780G',
                  subtitle: _accessibilityAccessGranted ? 'Ativo' : 'Ativar',
                  active: _accessibilityAccessGranted,
                  onTap: _notificationService.openAccessibilitySettings,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.notifications_none_rounded,
                  title: 'Listener notif.',
                  subtitle: _notifAccessGranted ? 'Ativo' : 'Opcional',
                  active: _notifAccessGranted,
                  onTap: _notificationService.openNotificationAccessSettings,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.battery_saver_rounded,
                  title: 'Bateria Pixel',
                  subtitle: _batteryOptIgnored
                      ? 'Sem restrições'
                      : 'Otimizada (rever)',
                  active: _batteryOptIgnored,
                  onTap: _notificationService.openBatteryOptimizationSettings,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.widgets_rounded,
                  title: 'Widget Pixel',
                  subtitle: 'Fixar no ecrã',
                  active: true,
                  onTap: WidgetService.requestPinToHomeScreen,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.auto_awesome_rounded,
                  title: 'Assistente Gemini',
                  subtitle: _hasGeminiKey ? 'API configurada' : 'Configurar chave',
                  active: _hasGeminiKey,
                  onTap: () => showGeminiApiKeySheet(
                    context: context,
                    assistantService: _assistantService,
                    onUpdated: () async {
                      final ok = await _assistantService.hasApiKey();
                      if (mounted) setState(() => _hasGeminiKey = ok);
                    },
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.local_bar_rounded,
                  title: 'Modo Álcool',
                  subtitle: (_alcoholContext != null &&
                          _alcoholContext!.isActiveAt(DateTime.now()))
                      ? 'Ativo (${_alcoholContext!.elapsedLabelPtAt(DateTime.now())})'
                      : 'Desativado',
                  active: _alcoholContext != null &&
                      _alcoholContext!.isActiveAt(DateTime.now()),
                  onTap: () => setState(() => _selectedTabIndex = 2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.emergency_rounded,
                  title: 'Emergência SOS',
                  subtitle: _emergencyConfig.activeContacts.isEmpty
                      ? 'Configurar pais'
                      : '${_emergencyConfig.activeContacts.length} contactos · ${_smsPermissionGranted ? "SMS ativo" : "Autorizar SMS"}',
                  active: _emergencyConfig.autoSmsEnabled &&
                      _smsPermissionGranted &&
                      _emergencyConfig.activeContacts.isNotEmpty,
                  onTap: () => showEmergencySettingsSheet(
                    context: context,
                    emergencyService: _emergencyService,
                    currentConfig: _emergencyConfig,
                    telemetry: _telemetry,
                    prediction30m: _currentPrediction30m,
                    sportEval: _currentSportEval,
                    alcoholContext: _alcoholContext,
                    onSaved: (updated) async {
                      await _emergencyService.saveConfig(updated);
                      final smsOk =
                          await _emergencyService.isSendSmsPermissionGranted();
                      if (mounted) {
                        setState(() {
                          _emergencyConfig = updated;
                          _smsPermissionGranted = smsOk;
                        });
                      }
                    },
                    onTriggerManualSos: _openManualSos,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _buildHomeActionTile(
                  icon: Icons.phone_in_talk_rounded,
                  title: 'SOS / 112',
                  subtitle: 'Desmaio ou hipo grave',
                  active: true,
                  onTap: _openManualSos,
                ),
              ),
            ],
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
            onPressed: () async {
              await _notificationService.clearBridgeState();
              await _historyStore.clearAllHistory();
              await _careLinkService.cacheTelemetry(PumpTelemetry.empty());
              if (!mounted) return;
              setState(() {
                _telemetry = PumpTelemetry.empty();
                _manualWorkout = null;
              });
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Histórico e cache locais limpos.')),
              );
            },
            icon: const Icon(Icons.delete_outline_rounded, size: 18),
            label: const Text('Limpar histórico e cache locais'),
          ),
        ],
      ),
    );
  }

  Widget _buildThemePreferenceCard() {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return AnimatedBuilder(
      animation: _themeController,
      builder: (context, _) {
        final current = _themeController.preset;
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
                onSelected: (next) => _themeController.setPreset(next),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDiagRow(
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

  Widget _buildHomeActionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool active,
    required VoidCallback onTap,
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
              color: active
                  ? p.accent.withValues(alpha: 0.16)
                  : p.cardSubtle,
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
        ],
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

class _MetricTileData {
  final String label;
  final String value;
  final String? subtitle;
  final bool highlight;

  const _MetricTileData({
    required this.label,
    required this.value,
    this.subtitle,
    this.highlight = false,
  });
}

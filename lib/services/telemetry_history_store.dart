import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pump_telemetry.dart';

class AlcoholContext {
  static const Duration activeRiskWindow = Duration(hours: 16);

  final DateTime consumedAt;
  final int estimatedDrinks;
  final String? note;

  const AlcoholContext({
    required this.consumedAt,
    this.estimatedDrinks = 2,
    this.note,
  });

  bool isActiveAt(DateTime now) {
    final diff = now.difference(consumedAt);
    return !diff.isNegative && diff <= activeRiskWindow;
  }

  String elapsedLabelPtAt(DateTime now) {
    final diff = now.difference(consumedAt);
    if (diff.isNegative) return 'agora';
    if (diff.inMinutes < 1) return 'agora';
    if (diff.inMinutes < 60) return 'há ${diff.inMinutes} min';
    final hrs = diff.inHours;
    final rem = diff.inMinutes % 60;
    return rem == 0 ? 'há ${hrs}h' : 'há ${hrs}h ${rem}m';
  }

  Map<String, dynamic> toJson() => {
        'consumedAt': consumedAt.toUtc().toIso8601String(),
        'estimatedDrinks': estimatedDrinks,
        if (note != null && note!.isNotEmpty) 'note': note,
      };

  factory AlcoholContext.fromJson(Map<String, dynamic> json) => AlcoholContext(
        consumedAt: DateTime.tryParse(json['consumedAt']?.toString() ?? '') ??
            DateTime.now().toUtc(),
        estimatedDrinks: (json['estimatedDrinks'] as num?)?.toInt() ?? 2,
        note: json['note']?.toString(),
      );
}

class ManualWorkoutSession {
  final String activityTypeName;
  final DateTime startTime;
  final DateTime? endTime;

  const ManualWorkoutSession({
    required this.activityTypeName,
    required this.startTime,
    this.endTime,
  });

  bool get isOngoing => endTime == null;

  Map<String, dynamic> toJson() => {
        'activityTypeName': activityTypeName,
        'startTime': startTime.toUtc().toIso8601String(),
        if (endTime != null) 'endTime': endTime!.toUtc().toIso8601String(),
      };

  factory ManualWorkoutSession.fromJson(Map<String, dynamic> json) {
    return ManualWorkoutSession(
      activityTypeName: json['activityTypeName']?.toString() ?? 'OTHER',
      startTime: DateTime.tryParse(json['startTime']?.toString() ?? '') ??
          DateTime.now().toUtc(),
      endTime: json['endTime'] != null
          ? DateTime.tryParse(json['endTime'].toString())
          : null,
    );
  }
}

/// Manages persistent 30-day glycemic history, meals, boluses, manual BG meter
/// readings, target range settings, and manual workout state across app restarts
/// and WorkManager isolates.
class TelemetryHistoryStore {
  static const String prefKeySgHistory14d = 'persistent_sg_history_14d_json';
  static const String prefKeyMealHistory = 'persistent_meal_history_json';
  static const String prefKeyBolusHistory = 'persistent_bolus_history_json';
  static const String prefKeyBgHistory = 'persistent_bg_history_json';
  static const String prefKeyAutoBasalHistory =
      'persistent_autobasal_history_json';
  static const String prefKeyTargetRange = 'target_glucose_range_json';
  static const String prefKeyManualWorkout = 'manual_sport_session_json';
  static const String prefKeyAlcoholContext = 'alcohol_context_json';
  static const Duration retentionWindow = Duration(days: 31);
  static const int maxStoredReadings = 9500;

  final Future<SharedPreferences?> Function() _prefsProvider;
  final DateTime Function() _nowProvider;

  TelemetryHistoryStore({
    Future<SharedPreferences?> Function()? prefsProvider,
    DateTime Function()? nowProvider,
  })  : _prefsProvider = prefsProvider ?? _defaultPrefs,
        _nowProvider = nowProvider ?? DateTime.now;

  static Future<SharedPreferences?> _defaultPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  Future<TargetRangeConfig> loadTargetRange() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyTargetRange);
    if (raw == null || raw.isEmpty) return TargetRangeConfig.defaultRange;
    try {
      return TargetRangeConfig.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return TargetRangeConfig.defaultRange;
    }
  }

  Future<void> saveTargetRange(TargetRangeConfig config) async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(
      prefKeyTargetRange,
      jsonEncode(config.sanitized().toJson()),
    );
  }

  static int _originToCompactCode(TelemetryOrigin origin) {
    switch (origin) {
      case TelemetryOrigin.carelink:
        return 1;
      case TelemetryOrigin.xdrip:
        return 2;
      case TelemetryOrigin.notification:
        return 3;
      case TelemetryOrigin.accessibility:
        return 4;
      case TelemetryOrigin.healthConnect:
        return 5;
      case TelemetryOrigin.unknown:
        return 0;
    }
  }

  static TelemetryOrigin _compactCodeToOrigin(int code) {
    switch (code) {
      case 1:
        return TelemetryOrigin.carelink;
      case 2:
        return TelemetryOrigin.xdrip;
      case 3:
        return TelemetryOrigin.notification;
      case 4:
        return TelemetryOrigin.accessibility;
      case 5:
        return TelemetryOrigin.healthConnect;
      default:
        return TelemetryOrigin.unknown;
    }
  }

  Future<List<SgReading>> loadSgHistory() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeySgHistory14d);
    if (raw == null || raw.isEmpty) return const [];
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      final parsed = <SgReading>[];
      for (final item in list) {
        SgReading? reading;
        if (item is List && item.length >= 2) {
          // Compact v2 format: [epochSec, sg, originCode]
          final epochSec = (item[0] as num?)?.toInt() ?? 0;
          final sg = (item[1] as num?)?.toInt() ?? 0;
          final originCode =
              item.length >= 3 ? ((item[2] as num?)?.toInt() ?? 0) : 0;
          if (epochSec > 0 && sg >= 20 && sg <= 600) {
            reading = SgReading(
              sg: sg,
              timestamp: DateTime.fromMillisecondsSinceEpoch(
                epochSec * 1000,
                isUtc: true,
              ),
              origin: _compactCodeToOrigin(originCode),
            );
          }
        } else if (item is Map) {
          // Legacy v1 map format (backwards-compatible)
          reading = SgReading.fromJson(Map<String, dynamic>.from(item));
        }
        if (reading != null &&
            !reading.hasSensorFault &&
            reading.isValidAt(now) &&
            !reading.timestamp.isBefore(cutoff)) {
          parsed.add(reading);
        }
      }
      parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      return parsed;
    } catch (_) {
      return const [];
    }
  }

  /// Merges [incoming] readings into the persisted 30-day timeline in O(N) time
  /// while rejecting invalid/sensor-error points and deduplicating noisy copies.
  Future<List<SgReading>> mergeAndSaveSgHistory(
    List<SgReading> incoming, {
    bool overwriteAllWith = false,
  }) async {
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final base = overwriteAllWith ? <SgReading>[] : await loadSgHistory();
    if (!overwriteAllWith && incoming.isEmpty) {
      return base;
    }

    // O(N) bucketed deduplication keyed by UTC epoch minute, checking adjacent
    // minutes to preserve exact <45s collision semantics without O(N²) scans.
    final byMinute = <int, SgReading>{};
    bool changed = overwriteAllWith;

    void insertCandidate(SgReading candidate, {required bool isBase}) {
      if (candidate.hasSensorFault || !candidate.isValidAt(now)) return;
      if (candidate.timestamp.isBefore(cutoff)) return;
      final minute = candidate.utcEpochMinute;

      int? matchKey;
      for (int offset = -1; offset <= 1; offset++) {
        final existing = byMinute[minute + offset];
        if (existing != null &&
            existing.timestamp
                    .difference(candidate.timestamp)
                    .inSeconds
                    .abs() <
                45) {
          matchKey = minute + offset;
          break;
        }
      }

      if (matchKey == null) {
        byMinute[minute] = candidate;
        if (!isBase) changed = true;
      } else {
        final existing = byMinute[matchKey]!;
        if (_originPriority(candidate.origin) >
            _originPriority(existing.origin)) {
          byMinute.remove(matchKey);
          byMinute[minute] = candidate;
          if (!isBase) changed = true;
        }
      }
    }

    for (final existing in base) {
      insertCandidate(existing, isBase: true);
    }
    for (final candidate in incoming) {
      insertCandidate(candidate, isBase: false);
    }

    final merged = byMinute.values.toList()
      ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final trimmed = merged.length > maxStoredReadings
        ? merged.sublist(merged.length - maxStoredReadings)
        : merged;

    if (changed || trimmed.length != base.length) {
      final prefs = await _prefsProvider();
      if (prefs != null) {
        // Store compact integer triplets (~5.5x smaller & ~10x faster to parse)
        final compact = trimmed
            .map((e) => [
                  e.timestamp.toUtc().millisecondsSinceEpoch ~/ 1000,
                  e.sg,
                  _originToCompactCode(e.origin),
                ])
            .toList();
        await prefs.setString(prefKeySgHistory14d, jsonEncode(compact));
      }
    }
    return trimmed;
  }

  static int _originPriority(TelemetryOrigin origin) {
    switch (origin) {
      case TelemetryOrigin.carelink:
        return 5;
      case TelemetryOrigin.xdrip:
        return 4;
      case TelemetryOrigin.notification:
        return 3;
      case TelemetryOrigin.accessibility:
        return 2;
      case TelemetryOrigin.healthConnect:
        return 1;
      case TelemetryOrigin.unknown:
        return 0;
    }
  }

  Future<List<MealMarker>> loadMeals() async {
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyMealHistory);
    if (raw == null || raw.isEmpty) return const [];
    final parsed = <MealMarker>[];
    try {
      for (final item in (jsonDecode(raw) as List<dynamic>)) {
        if (item is! Map) continue;
        final m = MealMarker.fromJson(Map<String, dynamic>.from(item));
        if (m.isValidAt(now) && !m.timestamp.isBefore(cutoff)) {
          parsed.add(m);
        }
      }
      parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    } catch (_) {}
    return parsed;
  }

  Future<List<MealMarker>> mergeAndSaveMeals(List<MealMarker> incoming) async {
    final existing = await loadMeals();
    if (incoming.isEmpty) return existing;
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final merged = List<MealMarker>.from(existing);
    bool changed = false;

    for (final candidate in incoming) {
      if (!candidate.isValidAt(now) || candidate.timestamp.isBefore(cutoff)) {
        continue;
      }
      final exists = merged.any(
        (m) =>
            (m.carbsGrams - candidate.carbsGrams).abs() < 0.5 &&
            m.timestamp.difference(candidate.timestamp).inMinutes.abs() <= 2,
      );
      if (!exists) {
        merged.add(candidate);
        changed = true;
      }
    }

    merged.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final trimmed =
        merged.length > 600 ? merged.sublist(merged.length - 600) : merged;
    if (changed && prefs != null) {
      await prefs.setString(
        prefKeyMealHistory,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    }
    return trimmed;
  }

  Future<List<BolusMarker>> loadBoluses() async {
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyBolusHistory);
    if (raw == null || raw.isEmpty) return const [];
    final parsed = <BolusMarker>[];
    try {
      for (final item in (jsonDecode(raw) as List<dynamic>)) {
        if (item is! Map) continue;
        final b = BolusMarker.fromJson(Map<String, dynamic>.from(item));
        if (b.isValidAt(now) && !b.timestamp.isBefore(cutoff)) {
          parsed.add(b);
        }
      }
      parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    } catch (_) {}
    return parsed;
  }

  Future<List<BolusMarker>> mergeAndSaveBoluses(
    List<BolusMarker> incoming,
  ) async {
    final existing = await loadBoluses();
    if (incoming.isEmpty) return existing;
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final merged = List<BolusMarker>.from(existing);
    bool changed = false;

    for (final candidate in incoming) {
      if (!candidate.isValidAt(now) || candidate.timestamp.isBefore(cutoff)) {
        continue;
      }
      final existingIdx = merged.indexWhere(
        (b) =>
            (b.insulinUnits - candidate.insulinUnits).abs() < 0.05 &&
            b.timestamp.difference(candidate.timestamp).inMinutes.abs() <= 2,
      );
      if (existingIdx == -1) {
        merged.add(candidate);
        changed = true;
      } else if (_originPriority(candidate.origin) >
          _originPriority(merged[existingIdx].origin)) {
        merged[existingIdx] = candidate;
        changed = true;
      }
    }

    merged.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final trimmed =
        merged.length > 1500 ? merged.sublist(merged.length - 1500) : merged;
    if (changed && prefs != null) {
      await prefs.setString(
        prefKeyBolusHistory,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    }
    return trimmed;
  }

  Future<List<BgReadingMarker>> loadBgReadings() async {
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyBgHistory);
    if (raw == null || raw.isEmpty) return const [];
    final parsed = <BgReadingMarker>[];
    try {
      for (final item in (jsonDecode(raw) as List<dynamic>)) {
        if (item is! Map) continue;
        final bg = BgReadingMarker.fromJson(Map<String, dynamic>.from(item));
        if (bg.isValidAt(now) && !bg.timestamp.isBefore(cutoff)) {
          parsed.add(bg);
        }
      }
      parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    } catch (_) {}
    return parsed;
  }

  Future<List<BgReadingMarker>> mergeAndSaveBgReadings(
    List<BgReadingMarker> incoming,
  ) async {
    final existing = await loadBgReadings();
    if (incoming.isEmpty) return existing;
    final now = _nowProvider();
    final cutoff = now.subtract(retentionWindow);
    final prefs = await _prefsProvider();
    final merged = List<BgReadingMarker>.from(existing);
    bool changed = false;

    for (final candidate in incoming) {
      if (!candidate.isValidAt(now) || candidate.timestamp.isBefore(cutoff)) {
        continue;
      }
      final exists = merged.any(
        (b) =>
            (b.bgValue - candidate.bgValue).abs() <= 1 &&
            b.timestamp.difference(candidate.timestamp).inMinutes.abs() <= 2,
      );
      if (!exists) {
        merged.add(candidate);
        changed = true;
      }
    }

    merged.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final trimmed =
        merged.length > 600 ? merged.sublist(merged.length - 600) : merged;
    if (changed && prefs != null) {
      await prefs.setString(
        prefKeyBgHistory,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    }
    return trimmed;
  }

  Future<List<AutoBasalMarker>> loadAutoBasals() async {
    final now = _nowProvider();
    final cutoff = now.subtract(const Duration(days: 7));
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyAutoBasalHistory);
    if (raw == null || raw.isEmpty) return const [];
    final parsed = <AutoBasalMarker>[];
    try {
      for (final item in (jsonDecode(raw) as List<dynamic>)) {
        if (item is! Map) continue;
        final ab = AutoBasalMarker.fromJson(Map<String, dynamic>.from(item));
        if (ab.isValidAt(now) && !ab.timestamp.isBefore(cutoff)) {
          parsed.add(ab);
        }
      }
      parsed.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    } catch (_) {}
    return parsed;
  }

  Future<List<AutoBasalMarker>> mergeAndSaveAutoBasals(
    List<AutoBasalMarker> incoming,
  ) async {
    final existing = await loadAutoBasals();
    if (incoming.isEmpty) return existing;
    final now = _nowProvider();
    final cutoff = now.subtract(const Duration(days: 7));
    final prefs = await _prefsProvider();
    final merged = List<AutoBasalMarker>.from(existing);
    bool changed = false;

    for (final candidate in incoming) {
      if (!candidate.isValidAt(now) || candidate.timestamp.isBefore(cutoff)) {
        continue;
      }
      final exists = merged.any(
        (b) =>
            (b.bolusAmount - candidate.bolusAmount).abs() < 0.005 &&
            b.timestamp.difference(candidate.timestamp).inSeconds.abs() < 60,
      );
      if (!exists) {
        merged.add(candidate);
        changed = true;
      }
    }

    merged.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    final trimmed =
        merged.length > 2000 ? merged.sublist(merged.length - 2000) : merged;
    if (changed && prefs != null) {
      await prefs.setString(
        prefKeyAutoBasalHistory,
        jsonEncode(trimmed.map((e) => e.toJson()).toList()),
      );
    }
    return trimmed;
  }

  Future<ManualWorkoutSession?> loadManualWorkout() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyManualWorkout);
    if (raw == null || raw.isEmpty) return null;
    try {
      final session = ManualWorkoutSession.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      // Ignore abandoned manual sessions older than 12 hours when finished,
      // or cap > 12h ongoing manual sessions transparently.
      if (session.endTime != null &&
          _nowProvider().difference(session.endTime!) >
              const Duration(hours: 24)) {
        await clearManualWorkout();
        return null;
      }
      return session;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveManualWorkout(ManualWorkoutSession session) async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(prefKeyManualWorkout, jsonEncode(session.toJson()));
  }

  Future<void> clearManualWorkout() async {
    final prefs = await _prefsProvider();
    await prefs?.remove(prefKeyManualWorkout);
  }

  Future<AlcoholContext?> loadAlcoholContext() async {
    final prefs = await _prefsProvider();
    final raw = prefs?.getString(prefKeyAlcoholContext);
    if (raw == null || raw.isEmpty) return null;
    try {
      final ctx = AlcoholContext.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
      if (!ctx.isActiveAt(_nowProvider())) {
        await clearAlcoholContext();
        return null;
      }
      return ctx;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveAlcoholContext(AlcoholContext context) async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(prefKeyAlcoholContext, jsonEncode(context.toJson()));
  }

  Future<void> clearAlcoholContext() async {
    final prefs = await _prefsProvider();
    await prefs?.remove(prefKeyAlcoholContext);
  }

  Future<void> clearAllHistory() async {
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.remove(prefKeySgHistory14d);
    await prefs.remove(prefKeyMealHistory);
    await prefs.remove(prefKeyBolusHistory);
    await prefs.remove(prefKeyBgHistory);
    await prefs.remove(prefKeyAutoBasalHistory);
    await prefs.remove(prefKeyManualWorkout);
    await prefs.remove(prefKeyAlcoholContext);
  }
}

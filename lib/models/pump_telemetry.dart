import 'dart:convert';
import 'dart:math' as math;

enum TelemetryOrigin {
  carelink,
  notification,
  accessibility,
  xdrip,
  healthConnect,
  unknown;

  static TelemetryOrigin fromString(String? raw) {
    final lower = (raw ?? '').trim().toLowerCase();
    for (final v in TelemetryOrigin.values) {
      if (v.name.toLowerCase() == lower) return v;
    }
    if (lower.contains('carelink')) return TelemetryOrigin.carelink;
    if (lower.contains('notif')) return TelemetryOrigin.notification;
    if (lower.contains('screen') || lower.contains('access')) {
      return TelemetryOrigin.accessibility;
    }
    if (lower.contains('xdrip')) return TelemetryOrigin.xdrip;
    if (lower.contains('health')) return TelemetryOrigin.healthConnect;
    return TelemetryOrigin.unknown;
  }
}

class TargetRangeConfig {
  final int lowMgDl;
  final int highMgDl;

  const TargetRangeConfig({
    this.lowMgDl = 70,
    this.highMgDl = 180,
  });

  static const TargetRangeConfig defaultRange = TargetRangeConfig();

  TargetRangeConfig sanitized() {
    final safeLow = lowMgDl.clamp(50, 140);
    final safeHigh = math.max(safeLow + 20, highMgDl.clamp(100, 300));
    return TargetRangeConfig(lowMgDl: safeLow, highMgDl: safeHigh);
  }

  Map<String, dynamic> toJson() => {
        'lowMgDl': lowMgDl,
        'highMgDl': highMgDl,
      };

  factory TargetRangeConfig.fromJson(Map<String, dynamic> json) {
    return TargetRangeConfig(
      lowMgDl: (json['lowMgDl'] as num?)?.toInt() ?? 70,
      highMgDl: (json['highMgDl'] as num?)?.toInt() ?? 180,
    ).sanitized();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TargetRangeConfig &&
          lowMgDl == other.lowMgDl &&
          highMgDl == other.highMgDl;

  @override
  int get hashCode => Object.hash(lowMgDl, highMgDl);
}

enum SensorAlertSeverity {
  critical,
  warning,
  info;

  static SensorAlertSeverity fromString(String? raw) {
    final lower = (raw ?? '').trim().toLowerCase();
    for (final v in values) {
      if (v.name == lower) return v;
    }
    return SensorAlertSeverity.warning;
  }
}

class SensorAlert {
  final String code;
  final String titlePt;
  final String messagePt;
  final SensorAlertSeverity severity;
  final bool invalidatesCurrentSg;
  final DateTime? timestamp;

  const SensorAlert({
    required this.code,
    required this.titlePt,
    required this.messagePt,
    this.severity = SensorAlertSeverity.warning,
    this.invalidatesCurrentSg = false,
    this.timestamp,
  });

  /// Returns true when [rawState] represents a sensor malfunction, calibration
  /// block, updating/warm-up phase, or missing signal whose SG values MUST NOT
  /// be counted in glucose averages, HbA1c, TIR, or chart curves.
  static bool isErrorSensorState(String? rawState) {
    if (rawState == null) return false;
    final norm = rawState.trim().toUpperCase();
    if (norm.isEmpty ||
        norm == 'NO_ERROR_MESSAGE' ||
        norm == 'NO_ERROR' ||
        norm == 'NONE' ||
        norm == 'OK' ||
        norm == 'NORMAL' ||
        norm == 'ACTIVE' ||
        norm == 'CALIBRATED' ||
        norm == 'CALIBRATION_NO_ERROR' ||
        norm == 'IN_RANGE' ||
        norm == 'GOOD') {
      return false;
    }
    const faultTokens = [
      'ERROR',
      'FAULT',
      'FAIL',
      'CHANGE',
      'REPLACE',
      'EXPIRED',
      'END_OF_LIFE',
      'UPDATING',
      'UPDATE',
      'WARM',
      'INIT',
      'CALIBRAT',
      'LOST',
      'NO_DATA',
      'NO_SENSOR',
      'NO_SG',
      'MISSING',
      'UNKNOWN',
      'OFF',
      'BAD',
      'INVALID',
      'WAIT',
      'DO_NOT',
      'SUSPEND',
      'DISCONNECT',
      'NOT_CONNECTED',
      'TRANSMITTER_BATTERY_EMPTY',
    ];
    return faultTokens.any((token) => norm.contains(token));
  }

  /// Maps CareLink `sensorState`, `systemStatusMessage`, or alarm codes to a
  /// clear Portuguese [SensorAlert]. Returns null when status is healthy/normal.
  static SensorAlert? fromCareLinkCode(
    String? rawCode, {
    DateTime? timestamp,
    String? fallbackMessage,
  }) {
    if (rawCode == null || rawCode.trim().isEmpty) return null;
    final code = rawCode.trim().toUpperCase();

    if (code == 'NO_ERROR_MESSAGE' ||
        code == 'NO_ERROR' ||
        code == 'NONE' ||
        code == 'OK' ||
        code == 'NORMAL' ||
        code == 'ACTIVE' ||
        code == 'CALIBRATED' ||
        code == 'CALIBRATION_NO_ERROR') {
      return null;
    }

    if (code.contains('UPDATING') || code.contains('SENSOR_UPDATE')) {
      return SensorAlert(
        code: 'SENSOR_UPDATING',
        titlePt: 'Atualizar sensor',
        messagePt:
            'O sensor está a atualizar leituras. Os valores durante esta fase são excluídos da média.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('CHANGE_SENSOR') ||
        code.contains('REPLACE_SENSOR') ||
        code.contains('END_OF_LIFE') ||
        code.contains('SENSOR_EXPIRED') ||
        code == 'EXPIRED') {
      return SensorAlert(
        code: 'CHANGE_SENSOR',
        titlePt: 'Mudar sensor',
        messagePt:
            'O sensor atingiu o fim de vida útil ou avariou e precisa de ser substituído.',
        severity: SensorAlertSeverity.critical,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('WARM') || code.contains('INITIALIZ')) {
      return SensorAlert(
        code: 'WARM_UP',
        titlePt: 'Sensor a aquecer',
        messagePt:
            'O novo sensor está em período de aquecimento. As leituras serão retomadas automaticamente.',
        severity: SensorAlertSeverity.info,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('CAL_ERROR') ||
        code.contains('CALIBRATION_NOT_ACCEPTED') ||
        code.contains('CALIBRATION_FAILED')) {
      return SensorAlert(
        code: 'CAL_ERROR',
        titlePt: 'Calibração não aceite',
        messagePt:
            'A calibração não foi aceite pelo sensor. Aguarda ou verifica uma nova medição capilar (GS).',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('DO_NOT_CALIBRATE') || code.contains('WAIT_TO_CALIBRATE')) {
      return SensorAlert(
        code: 'WAIT_TO_CALIBRATE',
        titlePt: 'Aguardar para calibrar',
        messagePt:
            'O sensor pediu para aguardar antes de inserir uma nova calibração.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('CALIBRAT') ||
        code.contains('BG_REQUIRED') ||
        code.contains('ENTER_BG')) {
      return SensorAlert(
        code: 'CALIBRATION_REQUIRED',
        titlePt: 'Calibração / GS necessária',
        messagePt:
            'A bomba solicitou uma medição de glicemia capilar (GS) com o medidor.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: false,
        timestamp: timestamp,
      );
    }

    if (code.contains('LOST_SENSOR') ||
        code.contains('LOST_SIGNAL') ||
        code.contains('NO_DATA_FROM_PUMP') ||
        code.contains('NO_COMMUNICATION') ||
        code.contains('DISCONNECT')) {
      return SensorAlert(
        code: 'LOST_SENSOR_SIGNAL',
        titlePt: 'Sinal do sensor perdido',
        messagePt:
            'Sem comunicação com o transmissor/sensor. Aproxima a bomba do sensor.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('SENSOR_ERROR') ||
        code.contains('SENSOR_FAIL') ||
        code.contains('SENSOR_FAULT') ||
        code.contains('BAD_READING') ||
        code.contains('NO_SG') ||
        code.contains('NO_SENSOR')) {
      return SensorAlert(
        code: 'SENSOR_ERROR',
        titlePt: 'Erro no sensor',
        messagePt:
            'Leitura indisponível devido a falha temporária do sensor (excluída da média).',
        severity: SensorAlertSeverity.critical,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    if (code.contains('TRANSMITTER') && code.contains('BATTERY')) {
      return SensorAlert(
        code: 'TRANSMITTER_BATTERY_LOW',
        titlePt: 'Bateria do transmissor baixa',
        messagePt: 'Recarrega o transmissor do sensor assim que possível.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: false,
        timestamp: timestamp,
      );
    }

    if (code.contains('SUSPENDED_ON_LOW') || code.contains('SUSPENDED_BEFORE_LOW')) {
      return SensorAlert(
        code: code,
        titlePt: 'Insulina suspensa (SmartGuard)',
        messagePt: 'A administração basal foi suspensa preventivamente pela bomba.',
        severity: SensorAlertSeverity.info,
        invalidatesCurrentSg: false,
        timestamp: timestamp,
      );
    }

    if (code.contains('BELOW_40') ||
        code.contains('LOW_SG') ||
        code.contains('URGENT_LOW') ||
        code.contains('SEVERE_HYPO')) {
      return SensorAlert(
        code: 'SEVERE_LOW_SG',
        titlePt: 'Hipoglicemia grave (LOW / <40)',
        messagePt: 'A bomba reportou glicose criticamente baixa.',
        severity: SensorAlertSeverity.critical,
        invalidatesCurrentSg: false,
        timestamp: timestamp,
      );
    }

    if (isErrorSensorState(code)) {
      return SensorAlert(
        code: code,
        titlePt: 'Aviso do sensor',
        messagePt: fallbackMessage ??
            'Estado do sensor reportado pela 780G: ${code.replaceAll('_', ' ').toLowerCase()}.',
        severity: SensorAlertSeverity.warning,
        invalidatesCurrentSg: true,
        timestamp: timestamp,
      );
    }

    return null;
  }

  /// Detects Portuguese and English sensor warning phrases scraped from
  /// MiniMed Mobile notifications or Accessibility screen text.
  static SensorAlert? fromNativeText(String? rawText, {DateTime? timestamp}) {
    if (rawText == null || rawText.trim().isEmpty) return null;
    final lower = rawText.trim().toLowerCase();

    if (lower.contains('atualizar sensor') ||
        lower.contains('a atualizar o sensor') ||
        lower.contains('sensor a atualizar') ||
        lower.contains('sensor updating') ||
        lower.contains('updating sensor')) {
      return fromCareLinkCode('SENSOR_UPDATING', timestamp: timestamp);
    }
    if (lower.contains('mudar sensor') ||
        lower.contains('mudar o sensor') ||
        lower.contains('substituir sensor') ||
        lower.contains('substituir o sensor') ||
        lower.contains('change sensor') ||
        lower.contains('replace sensor') ||
        lower.contains('sensor expirado') ||
        lower.contains('fim do sensor') ||
        lower.contains('sensor expired') ||
        lower.contains('end of life')) {
      return fromCareLinkCode('CHANGE_SENSOR', timestamp: timestamp);
    }
    if (lower.contains('aquecimento') ||
        lower.contains('a aquecer') ||
        lower.contains('warm up') ||
        lower.contains('warm-up') ||
        lower.contains('warming up')) {
      return fromCareLinkCode('WARM_UP', timestamp: timestamp);
    }
    if (lower.contains('calibração não aceite') ||
        lower.contains('calibracao nao aceite') ||
        lower.contains('calibration not accepted') ||
        lower.contains('erro de calibração')) {
      return fromCareLinkCode('CAL_ERROR', timestamp: timestamp);
    }
    if (lower.contains('calibração necessária') ||
        lower.contains('calibracao necessaria') ||
        lower.contains('calibrar agora') ||
        lower.contains('inserir gs') ||
        lower.contains('bg required') ||
        lower.contains('calibration required')) {
      return fromCareLinkCode('CALIBRATION_REQUIRED', timestamp: timestamp);
    }
    if (lower.contains('sinal do sensor perdido') ||
        lower.contains('perda de sinal') ||
        lower.contains('lost sensor signal') ||
        lower.contains('sem comunicação com o sensor') ||
        lower.contains('sem sinal do sensor')) {
      return fromCareLinkCode('LOST_SENSOR_SIGNAL', timestamp: timestamp);
    }
    if (lower.contains('erro do sensor') ||
        lower.contains('erro no sensor') ||
        lower.contains('falha do sensor') ||
        lower.contains('sensor error') ||
        lower.contains('sem leituras do sensor')) {
      return fromCareLinkCode('SENSOR_ERROR', timestamp: timestamp);
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'code': code,
        'titlePt': titlePt,
        'messagePt': messagePt,
        'severity': severity.name,
        'invalidatesCurrentSg': invalidatesCurrentSg,
        if (timestamp != null) 'timestamp': timestamp!.toUtc().toIso8601String(),
      };

  factory SensorAlert.fromJson(Map<String, dynamic> json) => SensorAlert(
        code: json['code']?.toString() ?? 'SENSOR_ALERT',
        titlePt: json['titlePt']?.toString() ?? 'Aviso do sensor',
        messagePt: json['messagePt']?.toString() ?? '',
        severity: SensorAlertSeverity.fromString(json['severity']?.toString()),
        invalidatesCurrentSg: json['invalidatesCurrentSg'] == true,
        timestamp: json['timestamp'] != null
            ? DateTime.tryParse(json['timestamp'].toString())
            : null,
      );
}

class BgReadingMarker {
  final int bgValue;
  final DateTime timestamp;
  final bool isCalibration;
  final TelemetryOrigin origin;
  final String? sourceId;

  const BgReadingMarker({
    required this.bgValue,
    required this.timestamp,
    this.isCalibration = false,
    this.origin = TelemetryOrigin.unknown,
    this.sourceId,
  });

  bool isValidAt(DateTime now) {
    if (bgValue < 20 || bgValue > 600) return false;
    if (timestamp.year < 2020) return false;
    if (timestamp.isAfter(now.add(const Duration(minutes: 5)))) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'bgValue': bgValue,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'isCalibration': isCalibration,
        'origin': origin.name,
        if (sourceId != null) 'sourceId': sourceId,
      };

  factory BgReadingMarker.fromJson(Map<String, dynamic> json) =>
      BgReadingMarker(
        bgValue: (json['bgValue'] as num?)?.toInt() ?? 0,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        isCalibration: json['isCalibration'] == true,
        origin: TelemetryOrigin.fromString(json['origin']?.toString()),
        sourceId: json['sourceId']?.toString(),
      );
}

class SgReading {
  final int sg;
  final DateTime timestamp;
  final TelemetryOrigin origin;
  final String? sourceId;
  final String? sensorState;
  final bool isSensorError;

  const SgReading({
    required this.sg,
    required this.timestamp,
    this.origin = TelemetryOrigin.unknown,
    this.sourceId,
    this.sensorState,
    this.isSensorError = false,
  });

  bool get hasSensorFault =>
      isSensorError || SensorAlert.isErrorSensorState(sensorState);

  bool isValidAt(DateTime now) {
    if (hasSensorFault) return false;
    if (sg < 20 || sg > 600) return false;
    // Reject absurd timestamps before 2020 or too far in the future.
    if (timestamp.year < 2020) return false;
    if (timestamp.isAfter(now.add(const Duration(minutes: 5)))) return false;
    return true;
  }

  int get utcEpochMinute => timestamp.toUtc().millisecondsSinceEpoch ~/ 60000;

  Map<String, dynamic> toJson() => {
        'sg': sg,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'origin': origin.name,
        if (sourceId != null) 'sourceId': sourceId,
        if (sensorState != null) 'sensorState': sensorState,
        if (isSensorError) 'isSensorError': true,
      };

  factory SgReading.fromJson(Map<String, dynamic> json) => SgReading(
        sg: (json['sg'] as num?)?.toInt() ?? 0,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        origin: TelemetryOrigin.fromString(json['origin']?.toString()),
        sourceId: json['sourceId']?.toString(),
        sensorState: json['sensorState']?.toString(),
        isSensorError: json['isSensorError'] == true,
      );
}

class MealMarker {
  final double carbsGrams;
  final DateTime timestamp;
  final String? displayTime;
  final TelemetryOrigin origin;
  final String? sourceId;

  const MealMarker({
    required this.carbsGrams,
    required this.timestamp,
    this.displayTime,
    this.origin = TelemetryOrigin.unknown,
    this.sourceId,
  });

  bool isValidAt(DateTime now) {
    if (carbsGrams <= 0 || carbsGrams > 500) return false;
    if (timestamp.year < 2020) return false;
    if (timestamp.isAfter(now.add(const Duration(minutes: 5)))) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'carbsGrams': carbsGrams,
        'timestamp': timestamp.toUtc().toIso8601String(),
        if (displayTime != null) 'displayTime': displayTime,
        'origin': origin.name,
        if (sourceId != null) 'sourceId': sourceId,
      };

  factory MealMarker.fromJson(Map<String, dynamic> json) => MealMarker(
        carbsGrams: (json['carbsGrams'] as num?)?.toDouble() ?? 0.0,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        displayTime: json['displayTime']?.toString(),
        origin: TelemetryOrigin.fromString(json['origin']?.toString()),
        sourceId: json['sourceId']?.toString(),
      );
}

class BolusMarker {
  final double insulinUnits;
  final DateTime timestamp;
  final String bolusType;
  final TelemetryOrigin origin;
  final String? sourceId;

  const BolusMarker({
    required this.insulinUnits,
    required this.timestamp,
    this.bolusType = 'BOLUS',
    this.origin = TelemetryOrigin.unknown,
    this.sourceId,
  });

  bool get isAutoCorrection {
    final u = bolusType.toUpperCase();
    return u.contains('AUTO') || u.contains('SMARTGUARD');
  }

  String get displayTypePt {
    final u = bolusType.toUpperCase();
    if (u.contains('AUTO')) return 'Autocorreção';
    if (u.contains('RECOMMEND')) return 'Bólus recomendado';
    if (u.contains('MANUAL')) return 'Bólus manual';
    if (u.contains('MEAL')) return 'Bólus refeição';
    if (u.contains('CORRECTION')) return 'Bólus correção';
    return 'Bólus';
  }

  bool isValidAt(DateTime now) {
    if (insulinUnits <= 0 || insulinUnits > 60) return false;
    if (timestamp.year < 2020) return false;
    if (timestamp.isAfter(now.add(const Duration(minutes: 5)))) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'insulinUnits': insulinUnits,
        'timestamp': timestamp.toUtc().toIso8601String(),
        'bolusType': bolusType,
        'origin': origin.name,
        if (sourceId != null) 'sourceId': sourceId,
      };

  factory BolusMarker.fromJson(Map<String, dynamic> json) => BolusMarker(
        insulinUnits: (json['insulinUnits'] as num?)?.toDouble() ?? 0.0,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        bolusType: json['bolusType']?.toString() ?? 'BOLUS',
        origin: TelemetryOrigin.fromString(json['origin']?.toString()),
        sourceId: json['sourceId']?.toString(),
      );
}

class AutoBasalMarker {
  final double bolusAmount;
  final DateTime timestamp;

  const AutoBasalMarker({
    required this.bolusAmount,
    required this.timestamp,
  });

  bool isValidAt(DateTime now) {
    if (bolusAmount <= 0 || bolusAmount > 25) return false;
    if (timestamp.year < 2020) return false;
    if (timestamp.isAfter(now.add(const Duration(minutes: 5)))) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'bolusAmount': bolusAmount,
        'timestamp': timestamp.toUtc().toIso8601String(),
      };

  factory AutoBasalMarker.fromJson(Map<String, dynamic> json) =>
      AutoBasalMarker(
        bolusAmount: (json['bolusAmount'] as num?)?.toDouble() ?? 0.0,
        timestamp: DateTime.tryParse(json['timestamp']?.toString() ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      );
}

class PumpTelemetry {
  static const Duration staleThreshold = Duration(minutes: 15);

  final int? sgValue;
  final DateTime? sgDateTime;
  final String sgTrend; // NONE, UP, UP_DOUBLE, DOWN, DOWN_DOUBLE
  final TelemetryOrigin sgOrigin;
  final double? activeInsulin;
  final double? reservoirRemaining;
  final int? pumpBatteryPercent;
  final String? pumpBatteryLabel;
  final String? sensorBatteryLabel;
  final String? sensorDaysRemaining;
  final int? sensorMinutesLeft;
  final String? sensorState;
  final String? systemStatusMessage;
  final bool isInsulinSuspended;
  final String? suspensionReason;
  final List<SensorAlert> sensorAlerts;
  final List<SgReading> sgHistory;
  final List<MealMarker> mealMarkers;
  final List<BolusMarker> bolusMarkers;
  final List<BgReadingMarker> bgMarkers;
  final List<AutoBasalMarker> autoBasalMarkers;
  final String dataSource;
  final String? rawNotificationSummary;
  final String? rawAccessibilitySummary;
  final String? errorMessage;

  const PumpTelemetry({
    required this.sgValue,
    required this.sgDateTime,
    required this.sgTrend,
    this.sgOrigin = TelemetryOrigin.unknown,
    required this.activeInsulin,
    required this.reservoirRemaining,
    required this.pumpBatteryPercent,
    this.pumpBatteryLabel,
    this.sensorBatteryLabel,
    this.sensorDaysRemaining,
    this.sensorMinutesLeft,
    this.sensorState,
    this.systemStatusMessage,
    this.isInsulinSuspended = false,
    this.suspensionReason,
    this.sensorAlerts = const [],
    required this.sgHistory,
    required this.mealMarkers,
    required this.bolusMarkers,
    this.bgMarkers = const [],
    this.autoBasalMarkers = const [],
    required this.dataSource,
    this.rawNotificationSummary,
    this.rawAccessibilitySummary,
    this.errorMessage,
  });

  factory PumpTelemetry.empty({
    String dataSource = 'A aguardar dados da 780G',
    String? errorMessage,
  }) {
    return PumpTelemetry(
      sgValue: null,
      sgDateTime: null,
      sgTrend: 'NONE',
      sgOrigin: TelemetryOrigin.unknown,
      activeInsulin: null,
      reservoirRemaining: null,
      pumpBatteryPercent: null,
      pumpBatteryLabel: null,
      sensorBatteryLabel: null,
      sensorDaysRemaining: null,
      sensorMinutesLeft: null,
      sensorState: null,
      systemStatusMessage: null,
      isInsulinSuspended: false,
      suspensionReason: null,
      sensorAlerts: const [],
      sgHistory: const [],
      mealMarkers: const [],
      bolusMarkers: const [],
      bgMarkers: const [],
      autoBasalMarkers: const [],
      dataSource: dataSource,
      rawNotificationSummary: null,
      rawAccessibilitySummary: null,
      errorMessage: errorMessage,
    );
  }

  int? get currentSg => sgValue;
  DateTime? get lastReadingTime => sgDateTime;
  String get trend => sgTrend;
  double? get iob => activeInsulin;
  double? get reservoirUnits => reservoirRemaining;

  bool get hasActiveSensorFault =>
      sensorAlerts.any((a) => a.invalidatesCurrentSg) ||
      SensorAlert.isErrorSensorState(sensorState);

  /// True when the 780G pump / SmartGuard has already suspended insulin delivery
  /// (Suspend on Low, Suspend before Low, manual suspend, or SmartGuard zero basal).
  bool get isPumpSuspended {
    if (isInsulinSuspended) return true;
    final sys = (systemStatusMessage ?? '').toUpperCase();
    if (sys.contains('SUSPEND') || sys.contains('NO_DELIVERY')) return true;
    if (sensorAlerts.any((a) => a.code.toUpperCase().contains('SUSPEND'))) {
      return true;
    }
    return false;
  }

  String get suspensionDisplayPt {
    if (!isPumpSuspended) return 'Administração ativa';
    if (suspensionReason != null && suspensionReason!.trim().isNotEmpty) {
      return suspensionReason!.trim();
    }
    final sys = (systemStatusMessage ?? '').toUpperCase();
    if (sys.contains('SUSPENDED_ON_LOW') || sys.contains('LOW_SG_SUSPEND')) {
      return 'Suspensão por baixa ativa';
    }
    if (sys.contains('SUSPENDED_BEFORE_LOW') || sys.contains('PREDICTED_LOW')) {
      return 'Suspensão antes de baixa ativa';
    }
    return 'Insulina suspensa pela bomba';
  }

  SensorAlert? get primarySensorAlert {
    if (sensorAlerts.isEmpty) return null;
    for (final sev in [
      SensorAlertSeverity.critical,
      SensorAlertSeverity.warning,
      SensorAlertSeverity.info,
    ]) {
      for (final alert in sensorAlerts) {
        if (alert.severity == sev) return alert;
      }
    }
    return sensorAlerts.first;
  }

  bool isReadingStaleAt(DateTime now) {
    final dt = sgDateTime;
    if (dt == null) return true;
    return now.difference(dt) > staleThreshold;
  }

  bool get isReadingStale => isReadingStaleAt(DateTime.now());

  String get trendArrow {
    switch (sgTrend.toUpperCase()) {
      case 'UP':
        return '↑';
      case 'UP_DOUBLE':
      case 'DOUBLE_UP':
      case 'UP_TRIPLE':
        return '↑↑';
      case 'DOWN':
        return '↓';
      case 'DOWN_DOUBLE':
      case 'DOUBLE_DOWN':
      case 'DOWN_TRIPLE':
        return '↓↓';
      case 'NONE':
      default:
        return '→';
    }
  }

  String trendDescriptionPt() {
    switch (sgTrend.toUpperCase()) {
      case 'UP':
        return 'Glicose a subir';
      case 'UP_DOUBLE':
      case 'DOUBLE_UP':
      case 'UP_TRIPLE':
        return 'Glicose a subir rapidamente';
      case 'DOWN':
        return 'Glicose a descer';
      case 'DOWN_DOUBLE':
      case 'DOUBLE_DOWN':
      case 'DOWN_TRIPLE':
        return 'Glicose a descer rapidamente';
      case 'NONE':
      default:
        return 'Glicose estável';
    }
  }

  String glycemicStatePt([TargetRangeConfig range = TargetRangeConfig.defaultRange]) {
    if (hasActiveSensorFault && sgValue == null) {
      return primarySensorAlert?.titlePt ?? 'Aviso do sensor';
    }
    final sg = sgValue;
    if (sg == null || sg <= 0) return 'Sem leitura';
    if (sg < 54) return 'Muito baixa';
    if (sg < range.lowMgDl) return 'Abaixo do alvo';
    if (sg <= range.highMgDl) return 'No alvo';
    if (sg <= 250) return 'Acima do alvo';
    return 'Muito alta';
  }

  MealMarker? get latestMealMarker {
    if (mealMarkers.isEmpty) return null;
    final sorted = List<MealMarker>.from(mealMarkers)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return sorted.first;
  }

  double? get lastCarbsGrams => latestMealMarker?.carbsGrams;

  DateTime? get lastCarbsTime => latestMealMarker?.timestamp;

  String? get lastCarbsDisplayTime => latestMealMarker?.displayTime;

  BolusMarker? get latestBolusMarker {
    if (bolusMarkers.isEmpty) return null;
    final sorted = List<BolusMarker>.from(bolusMarkers)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return sorted.first;
  }

  double? get lastBolusUnits => latestBolusMarker?.insulinUnits;

  BgReadingMarker? get latestBgMarker {
    if (bgMarkers.isEmpty) return null;
    final sorted = List<BgReadingMarker>.from(bgMarkers)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return sorted.first;
  }

  static final Expando<List<SgReading>> _sortedValidSgsMemo =
      Expando<List<SgReading>>('PumpTelemetry._sortedValidSgs');

  List<SgReading> get _sortedValidSgs {
    final cached = _sortedValidSgsMemo[this];
    if (cached != null) return cached;

    final valid = <SgReading>[];
    bool alreadySorted = true;
    DateTime? prevTs;
    for (final r in sgHistory) {
      if (!r.hasSensorFault && r.sg >= 20 && r.sg <= 600) {
        if (prevTs != null && r.timestamp.isBefore(prevTs)) {
          alreadySorted = false;
        }
        prevTs = r.timestamp;
        valid.add(r);
      }
    }
    if (!alreadySorted) {
      valid.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    }
    final immutable = List<SgReading>.unmodifiable(valid);
    _sortedValidSgsMemo[this] = immutable;
    return immutable;
  }

  int get totalValidSgCount => _sortedValidSgs.length;

  /// Slices valid readings in `[ref - window, ref + 5m]` in O(log N + K) time
  /// using binary search on the memoized sorted timeline.
  List<SgReading> validSgsInWindow(Duration window, {DateTime? now}) {
    final sorted = _sortedValidSgs;
    if (sorted.isEmpty) return const [];
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(window);
    final upper = ref.add(const Duration(minutes: 5));

    int lo = 0;
    int hi = sorted.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sorted[mid].timestamp.isBefore(cutoff)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (lo >= sorted.length) return const [];

    int end = sorted.length;
    while (end > lo && sorted[end - 1].timestamp.isAfter(upper)) {
      end--;
    }
    if (end <= lo) return const [];
    return sorted.sublist(lo, end);
  }

  static (double mean, double sd)? _computeMeanAndSd(List<SgReading> items) {
    if (items.isEmpty) return null;
    int sum = 0;
    for (final r in items) {
      sum += r.sg;
    }
    final mean = sum / items.length;
    double sumSq = 0.0;
    for (final r in items) {
      final diff = r.sg - mean;
      sumSq += diff * diff;
    }
    return (mean, math.sqrt(sumSq / items.length));
  }

  /// Mean glucose over [window], strictly excluding sensor error/malfunction points.
  double? meanGlucoseInWindow(Duration window, {DateTime? now}) {
    final items = validSgsInWindow(window, now: now);
    if (items.isEmpty) return null;
    int sum = 0;
    for (final r in items) {
      sum += r.sg;
    }
    return sum / items.length;
  }

  /// Estimated HbA1c % (GMI formula) ALWAYS computed over the last 30 days.
  double? estimatedHbA1c30d({DateTime? now}) {
    final mean30d = meanGlucoseInWindow(const Duration(days: 30), now: now);
    if (mean30d == null) return null;
    return 3.31 + (0.02392 * mean30d);
  }

  int sgCountInWindow(Duration window, {DateTime? now}) =>
      validSgsInWindow(window, now: now).length;

  Duration sgSpanInWindow(Duration window, {DateTime? now}) {
    final items = validSgsInWindow(window, now: now);
    if (items.length < 2) return Duration.zero;
    return items.last.timestamp.difference(items.first.timestamp);
  }

  double? standardDeviationInWindow(Duration window, {DateTime? now}) {
    final stats = _computeMeanAndSd(validSgsInWindow(window, now: now));
    return stats?.$2;
  }

  double? cvPercentInWindow(Duration window, {DateTime? now}) {
    final stats = _computeMeanAndSd(validSgsInWindow(window, now: now));
    if (stats == null || stats.$1 <= 0) return null;
    return (stats.$2 / stats.$1) * 100.0;
  }

  List<BolusMarker> bolusesInWindow(Duration window, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(window);
    final items = bolusMarkers
        .where((b) =>
            !b.timestamp.isBefore(cutoff) &&
            !b.timestamp.isAfter(ref.add(const Duration(minutes: 5))))
        .toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return items;
  }

  List<MealMarker> mealsInWindow(Duration window, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(window);
    final items = mealMarkers
        .where((m) =>
            !m.timestamp.isBefore(cutoff) &&
            !m.timestamp.isAfter(ref.add(const Duration(minutes: 5))))
        .toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return items;
  }

  List<BgReadingMarker> bgReadingsInWindow(Duration window, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(window);
    final items = bgMarkers
        .where((b) =>
            !b.timestamp.isBefore(cutoff) &&
            !b.timestamp.isAfter(ref.add(const Duration(minutes: 5))))
        .toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return items;
  }

  List<AutoBasalMarker> autoBasalsInWindow(Duration window, {DateTime? now}) {
    final ref = now ?? DateTime.now();
    final cutoff = ref.subtract(window);
    return autoBasalMarkers
        .where((b) =>
            !b.timestamp.isBefore(cutoff) &&
            !b.timestamp.isAfter(ref.add(const Duration(minutes: 5))))
        .toList();
  }

  double? get meanGlucose {
    final valid = _sortedValidSgs;
    if (valid.isEmpty) return null;
    int sum = 0;
    for (final r in valid) {
      sum += r.sg;
    }
    return sum / valid.length;
  }

  double? get standardDeviation => _computeMeanAndSd(_sortedValidSgs)?.$2;

  double? get cvPercent {
    final stats = _computeMeanAndSd(_sortedValidSgs);
    if (stats == null || stats.$1 <= 0) return null;
    return (stats.$2 / stats.$1) * 100.0;
  }

  /// Estimated HbA1c % (GMI formula: 3.31 + 0.02392 * meanGlucoseMgDl).
  double? get estimatedHbA1cPercent => estimatedHbA1c30d();

  /// Recent change between the last two consecutive valid readings IF separated by <= 15 minutes.
  int? get sgDelta {
    final valid = _sortedValidSgs;
    if (valid.length < 2) return null;
    final latest = valid.last;
    final prev = valid[valid.length - 2];
    final diffMins = latest.timestamp.difference(prev.timestamp).inSeconds / 60.0;
    if (diffMins <= 0 || diffMins > 15.0) return null;
    return latest.sg - prev.sg;
  }

  /// Actual time-normalized rate of change (mg/dL/min) between the last two consecutive readings <= 15 min apart.
  double? get sgVelocityPerMin {
    final valid = _sortedValidSgs;
    if (valid.length < 2) return null;
    final latest = valid.last;
    final prev = valid[valid.length - 2];
    final diffMins = latest.timestamp.difference(prev.timestamp).inSeconds / 60.0;
    if (diffMins <= 0.25 || diffMins > 15.0) return null;
    return (latest.sg - prev.sg) / diffMins;
  }

  /// Rough linear heuristic for carbohydrate absorption still pending over a 3h window.
  /// Always displayed explicitly as an estimate.
  double? estimatedRemainingCarbsAt(DateTime now) {
    final meal = latestMealMarker;
    if (meal == null) return null;
    final minutesSinceMeal =
        math.max(0.0, now.difference(meal.timestamp).inSeconds / 60.0);
    if (minutesSinceMeal >= 180.0) return 0.0;
    return math.max(
      0.0,
      meal.carbsGrams * (1.0 - (minutesSinceMeal / 180.0)),
    );
  }

  double? get estimatedRemainingCarbs => estimatedRemainingCarbsAt(DateTime.now());

  double get totalBolusUnits =>
      bolusMarkers.fold<double>(0.0, (sum, b) => sum + b.insulinUnits);

  double get totalAutoBasalUnits =>
      autoBasalMarkers.fold<double>(0.0, (sum, b) => sum + b.bolusAmount);

  String get sensorRemainingDisplay {
    if (sensorMinutesLeft != null && sensorMinutesLeft! > 0) {
      final days = sensorMinutesLeft! ~/ (24 * 60);
      final hours = (sensorMinutesLeft! % (24 * 60)) ~/ 60;
      if (days > 0) return '${days}d ${hours}h';
      return '${hours}h';
    }
    if (sensorDaysRemaining != null && sensorDaysRemaining!.isNotEmpty) {
      return sensorDaysRemaining!;
    }
    return '--';
  }

  String timeSinceReadingLabelAt(DateTime now) {
    final dt = sgDateTime;
    if (dt == null) return '--';
    final diff = now.difference(dt);
    if (diff.isNegative && diff.abs().inMinutes > 2) return 'hora inválida';
    final absDiff = diff.abs();
    if (absDiff.inMinutes < 1) return 'agora';
    if (absDiff.inMinutes < 60) return 'há ${absDiff.inMinutes} min';
    final hours = absDiff.inHours;
    final mins = absDiff.inMinutes % 60;
    return mins == 0 ? 'há ${hours}h' : 'há ${hours}h ${mins}m';
  }

  String get timeSinceReadingLabel => timeSinceReadingLabelAt(DateTime.now());

  /// Never fabricates percentages when only qualitative label exists.
  String get pumpBatteryDisplay {
    if (pumpBatteryLabel != null && pumpBatteryLabel!.isNotEmpty) {
      final trimmed = pumpBatteryLabel!.trim();
      final lower = trimmed.toLowerCase();
      if (lower == 'alta' ||
          lower == 'média' ||
          lower == 'media' ||
          lower == 'baixa' ||
          lower == 'high' ||
          lower == 'medium' ||
          lower == 'low') {
        return trimmed;
      }
      return trimmed;
    }
    if (pumpBatteryPercent != null) {
      return '$pumpBatteryPercent%';
    }
    return '--';
  }

  /// Used ONLY for graphical bar progress (never displayed as fake % text).
  double get pumpBatteryVisualFraction {
    if (pumpBatteryPercent != null) {
      return (pumpBatteryPercent! / 100.0).clamp(0.0, 1.0);
    }
    final lower = (pumpBatteryLabel ?? '').trim().toLowerCase();
    switch (lower) {
      case 'alta':
      case 'high':
        return 0.85;
      case 'média':
      case 'media':
      case 'medium':
        return 0.5;
      case 'baixa':
      case 'low':
        return 0.2;
      default:
        return 0.0;
    }
  }

  PumpTelemetry copyWith({
    int? sgValue,
    bool clearSgValue = false,
    DateTime? sgDateTime,
    String? sgTrend,
    TelemetryOrigin? sgOrigin,
    double? activeInsulin,
    double? reservoirRemaining,
    int? pumpBatteryPercent,
    bool clearPumpBatteryPercent = false,
    String? pumpBatteryLabel,
    String? sensorBatteryLabel,
    String? sensorDaysRemaining,
    int? sensorMinutesLeft,
    String? sensorState,
    String? systemStatusMessage,
    bool? isInsulinSuspended,
    String? suspensionReason,
    bool clearSuspensionReason = false,
    List<SensorAlert>? sensorAlerts,
    List<SgReading>? sgHistory,
    List<MealMarker>? mealMarkers,
    List<BolusMarker>? bolusMarkers,
    List<BgReadingMarker>? bgMarkers,
    List<AutoBasalMarker>? autoBasalMarkers,
    String? dataSource,
    String? rawNotificationSummary,
    String? rawAccessibilitySummary,
    String? errorMessage,
    bool clearError = false,
  }) {
    return PumpTelemetry(
      sgValue: clearSgValue ? null : (sgValue ?? this.sgValue),
      sgDateTime: sgDateTime ?? this.sgDateTime,
      sgTrend: sgTrend ?? this.sgTrend,
      sgOrigin: sgOrigin ?? this.sgOrigin,
      activeInsulin: activeInsulin ?? this.activeInsulin,
      reservoirRemaining: reservoirRemaining ?? this.reservoirRemaining,
      pumpBatteryPercent: clearPumpBatteryPercent
          ? null
          : (pumpBatteryPercent ?? this.pumpBatteryPercent),
      pumpBatteryLabel: pumpBatteryLabel ?? this.pumpBatteryLabel,
      sensorBatteryLabel: sensorBatteryLabel ?? this.sensorBatteryLabel,
      sensorDaysRemaining: sensorDaysRemaining ?? this.sensorDaysRemaining,
      sensorMinutesLeft: sensorMinutesLeft ?? this.sensorMinutesLeft,
      sensorState: sensorState ?? this.sensorState,
      systemStatusMessage: systemStatusMessage ?? this.systemStatusMessage,
      isInsulinSuspended: isInsulinSuspended ?? this.isInsulinSuspended,
      suspensionReason:
          clearSuspensionReason ? null : (suspensionReason ?? this.suspensionReason),
      sensorAlerts: sensorAlerts ?? this.sensorAlerts,
      sgHistory: sgHistory ?? this.sgHistory,
      mealMarkers: mealMarkers ?? this.mealMarkers,
      bolusMarkers: bolusMarkers ?? this.bolusMarkers,
      bgMarkers: bgMarkers ?? this.bgMarkers,
      autoBasalMarkers: autoBasalMarkers ?? this.autoBasalMarkers,
      dataSource: dataSource ?? this.dataSource,
      rawNotificationSummary:
          rawNotificationSummary ?? this.rawNotificationSummary,
      rawAccessibilitySummary:
          rawAccessibilitySummary ?? this.rawAccessibilitySummary,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  Map<String, dynamic> toJson() => {
        if (sgValue != null) 'sgValue': sgValue,
        if (sgDateTime != null)
          'sgDateTime': sgDateTime!.toUtc().toIso8601String(),
        'sgTrend': sgTrend,
        'sgOrigin': sgOrigin.name,
        if (activeInsulin != null) 'activeInsulin': activeInsulin,
        if (reservoirRemaining != null)
          'reservoirRemaining': reservoirRemaining,
        if (pumpBatteryPercent != null)
          'pumpBatteryPercent': pumpBatteryPercent,
        if (pumpBatteryLabel != null) 'pumpBatteryLabel': pumpBatteryLabel,
        if (sensorBatteryLabel != null)
          'sensorBatteryLabel': sensorBatteryLabel,
        if (sensorDaysRemaining != null)
          'sensorDaysRemaining': sensorDaysRemaining,
        if (sensorMinutesLeft != null) 'sensorMinutesLeft': sensorMinutesLeft,
        if (sensorState != null) 'sensorState': sensorState,
        if (systemStatusMessage != null)
          'systemStatusMessage': systemStatusMessage,
        'isInsulinSuspended': isInsulinSuspended,
        if (suspensionReason != null) 'suspensionReason': suspensionReason,
        'sensorAlerts': sensorAlerts.map((e) => e.toJson()).toList(),
        'sgHistory': sgHistory.map((e) => e.toJson()).toList(),
        'mealMarkers': mealMarkers.map((e) => e.toJson()).toList(),
        'bolusMarkers': bolusMarkers.map((e) => e.toJson()).toList(),
        'bgMarkers': bgMarkers.map((e) => e.toJson()).toList(),
        'autoBasalMarkers': autoBasalMarkers.map((e) => e.toJson()).toList(),
        'dataSource': dataSource,
        if (rawNotificationSummary != null)
          'rawNotificationSummary': rawNotificationSummary,
        if (rawAccessibilitySummary != null)
          'rawAccessibilitySummary': rawAccessibilitySummary,
        if (errorMessage != null) 'errorMessage': errorMessage,
      };

  factory PumpTelemetry.fromJson(Map<String, dynamic> json) {
    return PumpTelemetry(
      sgValue: (json['sgValue'] as num?)?.toInt(),
      sgDateTime: json['sgDateTime'] != null
          ? DateTime.tryParse(json['sgDateTime'].toString())
          : null,
      sgTrend: json['sgTrend']?.toString() ?? 'NONE',
      sgOrigin: TelemetryOrigin.fromString(json['sgOrigin']?.toString()),
      activeInsulin: (json['activeInsulin'] as num?)?.toDouble(),
      reservoirRemaining: (json['reservoirRemaining'] as num?)?.toDouble(),
      pumpBatteryPercent: (json['pumpBatteryPercent'] as num?)?.toInt(),
      pumpBatteryLabel: json['pumpBatteryLabel']?.toString(),
      sensorBatteryLabel: json['sensorBatteryLabel']?.toString(),
      sensorDaysRemaining: json['sensorDaysRemaining']?.toString(),
      sensorMinutesLeft: (json['sensorMinutesLeft'] as num?)?.toInt(),
      sensorState: json['sensorState']?.toString(),
      systemStatusMessage: json['systemStatusMessage']?.toString(),
      isInsulinSuspended: json['isInsulinSuspended'] == true,
      suspensionReason: json['suspensionReason']?.toString(),
      sensorAlerts: (json['sensorAlerts'] as List<dynamic>? ?? [])
          .map((e) => SensorAlert.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      sgHistory: (json['sgHistory'] as List<dynamic>? ?? [])
          .map((e) => SgReading.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      mealMarkers: (json['mealMarkers'] as List<dynamic>? ?? [])
          .map((e) => MealMarker.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      bolusMarkers: (json['bolusMarkers'] as List<dynamic>? ?? [])
          .map((e) => BolusMarker.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      bgMarkers: (json['bgMarkers'] as List<dynamic>? ?? [])
          .map((e) =>
              BgReadingMarker.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      autoBasalMarkers: (json['autoBasalMarkers'] as List<dynamic>? ?? [])
          .map((e) =>
              AutoBasalMarker.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList(),
      dataSource: json['dataSource']?.toString() ?? 'A aguardar dados da 780G',
      rawNotificationSummary: json['rawNotificationSummary']?.toString(),
      rawAccessibilitySummary: json['rawAccessibilitySummary']?.toString(),
      errorMessage: json['errorMessage']?.toString(),
    );
  }

  String encode() => jsonEncode(toJson());

  static PumpTelemetry? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      return PumpTelemetry.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return null;
    }
  }
}

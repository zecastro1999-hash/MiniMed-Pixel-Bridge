import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pump_telemetry.dart';
import 'credential_store.dart';

enum CareLinkSessionStatus {
  connected('CareLink ligada'),
  refreshing('A renovar sessão'),
  offline('Sem ligação'),
  reauthRequired('Necessária nova autenticação'),
  xdrip('xDrip+ local'),
  unconfigured('Não configurado');

  final String labelPt;
  const CareLinkSessionStatus(this.labelPt);
}

enum CareLinkAuthErrorKind {
  invalidFormat,
  reauthRequired,
  networkError,
  serverError,
  missingUsername,
}

class CareLinkAuthException implements Exception {
  final CareLinkAuthErrorKind kind;
  final String message;
  final int? statusCode;

  CareLinkAuthException(this.kind, this.message, {this.statusCode});

  @override
  String toString() => message;
}

class CareLinkEndpointConfig {
  final String region;
  final String baseUrlCareLink;
  final String baseUrlCumulus;
  final String tokenUrl;
  final String ssoConfigKey;
  final bool isAuth0;
  final String? ssoClientId;
  final String? ssoScope;

  const CareLinkEndpointConfig({
    required this.region,
    required this.baseUrlCareLink,
    required this.baseUrlCumulus,
    required this.tokenUrl,
    this.ssoConfigKey = 'Auth0SSOConfiguration',
    this.isAuth0 = true,
    this.ssoClientId,
    this.ssoScope,
  });
}

enum CareLinkRefreshReadiness {
  verified('Ativa e verificada'),
  readyToTest('Parâmetros presentes (não testada)'),
  incomplete('Indisponível (campos em falta)'),
  failed('Falha na verificação / Reautenticação'),
  unconfigured('Não configurada');

  final String labelPt;
  const CareLinkRefreshReadiness(this.labelPt);
}

class CareLinkRefreshDiagnostics {
  final CareLinkRefreshReadiness readiness;
  final bool isAuth0Flow;
  final List<String> presentFields;
  final List<String> missingFields;
  final String? clientIdSource;
  final String? tokenUrl;
  final DateTime? lastVerifiedAt;
  final String summaryPt;
  final String detailPt;
  final bool preservedActiveSession;

  const CareLinkRefreshDiagnostics({
    required this.readiness,
    required this.isAuth0Flow,
    this.presentFields = const [],
    this.missingFields = const [],
    this.clientIdSource,
    this.tokenUrl,
    this.lastVerifiedAt,
    required this.summaryPt,
    required this.detailPt,
    this.preservedActiveSession = false,
  });

  bool get isVerified => readiness == CareLinkRefreshReadiness.verified;
}

class CareLinkTokenBundle {
  final String accessToken;
  final String? refreshToken;
  final String? clientId;
  final String? clientSecret;
  final String? magIdentifier;
  final String? scope;
  final String? username;
  final String? country;
  final DateTime? expiresAt;
  final DateTime? lastRefreshedAt;
  final DateTime? lastRefreshVerifiedAt;
  final bool? lastRefreshTestSucceeded;
  final String? lastRefreshTestMessage;
  final bool reauthRequired;

  const CareLinkTokenBundle({
    required this.accessToken,
    this.refreshToken,
    this.clientId,
    this.clientSecret,
    this.magIdentifier,
    this.scope,
    this.username,
    this.country,
    this.expiresAt,
    this.lastRefreshedAt,
    this.lastRefreshVerifiedAt,
    this.lastRefreshTestSucceeded,
    this.lastRefreshTestMessage,
    this.reauthRequired = false,
  });

  bool isExpiredAt(DateTime now) =>
      expiresAt != null && !now.isBefore(expiresAt!);

  bool get isExpired => isExpiredAt(DateTime.now());

  /// Proactive 10-minute (600s) renewal buffer matching `carelink-python-client`.
  bool needsProactiveRefreshAt(
    DateTime now, {
    Duration buffer = const Duration(seconds: 600),
  }) {
    if (expiresAt == null) return false;
    return !now.add(buffer).isBefore(expiresAt!);
  }

  bool get needsProactiveRefresh => needsProactiveRefreshAt(DateTime.now());

  bool get hasRefreshToken =>
      refreshToken != null && refreshToken!.trim().isNotEmpty;

  bool get hasMagCredentials =>
      (magIdentifier != null && magIdentifier!.trim().isNotEmpty) ||
      (clientSecret != null && clientSecret!.trim().isNotEmpty);

  /// True when minimum stored credentials exist to perform `_do_refresh()`
  /// without needing extra parameters. Note: Auth0 flows can also supply a
  /// public `client_id` dynamically via SSO discovery when omitted from JSON.
  bool get canRefresh {
    if (!hasRefreshToken) return false;
    if (hasMagCredentials) {
      return clientId != null &&
          clientId!.trim().isNotEmpty &&
          clientSecret != null &&
          clientSecret!.trim().isNotEmpty &&
          magIdentifier != null &&
          magIdentifier!.trim().isNotEmpty;
    }
    return clientId != null && clientId!.trim().isNotEmpty;
  }

  CareLinkTokenBundle copyWith({
    String? accessToken,
    String? refreshToken,
    String? clientId,
    String? clientSecret,
    String? magIdentifier,
    String? scope,
    String? username,
    String? country,
    DateTime? expiresAt,
    DateTime? lastRefreshedAt,
    DateTime? lastRefreshVerifiedAt,
    bool clearLastRefreshVerifiedAt = false,
    bool? lastRefreshTestSucceeded,
    bool clearLastRefreshTestSucceeded = false,
    String? lastRefreshTestMessage,
    bool clearLastRefreshTestMessage = false,
    bool? reauthRequired,
  }) {
    return CareLinkTokenBundle(
      accessToken: accessToken ?? this.accessToken,
      refreshToken: refreshToken ?? this.refreshToken,
      clientId: clientId ?? this.clientId,
      clientSecret: clientSecret ?? this.clientSecret,
      magIdentifier: magIdentifier ?? this.magIdentifier,
      scope: scope ?? this.scope,
      username: username ?? this.username,
      country: country ?? this.country,
      expiresAt: expiresAt ?? this.expiresAt,
      lastRefreshedAt: lastRefreshedAt ?? this.lastRefreshedAt,
      lastRefreshVerifiedAt: clearLastRefreshVerifiedAt
          ? null
          : (lastRefreshVerifiedAt ?? this.lastRefreshVerifiedAt),
      lastRefreshTestSucceeded: clearLastRefreshTestSucceeded
          ? null
          : (lastRefreshTestSucceeded ?? this.lastRefreshTestSucceeded),
      lastRefreshTestMessage: clearLastRefreshTestMessage
          ? null
          : (lastRefreshTestMessage ?? this.lastRefreshTestMessage),
      reauthRequired: reauthRequired ?? this.reauthRequired,
    );
  }

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        if (refreshToken != null && refreshToken!.isNotEmpty)
          'refresh_token': refreshToken,
        if (clientId != null && clientId!.isNotEmpty) 'client_id': clientId,
        if (clientSecret != null && clientSecret!.isNotEmpty)
          'client_secret': clientSecret,
        if (magIdentifier != null && magIdentifier!.isNotEmpty)
          'mag-identifier': magIdentifier,
        if (scope != null && scope!.isNotEmpty) 'scope': scope,
        if (username != null && username!.isNotEmpty) 'username': username,
        if (country != null && country!.isNotEmpty) 'country': country,
        if (expiresAt != null)
          'expires_at_ms': expiresAt!.toUtc().millisecondsSinceEpoch,
        if (lastRefreshedAt != null)
          'last_refreshed_ms': lastRefreshedAt!.toUtc().millisecondsSinceEpoch,
        if (lastRefreshVerifiedAt != null)
          'last_refresh_verified_ms':
              lastRefreshVerifiedAt!.toUtc().millisecondsSinceEpoch,
        if (lastRefreshTestSucceeded != null)
          'last_refresh_test_ok': lastRefreshTestSucceeded,
        if (lastRefreshTestMessage != null &&
            lastRefreshTestMessage!.isNotEmpty)
          'last_refresh_test_message': lastRefreshTestMessage,
        'reauth_required': reauthRequired,
      };

  factory CareLinkTokenBundle.fromJson(Map<String, dynamic> json) {
    final rawAccess = json['access_token']?.toString() ?? '';
    final jwtClaims = CareLinkService.decodeJwtClaims(rawAccess);

    final expMs = (json['expires_at_ms'] as num?)?.toInt();
    final expiresAt = expMs != null
        ? DateTime.fromMillisecondsSinceEpoch(expMs, isUtc: true)
        : jwtClaims.expiresAt;

    final lastRefMs = (json['last_refreshed_ms'] as num?)?.toInt();
    final lastVerifiedMs = (json['last_refresh_verified_ms'] as num?)?.toInt();

    return CareLinkTokenBundle(
      accessToken: rawAccess,
      refreshToken: _nonEmptyOrNull(json['refresh_token']),
      clientId: _nonEmptyOrNull(json['client_id']),
      clientSecret: _nonEmptyOrNull(json['client_secret']),
      magIdentifier: _nonEmptyOrNull(json['mag-identifier'] ??
          json['mag_identifier'] ??
          json['magIdentifier']),
      scope: _nonEmptyOrNull(json['scope']),
      username: _nonEmptyOrNull(json['username']) ?? jwtClaims.username,
      country: _nonEmptyOrNull(json['country']) ?? jwtClaims.country,
      expiresAt: expiresAt,
      lastRefreshedAt: lastRefMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastRefMs, isUtc: true)
          : null,
      lastRefreshVerifiedAt: lastVerifiedMs != null
          ? DateTime.fromMillisecondsSinceEpoch(lastVerifiedMs, isUtc: true)
          : null,
      lastRefreshTestSucceeded: json['last_refresh_test_ok'] is bool
          ? json['last_refresh_test_ok'] as bool
          : null,
      lastRefreshTestMessage: _nonEmptyOrNull(json['last_refresh_test_message']),
      reauthRequired: json['reauth_required'] == true,
    );
  }

  static String? _nonEmptyOrNull(Object? value) {
    if (value == null) return null;
    final str = value.toString().trim();
    return str.isEmpty ? null : str;
  }
}

class JwtClaims {
  final String? username;
  final String? country;
  final DateTime? expiresAt;

  const JwtClaims({this.username, this.country, this.expiresAt});
}

class CareLinkService {
  static const String careLinkConfigUrl =
      'https://clcloud.minimed.eu/connect/carepartner/v13/discover/android/3.6';
  static const String careLinkEuV13Url =
      'https://clcloud.minimed.eu/connect/carepartner/v13/display/message';
  static const String careLinkEuV11Url =
      'https://clcloud.minimed.eu/connect/carepartner/v11/display/message';
  static const String careLinkEuUrl =
      'https://clcloud.minimed.eu/connect/carepartner/v6/display/message';
  static const String defaultXdripUrl = 'http://127.0.0.1:17580/sgv.json';

  static const String secureKeyTokenBundle = 'carelink_secure_token_bundle_v2';
  static const String prefKeyUsername = 'carelink_username';
  static const String prefKeyPatientId = 'carelink_patient_id';
  static const String prefKeyLegacyAuthToken = 'carelink_auth_token';
  static const String prefKeyUseXdrip = 'use_xdrip_local';
  static const String prefKeyXdripUrl = 'xdrip_local_url';
  static const String prefKeyCachedTelemetry = 'cached_pump_telemetry_json';
  static const String prefKeyCachedRole = 'carelink_cached_role';
  static const String prefKeyLastSessionStatus = 'carelink_session_status';
  static const String prefKeyLastRefreshIso = 'carelink_last_refresh_iso';
  static const String prefKeyLastError = 'carelink_last_sanitized_error';

  static const Duration proactiveRefreshBuffer = Duration(seconds: 600);

  /// Shared single-flight refresh futures keyed by credential store identity so
  /// concurrent callers within the isolate share a single OAuth2 token exchange.
  static final Map<int, Future<CareLinkTokenBundle>> _inFlightRefreshes = {};

  final http.Client _httpClient;
  final CredentialStore _credentialStore;
  final DateTime Function() _nowProvider;
  final Future<SharedPreferences?> Function() _prefsProvider;
  final void Function(CareLinkSessionStatus status)? onStatusChanged;

  CareLinkEndpointConfig? _cachedEndpointConfig;
  DateTime? _endpointCachedAt;

  CareLinkService({
    http.Client? httpClient,
    CredentialStore? credentialStore,
    DateTime Function()? nowProvider,
    Future<SharedPreferences?> Function()? prefsProvider,
    this.onStatusChanged,
  })  : _httpClient = httpClient ?? http.Client(),
        _credentialStore = credentialStore ?? SecureCredentialStore(),
        _nowProvider = nowProvider ?? DateTime.now,
        _prefsProvider = prefsProvider ?? _defaultPrefs;

  static Future<SharedPreferences?> _defaultPrefs() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (_) {
      return null;
    }
  }

  /// Decodes JWT claims safely without logging sensitive token material.
  static JwtClaims decodeJwtClaims(String token) {
    final clean = token.startsWith('Bearer ') ? token.substring(7).trim() : token;
    final parts = clean.split('.');
    if (parts.length < 2) return const JwtClaims();
    try {
      var payloadB64 = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      while (payloadB64.length % 4 != 0) {
        payloadB64 += '=';
      }
      final decodedJson = utf8.decode(base64Decode(payloadB64));
      final payload =
          Map<String, dynamic>.from(jsonDecode(decodedJson) as Map);
      final tokenDetails = payload['token_details'] is Map
          ? Map<String, dynamic>.from(payload['token_details'] as Map)
          : null;
      final username = (tokenDetails?['preferred_username'] ??
              payload['preferred_username'])
          ?.toString()
          .trim();
      final country = tokenDetails?['country']?.toString().trim();
      final exp = (payload['exp'] as num?)?.toInt();
      final expiresAt = exp != null
          ? DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true)
          : null;
      return JwtClaims(
        username: (username != null && username.isNotEmpty) ? username : null,
        country: (country != null && country.isNotEmpty) ? country : null,
        expiresAt: expiresAt,
      );
    } catch (_) {
      return const JwtClaims();
    }
  }

  /// Parses `logindata.json` (exported by `carelink-python-client`) or a raw
  /// Bearer token into [CareLinkTokenBundle], preserving `refresh_token`,
  /// `client_id`, `client_secret` (when provided in the file), `scope`, and
  /// `mag-identifier`.
  static CareLinkTokenBundle? parseLoginDataOrToken(
    String rawInput, {
    DateTime? now,
  }) {
    var trimmed = rawInput.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) return null;

    String accessToken = trimmed;
    String? refreshToken;
    String? clientId;
    String? clientSecret;
    String? magIdentifier;
    String? scope;
    String? username;
    String? country;
    DateTime? expiresAt;

    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decodedRoot = Map<String, dynamic>.from(jsonDecode(trimmed) as Map);
        var obj = decodedRoot;
        // Support wrapped exports (e.g. {"token_data": {...}}) gracefully.
        for (final nestedKey in const ['token_data', 'tokens', 'auth', 'credentials']) {
          final nested = decodedRoot[nestedKey];
          if (obj['access_token'] == null &&
              obj['accessToken'] == null &&
              nested is Map) {
            obj = Map<String, dynamic>.from(nested);
            break;
          }
        }

        accessToken = (obj['access_token'] ?? obj['accessToken'])?.toString().trim() ?? '';
        refreshToken = CareLinkTokenBundle._nonEmptyOrNull(
          obj['refresh_token'] ?? obj['refreshToken'],
        );
        clientId = CareLinkTokenBundle._nonEmptyOrNull(
          obj['client_id'] ?? obj['clientId'],
        );
        clientSecret = CareLinkTokenBundle._nonEmptyOrNull(
          obj['client_secret'] ?? obj['clientSecret'],
        );
        magIdentifier = CareLinkTokenBundle._nonEmptyOrNull(
          obj['mag-identifier'] ??
              obj['mag_identifier'] ??
              obj['magIdentifier'],
        );
        scope = CareLinkTokenBundle._nonEmptyOrNull(obj['scope']);
        username = CareLinkTokenBundle._nonEmptyOrNull(
          obj['username'] ?? obj['preferred_username'],
        );
        country = CareLinkTokenBundle._nonEmptyOrNull(obj['country']);

        final expMs = (obj['expires_at_ms'] as num?)?.toInt();
        final expIn = (obj['expires_in'] as num?)?.toInt();
        final expIso = obj['expires_at']?.toString();
        if (expMs != null) {
          expiresAt = DateTime.fromMillisecondsSinceEpoch(expMs, isUtc: true);
        } else if (expIso != null && expIso.trim().isNotEmpty) {
          expiresAt = DateTime.tryParse(expIso.trim())?.toUtc();
        } else if (expIn != null && expIn > 0) {
          expiresAt = (now ?? DateTime.now()).toUtc().add(
                Duration(seconds: expIn),
              );
        }
      } catch (_) {
        return null;
      }
    }

    if (accessToken.startsWith('Bearer ')) {
      accessToken = accessToken.substring(7).trim();
    }
    if (accessToken.isEmpty) return null;

    final claims = decodeJwtClaims(accessToken);
    return CareLinkTokenBundle(
      accessToken: accessToken,
      refreshToken: refreshToken,
      clientId: clientId,
      clientSecret: clientSecret,
      magIdentifier: magIdentifier,
      scope: scope,
      username: username ?? claims.username,
      country: country ?? claims.country,
      expiresAt: claims.expiresAt ?? expiresAt,
      reauthRequired: false,
    );
  }

  /// Inspects stored or imported credentials WITHOUT leaking any token values,
  /// naming exact missing parameters and distinguishing untested credentials
  /// from an actually verified OAuth2 refresh flow.
  static CareLinkRefreshDiagnostics inspectBundleRefresh(
    CareLinkTokenBundle? bundle, {
    CareLinkEndpointConfig? endpoints,
  }) {
    if (bundle == null || bundle.accessToken.trim().isEmpty) {
      return const CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.unconfigured,
        isAuth0Flow: true,
        summaryPt: 'CareLink não configurada',
        detailPt: 'Importa o ficheiro logindata.json para configurar a ligação.',
      );
    }

    final isAuth0 = endpoints != null
        ? endpoints.isAuth0
        : !bundle.hasMagCredentials;

    final present = <String>['access_token'];
    final missing = <String>[];

    if (bundle.hasRefreshToken) {
      present.add('refresh_token');
    } else {
      missing.add('refresh_token');
    }

    String? clientIdSource;
    if (bundle.clientId != null && bundle.clientId!.trim().isNotEmpty) {
      present.add('client_id');
      clientIdSource = 'logindata.json';
    } else if (isAuth0 &&
        endpoints?.ssoClientId != null &&
        endpoints!.ssoClientId!.trim().isNotEmpty) {
      present.add('client_id (SSO Auth0)');
      clientIdSource = 'Descoberta SSO Auth0';
    } else {
      missing.add('client_id');
    }

    if (isAuth0) {
      if (bundle.scope != null && bundle.scope!.trim().isNotEmpty) {
        present.add('scope');
      }
    } else {
      if (bundle.clientSecret != null &&
          bundle.clientSecret!.trim().isNotEmpty) {
        present.add('client_secret');
      } else {
        missing.add('client_secret');
      }
      if (bundle.magIdentifier != null &&
          bundle.magIdentifier!.trim().isNotEmpty) {
        present.add('mag-identifier');
      } else {
        missing.add('mag-identifier');
      }
      if (bundle.scope != null && bundle.scope!.trim().isNotEmpty) {
        present.add('scope');
      }
    }

    if (bundle.reauthRequired) {
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.failed,
        isAuth0Flow: isAuth0,
        presentFields: present,
        missingFields: missing,
        clientIdSource: clientIdSource,
        tokenUrl: endpoints?.tokenUrl,
        lastVerifiedAt: bundle.lastRefreshVerifiedAt,
        summaryPt: 'Necessária nova autenticação',
        detailPt: bundle.lastRefreshTestMessage ??
            'A sessão foi rejeitada ou expirou sem renovação.',
      );
    }

    if (missing.isNotEmpty) {
      final onlyMissingClientIdOffline = missing.length == 1 &&
          missing.first == 'client_id' &&
          isAuth0 &&
          endpoints == null;
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.incomplete,
        isAuth0Flow: isAuth0,
        presentFields: present,
        missingFields: missing,
        clientIdSource: clientIdSource,
        tokenUrl: endpoints?.tokenUrl,
        lastVerifiedAt: bundle.lastRefreshVerifiedAt,
        summaryPt: 'Indisponível (em falta: ${missing.join(", ")})',
        detailPt: onlyMissingClientIdOffline
            ? 'Falta client_id guardado; toca em "Testar renovação" para tentar obtê-lo via descoberta SSO Auth0 e validar o refresh_token.'
            : 'Campos ausentes nas credenciais guardadas: ${missing.join(", ")}. Importa um logindata.json completo gerado por carelink_carepartner_api_login.py.',
      );
    }

    if (bundle.lastRefreshTestSucceeded == false) {
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.failed,
        isAuth0Flow: isAuth0,
        presentFields: present,
        missingFields: missing,
        clientIdSource: clientIdSource,
        tokenUrl: endpoints?.tokenUrl,
        lastVerifiedAt: bundle.lastRefreshVerifiedAt,
        summaryPt: 'Falha ao testar renovação',
        detailPt: bundle.lastRefreshTestMessage ??
            'O servidor OAuth recusou a renovação no último teste.',
        preservedActiveSession: !bundle.isExpired,
      );
    }

    if (bundle.lastRefreshTestSucceeded == true &&
        bundle.lastRefreshVerifiedAt != null) {
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.verified,
        isAuth0Flow: isAuth0,
        presentFields: present,
        missingFields: missing,
        clientIdSource: clientIdSource,
        tokenUrl: endpoints?.tokenUrl,
        lastVerifiedAt: bundle.lastRefreshVerifiedAt,
        summaryPt: 'Verificada com sucesso',
        detailPt: bundle.lastRefreshTestMessage ??
            'Renovação OAuth2 confirmada com o servidor CareLink.',
      );
    }

    return CareLinkRefreshDiagnostics(
      readiness: CareLinkRefreshReadiness.readyToTest,
      isAuth0Flow: isAuth0,
      presentFields: present,
      missingFields: missing,
      clientIdSource: clientIdSource,
      tokenUrl: endpoints?.tokenUrl,
      summaryPt: 'Parâmetros presentes (não testada)',
      detailPt:
          'Os parâmetros OAuth existem, mas a renovação automática ainda não foi confirmada. Toca em "Testar renovação".',
    );
  }

  /// Redacts tokens and credentials before printing or storing diagnostic text.
  static String sanitizeErrorText(String raw) {
    var clean = raw
        .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*', caseSensitive: false), 'Bearer [REDACTED]')
        .replaceAll(RegExp(r'(access_token|refresh_token|client_secret|mag-identifier)["\s:=]+[^"\s,}]+', caseSensitive: false), r'$1=[REDACTED]')
        .replaceAll(RegExp(r'eyJ[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]*'), '[JWT_REDACTED]');
    if (clean.length > 220) {
      clean = '${clean.substring(0, 220)}...';
    }
    return clean;
  }

  void _requireHttps(Uri uri, {bool allowLoopbackHttp = false}) {
    if (uri.scheme == 'https') return;
    if (allowLoopbackHttp &&
        uri.scheme == 'http' &&
        (uri.host == '127.0.0.1' || uri.host == 'localhost')) {
      return;
    }
    throw CareLinkAuthException(
      CareLinkAuthErrorKind.invalidFormat,
      'Ligação recusada: apenas HTTPS permitido para endpoints CareLink.',
    );
  }

  /// Loads stored CareLink credentials from encrypted storage, performing a
  /// one-time migration if legacy unencrypted SharedPreferences still hold them.
  Future<CareLinkTokenBundle?> loadStoredTokenBundle() async {
    final encryptedRaw = await _credentialStore.read(secureKeyTokenBundle);
    if (encryptedRaw != null && encryptedRaw.trim().isNotEmpty) {
      try {
        final json =
            Map<String, dynamic>.from(jsonDecode(encryptedRaw) as Map);
        final bundle = CareLinkTokenBundle.fromJson(json);
        if (bundle.accessToken.isNotEmpty) {
          return bundle;
        }
      } catch (_) {}
    }

    // Legacy migration from SharedPreferences -> encrypted storage
    final prefs = await _prefsProvider();
    final legacyRaw = prefs?.getString(prefKeyLegacyAuthToken)?.trim();
    if (legacyRaw != null && legacyRaw.isNotEmpty) {
      final migrated = parseLoginDataOrToken(legacyRaw, now: _nowProvider());
      if (migrated != null) {
        await saveTokenBundle(migrated);
      }
      await prefs?.remove(prefKeyLegacyAuthToken);
      return migrated;
    }

    return null;
  }

  Future<void> saveTokenBundle(CareLinkTokenBundle bundle) async {
    await _credentialStore.write(
      secureKeyTokenBundle,
      jsonEncode(bundle.toJson()),
    );
    final prefs = await _prefsProvider();
    if (prefs != null) {
      await prefs.remove(prefKeyLegacyAuthToken);
      if (bundle.username != null && bundle.username!.isNotEmpty) {
        final existingUser = prefs.getString(prefKeyUsername)?.trim() ?? '';
        if (existingUser.isEmpty) {
          await prefs.setString(prefKeyUsername, bundle.username!);
        }
      }
      if (bundle.reauthRequired) {
        await _persistSessionMeta(
          CareLinkSessionStatus.reauthRequired,
          error: 'Necessária nova autenticação na CareLink.',
        );
      } else if (!bundle.isExpired) {
        await _persistSessionMeta(CareLinkSessionStatus.connected, clearError: true);
      }
    }
  }

  Future<CareLinkTokenBundle> saveRawLoginData(
    String rawInput, {
    String? usernameOverride,
  }) async {
    final bundle = parseLoginDataOrToken(rawInput, now: _nowProvider());
    if (bundle == null) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.invalidFormat,
        'Formato inválido para logindata.json ou token OAuth.',
      );
    }
    final updated = (usernameOverride != null &&
            usernameOverride.trim().isNotEmpty)
        ? bundle.copyWith(
            username: usernameOverride.trim(),
            reauthRequired: false,
            clearLastRefreshVerifiedAt: true,
            clearLastRefreshTestSucceeded: true,
            clearLastRefreshTestMessage: true,
          )
        : bundle.copyWith(
            reauthRequired: false,
            clearLastRefreshVerifiedAt: true,
            clearLastRefreshTestSucceeded: true,
            clearLastRefreshTestMessage: true,
          );
    final prefs = await _prefsProvider();
    await prefs?.remove(prefKeyCachedRole);
    await saveTokenBundle(updated);
    return updated;
  }

  Future<void> clearCredentials() async {
    await _credentialStore.delete(secureKeyTokenBundle);
    _cachedEndpointConfig = null;
    _endpointCachedAt = null;
    final prefs = await _prefsProvider();
    if (prefs != null) {
      await prefs.remove(prefKeyLegacyAuthToken);
      await prefs.remove(prefKeyCachedRole);
      await _persistSessionMeta(CareLinkSessionStatus.unconfigured, clearError: true);
    }
  }

  Future<void> _persistSessionMeta(
    CareLinkSessionStatus status, {
    String? error,
    bool clearError = false,
  }) async {
    onStatusChanged?.call(status);
    final prefs = await _prefsProvider();
    if (prefs == null) return;
    await prefs.setString(prefKeyLastSessionStatus, status.name);
    if (status == CareLinkSessionStatus.connected) {
      await prefs.setString(
        prefKeyLastRefreshIso,
        _nowProvider().toUtc().toIso8601String(),
      );
    }
    if (clearError) {
      await prefs.remove(prefKeyLastError);
    } else if (error != null) {
      await prefs.setString(prefKeyLastError, sanitizeErrorText(error));
    }
  }

  Future<CareLinkSessionStatus> getSessionStatus() async {
    final prefs = await _prefsProvider();
    if (prefs?.getBool(prefKeyUseXdrip) == true) {
      return CareLinkSessionStatus.xdrip;
    }

    final bundle = await loadStoredTokenBundle();
    if (bundle == null) {
      return CareLinkSessionStatus.unconfigured;
    }
    if (bundle.reauthRequired) {
      return CareLinkSessionStatus.reauthRequired;
    }
    if (bundle.isExpired && !bundle.hasRefreshToken) {
      return CareLinkSessionStatus.reauthRequired;
    }

    final lastStr = prefs?.getString(prefKeyLastSessionStatus);
    for (final s in CareLinkSessionStatus.values) {
      if (s.name == lastStr) return s;
    }
    return CareLinkSessionStatus.connected;
  }

  /// Evaluates currently stored CareLink credentials for UI diagnostics without
  /// issuing network refresh calls or exposing raw secrets.
  Future<CareLinkRefreshDiagnostics> inspectStoredRefresh() async {
    final bundle = await loadStoredTokenBundle();
    return inspectBundleRefresh(bundle, endpoints: _cachedEndpointConfig);
  }

  /// Safely verifies the CareLink OAuth2 refresh flow end-to-end:
  /// 1. Discovers endpoints and `token_url` from CareLink discovery/SSO config.
  /// 2. Checks whether required OAuth2 fields exist (and resolves Auth0 public
  ///    `client_id` via SSO discovery if omitted in an Auth0 `logindata.json`).
  /// 3. Executes a single-flight POST to `token_url`, immediately persisting rotated
  ///    tokens so a working session is never invalidated unnecessarily.
  Future<CareLinkRefreshDiagnostics> testRefresh() async {
    final bundle = await loadStoredTokenBundle();
    if (bundle == null) {
      return inspectBundleRefresh(null);
    }

    CareLinkEndpointConfig endpoints;
    try {
      endpoints = await discoverEndpoints(
        country: bundle.country,
        forceRefresh: true,
      );
    } catch (e) {
      final safeErr = sanitizeErrorText(e.toString());
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.failed,
        isAuth0Flow: !bundle.hasMagCredentials,
        presentFields: inspectBundleRefresh(bundle).presentFields,
        missingFields: inspectBundleRefresh(bundle).missingFields,
        lastVerifiedAt: bundle.lastRefreshVerifiedAt,
        summaryPt: 'Não foi possível contactar a CareLink SSO',
        detailPt: safeErr,
        preservedActiveSession: !bundle.isExpiredAt(_nowProvider()),
      );
    }

    final preflight = inspectBundleRefresh(bundle, endpoints: endpoints);
    if (preflight.missingFields.isNotEmpty) {
      final msg =
          'Campos em falta para renovação: ${preflight.missingFields.join(", ")}.';
      final updated = bundle.copyWith(
        lastRefreshTestSucceeded: false,
        lastRefreshTestMessage: msg,
        clearLastRefreshVerifiedAt: true,
      );
      await saveTokenBundle(updated);
      return inspectBundleRefresh(updated, endpoints: endpoints);
    }

    try {
      final refreshed = await _refreshTokenSynchronized(
        expectedOldAccessToken: bundle.accessToken,
        force: true,
        preserveActiveSessionOnRefreshError: true,
        forceDiscovery: true,
      );
      return inspectBundleRefresh(refreshed, endpoints: endpoints);
    } catch (e) {
      final latestAfter = await loadStoredTokenBundle() ?? bundle;
      final diag = inspectBundleRefresh(latestAfter, endpoints: endpoints);
      return CareLinkRefreshDiagnostics(
        readiness: CareLinkRefreshReadiness.failed,
        isAuth0Flow: diag.isAuth0Flow,
        presentFields: diag.presentFields,
        missingFields: diag.missingFields,
        clientIdSource: diag.clientIdSource,
        tokenUrl: endpoints.tokenUrl,
        lastVerifiedAt: latestAfter.lastRefreshVerifiedAt,
        summaryPt: diag.summaryPt,
        detailPt: sanitizeErrorText(e.toString()),
        preservedActiveSession: !latestAfter.isExpiredAt(_nowProvider()) &&
            !latestAfter.reauthRequired,
      );
    }
  }

  Future<String?> getLastSessionError() async {
    final prefs = await _prefsProvider();
    return prefs?.getString(prefKeyLastError);
  }

  /// Resolves CareLink discovery & SSO `token_url` following
  /// `carelink_client2.py`'s `_get_config` and `carelink_carepartner_api_login.py`.
  Future<CareLinkEndpointConfig> discoverEndpoints({
    String? country,
    bool forceRefresh = false,
  }) async {
    final now = _nowProvider();
    if (!forceRefresh &&
        _cachedEndpointConfig != null &&
        _endpointCachedAt != null &&
        now.difference(_endpointCachedAt!) < const Duration(hours: 6)) {
      return _cachedEndpointConfig!;
    }

    final discoverUri = Uri.parse(careLinkConfigUrl);
    _requireHttps(discoverUri);

    http.Response cfgResp;
    try {
      cfgResp = await _httpClient
          .get(discoverUri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 10));
    } catch (e) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.networkError,
        'Sem ligação ao servidor de configuração CareLink.',
      );
    }

    if (cfgResp.statusCode != 200) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'Erro ao obter configuração CareLink (HTTP ${cfgResp.statusCode}).',
        statusCode: cfgResp.statusCode,
      );
    }

    final cfgJson = Map<String, dynamic>.from(jsonDecode(cfgResp.body) as Map);
    String region = 'EU';
    final upperCountry = country?.trim().toUpperCase();
    if (upperCountry != null && upperCountry.isNotEmpty) {
      for (final item in (cfgJson['supportedCountries'] as List? ?? [])) {
        if (item is Map && item.containsKey(upperCountry)) {
          final entry =
              Map<String, dynamic>.from(item[upperCountry] as Map);
          final foundRegion = entry['region']?.toString().trim();
          if (foundRegion != null && foundRegion.isNotEmpty) {
            region = foundRegion;
          }
          break;
        }
      }
    }

    Map<String, dynamic>? cpEntry;
    for (final item in (cfgJson['CP'] as List? ?? [])) {
      if (item is Map &&
          item['region']?.toString().toUpperCase() == region.toUpperCase()) {
        cpEntry = Map<String, dynamic>.from(item);
        break;
      }
    }
    if (cpEntry == null) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'Região CareLink "$region" não encontrada na configuração.',
      );
    }

    final baseCareLink = cpEntry['baseUrlCareLink']?.toString() ??
        'https://carelink.minimed.eu/api/carepartner/v2';
    final baseCumulus = cpEntry['baseUrlCumulus']?.toString() ??
        'https://clcloud.minimed.eu/connect/carepartner/v13';
    final ssoKey = cpEntry['UseSSOConfiguration']?.toString() ??
        'Auth0SSOConfiguration';
    final ssoUrl = (cpEntry[ssoKey] ??
            cpEntry['Auth0SSOConfiguration'] ??
            cpEntry['SSOConfiguration'])
        ?.toString();

    if (ssoUrl == null || ssoUrl.isEmpty) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'URL de configuração SSO em falta na resposta CareLink.',
      );
    }

    final ssoUri = Uri.parse(ssoUrl);
    _requireHttps(ssoUri);

    http.Response ssoResp;
    try {
      ssoResp = await _httpClient
          .get(ssoUri, headers: {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.networkError,
        'Sem ligação ao servidor SSO da CareLink.',
      );
    }

    if (ssoResp.statusCode != 200) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'Erro ao obter configuração SSO CareLink (HTTP ${ssoResp.statusCode}).',
        statusCode: ssoResp.statusCode,
      );
    }

    final ssoJson = Map<String, dynamic>.from(jsonDecode(ssoResp.body) as Map);
    final tokenUrl = buildTokenUrlFromSsoConfig(ssoJson);
    final clientMap = ssoJson['client'] is Map
        ? Map<String, dynamic>.from(ssoJson['client'] as Map)
        : (ssoJson['oauth'] is Map &&
                (ssoJson['oauth'] as Map)['client'] is Map)
            ? Map<String, dynamic>.from(
                (ssoJson['oauth'] as Map)['client'] as Map)
            : <String, dynamic>{};
    final ssoClientId = CareLinkTokenBundle._nonEmptyOrNull(
      clientMap['client_id'],
    );
    final ssoScope = CareLinkTokenBundle._nonEmptyOrNull(clientMap['scope']);
    final isAuth0 = ssoKey.toLowerCase().contains('auth0') ||
        (ssoJson['system_endpoints'] is Map && ssoJson['oauth'] == null);

    final resolved = CareLinkEndpointConfig(
      region: region,
      baseUrlCareLink: baseCareLink,
      baseUrlCumulus: baseCumulus,
      tokenUrl: tokenUrl,
      ssoConfigKey: ssoKey,
      isAuth0: isAuth0,
      ssoClientId: ssoClientId,
      ssoScope: ssoScope,
    );
    _cachedEndpointConfig = resolved;
    _endpointCachedAt = now;
    return resolved;
  }

  /// Constructs `token_url` from SSO config JSON matching `carelink_client2.py`:
  /// supports both Auth0 top-level `system_endpoints` and MAG `oauth.system_endpoints`.
  static String buildTokenUrlFromSsoConfig(Map<String, dynamic> ssoConfig) {
    final server = ssoConfig['server'] is Map
        ? Map<String, dynamic>.from(ssoConfig['server'] as Map)
        : <String, dynamic>{};
    final host = server['hostname']?.toString().trim() ?? '';
    final port = (server['port'] as num?)?.toInt() ?? 443;
    final rawPrefix = server['prefix']?.toString().trim() ?? '';
    final cleanPrefix = rawPrefix.replaceAll(RegExp(r'^/+|/+$'), '');

    final sysEndpoints = ssoConfig['system_endpoints'] is Map
        ? Map<String, dynamic>.from(ssoConfig['system_endpoints'] as Map)
        : (ssoConfig['oauth'] is Map &&
                (ssoConfig['oauth'] as Map)['system_endpoints'] is Map)
            ? Map<String, dynamic>.from(
                (ssoConfig['oauth'] as Map)['system_endpoints'] as Map)
            : <String, dynamic>{};

    final tokenPathRaw =
        sysEndpoints['token_endpoint_path']?.toString().trim() ??
            '/oauth/token';
    final tokenPath =
        tokenPathRaw.startsWith('/') ? tokenPathRaw : '/$tokenPathRaw';

    final portSegment = (port > 0 && port != 443) ? ':$port' : '';
    final base = cleanPrefix.isEmpty
        ? 'https://$host$portSegment'
        : 'https://$host$portSegment/$cleanPrefix';
    return '$base$tokenPath';
  }

  /// Ensures a valid non-expired token bundle is returned, refreshing
  /// automatically with a single-flight lock if within the 600s expiry buffer
  /// or when [forceRefresh] is true (e.g., after a `401`/`403` API response).
  Future<CareLinkTokenBundle> ensureValidTokenBundle({
    bool forceRefresh = false,
  }) async {
    final current = await loadStoredTokenBundle();
    if (current == null) {
      await _persistSessionMeta(CareLinkSessionStatus.unconfigured);
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        'CareLink ainda não configurada. Importa o logindata.json.',
      );
    }

    if (current.reauthRequired) {
      await _persistSessionMeta(
        CareLinkSessionStatus.reauthRequired,
        error: 'Necessária nova autenticação na CareLink.',
      );
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        'Necessária nova autenticação na CareLink.',
      );
    }

    final now = _nowProvider();
    final mustRefresh =
        forceRefresh || current.isExpiredAt(now) || current.needsProactiveRefreshAt(now);

    if (!mustRefresh) {
      await _persistSessionMeta(CareLinkSessionStatus.connected, clearError: true);
      return current;
    }

    if (!current.hasRefreshToken) {
      final marked = current.copyWith(
        reauthRequired: true,
        lastRefreshTestSucceeded: false,
        lastRefreshTestMessage: 'Campo ausente: refresh_token.',
      );
      await saveTokenBundle(marked);
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        'Sessão expirada e falta refresh_token válido. Importa o logindata.json completo.',
      );
    }

    return _refreshTokenSynchronized(
      expectedOldAccessToken: current.accessToken,
      force: forceRefresh,
    );
  }

  Future<CareLinkTokenBundle> _refreshTokenSynchronized({
    required String expectedOldAccessToken,
    required bool force,
    bool preserveActiveSessionOnRefreshError = false,
    bool forceDiscovery = false,
  }) async {
    final lockKey = identityHashCode(_credentialStore);
    final existingFuture = _inFlightRefreshes[lockKey];
    if (existingFuture != null) {
      return await existingFuture;
    }

    final completer = Completer<CareLinkTokenBundle>();
    _inFlightRefreshes[lockKey] = completer.future;

    unawaited(() async {
      try {
        final result = await _performRefreshInternal(
          expectedOldAccessToken: expectedOldAccessToken,
          force: force,
          preserveActiveSessionOnRefreshError:
              preserveActiveSessionOnRefreshError,
          forceDiscovery: forceDiscovery,
        );
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      } finally {
        _inFlightRefreshes.remove(lockKey);
      }
    }());

    return await completer.future;
  }

  Future<CareLinkTokenBundle> _performRefreshInternal({
    required String expectedOldAccessToken,
    required bool force,
    bool preserveActiveSessionOnRefreshError = false,
    bool forceDiscovery = false,
  }) async {
    // Re-read storage after acquiring single-flight lock: another isolate or
    // caller might have just finished refreshing the token.
    final latest = await loadStoredTokenBundle();
    if (latest == null) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        'Sessão CareLink não encontrada.',
      );
    }
    if (latest.reauthRequired) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        'Necessária nova autenticação na CareLink.',
      );
    }

    final now = _nowProvider();
    if (!force &&
        latest.accessToken != expectedOldAccessToken &&
        !latest.needsProactiveRefreshAt(now)) {
      await _persistSessionMeta(CareLinkSessionStatus.connected, clearError: true);
      return latest;
    }

    final keepActiveSession =
        preserveActiveSessionOnRefreshError && !latest.isExpiredAt(now);

    if (!keepActiveSession) {
      await _persistSessionMeta(CareLinkSessionStatus.refreshing);
    }

    CareLinkEndpointConfig endpoints;
    try {
      endpoints = await discoverEndpoints(
        country: latest.country,
        forceRefresh: forceDiscovery,
      );
    } catch (e) {
      if (!keepActiveSession) {
        await _persistSessionMeta(
          CareLinkSessionStatus.offline,
          error: e.toString(),
        );
      }
      rethrow;
    }

    final preflight = inspectBundleRefresh(latest, endpoints: endpoints);
    final effectiveClientId =
        latest.clientId ?? (endpoints.isAuth0 ? endpoints.ssoClientId : null);

    if (preflight.missingFields.isNotEmpty ||
        !latest.hasRefreshToken ||
        effectiveClientId == null ||
        effectiveClientId.isEmpty) {
      final missingList = preflight.missingFields.isNotEmpty
          ? preflight.missingFields
          : <String>[
              if (!latest.hasRefreshToken) 'refresh_token',
              if (effectiveClientId == null || effectiveClientId.isEmpty)
                'client_id',
            ];
      final errMsg =
          'Parâmetros OAuth ausentes para renovação: ${missingList.join(", ")}.';
      await saveTokenBundle(
        latest.copyWith(
          reauthRequired: !keepActiveSession,
          lastRefreshTestSucceeded: false,
          lastRefreshTestMessage: errMsg,
          clearLastRefreshVerifiedAt: true,
        ),
      );
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        errMsg,
      );
    }

    final tokenUri = Uri.parse(endpoints.tokenUrl);
    _requireHttps(tokenUri);

    final body = <String, String>{
      'refresh_token': latest.refreshToken!,
      'client_id': effectiveClientId,
      'grant_type': 'refresh_token',
    };
    if (latest.clientSecret != null && latest.clientSecret!.isNotEmpty) {
      body['client_secret'] = latest.clientSecret!;
    }

    final headers = <String, String>{
      'Accept': 'application/json',
      'User-Agent':
          'Dalvik/2.1.0 (Linux; U; Android 15; Pixel 10a Build/AP3A.241005.015)',
      if (latest.magIdentifier != null && latest.magIdentifier!.isNotEmpty)
        'mag-identifier': latest.magIdentifier!,
    };

    http.Response resp;
    try {
      resp = await _httpClient
          .post(tokenUri, headers: headers, body: body)
          .timeout(const Duration(seconds: 15));
    } catch (_) {
      if (!keepActiveSession) {
        await _persistSessionMeta(
          CareLinkSessionStatus.offline,
          error: 'Sem ligação ao tentar renovar a sessão CareLink.',
        );
      }
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.networkError,
        'Sem ligação ao tentar renovar a sessão CareLink.',
      );
    }

    if (resp.statusCode == 200) {
      Map<String, dynamic> newJson;
      try {
        newJson = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
      } catch (_) {
        if (!keepActiveSession) {
          await _persistSessionMeta(
            CareLinkSessionStatus.offline,
            error: 'Resposta inválida ao renovar token CareLink.',
          );
        }
        throw CareLinkAuthException(
          CareLinkAuthErrorKind.serverError,
          'Resposta inválida ao renovar token CareLink.',
          statusCode: resp.statusCode,
        );
      }

      final newAccess = newJson['access_token']?.toString().trim() ?? '';
      if (newAccess.isEmpty) {
        await saveTokenBundle(
          latest.copyWith(
            reauthRequired: !keepActiveSession,
            lastRefreshTestSucceeded: false,
            lastRefreshTestMessage: 'Resposta OAuth sem novo access_token.',
            clearLastRefreshVerifiedAt: true,
          ),
        );
        throw CareLinkAuthException(
          CareLinkAuthErrorKind.reauthRequired,
          'Resposta sem novo token de acesso. Necessária nova autenticação.',
        );
      }

      // Immediately persist rotated refresh_token if returned by server,
      // otherwise retain current refresh_token cleanly.
      final returnedRefresh =
          CareLinkTokenBundle._nonEmptyOrNull(newJson['refresh_token']);
      final newRefresh = returnedRefresh ?? latest.refreshToken;
      final claims = decodeJwtClaims(newAccess);
      final expInSec = (newJson['expires_in'] as num?)?.toInt();
      final newExpiresAt = claims.expiresAt ??
          (expInSec != null && expInSec > 0
              ? _nowProvider().toUtc().add(Duration(seconds: expInSec))
              : latest.expiresAt);
      final verifiedNow = _nowProvider().toUtc();

      final updatedBundle = latest.copyWith(
        accessToken: newAccess,
        refreshToken: newRefresh,
        clientId: effectiveClientId,
        scope: CareLinkTokenBundle._nonEmptyOrNull(newJson['scope']) ??
            latest.scope,
        username: claims.username ?? latest.username,
        country: claims.country ?? latest.country,
        expiresAt: newExpiresAt,
        lastRefreshedAt: verifiedNow,
        lastRefreshVerifiedAt: verifiedNow,
        lastRefreshTestSucceeded: true,
        lastRefreshTestMessage: 'Renovação OAuth2 confirmada com sucesso.',
        reauthRequired: false,
      );

      await saveTokenBundle(updatedBundle);
      await _persistSessionMeta(
        CareLinkSessionStatus.connected,
        clearError: true,
      );
      return updatedBundle;
    }

    // Check permanent OAuth revocation / invalid grant vs transient outage
    String? oauthErrorCode;
    try {
      final errObj = jsonDecode(resp.body);
      if (errObj is Map) {
        final code = errObj['error']?.toString().trim();
        final desc = errObj['error_description']?.toString().trim();
        oauthErrorCode = sanitizeErrorText(
          [
            if (code != null && code.isNotEmpty) code,
            if (desc != null && desc.isNotEmpty) desc,
          ].join(': '),
        );
      }
    } catch (_) {}

    final lowerBody = resp.body.toLowerCase();
    final isPermanentAuthFailure = resp.statusCode == 400 ||
        resp.statusCode == 401 ||
        resp.statusCode == 403 ||
        lowerBody.contains('invalid_grant') ||
        lowerBody.contains('invalid_token') ||
        lowerBody.contains('unauthorized_client') ||
        lowerBody.contains('invalid_client');

    if (isPermanentAuthFailure) {
      final safeReason = (oauthErrorCode != null && oauthErrorCode.isNotEmpty)
          ? 'Servidor recusou renovação (HTTP ${resp.statusCode}: $oauthErrorCode).'
          : 'Servidor recusou renovação (HTTP ${resp.statusCode}).';
      await saveTokenBundle(
        latest.copyWith(
          clientId: effectiveClientId,
          reauthRequired: !keepActiveSession,
          lastRefreshTestSucceeded: false,
          lastRefreshTestMessage: keepActiveSession
              ? '$safeReason Sessão atual mantida até expirar.'
              : safeReason,
          clearLastRefreshVerifiedAt: true,
        ),
      );
      if (!keepActiveSession) {
        await _persistSessionMeta(
          CareLinkSessionStatus.reauthRequired,
          error: '$safeReason Necessária nova autenticação.',
        );
      }
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.reauthRequired,
        keepActiveSession
            ? '$safeReason A sessão atual continua ativa até expirar.'
            : '$safeReason Necessária nova autenticação.',
        statusCode: resp.statusCode,
      );
    }

    if (!keepActiveSession) {
      await _persistSessionMeta(
        CareLinkSessionStatus.offline,
        error: 'Erro temporário CareLink (HTTP ${resp.statusCode}).',
      );
    }
    throw CareLinkAuthException(
      CareLinkAuthErrorKind.serverError,
      'Servidor CareLink temporariamente indisponível (HTTP ${resp.statusCode}).',
      statusCode: resp.statusCode,
    );
  }

  /// Fetches the latest telemetry according to configured source:
  /// 1. Local xDrip+ (`http://127.0.0.1:17580/sgv.json`) if enabled.
  /// 2. CareLink EU Cloud with automatic OAuth2 token refresh & encrypted storage.
  /// 3. Cached real telemetry fallback without ever generating fake values.
  Future<PumpTelemetry> fetchLatestTelemetry({
    bool throwOnError = false,
  }) async {
    final prefs = await _prefsProvider();
    final useXdrip = prefs?.getBool(prefKeyUseXdrip) ?? false;
    final xdripUrl = prefs?.getString(prefKeyXdripUrl) ?? defaultXdripUrl;
    final configuredUsername = (prefs?.getString(prefKeyUsername) ?? '').trim();
    final configuredPatientId =
        (prefs?.getString(prefKeyPatientId) ?? '').trim();

    String? fetchError;
    if (useXdrip) {
      try {
        final telemetry = await fetchFromLocalXdrip(endpointUrl: xdripUrl);
        await cacheTelemetry(telemetry);
        await _persistSessionMeta(CareLinkSessionStatus.xdrip, clearError: true);
        return telemetry;
      } catch (e) {
        fetchError = sanitizeErrorText(e.toString());
        await _persistSessionMeta(CareLinkSessionStatus.offline, error: fetchError);
        if (throwOnError) rethrow;
      }
    } else {
      final storedBundle = await loadStoredTokenBundle();
      if (storedBundle != null) {
        try {
          final telemetry = await fetchFromCareLinkEu(
            usernameOverride:
                configuredUsername.isEmpty ? null : configuredUsername,
            patientIdOverride:
                configuredPatientId.isEmpty ? null : configuredPatientId,
          );
          await cacheTelemetry(telemetry);
          return telemetry;
        } catch (e) {
          fetchError = sanitizeErrorText(e.toString());
          if (e is CareLinkAuthException &&
              e.kind == CareLinkAuthErrorKind.reauthRequired) {
            await _persistSessionMeta(
              CareLinkSessionStatus.reauthRequired,
              error: fetchError,
            );
          } else if (e is CareLinkAuthException &&
              e.kind == CareLinkAuthErrorKind.networkError) {
            await _persistSessionMeta(
              CareLinkSessionStatus.offline,
              error: fetchError,
            );
          }
          if (throwOnError) rethrow;
        }
      } else {
        await _persistSessionMeta(CareLinkSessionStatus.unconfigured);
      }
    }

    final cached = await getCachedTelemetry();
    if (cached != null) {
      return cached.copyWith(
        errorMessage: fetchError,
        clearError: fetchError == null,
      );
    }

    if (fetchError != null) {
      return PumpTelemetry.empty(
        dataSource: useXdrip ? 'xDrip+ offline' : 'CareLink indisponível',
        errorMessage: fetchError,
      );
    }

    return PumpTelemetry.empty(
      dataSource: 'Sensores locais',
    );
  }

  /// Queries CareLink Cloud using encrypted credentials and automatically
  /// refreshes & retries once on `401`/`403` before giving up.
  Future<PumpTelemetry> fetchFromCareLinkEu({
    String? usernameOverride,
    String? patientIdOverride,
  }) async {
    var bundle = await ensureValidTokenBundle(forceRefresh: false);

    final username = (usernameOverride != null && usernameOverride.isNotEmpty)
        ? usernameOverride
        : (bundle.username ?? '');
    if (username.isEmpty) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.missingUsername,
        'Nome de utilizador CareLink em falta.',
      );
    }

    Future<PumpTelemetry> executeFetch(CareLinkTokenBundle activeBundle) async {
      CareLinkEndpointConfig endpoints;
      try {
        endpoints = await discoverEndpoints(country: activeBundle.country);
      } on CareLinkAuthException {
        rethrow;
      }

      final headers = <String, String>{
        'Authorization': 'Bearer ${activeBundle.accessToken}',
        if (activeBundle.magIdentifier != null &&
            activeBundle.magIdentifier!.isNotEmpty)
          'mag-identifier': activeBundle.magIdentifier!,
        'Content-Type': 'application/json; charset=utf-8',
        'Accept': 'application/json',
        'User-Agent':
            'Dalvik/2.1.0 (Linux; U; Android 15; Pixel 10a Build/AP3A.241005.015)',
      };

      final prefs = await _prefsProvider();
      final cachedRole = prefs?.getString(prefKeyCachedRole)?.trim();
      var resolvedPatientId = (patientIdOverride != null &&
              patientIdOverride.trim().isNotEmpty)
          ? patientIdOverride.trim()
          : prefs?.getString(prefKeyPatientId)?.trim();
      var resolvedRole =
          (patientIdOverride != null && patientIdOverride.trim().isNotEmpty)
              ? 'carepartner'
              : (cachedRole != null && cachedRole.isNotEmpty
                  ? cachedRole
                  : 'patient');

      final bool hasCachedRoleAndPatient = cachedRole != null &&
          cachedRole.isNotEmpty &&
          (cachedRole != 'carepartner' ||
              (resolvedPatientId != null && resolvedPatientId.isNotEmpty));

      // Only query /users/me (and /links/patients) when role/patientId is NOT yet
      // cached (e.g. first login or after re-authentication), eliminating a
      // redundant HTTP round-trip on every single telemetry refresh!
      if (!hasCachedRoleAndPatient &&
          (patientIdOverride == null || patientIdOverride.trim().isEmpty)) {
        final usersMeUri = Uri.parse('${endpoints.baseUrlCareLink}/users/me');
        _requireHttps(usersMeUri);
        final meResp = await _httpClient
            .get(usersMeUri, headers: headers)
            .timeout(const Duration(seconds: 10));

        if (meResp.statusCode == 401 || meResp.statusCode == 403) {
          throw CareLinkAuthException(
            CareLinkAuthErrorKind.reauthRequired,
            'Token rejeitado em /users/me (HTTP ${meResp.statusCode}).',
            statusCode: meResp.statusCode,
          );
        }

        if (meResp.statusCode == 200) {
          final meJson =
              Map<String, dynamic>.from(jsonDecode(meResp.body) as Map);
          final roleStr = meJson['role']?.toString() ?? '';
          if (roleStr == 'CARE_PARTNER' || roleStr == 'CARE_PARTNER_OUS') {
            resolvedRole = 'carepartner';
            await prefs?.setString(prefKeyCachedRole, 'carepartner');
            if (resolvedPatientId == null || resolvedPatientId.isEmpty) {
              final patientsUri =
                  Uri.parse('${endpoints.baseUrlCareLink}/links/patients');
              _requireHttps(patientsUri);
              final pResp = await _httpClient
                  .get(patientsUri, headers: headers)
                  .timeout(const Duration(seconds: 10));
              if (pResp.statusCode == 401 || pResp.statusCode == 403) {
                throw CareLinkAuthException(
                  CareLinkAuthErrorKind.reauthRequired,
                  'Token rejeitado em /links/patients.',
                  statusCode: pResp.statusCode,
                );
              }
              if (pResp.statusCode == 200) {
                final pList = jsonDecode(pResp.body) as List;
                if (pList.isNotEmpty && pList.first is Map) {
                  resolvedPatientId = pList.first['username']?.toString();
                  if (resolvedPatientId != null &&
                      resolvedPatientId.isNotEmpty) {
                    await prefs?.setString(prefKeyPatientId, resolvedPatientId);
                  }
                }
              }
            }
          } else {
            resolvedRole = 'patient';
            await prefs?.setString(prefKeyCachedRole, 'patient');
          }
        }
      }

      final bodyPayload = <String, dynamic>{
        'username': username,
        'role': resolvedRole,
        if (resolvedRole == 'carepartner' &&
            resolvedPatientId != null &&
            resolvedPatientId.isNotEmpty)
          'patientId': resolvedPatientId,
      };

      // Primary endpoint: baseUrlCumulus + /display/message (v13 in discover 3.6)
      final primaryUri = Uri.parse('${endpoints.baseUrlCumulus}/display/message');
      _requireHttps(primaryUri);
      var response = await _httpClient
          .post(
            primaryUri,
            headers: headers,
            body: jsonEncode(bodyPayload),
          )
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 404) {
        final fallbackUri = Uri.parse(careLinkEuV11Url);
        response = await _httpClient
            .post(
              fallbackUri,
              headers: headers,
              body: jsonEncode(bodyPayload),
            )
            .timeout(const Duration(seconds: 15));
      }

      if (response.statusCode == 401 || response.statusCode == 403) {
        throw CareLinkAuthException(
          CareLinkAuthErrorKind.reauthRequired,
          'Acesso negado pela CareLink (HTTP ${response.statusCode}).',
          statusCode: response.statusCode,
        );
      }

      if (response.statusCode != 200) {
        throw CareLinkAuthException(
          CareLinkAuthErrorKind.serverError,
          'CareLink HTTP ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }

      final decoded =
          Map<String, dynamic>.from(jsonDecode(response.body) as Map);
      return parseCareLinkMessageJson(decoded);
    }

    try {
      final result = await executeFetch(bundle);
      await _persistSessionMeta(
        CareLinkSessionStatus.connected,
        clearError: true,
      );
      return result;
    } on CareLinkAuthException catch (e) {
      if (e.kind == CareLinkAuthErrorKind.reauthRequired &&
          (e.statusCode == 401 || e.statusCode == 403) &&
          bundle.hasRefreshToken) {
        // Token was rejected server-side despite local exp check -> force refresh & retry once.
        bundle = await ensureValidTokenBundle(forceRefresh: true);
        final retried = await executeFetch(bundle);
        await _persistSessionMeta(
          CareLinkSessionStatus.connected,
          clearError: true,
        );
        return retried;
      }
      rethrow;
    } catch (e) {
      if (e is CareLinkAuthException) rethrow;
      await _persistSessionMeta(
        CareLinkSessionStatus.offline,
        error: 'Sem ligação ao servidor CareLink.',
      );
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.networkError,
        'Sem ligação ao servidor CareLink.',
      );
    }
  }

  static double? _asDouble(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    final str = value.toString().trim().replaceAll(',', '.');
    if (str.isEmpty) return null;
    return double.tryParse(str);
  }

  static int? _asInt(Object? value) {
    if (value == null) return null;
    if (value is num) return value.toInt();
    final d = _asDouble(value);
    return d?.round();
  }

  static DateTime? _parseCareLinkTimestamp(
    Map<String, dynamic> map, {
    DateTime? anchorTime,
  }) {
    for (final key in const [
      'timestamp',
      'dateTime',
      'datetime',
      'displayTime',
      'time',
    ]) {
      final raw = map[key];
      if (raw == null) continue;
      if (raw is num) {
        final v = raw.toInt();
        if (v > 1000000000000) {
          return DateTime.fromMillisecondsSinceEpoch(v, isUtc: true);
        }
        if (v > 1000000000) {
          return DateTime.fromMillisecondsSinceEpoch(v * 1000, isUtc: true);
        }
      } else {
        final str = raw.toString().trim();
        if (str.isEmpty) continue;
        final parsed = DateTime.tryParse(str);
        if (parsed != null) return parsed;
        final asInt = int.tryParse(str);
        if (asInt != null && asInt > 1000000000000) {
          return DateTime.fromMillisecondsSinceEpoch(asInt, isUtc: true);
        }
      }
    }
    final relOffset = _asInt(map['relativeOffset']);
    if (relOffset != null && anchorTime != null && relOffset >= 0) {
      // CareLink v6/v11 uses minutes relative to the 24h window start;
      // CareLink v13 markers may use seconds or milliseconds.
      final windowStart = anchorTime.subtract(const Duration(hours: 24));
      if (relOffset <= 2000) {
        return windowStart.add(Duration(minutes: relOffset));
      } else if (relOffset <= 172800) {
        return windowStart.add(Duration(seconds: relOffset));
      } else {
        return windowStart.add(Duration(milliseconds: relOffset));
      }
    }
    return null;
  }

  /// Flattens CareLink v6/v11/v13 marker structures where payloads may sit
  /// either at top-level or nested inside `data` / `dataValues` / `data.dataValues`.
  static Map<String, dynamic> _flattenCareLinkMarker(
    Map<String, dynamic> marker,
  ) {
    final flat = <String, dynamic>{};
    if (marker['data'] is Map) {
      final dataMap = Map<String, dynamic>.from(marker['data'] as Map);
      flat.addAll(dataMap);
      if (dataMap['dataValues'] is Map) {
        flat.addAll(Map<String, dynamic>.from(dataMap['dataValues'] as Map));
      }
    }
    if (marker['dataValues'] is Map) {
      flat.addAll(Map<String, dynamic>.from(marker['dataValues'] as Map));
    }
    flat.addAll(marker);
    return flat;
  }

  /// Parses the CareLink v6/v11/v13 display/message JSON structure, including
  /// boluses, meals/carbs, manual fingerstick BG readings, sensor warnings, and
  /// strict filtering of sensor-error SG points.
  PumpTelemetry parseCareLinkMessageJson(Map<String, dynamic> rootJson) {
    final now = _nowProvider();
    final Map<String, dynamic> data = rootJson['patientData'] is Map
        ? Map<String, dynamic>.from(rootJson['patientData'] as Map)
        : rootJson;

    final DateTime? anchorTime = _parseCareLinkTimestamp({
      'timestamp': data['lastMedicalDeviceDataUpdateServerTime'] ??
          data['medicalDeviceTimeAsString'] ??
          data['sMedicalDeviceTime'],
    });

    final Map<String, dynamic> lastSgMap = data['lastSG'] is Map
        ? Map<String, dynamic>.from(data['lastSG'] as Map)
        : <String, dynamic>{};

    final String? rootSensorState =
        data['sensorState']?.toString().trim().isNotEmpty == true
            ? data['sensorState'].toString().trim()
            : data['sensorStatus']?.toString().trim();
    final String? lastSgSensorState =
        lastSgMap['sensorState']?.toString().trim().isNotEmpty == true
            ? lastSgMap['sensorState'].toString().trim()
            : rootSensorState;
    final String? systemStatusMessage =
        data['systemStatusMessage']?.toString().trim().isNotEmpty == true
            ? data['systemStatusMessage'].toString().trim()
            : null;

    // Collect sensor alerts & active pump notifications
    final List<SensorAlert> sensorAlerts = [];
    void addAlert(SensorAlert? alert) {
      if (alert == null) return;
      if (sensorAlerts.any((a) => a.code == alert.code)) return;
      sensorAlerts.add(alert);
    }

    final DateTime? lastSgTime =
        _parseCareLinkTimestamp(lastSgMap, anchorTime: anchorTime);

    addAlert(SensorAlert.fromCareLinkCode(
      lastSgSensorState,
      timestamp: lastSgTime ?? anchorTime ?? now,
    ));
    addAlert(SensorAlert.fromCareLinkCode(
      rootSensorState,
      timestamp: anchorTime ?? now,
    ));
    addAlert(SensorAlert.fromCareLinkCode(
      systemStatusMessage,
      timestamp: anchorTime ?? now,
    ));

    if (data['lastAlarm'] is Map) {
      final alarm = Map<String, dynamic>.from(data['lastAlarm'] as Map);
      final alarmActive = alarm['active'] != false;
      if (alarmActive) {
        final alarmTime =
            _parseCareLinkTimestamp(alarm, anchorTime: anchorTime);
        final isRecentAlarm = alarmTime == null ||
            now.difference(alarmTime).abs() <= const Duration(hours: 6);
        if (isRecentAlarm) {
          final alarmCode = (alarm['code'] ??
                  alarm['type'] ??
                  alarm['messageId'] ??
                  alarm['faultId'] ??
                  alarm['referenceGUID'])
              ?.toString();
          addAlert(SensorAlert.fromCareLinkCode(
            alarmCode,
            timestamp: alarmTime ?? now,
          ));
        }
      }
    }

    if (data['notificationHistory'] is Map) {
      final notifHist =
          Map<String, dynamic>.from(data['notificationHistory'] as Map);
      final activeList = notifHist['activeNotifications'];
      if (activeList is List) {
        for (final item in activeList) {
          if (item is! Map) continue;
          final n = Map<String, dynamic>.from(item);
          final nTime = _parseCareLinkTimestamp(n, anchorTime: anchorTime);
          final msgId = (n['messageId'] ?? n['type'] ?? n['faultId'])?.toString();
          addAlert(
            SensorAlert.fromCareLinkCode(msgId, timestamp: nTime ?? now) ??
                SensorAlert.fromNativeText(
                  n['message']?.toString() ?? n['text']?.toString(),
                  timestamp: nTime ?? now,
                ),
          );
        }
      }
    }

    final rawActiveAlerts = data['activeAlerts'] ?? data['alarms'];
    if (rawActiveAlerts is List) {
      for (final item in rawActiveAlerts) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final aTime = _parseCareLinkTimestamp(m, anchorTime: anchorTime);
          final code = (m['messageId'] ?? m['code'] ?? m['type'])?.toString();
          addAlert(
            SensorAlert.fromCareLinkCode(code, timestamp: aTime ?? now) ??
                SensorAlert.fromNativeText(
                  m['message']?.toString(),
                  timestamp: aTime ?? now,
                ),
          );
        } else if (item is String) {
          addAlert(
            SensorAlert.fromCareLinkCode(item, timestamp: now) ??
                SensorAlert.fromNativeText(item, timestamp: now),
          );
        }
      }
    }

    final bool lastSgHasFault =
        SensorAlert.isErrorSensorState(lastSgSensorState) ||
            SensorAlert.isErrorSensorState(rootSensorState);
    final int? rawSg = _asInt(lastSgMap['sg']);
    final int? sgValue = (!lastSgHasFault &&
            rawSg != null &&
            rawSg >= 20 &&
            rawSg <= 600)
        ? rawSg
        : null;
    final DateTime? sgDateTime = sgValue != null ? lastSgTime : null;

    String lastSgTrend = 'NONE';
    if (data['lastSGTrend'] is String) {
      lastSgTrend = (data['lastSGTrend'] as String).toUpperCase();
    } else if (data['lastSGTrend'] is Map) {
      final trendMap = Map<String, dynamic>.from(data['lastSGTrend'] as Map);
      lastSgTrend = (trendMap['trend'] ?? 'NONE').toString().toUpperCase();
    }

    final Map<String, dynamic> activeInsulinMap = data['activeInsulin'] is Map
        ? Map<String, dynamic>.from(data['activeInsulin'] as Map)
        : <String, dynamic>{};
    final double? activeInsulin = _asDouble(activeInsulinMap['amount']);

    final List<MealMarker> mealMarkers = [];
    final List<BolusMarker> bolusMarkers = [];
    final List<BgReadingMarker> bgMarkers = [];
    final List<AutoBasalMarker> autoBasalMarkers = [];

    final rawMarkers =
        data['markers'] ?? data['recentMarkers'] ?? rootJson['markers'];
    final Set<String> seenMarkerTypes = <String>{};
    if (rawMarkers is List) {
      for (final item in rawMarkers) {
        if (item is! Map) continue;
        final rawMarker = Map<String, dynamic>.from(item);
        final marker = _flattenCareLinkMarker(rawMarker);
        final rawType = (marker['type'] ??
                marker['subType'] ??
                marker['kind'] ??
                marker['eventType'] ??
                '')
            .toString()
            .trim()
            .toUpperCase();
        // Strip optional namespace prefixes like "EXTRACTOR/MEAL"
        final type =
            rawType.contains('/') ? rawType.split('/').last.trim() : rawType;
        if (type.isNotEmpty) seenMarkerTypes.add(type);

        final parsedTime =
            _parseCareLinkTimestamp(marker, anchorTime: anchorTime);
        if (parsedTime == null) continue;

        final markerId = (marker['index'] ?? marker['id'])?.toString();

        if (type == 'MEAL' ||
            type == 'CARB' ||
            type == 'CARBS' ||
            type == 'CARBOHYDRATE' ||
            type == 'CARBOHYDRATES' ||
            type == 'FOOD' ||
            type.contains('MEAL') ||
            type.contains('CARB')) {
          final carbs = _asDouble(
                marker['amount'] ??
                    marker['carbInput'] ??
                    marker['bwzCarbInput'] ??
                    marker['carbsInputGrams'] ??
                    marker['carbohydrates'] ??
                    marker['carbs'] ??
                    marker['mealAmount'] ??
                    marker['foodAmount'] ??
                    marker['value'],
              ) ??
              0.0;
          final meal = MealMarker(
            carbsGrams: carbs,
            timestamp: parsedTime,
            origin: TelemetryOrigin.carelink,
            sourceId: markerId,
          );
          if (meal.isValidAt(now)) {
            mealMarkers.add(meal);
          }
        }

        if (type == 'INSULIN' ||
            type == 'BOLUS' ||
            type == 'MEAL_BOLUS' ||
            type == 'CORRECTION_BOLUS' ||
            type == 'DUAL_BOLUS' ||
            type == 'SQUARE_BOLUS' ||
            type == 'NORMAL_BOLUS' ||
            type == 'AUTOCORRECTION' ||
            type == 'AUTO_CORRECTION' ||
            type == 'BOLUS_WIZARD' ||
            type == 'BWZ' ||
            (type.contains('BOLUS') && !type.contains('AUTO_BASAL'))) {
          final double deliveredExtended =
              _asDouble(marker['deliveredExtendedAmount']) ?? 0.0;
          final double deliveredFast =
              _asDouble(marker['deliveredFastAmount']) ?? 0.0;
          final double summedDelivered = deliveredExtended + deliveredFast;
          final double programmedSum =
              (_asDouble(marker['programmedFastAmount']) ?? 0.0) +
                  (_asDouble(marker['programmedExtendedAmount']) ?? 0.0);
          final double fallbackAmount = _asDouble(
                marker['deliveredAmount'] ??
                    marker['bolusAmount'] ??
                    marker['insulinAmount'] ??
                    marker['amount'] ??
                    marker['value'],
              ) ??
              0.0;
          final double insulinAmount = summedDelivered > 0
              ? summedDelivered
              : (fallbackAmount > 0 ? fallbackAmount : programmedSum);
          final activationType = (marker['activationType'] ??
                  marker['bolusType'] ??
                  marker['subType'] ??
                  type)
              .toString();
          final bolus = BolusMarker(
            insulinUnits: insulinAmount,
            timestamp: parsedTime,
            bolusType: activationType,
            origin: TelemetryOrigin.carelink,
            sourceId: markerId,
          );
          if (bolus.isValidAt(now)) {
            bolusMarkers.add(bolus);
          }

          // Some CareLink bolus/wizard records also embed carbInput inline.
          final embeddedCarbs = _asDouble(
                marker['carbInput'] ??
                    marker['bwzCarbInput'] ??
                    marker['carbsInputGrams'] ??
                    marker['carbohydrates'] ??
                    marker['carbs'] ??
                    marker['mealAmount'],
              ) ??
              0.0;
          if (embeddedCarbs > 0) {
            final embeddedMeal = MealMarker(
              carbsGrams: embeddedCarbs,
              timestamp: parsedTime,
              origin: TelemetryOrigin.carelink,
              sourceId: markerId != null ? '${markerId}_carbs' : null,
            );
            if (embeddedMeal.isValidAt(now) &&
                !mealMarkers.any((m) =>
                    (m.carbsGrams - embeddedCarbs).abs() < 0.5 &&
                    m.timestamp.difference(parsedTime).inMinutes.abs() <= 2)) {
              mealMarkers.add(embeddedMeal);
            }
          }
        } else if (type == 'BG_READING' ||
            type == 'CALIBRATION' ||
            type == 'BG' ||
            type == 'FINGERSTICK' ||
            type == 'METER_BG' ||
            type == 'BLOOD_GLUCOSE' ||
            type == 'MANUAL_BG' ||
            type == 'SMBG' ||
            type.contains('BG_READING') ||
            type.contains('CALIBRAT')) {
          final rawVal = _asDouble(
            marker['value'] ??
                marker['bg'] ??
                marker['bgValue'] ??
                marker['bgInput'] ??
                marker['amount'] ??
                marker['sg'],
          );
          if (rawVal != null && rawVal > 0) {
            final unitStr =
                (marker['unit'] ?? marker['bgUnits'] ?? '').toString().toLowerCase();
            final int mgDl =
                (unitStr.contains('mmol') || (rawVal > 0 && rawVal < 25))
                    ? (rawVal * 18.0182).round()
                    : rawVal.round();
            final bgMarker = BgReadingMarker(
              bgValue: mgDl,
              timestamp: parsedTime,
              isCalibration: type.contains('CALIBRAT') ||
                  marker['calibrationSuccess'] != null,
              origin: TelemetryOrigin.carelink,
              sourceId: markerId,
            );
            if (bgMarker.isValidAt(now)) {
              bgMarkers.add(bgMarker);
            }
          }
        } else if (type == 'AUTO_BASAL_DELIVERY') {
          final double bolusAmount = _asDouble(
                marker['bolusAmount'] ??
                    marker['deliveredAmount'] ??
                    marker['amount'],
              ) ??
              0.0;
          final ab = AutoBasalMarker(
            bolusAmount: bolusAmount,
            timestamp: parsedTime,
          );
          if (ab.isValidAt(now)) {
            autoBasalMarkers.add(ab);
          }
        }
      }
    }

    debugPrint(
      'CareLink parse: sgs=${data['sgs'] is List ? (data['sgs'] as List).length : 0} '
      'rawMarkers=${rawMarkers is List ? rawMarkers.length : 0} '
      'meals=${mealMarkers.length} boluses=${bolusMarkers.length} '
      'bgs=${bgMarkers.length} autoBasals=${autoBasalMarkers.length} '
      'types=${seenMarkerTypes.take(6).join(",")}',
    );

    // Fallback check for standalone lastBG / lastBolus fields in CareLink JSON
    if (data['lastBG'] is Map) {
      final lastBgMap = Map<String, dynamic>.from(data['lastBG'] as Map);
      final rawVal = _asDouble(lastBgMap['value'] ?? lastBgMap['bg']);
      final dt = _parseCareLinkTimestamp(lastBgMap, anchorTime: anchorTime);
      if (rawVal != null && rawVal > 0 && dt != null) {
        final mgDl = rawVal < 25 ? (rawVal * 18.0182).round() : rawVal.round();
        final bg = BgReadingMarker(
          bgValue: mgDl,
          timestamp: dt,
          origin: TelemetryOrigin.carelink,
        );
        if (bg.isValidAt(now) &&
            !bgMarkers.any((b) =>
                (b.bgValue - mgDl).abs() <= 1 &&
                b.timestamp.difference(dt).inMinutes.abs() <= 2)) {
          bgMarkers.add(bg);
        }
      }
    }

    final Map<String, dynamic> deviceInfo =
        data['medicalDeviceInformation'] is Map
            ? Map<String, dynamic>.from(data['medicalDeviceInformation'] as Map)
            : <String, dynamic>{};

    final double? rawReservoirUnits = _asDouble(
      deviceInfo['reservoirRemainingUnits'] ??
          deviceInfo['reservoirAmount'] ??
          data['reservoirRemainingUnits'] ??
          data['reservoirAmount'],
    );
    final double? reservoirUnits =
        (rawReservoirUnits != null && rawReservoirUnits > 0)
            ? rawReservoirUnits
            : null;

    final int? pumpBattery = _asInt(
      deviceInfo['pumpBatteryLevel'] ??
          deviceInfo['deviceBatteryLevel'] ??
          deviceInfo['batteryLevelPercent'] ??
          deviceInfo['medicalDeviceBatteryLevelPercent'] ??
          data['medicalDeviceBatteryLevelPercent'] ??
          data['conduitBatteryLevel'],
    )?.clamp(0, 100);

    final int? sensorMinutesLeft = _asInt(
      data['sensorDurationMinutes'] ?? deviceInfo['sensorDurationMinutes'],
    );
    if (sensorMinutesLeft != null) {
      if (sensorMinutesLeft <= 0) {
        addAlert(SensorAlert(
          code: 'CHANGE_SENSOR',
          titlePt: 'Mudar sensor',
          messagePt: 'Tempo útil do sensor terminado. Substitui o sensor.',
          severity: SensorAlertSeverity.critical,
          invalidatesCurrentSg: false,
          timestamp: now,
        ));
      } else if (sensorMinutesLeft <= 720) {
        final hrs = (sensorMinutesLeft / 60).ceil();
        addAlert(SensorAlert(
          code: 'SENSOR_EXPIRING_SOON',
          titlePt: 'Sensor termina em ~${hrs}h',
          messagePt: 'Prepara a substituição do sensor nas próximas horas.',
          severity: SensorAlertSeverity.info,
          invalidatesCurrentSg: false,
          timestamp: now,
        ));
      }
    }

    final List<SgReading> sgHistory = [];
    final rawSgs = data['sgs'];
    if (rawSgs is List) {
      for (final item in rawSgs) {
        if (item is! Map) continue;
        final sgEntry = Map<String, dynamic>.from(item);
        final entryState = sgEntry['sensorState']?.toString().trim();
        // Exclude any sensor error / updating / warmup / invalid points completely!
        if (SensorAlert.isErrorSensorState(entryState)) {
          continue;
        }
        final val = _asInt(sgEntry['sg']) ?? 0;
        if (val < 20 || val > 600) continue;
        final dt = _parseCareLinkTimestamp(sgEntry, anchorTime: anchorTime);
        if (dt != null) {
          final reading = SgReading(
            sg: val,
            timestamp: dt,
            origin: TelemetryOrigin.carelink,
            sourceId: sgEntry['version']?.toString(),
            sensorState: entryState,
          );
          if (reading.isValidAt(now)) {
            sgHistory.add(reading);
          }
        }
      }
    }

    sgHistory.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    // Only fall back to sgHistory.last when there is NO active sensor fault
    // invalidating the current reading!
    final bool currentSensorInvalidated = lastSgHasFault ||
        sensorAlerts.any((a) => a.invalidatesCurrentSg);

    final resolvedSg = currentSensorInvalidated
        ? null
        : (sgValue ?? (sgHistory.isNotEmpty ? sgHistory.last.sg : null));
    final resolvedDateTime = currentSensorInvalidated
        ? null
        : (sgDateTime ??
            (sgHistory.isNotEmpty ? sgHistory.last.timestamp : null));

    if (resolvedSg != null && resolvedDateTime != null) {
      final candidate = SgReading(
        sg: resolvedSg,
        timestamp: resolvedDateTime,
        origin: TelemetryOrigin.carelink,
        sensorState: lastSgSensorState,
      );
      if (candidate.isValidAt(now) &&
          !sgHistory.any(
            (r) => r.timestamp.difference(resolvedDateTime).inSeconds.abs() < 30,
          )) {
        sgHistory.add(candidate);
      }
    }
    sgHistory.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    // Detect whether the 780G pump / SmartGuard has already suspended insulin delivery
    final therapyState = data['therapyAlgorithmState'] is Map
        ? Map<String, dynamic>.from(data['therapyAlgorithmState'] as Map)
        : <String, dynamic>{};
    final basalMap = data['basal'] is Map
        ? Map<String, dynamic>.from(data['basal'] as Map)
        : <String, dynamic>{};
    final upperSys = (systemStatusMessage ?? '').toUpperCase();
    final bool isSuspended = data['pumpSuspended'] == true ||
        therapyState['pumpSuspended'] == true ||
        basalMap['suspended'] == true ||
        upperSys.contains('SUSPEND') ||
        upperSys.contains('NO_DELIVERY') ||
        sensorAlerts.any((a) => a.code.toUpperCase().contains('SUSPEND'));
    final String? suspensionReason = !isSuspended
        ? null
        : (upperSys.contains('SUSPENDED_ON_LOW')
            ? 'Suspensão por baixa (SmartGuard)'
            : (upperSys.contains('SUSPENDED_BEFORE_LOW')
                ? 'Suspensão antes de baixa (SmartGuard)'
                : (upperSys.contains('NO_DELIVERY')
                    ? 'Sem administração de insulina'
                    : 'Insulina suspensa pela bomba')));

    return PumpTelemetry(
      sgValue: resolvedSg,
      sgDateTime: resolvedDateTime,
      sgTrend: resolvedSg != null ? lastSgTrend : 'NONE',
      sgOrigin: TelemetryOrigin.carelink,
      activeInsulin: activeInsulin,
      reservoirRemaining: reservoirUnits,
      pumpBatteryPercent: pumpBattery,
      pumpBatteryLabel: pumpBattery != null ? '$pumpBattery%' : null,
      sensorMinutesLeft: sensorMinutesLeft,
      sensorState: lastSgSensorState ?? rootSensorState,
      systemStatusMessage: systemStatusMessage,
      isInsulinSuspended: isSuspended,
      suspensionReason: suspensionReason,
      sensorAlerts: sensorAlerts,
      sgHistory: sgHistory,
      mealMarkers: mealMarkers,
      bolusMarkers: bolusMarkers,
      bgMarkers: bgMarkers,
      autoBasalMarkers: autoBasalMarkers,
      dataSource: 'CareLink EU',
    );
  }

  /// Queries the local xDrip+ endpoint (`http://127.0.0.1:17580/sgv.json`).
  Future<PumpTelemetry> fetchFromLocalXdrip({
    String endpointUrl = defaultXdripUrl,
  }) async {
    final uri = Uri.parse(
      endpointUrl.contains('?') ? endpointUrl : '$endpointUrl?count=288',
    );
    _requireHttps(uri, allowLoopbackHttp: true);

    final response = await _httpClient
        .get(uri, headers: {'Accept': 'application/json'})
        .timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'xDrip+ local HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(response.body);
    if (decoded is Map) {
      return parseCareLinkMessageJson(Map<String, dynamic>.from(decoded));
    }
    if (decoded is! List || decoded.isEmpty) {
      throw CareLinkAuthException(
        CareLinkAuthErrorKind.serverError,
        'xDrip+ local sem leituras disponíveis',
      );
    }

    final now = _nowProvider();
    final List<SgReading> history = [];
    final List<MealMarker> meals = [];
    final List<BolusMarker> boluses = [];

    double? latestIob;
    double? reservoir;
    int? pumpBattery;
    String latestTrend = 'NONE';
    int? latestSg;
    DateTime? latestTime;

    for (int i = 0; i < decoded.length; i++) {
      final raw = decoded[i];
      if (raw is! Map) continue;
      final entry = Map<String, dynamic>.from(raw);
      final sgv = (entry['sgv'] as num?)?.toInt() ?? 0;
      final epochMs = (entry['date'] as num?)?.toInt();
      if (epochMs == null) continue;
      final dt = DateTime.fromMillisecondsSinceEpoch(epochMs, isUtc: true);

      final reading = SgReading(
        sg: sgv,
        timestamp: dt,
        origin: TelemetryOrigin.xdrip,
      );
      if (reading.isValidAt(now)) {
        history.add(reading);
      }

      if (i == 0) {
        if (reading.isValidAt(now)) latestSg = sgv;
        latestTime = dt;
        latestTrend = _mapXdripDirectionToCareLinkTrend(
          entry['direction']?.toString(),
        );
        latestIob = (entry['iob'] as num?)?.toDouble();
        reservoir = (entry['reservoir'] as num?)?.toDouble();
        final rawBatt =
            (entry['uploaderBattery'] ?? entry['pumpBattery']) as num?;
        pumpBattery = rawBatt?.toInt().clamp(0, 100);

        final cob = (entry['cob'] as num?)?.toDouble() ?? 0.0;
        if (cob > 0) {
          meals.add(
            MealMarker(
              carbsGrams: cob,
              timestamp: dt,
              origin: TelemetryOrigin.xdrip,
            ),
          );
        }
      }
    }

    history.sort((a, b) => a.timestamp.compareTo(b.timestamp));

    return PumpTelemetry(
      sgValue: latestSg,
      sgDateTime: latestTime,
      sgTrend: latestTrend,
      sgOrigin: TelemetryOrigin.xdrip,
      activeInsulin: latestIob,
      reservoirRemaining: reservoir,
      pumpBatteryPercent: pumpBattery,
      pumpBatteryLabel: pumpBattery != null ? '$pumpBattery%' : null,
      sgHistory: history,
      mealMarkers: meals,
      bolusMarkers: boluses,
      dataSource: 'xDrip+ Local',
    );
  }

  String _mapXdripDirectionToCareLinkTrend(String? direction) {
    switch (direction) {
      case 'DoubleUp':
      case 'TripleUp':
        return 'UP_DOUBLE';
      case 'SingleUp':
      case 'FortyFiveUp':
        return 'UP';
      case 'SingleDown':
      case 'FortyFiveDown':
        return 'DOWN';
      case 'DoubleDown':
      case 'TripleDown':
        return 'DOWN_DOUBLE';
      case 'Flat':
      default:
        return 'NONE';
    }
  }

  Future<void> cacheTelemetry(PumpTelemetry telemetry) async {
    try {
      final prefs = await _prefsProvider();
      // Keep only the latest 24h (max 320 points) inside cached_pump_telemetry_json
      // because the full 30-day history is persisted separately in TelemetryHistoryStore.
      // This shrinks FlutterSharedPreferences.xml from ~3.1 MB down to ~220 KB!
      final compactSg = telemetry.sgHistory.length > 320
          ? telemetry.sgHistory.sublist(telemetry.sgHistory.length - 320)
          : telemetry.sgHistory;
      final compactMeals = telemetry.mealMarkers.length > 60
          ? telemetry.mealMarkers.sublist(telemetry.mealMarkers.length - 60)
          : telemetry.mealMarkers;
      final compactBoluses = telemetry.bolusMarkers.length > 100
          ? telemetry.bolusMarkers.sublist(telemetry.bolusMarkers.length - 100)
          : telemetry.bolusMarkers;
      final compactBgs = telemetry.bgMarkers.length > 60
          ? telemetry.bgMarkers.sublist(telemetry.bgMarkers.length - 60)
          : telemetry.bgMarkers;
      final compactAutoBasals = telemetry.autoBasalMarkers.length > 120
          ? telemetry.autoBasalMarkers
              .sublist(telemetry.autoBasalMarkers.length - 120)
          : telemetry.autoBasalMarkers;
      final compact = telemetry.copyWith(
        sgHistory: compactSg,
        mealMarkers: compactMeals,
        bolusMarkers: compactBoluses,
        bgMarkers: compactBgs,
        autoBasalMarkers: compactAutoBasals,
      );
      await prefs?.setString(prefKeyCachedTelemetry, compact.encode());
    } catch (e) {
      debugPrint('CareLinkService.cacheTelemetry warning: ${e.runtimeType}');
    }
  }

  Future<PumpTelemetry?> getCachedTelemetry() async {
    try {
      final prefs = await _prefsProvider();
      final raw = prefs?.getString(prefKeyCachedTelemetry);
      return PumpTelemetry.decode(raw);
    } catch (e) {
      debugPrint('CareLinkService.getCachedTelemetry warning: ${e.runtimeType}');
      return null;
    }
  }
}

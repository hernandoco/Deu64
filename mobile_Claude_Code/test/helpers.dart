// Utilidades compartidas por los tests de pantallas.
//
// En los tests de Flutter toda petición HTTP responde 400, así que ApiClient
// siempre cae a la copia guardada en SharedPreferences. Los tests aprovechan
// eso: guardan datos de prueba en esa caché y las pantallas los cargan como
// si vinieran del backend.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mobile/api.dart';
import 'package:mobile/auth/auth_token.dart';
import 'package:mobile/services/auth_service.dart';
import 'package:mobile/theme/app_theme.dart';

const kTestTopicId = 'tema-prueba';

/// Claves de caché que usa ApiClient (lib/api.dart).
String questionsCacheKey(String topicId) => 'cache_questions_v1_$topicId';
const kPrayerCacheKey = 'cache_prayer_v1';
const kChallengeCacheKey = 'cache_challenge_v1';

/// Deja la caché con [values] (JSON ya codificado) y nada más.
void seedCache(Map<String, Object> values) {
  SharedPreferences.setMockInitialValues(values);
}

Map<String, Object> questionsCache(List<Map<String, dynamic>> questions) => {
  questionsCacheKey(kTestTopicId): jsonEncode({
    'topicId': kTestTopicId,
    'questions': questions,
  }),
};

Map<String, dynamic> question(
  int index,
  String text,
  List<(String, bool)> options, {
  String recommendation = '',
}) => {
  'index': index,
  'question': text,
  'recommendation': recommendation,
  'options': [
    for (final (t, ok) in options) {'text': t, 'isCorrect': ok},
  ],
};

/// Dos preguntas: la correcta de la 1 es "Moisés" y la de la 2 es "Siete".
final kTwoQuestions = [
  question(1, '¿Quién guió al pueblo?', [
    ('Moisés', true),
    ('Faraón', false),
  ], recommendation: 'Piensa en la historia de hoy'),
  question(2, '¿Cuántos días tiene la semana?', [
    ('Cinco', false),
    ('Siete', true),
  ]),
];

/// Monta [screen] dentro de una app con el tema real de Deu64.
Future<void> pumpScreen(WidgetTester tester, Widget screen) {
  return tester.pumpWidget(MaterialApp(theme: buildKidsTheme(), home: screen));
}

/// Espera a que termine la carga (desaparece el indicador de progreso).
///
/// No se usa pumpAndSettle mientras carga porque el indicador gira sin fin.
/// [step]: tiempo que avanza en cada vuelta. Hace falta cuando, mientras
/// carga, hay una animación que debe terminar (p. ej. el cambio de pantalla).
Future<void> waitForLoad(
  WidgetTester tester, {
  Duration step = Duration.zero,
}) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(step);
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
      await tester.pumpAndSettle();
      return;
    }
  }
  fail('La pantalla siguió cargando');
}

/// Caché falsa: la caché real necesita carpetas del teléfono (path_provider)
/// que no existen en los tests.
class FakeCacheManager extends Fake implements BaseCacheManager {
  /// true: la descarga falla. false: se queda cargando para siempre.
  final bool fails;
  final _pending = <StreamController<FileResponse>>[];

  /// URLs que se pidieron precargar (getFileFromCache/downloadFile).
  final precached = <String>[];

  FakeCacheManager({required this.fails});

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    if (fails) return Stream.error(Exception('Sin red: $url'));
    final c = StreamController<FileResponse>();
    _pending.add(c);
    return c.stream;
  }

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    precached.add(key);
    return null; // nada guardado todavía
  }

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) => Future.error(Exception('Sin red: $url'));

  void closePending() {
    for (final c in _pending) {
      c.close();
    }
  }
}

AuthorizationTokenResponse tokens() => AuthorizationTokenResponse(
  'access-token',
  'refresh-token',
  null,
  'id-token',
  'Bearer',
  const ['openid'],
  null,
  null,
);

/// JWT de mentira con [claims] (la app no valida la firma, solo lo lee).
String fakeJwt(Map<String, Object> claims) {
  String part(Object o) =>
      base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
  return '${part({'alg': 'none'})}.${part(claims)}.firma';
}

/// Almacenamiento del refresh token en memoria: el real (flutter_secure_storage)
/// necesita el teléfono.
class MemoryTokenStorage extends TokenStorage {
  MemoryTokenStorage([this.refreshToken]);

  String? refreshToken;

  @override
  Future<void> saveRefreshToken(String token) async => refreshToken = token;

  @override
  Future<String?> readRefreshToken() async => refreshToken;

  @override
  Future<void> clear() async => refreshToken = null;
}

/// AuthService falso: cada login espera a que el test lo complete.
/// [hasSession]: true simula una sesión guardada (se entra sin login).
class FakeAuthService extends AuthService {
  FakeAuthService({this.hasSession = false})
    : super(tokenStorage: MemoryTokenStorage());

  bool hasSession;
  int calls = 0;
  int logoutCalls = 0;
  Completer<AuthorizationTokenResponse?> _pending = Completer();

  /// Usuario de la sesión falsa.
  @override
  String? get email => hasSession ? 'ana@example.com' : null;

  @override
  String? get userId => hasSession ? 'sub-prueba' : null;

  @override
  Future<bool> restoreSession() async => hasSession;

  @override
  Future<String?> validAccessToken() async =>
      hasSession ? 'access-token' : null;

  @override
  Future<void> logout() async {
    logoutCalls++;
    hasSession = false;
  }

  @override
  Future<AuthorizationTokenResponse?> login() {
    calls++;
    _pending = Completer();
    return _pending.future;
  }

  void succeed(AuthorizationTokenResponse r) {
    hasSession = true;
    _pending.complete(r);
  }
  void cancel() => _pending.complete(null);
  void fail(Object error) => _pending.completeError(error);
}

/// Backend falso para el registro: atiende /api/v1/perfil y /api/v1/paises.
/// Las demás rutas responden 400, como cualquier petición en los tests, así
/// que el resto de la app sigue usando la caché.
class FakeBackend {
  FakeBackend({this.profileStatus = 200});

  /// Respuesta de GET /perfil: 200 (ya registrado) o 404 (usuario nuevo).
  int profileStatus;

  /// true: /perfil no responde (sin red).
  bool offline = false;

  /// Respuesta de PUT /perfil (null = 200 con el perfil guardado).
  http.Response? saveResponse;

  /// true: /paises falla.
  bool countriesFail = false;

  final requests = <http.Request>[];

  /// Cuerpos de los PUT /perfil recibidos.
  final saved = <Map<String, dynamic>>[];

  late final ApiClient api = ApiClient(client: MockClient(_handle));

  static const countries = [
    {'code': 'AR', 'name': 'Argentina'},
    {'code': 'CO', 'name': 'Colombia'},
    {'code': 'PE', 'name': 'Perú'},
  ];

  Map<String, dynamic> _profile([Map<String, dynamic>? form]) => {
    'email': 'ana@example.com',
    'firstName': form?['firstName'] ?? 'Ana',
    'lastName': form?['lastName'] ?? '',
    'countryCode': form?['countryCode'] ?? 'CO',
    'usageTime': form?['usageTime'] ?? '20:00',
    'timeZone': form?['timeZone'] ?? 'America/Bogota',
    'language': 'es',
    'termsVersion': '2026-12-v1',
    'termsAcceptedAt': '2026-12-12T10:00:00Z',
    'adultConfirmedAt': '2026-12-12T10:00:00Z',
  };

  static http.Response json(int status, Object body) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Future<http.Response> _handle(http.Request req) async {
    requests.add(req);
    switch ((req.method, req.url.path)) {
      case ('GET', '/api/v1/perfil'):
        if (offline) throw http.ClientException('sin red');
        return profileStatus == 200
            ? json(200, _profile())
            : json(profileStatus, {'error': 'profile_not_found'});
      case ('PUT', '/api/v1/perfil'):
        if (offline) throw http.ClientException('sin red');
        final form = jsonDecode(req.body) as Map<String, dynamic>;
        saved.add(form);
        final r = saveResponse;
        if (r != null) return r;
        profileStatus = 200;
        return json(200, _profile(form));
      case ('GET', '/api/v1/paises'):
        return countriesFail
            ? json(500, {'error': 'database_error'})
            : json(200, {'language': 'es', 'countries': countries});
      default:
        return http.Response('', 400);
    }
  }
}

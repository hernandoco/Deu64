import 'package:flutter/material.dart';
import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mobile/config/auth_config.dart';
import 'package:mobile/pages/login_page.dart';
import 'package:mobile/services/auth_service.dart';

import '../helpers.dart';

FlutterAppAuthPlatformErrorDetails errorDetails() =>
    FlutterAppAuthPlatformErrorDetails(error: 'invalid_client');

/// Cliente de AppAuth falso para probar AuthService sin Cognito.
class FakeAppAuth extends Fake implements FlutterAppAuth {
  FakeAppAuth(this.onAuthorize, {this.onToken, this.onEndSession});

  final Future<AuthorizationTokenResponse> Function(AuthorizationTokenRequest)
  onAuthorize;
  final Future<TokenResponse> Function(TokenRequest)? onToken;
  final Future<EndSessionResponse> Function(EndSessionRequest)? onEndSession;
  AuthorizationTokenRequest? lastRequest;
  final tokenRequests = <TokenRequest>[];
  final endSessionRequests = <EndSessionRequest>[];

  @override
  Future<AuthorizationTokenResponse> authorizeAndExchangeCode(
    AuthorizationTokenRequest request,
  ) {
    lastRequest = request;
    return onAuthorize(request);
  }

  @override
  Future<TokenResponse> token(TokenRequest request) {
    tokenRequests.add(request);
    return onToken!(request);
  }

  @override
  Future<EndSessionResponse> endSession(EndSessionRequest request) {
    endSessionRequests.add(request);
    return onEndSession?.call(request) ?? Future.value(EndSessionResponse(null));
  }
}

/// Login que no se usa en el test.
Future<AuthorizationTokenResponse> _noLogin(AuthorizationTokenRequest _) =>
    Future.error(StateError('no se esperaba login'));

/// Respuesta de Cognito al renovar: access token nuevo, sin refresh token.
TokenResponse refreshed(DateTime expires, {String? idToken}) => TokenResponse(
  'access-nuevo',
  null,
  expires,
  idToken,
  'Bearer',
  const ['openid', 'email'],
  null,
);

FlutterAppAuthPlatformException invalidGrant() =>
    FlutterAppAuthPlatformException(
      code: 'token_failed',
      platformErrorDetails: FlutterAppAuthPlatformErrorDetails(
        error: 'invalid_grant',
      ),
    );

/// Abre el login desde otra pantalla, como hace LoadingScreen, y guarda lo
/// que devuelve al cerrarse.
class _Host extends StatefulWidget {
  const _Host(this.auth);
  final AuthService auth;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  bool returned = false;
  AuthorizationTokenResponse? result;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final r = await Navigator.of(context).push<AuthorizationTokenResponse>(
        MaterialPageRoute(builder: (_) => LoginPage(authService: widget.auth)),
      );
      setState(() {
        returned = true;
        result = r;
      });
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('Origen'));
}

Future<_HostState> _openLogin(WidgetTester tester, AuthService auth) async {
  await pumpScreen(tester, _Host(auth));
  await tester.pumpAndSettle();
  return tester.state<_HostState>(
    // El origen queda oculto detrás del login.
    find.byType(_Host, skipOffstage: false),
  );
}

ElevatedButton loginButton(WidgetTester tester) =>
    tester.widget<ElevatedButton>(find.byType(ElevatedButton));

void main() {
  group('LoginPage', () {
    testWidgets('muestra la bienvenida y el botón de iniciar sesión', (
      tester,
    ) async {
      await pumpScreen(tester, LoginPage(authService: FakeAuthService()));

      expect(find.text('DEU64'), findsOneWidget);
      expect(find.text('Bienvenido'), findsOneWidget);
      expect(find.text('Iniciar sesión'), findsOneWidget);
      expect(loginButton(tester).onPressed, isNotNull);
    });

    testWidgets('mientras inicia sesión muestra carga y bloquea el botón', (
      tester,
    ) async {
      final auth = FakeAuthService();
      await pumpScreen(tester, LoginPage(authService: auth));

      await tester.tap(find.text('Iniciar sesión'));
      await tester.pump();

      expect(auth.calls, 1);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('Iniciar sesión'), findsNothing);
      expect(loginButton(tester).onPressed, isNull);

      auth.cancel();
      await tester.pumpAndSettle();
    });

    testWidgets('si el login funciona, se cierra y devuelve los tokens', (
      tester,
    ) async {
      final auth = FakeAuthService();
      final host = await _openLogin(tester, auth);

      await tester.tap(find.text('Iniciar sesión'));
      await tester.pump();
      final t = tokens();
      auth.succeed(t);
      await tester.pumpAndSettle();

      expect(find.byType(LoginPage), findsNothing);
      expect(host.returned, isTrue);
      expect(host.result, same(t));
    });

    testWidgets('si el usuario cancela, se queda y puede reintentar', (
      tester,
    ) async {
      final auth = FakeAuthService();
      final host = await _openLogin(tester, auth);

      await tester.tap(find.text('Iniciar sesión'));
      await tester.pump();
      auth.cancel();
      await tester.pumpAndSettle();

      expect(find.byType(LoginPage), findsOneWidget);
      expect(host.returned, isFalse);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(loginButton(tester).onPressed, isNotNull);
    });

    testWidgets('si falla, muestra el error y el reintento lo borra', (
      tester,
    ) async {
      final auth = FakeAuthService();
      await _openLogin(tester, auth);

      await tester.tap(find.text('Iniciar sesión'));
      await tester.pump();
      auth.fail(Exception('Error de AppAuth: sin conexión'));
      await tester.pumpAndSettle();

      expect(
        find.text('Exception: Error de AppAuth: sin conexión'),
        findsOneWidget,
      );
      expect(loginButton(tester).onPressed, isNotNull);

      await tester.tap(find.text('Iniciar sesión'));
      await tester.pump();

      expect(find.textContaining('sin conexión'), findsNothing);
      expect(auth.calls, 2);

      auth.cancel();
      await tester.pumpAndSettle();
    });
  });

  group('AuthService', () {
    test('pide el login con la configuración de Cognito', () async {
      final appAuth = FakeAppAuth((_) async => tokens());

      await AuthService(appAuth: appAuth, tokenStorage: MemoryTokenStorage()).login();

      final req = appAuth.lastRequest!;
      expect(req.clientId, AuthConfig.clientId);
      expect(req.redirectUrl, AuthConfig.redirectUri);
      expect(req.discoveryUrl, AuthConfig.discoveryUrl);
      expect(req.scopes, AuthConfig.scopes);
    });

    test('si Cognito responde, devuelve los tokens', () async {
      final t = tokens();

      final result = await AuthService(
        appAuth: FakeAppAuth((_) async => t),
        tokenStorage: MemoryTokenStorage(),
      ).login();

      expect(result, same(t));
    });

    test('si el usuario cierra el navegador, devuelve null', () async {
      final service = AuthService(
        tokenStorage: MemoryTokenStorage(),
        appAuth: FakeAppAuth(
          (_) => Future.error(
            FlutterAppAuthUserCancelledException(
              code: 'user_cancelled',
              platformErrorDetails: errorDetails(),
            ),
          ),
        ),
      );

      expect(await service.login(), isNull);
    });

    test('un error de AppAuth se informa como "Error de AppAuth"', () async {
      final service = AuthService(
        tokenStorage: MemoryTokenStorage(),
        appAuth: FakeAppAuth(
          (_) => Future.error(
            FlutterAppAuthPlatformException(
              code: 'authorize_and_exchange_code_failed',
              platformErrorDetails: errorDetails(),
            ),
          ),
        ),
      );

      await expectLater(
        service.login(),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'mensaje',
            contains('Error de AppAuth'),
          ),
        ),
      );
    });

    test(
      'cualquier otro error se informa como error de autenticación',
      () async {
        final service = AuthService(
          tokenStorage: MemoryTokenStorage(),
          appAuth: FakeAppAuth((_) => Future.error(StateError('sin red'))),
        );

        await expectLater(
          service.login(),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'mensaje',
              allOf(
                contains('Error durante autenticación'),
                contains('sin red'),
              ),
            ),
          ),
        );
      },
    );
  });

  group('AuthService: sesión guardada', () {
    final now = DateTime(2026, 12, 12, 10);
    DateTime clock() => now;

    test('al iniciar sesión guarda el refresh token y lee el correo', () async {
      final storage = MemoryTokenStorage();
      final t = AuthorizationTokenResponse(
        'access-token',
        'refresh-token',
        now.add(const Duration(hours: 1)),
        fakeJwt({'sub': 'abc-123', 'email': 'ana@example.com'}),
        'Bearer',
        const ['openid', 'email'],
        null,
        null,
      );
      final service = AuthService(
        appAuth: FakeAppAuth((_) async => t),
        tokenStorage: storage,
        clock: clock,
      );

      await service.login();

      expect(storage.refreshToken, 'refresh-token');
      expect(service.email, 'ana@example.com');
      expect(service.userId, 'abc-123');
      expect(await service.validAccessToken(), 'access-token');
    });

    test('sin refresh token guardado no hay sesión y no llama a Cognito', () async {
      final appAuth = FakeAppAuth(_noLogin, onToken: (_) => throw StateError('no'));
      final service = AuthService(
        appAuth: appAuth,
        tokenStorage: MemoryTokenStorage(),
      );

      expect(await service.restoreSession(), isFalse);
      expect(await service.validAccessToken(), isNull);
      expect(appAuth.tokenRequests, isEmpty);
    });

    test('con refresh token guardado renueva la sesión sin login', () async {
      final storage = MemoryTokenStorage('refresh-guardado');
      final appAuth = FakeAppAuth(
        _noLogin,
        onToken: (_) async => refreshed(
          now.add(const Duration(hours: 1)),
          idToken: fakeJwt({'sub': 'abc-123', 'email': 'ana@example.com'}),
        ),
      );
      final service = AuthService(
        appAuth: appAuth,
        tokenStorage: storage,
        clock: clock,
      );

      expect(await service.restoreSession(), isTrue);

      final req = appAuth.tokenRequests.single;
      expect(req.refreshToken, 'refresh-guardado');
      expect(req.grantType, GrantType.refreshToken);
      expect(req.clientId, AuthConfig.clientId);
      expect(await service.validAccessToken(), 'access-nuevo');
      expect(service.email, 'ana@example.com');
      // Cognito no mandó refresh token nuevo: se conserva el guardado
      expect(storage.refreshToken, 'refresh-guardado');
    });

    test('si Cognito rechaza el refresh token, lo borra', () async {
      final storage = MemoryTokenStorage('refresh-vencido');
      final service = AuthService(
        appAuth: FakeAppAuth(_noLogin, onToken: (_) => Future.error(invalidGrant())),
        tokenStorage: storage,
      );

      expect(await service.restoreSession(), isFalse);
      expect(storage.refreshToken, isNull);
    });

    test('sin red no hay sesión, pero el refresh token se conserva', () async {
      final storage = MemoryTokenStorage('refresh-guardado');
      final service = AuthService(
        appAuth: FakeAppAuth(
          _noLogin,
          onToken: (_) => Future.error(StateError('sin red')),
        ),
        tokenStorage: storage,
      );

      expect(await service.restoreSession(), isFalse);
      expect(storage.refreshToken, 'refresh-guardado');
    });

    test('renueva el access token cuando está por vencer', () async {
      var time = now;
      final appAuth = FakeAppAuth(
        _noLogin,
        onToken: (_) async => refreshed(time.add(const Duration(hours: 1))),
      );
      final service = AuthService(
        appAuth: appAuth,
        tokenStorage: MemoryTokenStorage('refresh-guardado'),
        clock: () => time,
      );
      await service.restoreSession();
      expect(appAuth.tokenRequests, hasLength(1));

      // 30 min después sigue vigente: no renueva
      time = now.add(const Duration(minutes: 30));
      await service.validAccessToken();
      expect(appAuth.tokenRequests, hasLength(1));

      // a 30 s de vencer: renueva
      time = now.add(const Duration(minutes: 59, seconds: 30));
      expect(await service.validAccessToken(), 'access-nuevo');
      expect(appAuth.tokenRequests, hasLength(2));
    });

    test('cerrar sesión borra los tokens y cierra la sesión de Cognito', () async {
      final storage = MemoryTokenStorage();
      final idToken = fakeJwt({'sub': 'abc-123', 'email': 'ana@example.com'});
      final appAuth = FakeAppAuth(
        (_) async => AuthorizationTokenResponse(
          'access-token',
          'refresh-token',
          now.add(const Duration(hours: 1)),
          idToken,
          'Bearer',
          const ['openid'],
          null,
          null,
        ),
      );
      final service = AuthService(
        appAuth: appAuth,
        tokenStorage: storage,
        clock: clock,
      );
      await service.login();

      await service.logout();

      expect(storage.refreshToken, isNull);
      expect(service.email, isNull);
      expect(await service.validAccessToken(), isNull);
      final req = appAuth.endSessionRequests.single;
      expect(req.idTokenHint, idToken);
      expect(req.postLogoutRedirectUrl, AuthConfig.logoutRedirectUri);
      expect(req.additionalParameters, {
        'client_id': AuthConfig.clientId,
        'logout_uri': AuthConfig.logoutRedirectUri,
      });
    });

    test('si el navegador falla al cerrar sesión, igual queda cerrada', () async {
      final storage = MemoryTokenStorage('refresh-token');
      final service = AuthService(
        appAuth: FakeAppAuth(
          _noLogin,
          onEndSession: (_) => Future.error(StateError('navegador cerrado')),
        ),
        tokenStorage: storage,
      );

      await service.logout();

      expect(storage.refreshToken, isNull);
    });
  });
}

import 'dart:convert';

import 'package:flutter/foundation.dart';
import '../l10n/l10n.dart';
import 'package:flutter_appauth/flutter_appauth.dart';

import '../auth/auth_token.dart';
import '../config/auth_config.dart';

// -----------------
// 23 sep 2026 : Hernando Cortes
// Clase generada por ChatGPR para AppAuth
// -----------------
/*
class AuthService {
  final FlutterAppAuth _appAuth = const FlutterAppAuth();

  Future<AuthorizationTokenResponse?> login() async {
    try {
      final AuthorizationTokenResponse result =
          await _appAuth.authorizeAndExchangeCode(
        AuthorizationTokenRequest(
          AuthConfig.clientId,
          AuthConfig.redirectUri,
          discoveryUrl: AuthConfig.discoveryUrl,
          scopes: AuthConfig.scopes,
        ),
      );

      return result;
    } on FlutterAppAuthUserCancelledException {
      // El usuario cerró/canceló el login.
      return null;
    } on FlutterAppAuthPlatformException catch (e) {
      throw Exception(
        L10n.t('auth.appauth_error', {'details': e.platformErrorDetails}),
      );
    } catch (e) {
      throw Exception(
        L10n.t('auth.generic_error', {'error': e}),
      );
    }
  }
}

origina 7 oct 2026 */



// -----------------
// 12 dic 2026: se unifican los dos AuthService (este y lib/auth/auth_service.dart).
// Ahora también guarda la sesión: el refresh token queda en el almacenamiento
// seguro del teléfono y, al abrir la app, se renueva sin volver a pedir login.
// -----------------
class AuthService {
  /// [appAuth] y [tokenStorage]: si son null se usan los reales; los tests
  /// pasan los suyos para no abrir Cognito ni el almacenamiento seguro.
  /// [clock]: hora actual (los tests la fijan para probar el vencimiento).
  AuthService({
    FlutterAppAuth? appAuth,
    TokenStorage? tokenStorage,
    DateTime Function()? clock,
  }) : _appAuth = appAuth ?? const FlutterAppAuth(),
       _tokenStorage = tokenStorage ?? TokenStorage(),
       _now = clock ?? DateTime.now;

  final FlutterAppAuth _appAuth;
  final TokenStorage _tokenStorage;
  final DateTime Function() _now;

  /// Margen para renovar el access token antes de que venza.
  static const _expiryMargin = Duration(minutes: 1);

  // Tokens de la sesión actual. Solo el refresh token se guarda en el
  // teléfono; el access y el ID token viven en memoria.
  String? _accessToken;
  DateTime? _accessTokenExpiresAt;
  String? _idToken;
  String? _refreshToken;

  /// Correo del usuario, leído del ID token de Cognito. Null sin sesión.
  String? get email => _claims(_idToken)['email'] as String?;

  /// `sub` de Cognito: identificador único y permanente del usuario.
  String? get userId => _claims(_idToken)['sub'] as String?;

  bool get _hasValidAccessToken =>
      _accessToken != null &&
      _accessTokenExpiresAt != null &&
      _accessTokenExpiresAt!.isAfter(_now().add(_expiryMargin));

  Future<AuthorizationTokenResponse?> login() async {
    try {

  debugPrint('=== ANTES DE APPAUTH ===');

      final AuthorizationTokenResponse result =
          await _appAuth.authorizeAndExchangeCode(
        AuthorizationTokenRequest(
          AuthConfig.clientId,
          AuthConfig.redirectUri,
          discoveryUrl: AuthConfig.discoveryUrl,
          scopes: AuthConfig.scopes,
        ),
      );

  debugPrint('=== APPAUTH TERMINÓ ===');
  //print('accessToken: ${result.accessToken}');
  //print('idToken: ${result.idToken}');
  //print('refreshToken: ${result.refreshToken}');

      await _keep(result);
      return result;
    } on FlutterAppAuthUserCancelledException {
      // El usuario cerró/canceló el login.
      return null;
    } on FlutterAppAuthPlatformException catch (e, stack) {

        debugPrint('=== ERROR APPAUTH ===');
        debugPrint('$e');
        debugPrint('$stack');
        debugPrint('=== ERROR APPAUTH ===');


      throw Exception(
        L10n.t('auth.appauth_error', {'details': e.platformErrorDetails}),
      );
    } catch (e, stack) {

      debugPrint('$e');
      debugPrint('$stack');


      throw Exception(
        L10n.t('auth.generic_error', {'error': e}),
      );
    }
  }

  /// Recupera la sesión guardada al abrir la app. true: hay sesión y el
  /// access token es válido, no hace falta mostrar el login.
  ///
  /// Si Cognito rechaza el refresh token (venció o se revocó) se borra.
  /// Si falla por otra causa (p. ej. sin red) se conserva para la próxima vez.
  Future<bool> restoreSession() async {
    if (_hasValidAccessToken) return true;
    try {
      _refreshToken ??= await _tokenStorage.readRefreshToken();
      if (_refreshToken == null) return false;
      await _refresh();
      return true;
    } catch (e) {
      debugPrint('No se pudo recuperar la sesión: $e');
      return false;
    }
  }

  /// Access token vigente para llamar a las APIs protegidas
  /// (`Authorization: Bearer ...`). Lo renueva si está por vencer.
  /// Null si no hay sesión o no se pudo renovar.
  Future<String?> validAccessToken() async {
    if (_hasValidAccessToken) return _accessToken;
    return await restoreSession() ? _accessToken : null;
  }

  /// Cierra la sesión: borra los tokens del teléfono y cierra también la
  /// sesión de Cognito en el navegador, para que el próximo login pida
  /// usuario y contraseña (y se pueda entrar con otra cuenta).
  Future<void> logout() async {
    final idToken = _idToken;
    _forget();
    try {
      await _tokenStorage.clear();
    } catch (e) {
      debugPrint('No se pudo borrar el refresh token: $e');
    }
    try {
      await _appAuth.endSession(
        EndSessionRequest(
          idTokenHint: idToken,
          postLogoutRedirectUrl: AuthConfig.logoutRedirectUri,
          discoveryUrl: AuthConfig.discoveryUrl,
          // Cognito pide client_id y logout_uri en su endpoint /logout.
          additionalParameters: {
            'client_id': AuthConfig.clientId,
            'logout_uri': AuthConfig.logoutRedirectUri,
          },
        ),
      );
    } catch (e) {
      // La sesión local ya se cerró; si el navegador falla o el usuario lo
      // cierra, no se considera un error.
      debugPrint('Cierre de sesión en Cognito no completado: $e');
    }
  }

  Future<void> _refresh() async {
    try {
      final result = await _appAuth.token(
        TokenRequest(
          AuthConfig.clientId,
          AuthConfig.redirectUri,
          discoveryUrl: AuthConfig.discoveryUrl,
          refreshToken: _refreshToken,
          grantType: GrantType.refreshToken,
          scopes: AuthConfig.scopes,
        ),
      );
      await _keep(result);
    } on FlutterAppAuthPlatformException catch (e) {
      if (e.platformErrorDetails.error == 'invalid_grant') {
        // Refresh token vencido o revocado: hay que iniciar sesión de nuevo.
        _forget();
        await _tokenStorage.clear();
      }
      rethrow;
    }
  }

  Future<void> _keep(TokenResponse r) async {
    _accessToken = r.accessToken;
    _accessTokenExpiresAt = r.accessTokenExpirationDateTime;
    _idToken = r.idToken ?? _idToken;
    // Cognito no siempre devuelve un refresh token nuevo al renovar.
    final refresh = r.refreshToken;
    if (refresh != null && refresh != _refreshToken) {
      _refreshToken = refresh;
      await _tokenStorage.saveRefreshToken(refresh);
    }
  }

  void _forget() {
    _accessToken = null;
    _accessTokenExpiresAt = null;
    _idToken = null;
    _refreshToken = null;
  }

  /// Claims (datos) de un JWT, sin validar la firma: solo para mostrar el
  /// correo en la app. El backend sí valida el token.
  static Map<String, dynamic> _claims(String? jwt) {
    final parts = jwt?.split('.') ?? const [];
    if (parts.length < 2) return const {};
    try {
      final payload = utf8.decode(base64Url.decode(base64Url.normalize(parts[1])));
      return jsonDecode(payload) as Map<String, dynamic>;
    } catch (_) {
      return const {};
    }
  }
}

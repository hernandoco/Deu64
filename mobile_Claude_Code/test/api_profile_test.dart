import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mobile/api.dart';
import 'package:mobile/models.dart';

ProfileForm form() => ProfileForm(
  firstName: 'Ana',
  lastName: '',
  countryCode: 'CO',
  usageTime: '20:00',
  timeZone: 'America/Bogota',
  language: 'es',
  acceptsTerms: true,
  termsVersion: '2026-12-v1',
  confirmsAdult: true,
);

http.Response json(int status, Object body) =>
    http.Response(jsonEncode(body), status);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('fetchProfile', () {
    test('manda el token y lee el perfil', () async {
      late http.Request sent;
      final api = ApiClient(
        client: MockClient((req) async {
          sent = req;
          return json(200, {'email': 'ana@example.com', 'firstName': 'Ana'});
        }),
      );

      final p = await api.fetchProfile('tok');

      expect(sent.method, 'GET');
      expect(sent.url.path, '/api/v1/perfil');
      expect(sent.headers['Authorization'], 'Bearer tok');
      expect(p!.firstName, 'Ana');
      expect(p.email, 'ana@example.com');
    });

    test('404: todavía no se registró (null)', () async {
      final api = ApiClient(
        client: MockClient((_) async => json(404, {'error': 'profile_not_found'})),
      );
      expect(await api.fetchProfile('tok'), isNull);
    });

    test('otros errores y sin red lanzan ApiException', () async {
      final unauthorized = ApiClient(
        client: MockClient((_) async => json(401, {'error': 'invalid_token'})),
      );
      await expectLater(
        unauthorized.fetchProfile('tok'),
        throwsA(isA<ApiException>()
            .having((e) => e.status, 'status', 401)
            .having((e) => e.code, 'code', 'invalid_token')),
      );

      final offline = ApiClient(
        client: MockClient((_) => throw http.ClientException('sin red')),
      );
      await expectLater(
        offline.fetchProfile('tok'),
        throwsA(isA<ApiException>().having((e) => e.status, 'status', 0)),
      );
    });
  });

  group('saveProfile', () {
    test('envía el formulario con PUT, sin correo', () async {
      late http.Request sent;
      final api = ApiClient(
        client: MockClient((req) async {
          sent = req;
          return json(200, {'email': 'ana@example.com', 'firstName': 'Ana'});
        }),
      );

      final p = await api.saveProfile('tok', form());

      expect(sent.method, 'PUT');
      expect(sent.headers['Authorization'], 'Bearer tok');
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body, {
        'firstName': 'Ana',
        'lastName': '',
        'countryCode': 'CO',
        'usageTime': '20:00',
        'timeZone': 'America/Bogota',
        'language': 'es',
        'acceptsTerms': true,
        'termsVersion': '2026-12-v1',
        'confirmsAdult': true,
      });
      expect(body.containsKey('email'), isFalse);
      expect(p.firstName, 'Ana');
    });

    test('400 con campos: ProfileValidationException', () async {
      final api = ApiClient(
        client: MockClient(
          (_) async => json(400, {
            'error': 'validation_failed',
            'fields': {'firstName': 'required', 'termsVersion': 'outdated'},
          }),
        ),
      );
      await expectLater(
        api.saveProfile('tok', form()),
        throwsA(isA<ProfileValidationException>().having(
          (e) => e.fields,
          'fields',
          {'firstName': 'required', 'termsVersion': 'outdated'},
        )),
      );
    });

    test('409 y JSON inválido: ApiException con el código', () async {
      final conflict = ApiClient(
        client: MockClient((_) async => json(409, {'error': 'email_in_use'})),
      );
      await expectLater(
        conflict.saveProfile('tok', form()),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'email_in_use')),
      );

      final badJson = ApiClient(
        client: MockClient((_) async => json(400, {'error': 'invalid_json'})),
      );
      await expectLater(
        badJson.saveProfile('tok', form()),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'invalid_json')),
      );
    });
  });

  test('fetchCountries pide el idioma activo y guarda la lista', () async {
    late Uri sent;
    final api = ApiClient(
      client: MockClient((req) async {
        sent = req.url;
        return json(200, {
          'language': 'es',
          'countries': [
            {'code': 'CO', 'name': 'Colombia'},
          ],
        });
      }),
    );

    final list = await api.fetchCountries();

    expect(sent.path, '/api/v1/paises');
    expect(sent.queryParameters['lang'], 'es');
    expect(list.single.name, 'Colombia');

    // Sin red usa la lista guardada
    final offline = ApiClient(
      client: MockClient((_) => throw http.ClientException('sin red')),
    );
    expect((await offline.fetchCountries()).single.code, 'CO');
  });
}

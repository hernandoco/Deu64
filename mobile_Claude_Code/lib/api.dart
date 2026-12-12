import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'config.dart';
import 'l10n/l10n.dart';
import 'models.dart';


/// Error del backend: [status] HTTP y [code] (campo "error" de la respuesta).
/// status 0 = sin conexión o sin respuesta.
class ApiException implements Exception {
  final int status;
  final String code;
  ApiException(this.status, this.code);

  @override
  String toString() => 'ApiException($status, $code)';
}

/// El backend rechazó el formulario: problema de cada campo
/// (required, too_long, invalid, outdated).
class ProfileValidationException implements Exception {
  final Map<String, String> fields;
  ProfileValidationException(this.fields);

  @override
  String toString() => 'ProfileValidationException($fields)';
}

class ApiClient {
  /// [client]: cliente HTTP. Si es null se usa uno normal; los tests pasan
  /// un MockClient para simular el backend.
  ApiClient({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const _cacheTopicKey = 'cache_topic_v1';
  static const _cacheLastTopicIdKey = 'cache_last_topic_id_v1';
  static const _cacheQuestionsPrefix = 'cache_questions_v1_';

  static const Duration _timeout = Duration(seconds: 6);

/*
  Future<TopicResponse> fetchTopic() async {
    print('=== FLAG: fetchTopic 0 ===');
    final prefs = await SharedPreferences.getInstance();
    final cachedTopicStr = prefs.getString(_cacheTopicKey);

    print('=== FLAG: fetchTopic 1 ===');
    try {
      final uri = Uri.parse('${AppConfig.baseUrl}/api/v1/leer_tema');
      final res = await http.get(uri).timeout(_timeout);

print('=== FLAG: fetchTopic 2 ===');

      if (res.statusCode != 200) {
        throw Exception('Error leer_tema: ${res.statusCode} ${res.body}');
      }

print('=== FLAG: fetchTopic 3 ===');
      await prefs.setString(_cacheTopicKey, res.body);

print('=== FLAG: fetchTopic 4 ===');
      final topic = TopicResponse.fromJson(jsonDecode(res.body));
      print('=== FLAG: fetchTopic 5 ===');
      await prefs.setString(_cacheLastTopicIdKey, topic.topicId);
      print('=== FLAG: fetchTopic 6 ===');
      return topic;
    } on SocketException catch (_) {
      if (cachedTopicStr != null && cachedTopicStr.isNotEmpty) {
        return TopicResponse.fromJson(jsonDecode(cachedTopicStr));
      }
      rethrow;
    } on HttpException catch (_) {
      if (cachedTopicStr != null && cachedTopicStr.isNotEmpty) {
        return TopicResponse.fromJson(jsonDecode(cachedTopicStr));
      }
      rethrow;
    } on FormatException catch (_) {
      // JSON inválido (raro, pero posible)
      rethrow;
    } on Exception catch (e) {
      // Timeout u otro error
      if (cachedTopicStr != null && cachedTopicStr.isNotEmpty) {
        return TopicResponse.fromJson(jsonDecode(cachedTopicStr));
      }
      throw e;
    }
  }
  original*/

  /// URL del backend con el idioma activo (?lang=xx).
  Uri _uri(String path, [Map<String, String> query = const {}]) =>
      Uri.parse('${AppConfig.baseUrl}$path')
          .replace(queryParameters: {...query, 'lang': L10n.lang});

  /// El caché de español conserva su clave original; los demás idiomas
  /// llevan el código para no mezclar contenidos.
  String _key(String base) =>
      L10n.lang == L10n.defaultLang ? base : '${base}_${L10n.lang}';

  Future<Map<String, dynamic>> fetchUi() => _getCached(
    '/api/v1/ui',
    'cache_ui_v1',
    (j) => j,
  );

  Future<TopicResponse> fetchTopic() async {
  final prefs = await SharedPreferences.getInstance();
  final cachedTopicStr = prefs.getString(_key(_cacheTopicKey));
  final uri = _uri('/api/v1/leer_tema');


  try {
    final res = await _client.get(uri).timeout(_timeout);

    if (res.statusCode != 200) {
      throw Exception('Error leer_tema: ${res.statusCode} ${res.body}');
    }

    final body = utf8.decode(res.bodyBytes);
    await prefs.setString(_key(_cacheTopicKey), body);
    final topic = TopicResponse.fromJson(jsonDecode(body));
    await prefs.setString(_cacheLastTopicIdKey, topic.topicId);
    return topic;
  } catch (e) {
    // Ya no se oculta el error

    if (cachedTopicStr != null && cachedTopicStr.isNotEmpty) {
      return TopicResponse.fromJson(jsonDecode(cachedTopicStr));
    }
    rethrow;
  }
}

  Future<QuestionsResponse> fetchQuestions(String topicId) async {
    final prefs = await SharedPreferences.getInstance();
    final cacheKey = _key('$_cacheQuestionsPrefix$topicId');
    final cachedQuestionsStr = prefs.getString(cacheKey);
    try {
      final uri = _uri('/api/v1/preguntas_tema', {'topicId': topicId});

      final res = await _client.get(uri).timeout(_timeout);

      if (res.statusCode != 200) {
        throw Exception('Error preguntas_tema: ${res.statusCode} ${res.body}');
      }

      final body = utf8.decode(res.bodyBytes);
      await prefs.setString(cacheKey, body);
      return QuestionsResponse.fromJson(jsonDecode(body));
    } catch (e) {
      if (cachedQuestionsStr != null && cachedQuestionsStr.isNotEmpty) {
        return QuestionsResponse.fromJson(jsonDecode(cachedQuestionsStr));
      }
      rethrow;
    }
  }

  // ---- Contenido diario (versículo, oración, reto, audio) ----------------
  // Misma estrategia que el tema: se guarda la última respuesta buena en
  // SharedPreferences y, si la red falla, se usa esa copia.

  Future<T> _getCached<T>(
    String path,
    String cacheKey,
    T Function(Map<String, dynamic>) parse,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    cacheKey = _key(cacheKey);
    final cached = prefs.getString(cacheKey);
    try {
      final res = await _client.get(_uri(path)).timeout(_timeout);
      if (res.statusCode != 200) {
        throw Exception('Error $path: ${res.statusCode} ${res.body}');
      }
      final parsed = parse(jsonDecode(utf8.decode(res.bodyBytes)));
      await prefs.setString(cacheKey, utf8.decode(res.bodyBytes));
      return parsed;
    } catch (e) {
      if (cached != null && cached.isNotEmpty) {
        return parse(jsonDecode(cached));
      }
      rethrow;
    }
  }

  Future<VerseResponse> fetchVerse() => _getCached(
    '/api/v1/versiculo_del_dia',
    'cache_verse_v1',
    VerseResponse.fromJson,
  );

  Future<PrayerResponse> fetchPrayer() => _getCached(
    '/api/v1/oracion_modelo',
    'cache_prayer_v1',
    PrayerResponse.fromJson,
  );

  Future<ChallengeResponse> fetchChallenge() => _getCached(
    '/api/v1/reto_del_dia',
    'cache_challenge_v1',
    ChallengeResponse.fromJson,
  );

  Future<AudioMessageResponse> fetchAudioMessage() => _getCached(
    '/api/v1/Mensaje_audible',
    'cache_audio_v1',
    AudioMessageResponse.fromJson,
  );

  // ---- Opciones del menú (Ayuda, Premios, Donaciones, Enseñanzas,
  // Ministerio) --------------------------------------------------------

  Future<InfoContent> fetchHelp() => _getCached(
    '/api/v1/ayuda',
    'cache_help_v1',
    (j) => InfoContent.fromJson(j, bodyKey: 'help'),
  );

  Future<InfoContent> fetchAwards() => _getCached(
    '/api/v1/premios',
    'cache_awards_v1',
    (j) => InfoContent.fromJson(
      j,
      subtitleKey: 'prayer',
      listKey: 'awards',
      itemKey: 'award',
    ),
  );

  Future<InfoContent> fetchDonations() => _getCached(
    '/api/v1/donations',
    'cache_donations_v1',
    (j) => InfoContent.fromJson(
      j,
      subtitleKey: 'prayer',
      listKey: 'teaching',
      itemKey: 'teach',
    ),
  );

  Future<InfoContent> fetchTeachings() => _getCached(
    '/api/v1/ensenanzas',
    'cache_teachings_v1',
    (j) => InfoContent.fromJson(
      j,
      subtitleKey: 'prayer',
      listKey: 'teaching',
      itemKey: 'teach',
    ),
  );

  Future<InfoContent> fetchMinistry() => _getCached(
    '/api/v1/ministerio',
    'cache_ministry_v1',
    (j) => InfoContent.fromJson(
      j,
      subtitleKey: 'base',
      listKey: 'verses',
      itemKey: 'verseMinistery',
    ),
  );

  // ---- Registro de usuario (12-dic-2026) --------------------------------

  Map<String, String> _authHeaders(String accessToken) => {
    'Authorization': 'Bearer $accessToken',
    'Content-Type': 'application/json; charset=utf-8',
  };

  static String _errorCode(http.Response res) {
    try {
      final j = jsonDecode(utf8.decode(res.bodyBytes));
      if (j is Map && j['error'] is String) return j['error'] as String;
    } catch (_) {}
    return 'http_${res.statusCode}';
  }

  /// Perfil del usuario. null = todavía no completó el registro (404).
  /// Sin caché: el resultado depende de la cuenta. Sin red lanza
  /// ApiException(0, ...).
  Future<UserProfile?> fetchProfile(String accessToken) async {
    final http.Response res;
    try {
      res = await _client
          .get(_uri('/api/v1/perfil'), headers: _authHeaders(accessToken))
          .timeout(_timeout);
    } catch (e) {
      throw ApiException(0, 'network_error');
    }
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) {
      throw ApiException(res.statusCode, _errorCode(res));
    }
    return UserProfile.fromJson(jsonDecode(utf8.decode(res.bodyBytes)));
  }

  /// Guarda el formulario. Lanza ProfileValidationException si el backend
  /// rechaza algún campo, o ApiException en los demás errores.
  Future<UserProfile> saveProfile(String accessToken, ProfileForm form) async {
    final http.Response res;
    try {
      res = await _client
          .put(
            _uri('/api/v1/perfil'),
            headers: _authHeaders(accessToken),
            body: jsonEncode(form.toJson()),
          )
          .timeout(_timeout);
    } catch (e) {
      throw ApiException(0, 'network_error');
    }
    final body = utf8.decode(res.bodyBytes);
    if (res.statusCode == 200) {
      return UserProfile.fromJson(jsonDecode(body));
    }
    if (res.statusCode == 400) {
      Object? j;
      try {
        j = jsonDecode(body);
      } on FormatException catch (_) {}
      if (j is Map && j['fields'] is Map) {
        throw ProfileValidationException(
          (j['fields'] as Map).map((k, v) => MapEntry('$k', '$v')),
        );
      }
    }
    throw ApiException(res.statusCode, _errorCode(res));
  }

  /// Países en el idioma activo, para el formulario. Se guardan en caché.
  Future<List<Country>> fetchCountries() => _getCached(
    '/api/v1/paises',
    'cache_countries_v1',
    (j) => (j['countries'] as List? ?? const [])
        .map((e) => Country.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

import 'config.dart';

class TopicResponse {
  final String topicId;
  final String title;
  final List<Scene> scenes;

  TopicResponse({required this.topicId, required this.title, required this.scenes});

  factory TopicResponse.fromJson(Map<String, dynamic> json) {
    return TopicResponse(
      topicId: json['topicId'] as String,
      title: json['title'] as String,
      scenes: (json['scenes'] as List).map((e) => Scene.fromJson(e)).toList(),
    );
  }
}

class Scene {
  final int index;
  final String title;
  final String description;
  final String imageUrl;

  Scene({required this.index, required this.title, required this.description, required this.imageUrl});

  factory Scene.fromJson(Map<String, dynamic> json) {
    return Scene(
      index: json['index'] as int,
      title: json['title'] as String,
      description: json['description'] as String,
      imageUrl: AppConfig.resolve(json['imageUrl'] as String),
    );
  }
}

class QuestionsResponse {
  final String topicId;
  final List<Question> questions;

  QuestionsResponse({required this.topicId, required this.questions});

  factory QuestionsResponse.fromJson(Map<String, dynamic> json) {
    return QuestionsResponse(
      topicId: json['topicId'] as String,
      questions: (json['questions'] as List).map((e) => Question.fromJson(e)).toList(),
    );
  }
}

class Question {
  final int index;
  final String question;
  final String recommendation;
  final List<Option> options;

  Question({
    required this.index,
    required this.question,
    required this.recommendation,
    required this.options,
  });

  factory Question.fromJson(Map<String, dynamic> json) {
    return Question(
      index: json['index'] as int,
      question: json['question'] as String,
      recommendation: json['recommendation'] as String,
      options: (json['options'] as List).map((e) => Option.fromJson(e)).toList(),
    );
  }
}

class Option {
  final String text;
  final bool isCorrect;

  Option({required this.text, required this.isCorrect});

  factory Option.fromJson(Map<String, dynamic> json) {
    return Option(
      text: json['text'] as String,
      isCorrect: json['isCorrect'] as bool,
    );
  }
}


/// Versículo del día (`/api/v1/versiculo_del_dia`).
class VerseResponse {
  final String topicId;
  final String title;
  final String description;
  final String verse;

  VerseResponse({
    required this.topicId,
    required this.title,
    required this.description,
    required this.verse,
  });

  factory VerseResponse.fromJson(Map<String, dynamic> json) {
    return VerseResponse(
      topicId: json['topicId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      verse: json['verse'] as String? ?? '',
    );
  }
}

/// Oración modelo (`/api/v1/oracion_modelo`).
class PrayerResponse {
  final String topicId;
  final String title;
  final String prayer;
  final List<String> verses;

  PrayerResponse({
    required this.topicId,
    required this.title,
    required this.prayer,
    required this.verses,
  });

  factory PrayerResponse.fromJson(Map<String, dynamic> json) {
    return PrayerResponse(
      topicId: json['topicId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      prayer: json['prayer'] as String? ?? '',
      verses: ((json['verses'] as List?) ?? const [])
          .map((e) => (e as Map<String, dynamic>)['verse'] as String? ?? '')
          .where((v) => v.isNotEmpty)
          .toList(),
    );
  }
}

/// Reto del día (`/api/v1/reto_del_dia`).
class ChallengeResponse {
  final String topicId;
  final String title;
  final String description;
  final List<ChallengeItem> challenges;

  ChallengeResponse({
    required this.topicId,
    required this.title,
    required this.description,
    required this.challenges,
  });

  factory ChallengeResponse.fromJson(Map<String, dynamic> json) {
    return ChallengeResponse(
      topicId: json['topicId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      challenges: ((json['listChallenge'] as List?) ?? const [])
          .map((e) => ChallengeItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class ChallengeItem {
  final String challenge;
  final String tips;

  ChallengeItem({required this.challenge, required this.tips});

  factory ChallengeItem.fromJson(Map<String, dynamic> json) {
    return ChallengeItem(
      challenge: json['challenge'] as String? ?? '',
      tips: json['tips'] as String? ?? '',
    );
  }
}

/// Mensaje de hoy en audio (`/api/v1/Mensaje_audible`).
class AudioMessageResponse {
  final String topicId;
  final String title;
  final String audioUrl;

  AudioMessageResponse({
    required this.topicId,
    required this.title,
    required this.audioUrl,
  });

  factory AudioMessageResponse.fromJson(Map<String, dynamic> json) {
    return AudioMessageResponse(
      topicId: json['topicId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      audioUrl: AppConfig.resolve(json['audio_url'] as String? ?? ''),
    );
  }
}

/// Contenido de las opciones informativas: Ayuda, Premios, Donaciones,
/// Enseñanzas y Ministerio. Cada endpoint usa sus propias claves, así que
/// [InfoContent.fromJson] recibe cuáles leer.
class InfoContent {
  final String title;

  /// Línea corta bajo el título ("Lista de premios", "Deutoronomio 6"...).
  final String subtitle;

  /// Texto largo (solo Ayuda lo trae).
  final String body;

  /// Lista de puntos (premios, enseñanzas, versículos...).
  final List<String> items;

  InfoContent({
    required this.title,
    this.subtitle = '',
    this.body = '',
    this.items = const [],
  });

  factory InfoContent.fromJson(
    Map<String, dynamic> json, {
    String subtitleKey = '',
    String bodyKey = '',
    String listKey = '',
    String itemKey = '',
  }) {
    String str(String key) =>
        key.isEmpty ? '' : (json[key] as String? ?? '').trim();
    final list = listKey.isEmpty ? null : json[listKey] as List?;
    return InfoContent(
      title: str('title'),
      subtitle: str(subtitleKey),
      body: str(bodyKey),
      items: (list ?? const [])
          .map((e) => ((e as Map<String, dynamic>)[itemKey] as String? ?? '')
              .trim())
          .where((v) => v.isNotEmpty)
          .toList(),
    );
  }
}

// ---- Registro de usuario (12-dic-2026) -----------------------------------

/// Perfil del usuario (`GET/PUT /api/v1/perfil`). El correo viene de Cognito.
class UserProfile {
  final String email;
  final String firstName;
  final String lastName;
  final String countryCode;
  final String usageTime; // "HH:MM"
  final String timeZone;
  final String language;
  final String termsVersion;

  UserProfile({
    required this.email,
    required this.firstName,
    required this.lastName,
    required this.countryCode,
    required this.usageTime,
    required this.timeZone,
    required this.language,
    required this.termsVersion,
  });

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      email: json['email'] as String? ?? '',
      firstName: json['firstName'] as String? ?? '',
      lastName: json['lastName'] as String? ?? '',
      countryCode: json['countryCode'] as String? ?? '',
      usageTime: json['usageTime'] as String? ?? '',
      timeZone: json['timeZone'] as String? ?? '',
      language: json['language'] as String? ?? '',
      termsVersion: json['termsVersion'] as String? ?? '',
    );
  }
}

/// Lo que el formulario envía en `PUT /api/v1/perfil`. No lleva el correo:
/// el backend lo toma de Cognito.
class ProfileForm {
  final String firstName;
  final String lastName;
  final String countryCode;
  final String usageTime;
  final String timeZone;
  final String language;
  final bool acceptsTerms;
  final String termsVersion;
  final bool confirmsAdult;

  ProfileForm({
    required this.firstName,
    required this.lastName,
    required this.countryCode,
    required this.usageTime,
    required this.timeZone,
    required this.language,
    required this.acceptsTerms,
    required this.termsVersion,
    required this.confirmsAdult,
  });

  Map<String, dynamic> toJson() => {
    'firstName': firstName,
    'lastName': lastName,
    'countryCode': countryCode,
    'usageTime': usageTime,
    'timeZone': timeZone,
    'language': language,
    'acceptsTerms': acceptsTerms,
    'termsVersion': termsVersion,
    'confirmsAdult': confirmsAdult,
  };
}

/// País del desplegable (`GET /api/v1/paises?lang=xx`).
class Country {
  final String code;
  final String name;

  Country({required this.code, required this.name});

  factory Country.fromJson(Map<String, dynamic> json) => Country(
    code: json['code'] as String? ?? '',
    name: json['name'] as String? ?? '',
  );
}

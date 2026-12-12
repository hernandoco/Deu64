import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mobile/l10n/l10n.dart';
import 'package:mobile/models.dart';
import 'package:mobile/pages/login_page.dart';
import 'package:mobile/screens/challenge_screen.dart';
import 'package:mobile/screens/home_screen.dart';
import 'package:mobile/screens/info_screen.dart';
import 'package:mobile/screens/prayer_screen.dart';
import 'package:mobile/screens/quiz_carousel_screen.dart';
import 'package:mobile/screens/scenes_carousel_screen.dart';

import '../helpers.dart';

const kVerseCacheKey = 'cache_verse_v1';
const kAudioCacheKey = 'cache_audio_v1';

final kTopic = TopicResponse.fromJson({
  'topicId': kTestTopicId,
  'title': 'Detrás del corazón de Dios',
  'scenes': [
    for (var i = 1; i <= 3; i++)
      {
        'index': i,
        'title': 'Escena $i',
        'description': 'Descripción $i',
        'imageUrl': 'http://example.invalid/escena$i.png',
      },
  ],
});

final kVerseJson = jsonEncode({
  'topicId': kTestTopicId,
  'verse': 'Juan 3:16',
  'description': 'Porque de tal manera amó Dios al mundo',
});

/// Audio sin URL: el título se muestra, pero no hay nada que reproducir
/// (la reproducción real necesita just_audio, que no existe en los tests).
final kAudioJson = jsonEncode({
  'topicId': kTestTopicId,
  'title': 'Dios cuida de ti',
  'audio_url': '',
});

/// Contenido de las opciones del menú, con las claves que manda el backend.
final kInfoCache = <String, Object>{
  'cache_help_v1': jsonEncode({
    'title': 'Guía de la App',
    'help': 'Aquí aprendes a usar la app',
  }),
  'cache_awards_v1': jsonEncode({
    'title': 'Sorpresas',
    'prayer': 'Lista de premios',
    'awards': [
      {'award': 'Libro Animado'},
    ],
  }),
  'cache_donations_v1': jsonEncode({
    'title': 'El obrero es digno',
    'prayer': 'Apóyanos',
    'teaching': [
      {'teach': 'Comparte la app'},
    ],
  }),
  'cache_teachings_v1': jsonEncode({
    'title': 'Lo que aprendimos',
    'prayer': 'Lista de Enseñanzas',
    'teaching': [
      {'teach': 'La oración es la regla de oro'},
    ],
  }),
  'cache_ministry_v1': jsonEncode({
    'title': 'Para papás con niños',
    'base': 'Deuteronomio 6',
    'verses': [
      {'verseMinistery': '7. y las repetirás a tus hijos'},
    ],
  }),
};

/// Abre el Home en una pantalla de teléfono, con la caché dada.
Future<void> openHome(WidgetTester tester, Map<String, Object> cache) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  seedCache(cache);
  await pumpScreen(
    tester,
    HomeScreen(topic: kTopic, imageCacheManager: FakeCacheManager(fails: true)),
  );
  await waitForLoad(tester);
}

/// Desliza el Home hasta [finder] y lo toca.
Future<void> scrollAndTap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pump();
  await waitForLoad(tester);
}

Future<void> goBack(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('contenido', () {
    testWidgets('muestra el título principal y la cita', (tester) async {
      await openHome(tester, {});

      expect(
        find.textContaining('palabras', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('Deu 6:4'), findsOneWidget);
    });

    testWidgets('muestra el menú y la barra inferior', (tester) async {
      await openHome(tester, {});

      for (final label in ['Devocional', 'Ayuda', 'Premios', 'Donación']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Enseñanzas'), findsOneWidget);
      expect(find.text('Ministerio'), findsOneWidget);
    });

    testWidgets('muestra las 4 secciones con el tema del día', (tester) async {
      await openHome(tester, {});

      for (final title in [
        'Devocional de hoy',
        'Preguntas del devocional',
        'Oración modelo',
        'Reto del día',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(find.text('Detrás del corazón de Dios'), findsNWidgets(4));
      expect(find.text('3 escenas'), findsOneWidget);
      expect(find.text('Responde y gana puntos'), findsOneWidget);
      expect(find.text('Ora junto con el pastor'), findsOneWidget);
      expect(find.text('Un pequeño desafío para hoy'), findsOneWidget);
    });

    testWidgets('muestra el versículo del día', (tester) async {
      await openHome(tester, {kVerseCacheKey: kVerseJson});

      expect(find.text('Versículo del día:'), findsOneWidget);
      expect(find.text('Juan 3:16'), findsOneWidget);
      expect(
        find.text('Porque de tal manera amó Dios al mundo'),
        findsOneWidget,
      );
    });

    testWidgets('sin versículo muestra "..."', (tester) async {
      await openHome(tester, {});

      expect(find.text('...'), findsOneWidget);
    });

    testWidgets('muestra el título del mensaje de hoy', (tester) async {
      await openHome(tester, {kAudioCacheKey: kAudioJson});

      expect(find.text('Mensaje de hoy'), findsOneWidget);
      expect(find.text('Dios cuida de ti'), findsOneWidget);
    });

    testWidgets('sin mensaje muestra "Toca para escuchar"', (tester) async {
      await openHome(tester, {});

      expect(find.text('Toca para escuchar'), findsOneWidget);
    });
  });

  group('mensaje de voz', () {
    testWidgets('sin audio, el botón avisa que no está disponible', (
      tester,
    ) async {
      await openHome(tester, {});

      await tester.tap(find.byTooltip('Escuchar mensaje'));
      await tester.pump();
      await waitForLoad(tester);

      expect(
        find.text('El mensaje de hoy aún no está disponible.'),
        findsOneWidget,
      );
    });

    testWidgets('un audio sin URL también avisa que no está disponible', (
      tester,
    ) async {
      await openHome(tester, {kAudioCacheKey: kAudioJson});

      await tester.tap(find.byTooltip('Escuchar mensaje'));
      await tester.pump();
      await waitForLoad(tester);

      expect(
        find.text('El mensaje de hoy aún no está disponible.'),
        findsOneWidget,
      );
    });
  });

  group('navegación', () {
    testWidgets('el menú Devocional abre las escenas y se puede volver', (
      tester,
    ) async {
      await openHome(tester, {});

      await scrollAndTap(tester, find.text('Devocional'));

      expect(find.byType(ScenesCarouselScreen), findsOneWidget);
      expect(find.text('Escena 1'), findsOneWidget);

      await goBack(tester);
      expect(find.byType(ScenesCarouselScreen), findsNothing);
      expect(find.text('Devocional de hoy'), findsOneWidget);
    });

    testWidgets('la tarjeta del devocional abre las escenas', (tester) async {
      await openHome(tester, {});

      await scrollAndTap(tester, find.byTooltip('Abrir devocional'));

      expect(find.byType(ScenesCarouselScreen), findsOneWidget);
    });

    testWidgets('la tarjeta de preguntas abre el quiz del tema', (
      tester,
    ) async {
      await openHome(tester, questionsCache(kTwoQuestions));

      await scrollAndTap(tester, find.byTooltip('Abrir preguntas'));

      expect(find.byType(QuizCarouselScreen), findsOneWidget);
      expect(find.text('Pregunta 1/2'), findsOneWidget);
    });

    testWidgets('la tarjeta de oración abre la oración modelo', (tester) async {
      await openHome(tester, {});

      await scrollAndTap(tester, find.byTooltip('Abrir oración modelo'));

      expect(find.byType(PrayerScreen), findsOneWidget);
    });

    testWidgets('la tarjeta del reto abre el reto del día', (tester) async {
      await openHome(tester, {});

      await scrollAndTap(tester, find.byTooltip('Abrir reto del día'));

      expect(find.byType(ChallengeScreen), findsOneWidget);
    });

    for (final (item, title, line) in [
      ('Ayuda', 'Guía de la App', 'Aquí aprendes a usar la app'),
      ('Premios', 'Sorpresas', 'Libro Animado'),
      ('Donación', 'El obrero es digno', 'Comparte la app'),
    ]) {
      testWidgets('el menú $item abre su contenido y se puede volver', (
        tester,
      ) async {
        await openHome(tester, kInfoCache);

        await scrollAndTap(tester, find.text(item));

        expect(find.byType(InfoScreen), findsOneWidget);
        expect(find.widgetWithText(AppBar, item), findsOneWidget);
        expect(find.text(title), findsOneWidget);
        expect(find.text(line), findsOneWidget);

        await goBack(tester);
        expect(find.byType(InfoScreen), findsNothing);
      });
    }

    testWidgets('la pestaña Enseñanzas muestra las enseñanzas', (
      tester,
    ) async {
      await openHome(tester, kInfoCache);

      await tester.tap(find.text('Enseñanzas'));
      await waitForLoad(tester);

      expect(
        find.text('La oración es la regla de oro').hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Devocional de hoy').hitTestable(), findsNothing);

      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Devocional de hoy'), findsOneWidget);
    });

    for (final tab in ['Enseñanzas', 'Ministerio']) {
      testWidgets('en $tab, la flecha de volver lleva al Home', (
        tester,
      ) async {
        await openHome(tester, kInfoCache);
        await tester.tap(find.text(tab));
        await waitForLoad(tester);

        await tester.tap(find.byType(BackButton).hitTestable());
        await tester.pumpAndSettle();

        // De nuevo en el Home: se ve el menú y ya no hay flecha.
        expect(find.text('Devocional').hitTestable(), findsOneWidget);
        expect(find.byType(BackButton).hitTestable(), findsNothing);
      });

      testWidgets('en $tab, "atrás" del teléfono lleva al Home', (
        tester,
      ) async {
        await openHome(tester, kInfoCache);
        await tester.tap(find.text(tab));
        await waitForLoad(tester);

        final handled = await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();

        expect(handled, isTrue); // no cierra la app
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.text('Devocional').hitTestable(), findsOneWidget);
        expect(find.byType(BackButton).hitTestable(), findsNothing);
      });
    }

    testWidgets('en el Home, "atrás" del teléfono cierra la app', (
      tester,
    ) async {
      await openHome(tester, {});

      // false: nadie lo atiende y Android cierra la app.
      expect(await tester.binding.handlePopRoute(), isFalse);
    });

    testWidgets('la pestaña Ministerio muestra el ministerio', (tester) async {
      await openHome(tester, kInfoCache);

      await tester.tap(find.text('Ministerio'));
      await waitForLoad(tester);

      expect(find.text('Para papás con niños').hitTestable(), findsOneWidget);
      expect(find.text('Deuteronomio 6').hitTestable(), findsOneWidget);
      expect(
        find.text('7. y las repetirás a tus hijos').hitTestable(),
        findsOneWidget,
      );
      expect(find.text('Devocional de hoy').hitTestable(), findsNothing);
    });
  });

  group('cambio de idioma', () {
    setUp(() {
      imageCache.clear();
      imageCache.clearLiveImages();
    });

    Future<void> chooseLanguage(WidgetTester tester, String name) async {
      await tester.tap(find.byIcon(Icons.language_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, name));
      // A diferencia de waitForLoad, aquí el tiempo avanza: el menú y la
      // transición al nuevo Home necesitan correr sus animaciones.
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
      await tester.pumpAndSettle();
    }

    testWidgets('con el tema del idioma guardado, abre el Home en ese idioma', (
      tester,
    ) async {
      addTearDown(L10n.reset);
      await openHome(tester, {
        'cache_topic_v1_de': jsonEncode({
          'topicId': kTestTopicId,
          'title': 'Nach dem Herzen Gottes',
          'scenes': [],
        }),
        'cache_ui_v1_de': jsonEncode({'home.devotional_today': 'Andacht heute'}),
      });

      await chooseLanguage(tester, 'Deutsch');

      expect(L10n.lang, 'de');
      expect(find.text('Andacht heute'), findsOneWidget);
      expect(find.text('Devocional de hoy'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('sin red ni copia del tema, avisa y vuelve al idioma anterior', (
      tester,
    ) async {
      addTearDown(L10n.reset);
      await openHome(tester, {});

      await chooseLanguage(tester, 'Deutsch');

      expect(L10n.lang, 'es');
      expect(
        find.text('No se pudo cambiar el idioma. Revisa tu conexión.'),
        findsOneWidget,
      );
      expect(find.text('Devocional de hoy'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });
  group('cerrar sesión', () {
    setUp(() {
      imageCache.clear();
      imageCache.clearLiveImages();
    });

    Future<FakeAuthService> openHomeWithSession(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final auth = FakeAuthService(hasSession: true);
      seedCache({});
      await pumpScreen(
        tester,
        HomeScreen(
          topic: kTopic,
          imageCacheManager: FakeCacheManager(fails: true),
          authService: auth,
        ),
      );
      await waitForLoad(tester);
      return auth;
    }

    testWidgets('pide confirmación y "Cancelar" no cierra la sesión', (
      tester,
    ) async {
      final auth = await openHomeWithSession(tester);

      await tester.tap(find.byTooltip('Cerrar sesión'));
      await tester.pumpAndSettle();
      expect(find.text('¿Quieres cerrar la sesión?'), findsOneWidget);

      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      expect(auth.logoutCalls, 0);
      expect(find.byType(HomeScreen), findsOneWidget);
    });

    testWidgets('al confirmar cierra la sesión y vuelve a pedir el login', (
      tester,
    ) async {
      final auth = await openHomeWithSession(tester);

      await tester.tap(find.byTooltip('Cerrar sesión'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Cerrar sesión'),
        ),
      );
      // La pantalla de carga lee el idioma y luego abre el login.
      for (var i = 0; i < 50 && find.byType(LoginPage).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();

      expect(auth.logoutCalls, 1);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
    });
  });
}

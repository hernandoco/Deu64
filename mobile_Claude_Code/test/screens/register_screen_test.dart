import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mobile/screens/register_screen.dart';

import '../helpers.dart';

/// Abre el formulario desde otra pantalla (como LoadingScreen) para poder
/// ver lo que devuelve al cerrarse.
class _Host extends StatefulWidget {
  const _Host(this.backend);
  final FakeBackend backend;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  bool? result;
  bool returned = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final r = await Navigator.of(context).push<bool>(
        MaterialPageRoute(
          builder: (_) => RegisterScreen(
            auth: FakeAuthService(hasSession: true),
            api: widget.backend.api,
            timeZone: () async => 'America/Bogota',
            initialCountry: 'CO',
          ),
        ),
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

Future<FakeBackend> openForm(WidgetTester tester, [FakeBackend? backend]) async {
  tester.view.physicalSize = const Size(412, 915);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  seedCache({});
  final b = backend ?? FakeBackend(profileStatus: 404);
  await pumpScreen(tester, _Host(b));
  await tester.pump(); // abre el formulario
  await waitForLoad(tester, step: const Duration(milliseconds: 100));
  return b;
}

Future<void> tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

/// Llena todo lo obligatorio (el país ya viene preseleccionado: CO).
Future<void> fillForm(WidgetTester tester) async {
  await tester.enterText(find.byKey(const Key('register.firstName')), ' Ana ');
  await tapKey(tester, 'register.usageTime');
  await tester.tap(find.text('OK')); // selector de hora: 20:00 por defecto
  await tester.pumpAndSettle();
  await tapKey(tester, 'register.adult');
  await tapKey(tester, 'register.terms');
}

Future<void> save(WidgetTester tester) async {
  await tapKey(tester, 'register.save');
  await waitForLoad(tester, step: const Duration(milliseconds: 100));
}

_HostState _host(WidgetTester tester) => tester.state<_HostState>(find.byType(_Host, skipOffstage: false));

void main() {
  testWidgets('muestra el correo de Cognito sin poder editarlo y el país '
      'del teléfono', (tester) async {
    await openForm(tester);

    expect(find.text('Crea tu perfil'), findsOneWidget);
    final email = tester.widget<TextFormField>(
      find.byKey(const Key('register.email')),
    );
    expect(email.initialValue, 'ana@example.com');
    expect(email.enabled, isFalse);
    expect(find.text('Colombia'), findsOneWidget);
    // No se pide teléfono
    expect(find.textContaining('eléfono'), findsNothing);
  });

  testWidgets('sin llenar no envía nada y marca lo obligatorio', (tester) async {
    final backend = await openForm(tester);

    await save(tester);

    expect(find.text('Este campo es obligatorio.'), findsNWidgets(4)); // nombre, hora, adulto, términos
    expect(backend.saved, isEmpty);
    expect(_host(tester).returned, isFalse);
  });

  testWidgets('al guardar envía el formulario y se cierra con true', (
    tester,
  ) async {
    final backend = await openForm(tester);

    await fillForm(tester);
    await save(tester);

    expect(backend.saved.single, {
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
    expect(
      backend.requests.last.headers['Authorization'],
      'Bearer access-token',
    );
    expect(_host(tester).result, isTrue);
  });

  testWidgets('el buscador encuentra países sin importar las tildes', (
    tester,
  ) async {
    await openForm(tester);

    await tapKey(tester, 'register.country');
    await tester.enterText(find.byKey(const Key('register.countrySearch')), 'peru');
    await tester.pumpAndSettle();
    expect(find.text('Argentina'), findsNothing);
    await tester.tap(find.text('Perú'));
    await tester.pumpAndSettle();

    expect(find.text('Perú'), findsOneWidget);
    expect(find.text('Colombia'), findsNothing);
  });

  testWidgets('muestra junto al campo el error que manda el backend', (
    tester,
  ) async {
    final backend = FakeBackend(profileStatus: 404)
      ..saveResponse = FakeBackend.json(400, {
        'error': 'validation_failed',
        'fields': {'firstName': 'too_long'},
      });
    await openForm(tester, backend);

    await fillForm(tester);
    await save(tester);

    expect(find.text('El texto es demasiado largo.'), findsOneWidget);
    expect(_host(tester).returned, isFalse);
  });

  testWidgets('avisa si el correo ya está en otra cuenta', (tester) async {
    final backend = FakeBackend(profileStatus: 404)
      ..saveResponse = FakeBackend.json(409, {'error': 'email_in_use'});
    await openForm(tester, backend);

    await fillForm(tester);
    await save(tester);

    expect(
      find.text('Este correo ya está registrado con otra cuenta.'),
      findsOneWidget,
    );
  });

  testWidgets('sin red avisa y permite volver a intentar', (tester) async {
    final backend = await openForm(tester);
    backend.offline = true;

    await fillForm(tester);
    await save(tester);
    expect(
      find.text(
        'No pudimos guardar tus datos. Revisa tu conexión e inténtalo de nuevo.',
      ),
      findsOneWidget,
    );

    backend.offline = false;
    await save(tester);
    expect(_host(tester).result, isTrue);
  });

  testWidgets('si no carga la lista de países, ofrece reintentar', (
    tester,
  ) async {
    final backend = FakeBackend(profileStatus: 404)..countriesFail = true;
    await openForm(tester, backend);

    expect(find.text('No pudimos cargar la lista de países.'), findsOneWidget);

    backend.countriesFail = false;
    await tester.tap(find.text('Reintentar'));
    await waitForLoad(tester, step: const Duration(milliseconds: 100));

    expect(find.text('Colombia'), findsOneWidget);
  });

  testWidgets('"Ver términos" muestra la versión', (tester) async {
    await openForm(tester);

    await tester.ensureVisible(find.text('Ver términos'));
    await tester.tap(find.text('Ver términos'));
    await tester.pumpAndSettle();

    expect(find.textContaining('2026-12-v1'), findsOneWidget);
  });
}


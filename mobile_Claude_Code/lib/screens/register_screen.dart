import 'package:flutter/material.dart';
import 'package:flutter_timezone/flutter_timezone.dart';

import '../api.dart';
import '../config.dart';
import '../l10n/l10n.dart';
import '../models.dart';
import '../services/auth_service.dart';

/// Zona horaria IANA del teléfono (p. ej. "America/Bogota").
Future<String> deviceTimeZone() async =>
    (await FlutterTimezone.getLocalTimezone()).identifier;

/// País del teléfono según su configuración regional (p. ej. "CO"), o null.
String? deviceCountryCode() {
  for (final l in WidgetsBinding.instance.platformDispatcher.locales) {
    final c = l.countryCode;
    if (c != null && c.length == 2) return c.toUpperCase();
  }
  return null;
}

/// Formulario de registro del usuario nuevo (12-dic-2026).
///
/// Lo llena el adulto responsable (padre, madre o tutor). No se pide teléfono
/// ni datos de los niños. El correo viene de Cognito y no se puede editar;
/// la zona horaria y el idioma se toman del teléfono y de la app.
/// Al guardar se cierra devolviendo true.
class RegisterScreen extends StatefulWidget {
  final AuthService auth;

  /// Si es null se usa uno normal; los tests pasan uno con MockClient.
  final ApiClient? api;

  /// Zona horaria del teléfono. Si es null se usa [deviceTimeZone]
  /// (los tests pasan una fija: el plugin necesita el teléfono).
  final Future<String> Function()? timeZone;

  /// País a preseleccionar. Si es null se usa [deviceCountryCode].
  final String? initialCountry;

  const RegisterScreen({
    super.key,
    required this.auth,
    this.api,
    this.timeZone,
    this.initialCountry,
  });

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  late final ApiClient _api = widget.api ?? ApiClient();
  final _formKey = GlobalKey<FormState>();
  final _firstName = TextEditingController();
  final _lastName = TextEditingController();

  List<Country>? _countries;
  bool _countriesFailed = false;
  String? _countryCode;
  TimeOfDay? _usageTime;
  bool _adult = false;
  bool _terms = false;

  bool _saving = false;
  // Se muestran los errores de las casillas, país y hora solo después de
  // intentar guardar (el TextFormField ya lo hace solo).
  bool _triedSave = false;
  Map<String, String> _serverErrors = const {};
  String? _message;

  @override
  void initState() {
    super.initState();
    _loadCountries();
  }

  @override
  void dispose() {
    _firstName.dispose();
    _lastName.dispose();
    super.dispose();
  }

  Future<void> _loadCountries() async {
    setState(() => _countriesFailed = false);
    try {
      final list = await _api.fetchCountries();
      if (!mounted) return;
      final initial = widget.initialCountry ?? deviceCountryCode();
      setState(() {
        _countries = list;
        if (_countryCode == null && list.any((c) => c.code == initial)) {
          _countryCode = initial;
        }
      });
    } catch (e) {
      debugPrint('Registro: no se pudieron cargar los países: $e');
      if (mounted) setState(() => _countriesFailed = true);
    }
  }

  String _errorText(String code) => switch (code) {
    'required' => L10n.t('register.error.required'),
    'too_long' => L10n.t('register.error.too_long'),
    'outdated' => L10n.t('register.error.terms_outdated'),
    _ => L10n.t('register.error.invalid'),
  };

  /// Error de un campo: primero el del backend, luego el local.
  String? _fieldError(String field, {bool missing = false}) {
    final server = _serverErrors[field];
    if (server != null) return _errorText(server);
    return _triedSave && missing ? _errorText('required') : null;
  }

  String get _countryName {
    final code = _countryCode;
    if (code == null) return '';
    return _countries
            ?.firstWhere(
              (c) => c.code == code,
              orElse: () => Country(code: code, name: code),
            )
            .name ??
        code;
  }

  static String _hhmm(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pickCountry() async {
    final list = _countries;
    if (list == null) return;
    final code = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CountryPicker(countries: list, selected: _countryCode),
    );
    if (code != null) {
      setState(() {
        _countryCode = code;
        _serverErrors = Map.of(_serverErrors)..remove('countryCode');
      });
    }
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: _usageTime ?? const TimeOfDay(hour: 20, minute: 0),
    );
    if (t != null) {
      setState(() {
        _usageTime = t;
        _serverErrors = Map.of(_serverErrors)..remove('usageTime');
      });
    }
  }

  void _showTerms() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(L10n.t('register.terms_title')),
        content: SelectableText(
          L10n.t('register.terms_body', {
            'version': AppConfig.termsVersion,
            'url': AppConfig.termsUrl,
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(L10n.t('common.close')),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    setState(() {
      _triedSave = true;
      _serverErrors = const {};
      _message = null;
    });
    final textOk = _formKey.currentState!.validate();
    if (!textOk ||
        _countryCode == null ||
        _usageTime == null ||
        !_adult ||
        !_terms) {
      return;
    }

    setState(() => _saving = true);
    try {
      final token = await widget.auth.validAccessToken();
      if (token == null) {
        throw ApiException(401, 'no_session');
      }
      final timeZone = await (widget.timeZone ?? deviceTimeZone)();
      await _api.saveProfile(
        token,
        ProfileForm(
          firstName: _firstName.text.trim(),
          lastName: _lastName.text.trim(),
          countryCode: _countryCode!,
          usageTime: _hhmm(_usageTime!),
          timeZone: timeZone,
          language: L10n.lang,
          acceptsTerms: _terms,
          termsVersion: AppConfig.termsVersion,
          confirmsAdult: _adult,
        ),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ProfileValidationException catch (e) {
      if (!mounted) return;
      // timeZone y language no son campos del formulario: los toma la app.
      final device = e.fields.keys.where(
        (k) => k == 'timeZone' || k == 'language',
      );
      setState(() {
        _saving = false;
        _serverErrors = e.fields;
        _message = device.isEmpty
            ? null
            : L10n.t('register.error.generic', {'code': device.join(', ')});
      });
      _formKey.currentState!.validate(); // muestra los errores del backend
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = switch (e) {
          ApiException(code: 'email_in_use') => L10n.t(
            'register.error.email_in_use',
          ),
          ApiException(status: 401) => L10n.t('register.error.session'),
          ApiException(status: 0) => L10n.t('register.error.network'),
          _ => L10n.t('register.error.generic', {'code': e.code}),
        };
      });
    } catch (e) {
      debugPrint('Registro: error al guardar: $e');
      if (!mounted) return;
      setState(() {
        _saving = false;
        _message = L10n.t('register.error.generic', {'code': '$e'});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final errorStyle = TextStyle(color: theme.colorScheme.error, fontSize: 12);
    final email = widget.auth.email ?? '';

    return Scaffold(
      appBar: AppBar(title: Text(L10n.t('register.title'))),
      body: SafeArea(
        // SingleChildScrollView y no ListView: el ListView destruye los
        // campos que salen de la pantalla y validate() ya no los revisa.
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  L10n.t('register.intro'),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 20),

                // Correo (de Cognito, solo lectura)
                TextFormField(
                  key: const Key('register.email'),
                  initialValue: email,
                  enabled: false,
                  decoration: InputDecoration(
                    labelText: L10n.t('register.email'),
                    prefixIcon: const Icon(Icons.email_outlined),
                  ),
                ),
                const SizedBox(height: 16),

                TextFormField(
                  key: const Key('register.firstName'),
                  controller: _firstName,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  maxLength: 80,
                  decoration: InputDecoration(
                    labelText: L10n.t('register.first_name'),
                    prefixIcon: const Icon(Icons.person_outline),
                  ),
                  validator: (v) {
                    final server = _serverErrors['firstName'];
                    if (server != null) return _errorText(server);
                    return (v ?? '').trim().isEmpty
                        ? _errorText('required')
                        : null;
                  },
                ),
                const SizedBox(height: 8),

                TextFormField(
                  key: const Key('register.lastName'),
                  controller: _lastName,
                  textCapitalization: TextCapitalization.words,
                  maxLength: 120,
                  decoration: InputDecoration(
                    labelText: L10n.t('register.last_name'),
                    prefixIcon: const Icon(Icons.badge_outlined),
                  ),
                  validator: (_) {
                    final server = _serverErrors['lastName'];
                    return server == null ? null : _errorText(server);
                  },
                ),
                const SizedBox(height: 8),

                // País
                InkWell(
                  key: const Key('register.country'),
                  onTap: _countries == null || _saving ? null : _pickCountry,
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: L10n.t('register.country'),
                      prefixIcon: const Icon(Icons.public),
                      suffixIcon: _countries == null && !_countriesFailed
                          ? const Padding(
                              padding: EdgeInsets.all(14),
                              child: SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : const Icon(Icons.arrow_drop_down),
                      errorText: _fieldError(
                        'countryCode',
                        missing: _countryCode == null,
                      ),
                    ),
                    isEmpty: _countryCode == null,
                    child: Text(_countryName),
                  ),
                ),
                if (_countriesFailed)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          L10n.t('register.countries_error'),
                          style: errorStyle,
                        ),
                      ),
                      TextButton(
                        onPressed: _loadCountries,
                        child: Text(L10n.t('common.retry')),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),

                // Hora de uso
                InkWell(
                  key: const Key('register.usageTime'),
                  onTap: _saving ? null : _pickTime,
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: L10n.t('register.usage_time'),
                      helperText: L10n.t('register.usage_time_help'),
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.schedule),
                      errorText: _fieldError(
                        'usageTime',
                        missing: _usageTime == null,
                      ),
                    ),
                    isEmpty: _usageTime == null,
                    child: Text(_usageTime == null ? '' : _hhmm(_usageTime!)),
                  ),
                ),
                const SizedBox(height: 16),

                // Confirmación de adulto
                CheckboxListTile(
                  key: const Key('register.adult'),
                  value: _adult,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() {
                          _adult = v ?? false;
                          _serverErrors = Map.of(_serverErrors)
                            ..remove('confirmsAdult');
                        }),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: Text(L10n.t('register.adult')),
                  subtitle:
                      _fieldError('confirmsAdult', missing: !_adult) == null
                      ? null
                      : Text(
                          _fieldError('confirmsAdult', missing: !_adult)!,
                          style: errorStyle,
                        ),
                ),

                // Términos y privacidad
                CheckboxListTile(
                  key: const Key('register.terms'),
                  value: _terms,
                  onChanged: _saving
                      ? null
                      : (v) => setState(() {
                          _terms = v ?? false;
                          _serverErrors = Map.of(_serverErrors)
                            ..remove('acceptsTerms')
                            ..remove('termsVersion');
                        }),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: Text(L10n.t('register.terms')),
                  subtitle: () {
                    final err =
                        _fieldError('acceptsTerms', missing: !_terms) ??
                        _fieldError('termsVersion');
                    return err == null ? null : Text(err, style: errorStyle);
                  }(),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _showTerms,
                    icon: const Icon(Icons.description_outlined),
                    label: Text(L10n.t('register.terms_view')),
                  ),
                ),
                const SizedBox(height: 16),

                if (_message != null) ...[
                  Text(
                    _message!,
                    key: const Key('register.message'),
                    style: errorStyle.copyWith(fontSize: 14),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                ],

                ElevatedButton(
                  key: const Key('register.save'),
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(L10n.t('register.save')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Lista de países con buscador (hoja inferior).
class _CountryPicker extends StatefulWidget {
  final List<Country> countries;
  final String? selected;

  const _CountryPicker({required this.countries, this.selected});

  @override
  State<_CountryPicker> createState() => _CountryPickerState();
}

class _CountryPickerState extends State<_CountryPicker> {
  String _query = '';

  // Sin tildes ni mayúsculas: "peru" encuentra "Perú".
  static String _plain(String s) {
    const from = 'áàâäãåéèêëíìîïóòôöõúùûüñçÁÀÂÄÃÅÉÈÊËÍÌÎÏÓÒÔÖÕÚÙÛÜÑÇ';
    const to = 'aaaaaaeeeeiiiiooooouuuuncaaaaaaeeeeiiiiooooouuuunc';
    final b = StringBuffer();
    for (final ch in s.split('')) {
      final i = from.indexOf(ch);
      b.write(i >= 0 ? to[i] : ch);
    }
    return b.toString().toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final q = _plain(_query.trim());
    final list = q.isEmpty
        ? widget.countries
        : widget.countries.where((c) => _plain(c.name).contains(q)).toList();

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.75,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  key: const Key('register.countrySearch'),
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: L10n.t('register.country_search'),
                    prefixIcon: const Icon(Icons.search),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (_, i) {
                    final c = list[i];
                    return ListTile(
                      title: Text(c.name),
                      selected: c.code == widget.selected,
                      trailing: c.code == widget.selected
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.of(context).pop(c.code),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

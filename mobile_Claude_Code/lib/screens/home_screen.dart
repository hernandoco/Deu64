import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:just_audio/just_audio.dart';

import '../api.dart';
import '../audio_cache_manager.dart';
import '../image_cache_manager.dart';
import '../l10n/l10n.dart';
import '../models.dart';
import '../services/auth_service.dart';
import '../theme/app_theme.dart';
import '../widgets/menu_illustrations.dart';
import 'challenge_screen.dart';
import 'info_screen.dart';
import 'loading_screen.dart';
import 'prayer_screen.dart';
import 'quiz_carousel_screen.dart';
import 'scenes_carousel_screen.dart';

/// Color de un segmento de la frase del Home (campo `c` de `ui.json`).
TextStyle? _verseColor(String? name) => switch (name) {
  'orange' => const TextStyle(color: Color(0xFFE8590C)),
  'teal' => const TextStyle(color: Color(0xFF0B8A7A)),
  'pink' => const TextStyle(color: Color(0xFFD6336C)),
  _ => null,
};

/// Pantalla principal: se muestra después del login y de cargar el tema.
class HomeScreen extends StatefulWidget {
  final TopicResponse topic;

  /// Caché de las imágenes de escenas. Si es null se usa
  /// [sceneImagesCacheManager] (la de la app); los tests pasan una propia.
  final BaseCacheManager? imageCacheManager;

  /// Sesión del usuario (para cerrar sesión). Si es null se usa uno nuevo.
  final AuthService? authService;

  const HomeScreen({
    super.key,
    required this.topic,
    this.imageCacheManager,
    this.authService,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _tab = 0;

  void _goHome() => setState(() => _tab = 0);

  @override
  Widget build(BuildContext context) {
    // En Enseñanzas o Ministerio, "atrás" vuelve al Home en vez de cerrar
    // la app. En el Home sí la cierra.
    return PopScope(
      canPop: _tab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goHome();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _tab,
          children: [
            _HomeTab(
              topic: widget.topic,
              imageCacheManager: widget.imageCacheManager,
              authService: widget.authService,
            ),
            InfoScreen(
              title: L10n.t('nav.teachings'),
              load: ApiClient().fetchTeachings,
              icon: Icons.school_rounded,
              color: kTitleDevocional,
              onBack: _goHome,
            ),
            InfoScreen(
              title: L10n.t('nav.ministry'),
              load: ApiClient().fetchMinistry,
              icon: Icons.church_rounded,
              color: kTitleDevocional,
              onBack: _goHome,
            ),
          ],
        ),
        bottomNavigationBar: SafeArea(
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(32),
              boxShadow: kCardShadow,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(32),
              child: NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                destinations: [
                  NavigationDestination(
                    icon: Icon(Icons.home_rounded, color: kOnSurfaceVariant),
                    selectedIcon: Icon(Icons.home_rounded),
                    label: L10n.t('nav.home'),
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.school_rounded, color: kOnSurfaceVariant),
                    selectedIcon: Icon(Icons.school_rounded),
                    label: L10n.t('nav.teachings'),
                  ),
                  NavigationDestination(
                    icon: Icon(Icons.church_rounded, color: kOnSurfaceVariant),
                    selectedIcon: Icon(Icons.church_rounded),
                    label: L10n.t('nav.ministry'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeTab extends StatefulWidget {
  final TopicResponse topic;
  final BaseCacheManager? imageCacheManager;
  final AuthService? authService;

  const _HomeTab({
    required this.topic,
    this.imageCacheManager,
    this.authService,
  });

  @override
  State<_HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<_HomeTab> {
  final _api = ApiClient();

  // Versículo del día (backend). Null mientras carga o si falla sin caché.
  VerseResponse? _verse;

  // Mensaje de hoy en audio.
  AudioMessageResponse? _audio;
  Future<void>? _audioFetch; // petición en curso de los datos del audio
  AudioPlayer? _player; // se crea la primera vez que se pulsa play
  bool _audioReady = false;
  bool _audioLoading = false;
  bool _playing = false;
  bool _changingLanguage = false; // cargando textos y tema del idioma nuevo
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  @override
  void initState() {
    super.initState();
    _loadDailyContent();
  }

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _loadDailyContent() async {
    _api
        .fetchVerse()
        .then((v) {
          if (mounted) setState(() => _verse = v);
        })
        .catchError((_) {});
    _audioFetch = _api
        .fetchAudioMessage()
        .then((a) {
          if (mounted) setState(() => _audio = a);
          // Descarga el audio en segundo plano para que ya esté guardado
          // (y suene sin esperar ni sin red) cuando el usuario pulse play.
          if (a.audioUrl.isNotEmpty) getAudioFile(_audioUrl(a)).ignore();
        })
        .catchError((_) {});
  }

  // El archivo de audio también depende del idioma.
  String _audioUrl(AudioMessageResponse a) {
    final uri = Uri.parse(a.audioUrl);
    return uri
        .replace(queryParameters: {...uri.queryParameters, 'lang': L10n.lang})
        .toString();
  }

  void _showSnack(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _togglePlay() async {
    if (_audioLoading) return; // ya hay una carga en curso
    // Si el usuario pulsa play antes de que lleguen los datos del audio (sin
    // red tardan hasta que vence el timeout y se usa la copia guardada), se
    // espera a esa petición en vez de decir que no está disponible.
    if (_audio == null && _audioFetch != null) {
      setState(() => _audioLoading = true);
      await _audioFetch;
      if (!mounted) return;
      setState(() => _audioLoading = false);
    }
    final audio = _audio;
    if (audio == null || audio.audioUrl.isEmpty) {
      _showSnack(L10n.t('snack.audio_unavailable'));
      return;
    }

    try {
      var player = _player;
      if (player == null) {
        player = AudioPlayer();
        _player = player;
        player.playerStateStream.listen((st) {
          if (st.processingState == ProcessingState.completed) {
            player!.pause();
            player.seek(Duration.zero);
          }
          if (mounted) {
            setState(() {
              _playing =
                  st.playing && st.processingState != ProcessingState.completed;
            });
          }
        });
        player.positionStream.listen((p) {
          if (mounted) setState(() => _position = p);
        });
        player.durationStream.listen((d) {
          if (mounted) setState(() => _duration = d ?? Duration.zero);
        });
      }

      if (!_audioReady) {
        setState(() => _audioLoading = true);
        // Se reproduce desde el archivo guardado; si no hay copia local ni se
        // pudo descargar, se transmite directamente desde el backend.
        final file = await getAudioFile(_audioUrl(audio));
        if (file != null) {
          await player.setFilePath(file.path);
        } else {
          await player.setUrl(_audioUrl(audio));
        }
        _audioReady = true;
        if (mounted) setState(() => _audioLoading = false);
      }

      if (player.playing) {
        await player.pause();
      } else {
        await player.play();
      }
    } catch (_) {
      if (mounted) setState(() => _audioLoading = false);
      _showSnack(L10n.t('snack.audio_failed'));
    }
  }

  // Devocional: solo la historia (escenas). Se abre con push para poder
  // volver al Home con la flecha atrás.
  void _openDevocional() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ScenesCarouselScreen(
          topic: widget.topic,
          cacheManager: widget.imageCacheManager,
        ),
      ),
    );
  }

  // Preguntas del devocional: frame aparte, independiente de la historia.
  void _openPreguntas() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => QuizCarouselScreen(topicId: widget.topic.topicId),
      ),
    );
  }

  void _openOracion() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const PrayerScreen()));
  }

  void _openReto() {
    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const ChallengeScreen()));
  }

  // Cambia el idioma: guarda la elección, recarga textos y tema, y reemplaza
  // el Home (sin volver a pedir login). Verso, audio, oración, etc. se
  // vuelven a pedir porque el nuevo Home los carga al iniciarse.
  //
  // 12-dic-2026: textos y tema se piden en paralelo (sin red se espera un
  // solo timeout de 6 s, no dos seguidos), se muestra un indicador mientras
  // tanto y, si el tema no se puede cargar, se vuelve al idioma anterior.
  Future<void> _changeLanguage(String code) async {
    if (code == L10n.lang || _changingLanguage) return;
    final nav = Navigator.of(context);
    final cache = widget.imageCacheManager;
    final previous = L10n.lang;
    setState(() => _changingLanguage = true);
    try {
      // setLanguage cambia L10n.lang antes de su primer await, así que
      // fetchTopic ya pide (y guarda) el tema en el idioma nuevo.
      final results = await Future.wait([
        L10n.setLanguage(code),
        _api.fetchTopic(),
      ]);
      nav.pushReplacement(
        MaterialPageRoute(
          builder: (_) => HomeScreen(
            topic: results[1] as TopicResponse,
            imageCacheManager: cache,
            authService: widget.authService,
          ),
        ),
      );
    } catch (_) {
      await L10n.setLanguage(previous);
      if (!mounted) return;
      setState(() => _changingLanguage = false);
      _showSnack(L10n.t('snack.language_failed'));
    }
  }

  // Cierra la sesión (tras confirmar) y vuelve al inicio, que pide el login.
  Future<void> _logout() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(L10n.t('home.logout_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L10n.t('common.cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(L10n.t('home.logout')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final nav = Navigator.of(context);
    final auth = widget.authService ?? AuthService();
    await auth.logout();
    nav.pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => LoadingScreen(
          authService: auth,
          imageCacheManager: widget.imageCacheManager,
        ),
      ),
      (_) => false,
    );
  }

  // Ayuda, Premios y Donación: contenido del backend.
  void _openInfo(
    String title,
    Future<InfoContent> Function() load,
    IconData icon,
    Color color,
  ) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            InfoScreen(title: title, load: load, icon: icon, color: color),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    // Marco del pastor: +20 % respecto al tamaño anterior (0.48 -> 0.576).
    final headerHeight = height * 0.576;
    const overlap = 40.0;

    final content = SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1) Marco del niño pastor con mensaje (fondo blanco)
          Stack(
            children: [
          Container(
            height: headerHeight,
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
              boxShadow: kCardShadow,
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                // espacio inferior para la tarjeta superpuesta
                padding: const EdgeInsets.fromLTRB(24, 16, 24, overlap + 12),
                // Tarjeta de color + imagen del pastor unidas en un solo
                // bloque; la tarjeta se desvanece sobre el borde de la foto.
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFFF1E6FF), Color(0xFFFFF1DC)],
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(14, 14, 6, 12),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Flexible(
                                  child: Text.rich(
                                    TextSpan(
                                      style: const TextStyle(
                                        fontFamily: 'GochiHand',
                                        fontSize: 22.5,
                                        height: 1.3,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF4A2C8F),
                                      ),
                                      children: [
                                        for (final seg in L10n.segments(
                                          'home.verse_segments',
                                        ))
                                          TextSpan(
                                            text: seg['t'] as String? ?? '',
                                            style: _verseColor(
                                              seg['c'] as String?,
                                            ),
                                          ),
                                      ],
                                    ),
                                    overflow: TextOverflow.fade,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                // Cita al final del título, alineada a la derecha
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: Text(
                                    L10n.t('home.verse_ref'),
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleLarge
                                        ?.copyWith(
                                          color: const Color(0xFF6A3FD0),
                                          fontFamily: 'GochiHand',
                                          fontSize: 18.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 1,
                                        ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        // Mitad derecha: pastor animado (PNG sin fondo)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(0, 8, 8, 8),
                            child: Image.asset(
                              'assets/images/pastor_infantil.png',
                              fit: BoxFit.contain,
                              alignment: Alignment.center,
                              semanticLabel: L10n.t('home.pastor_alt'),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
              Positioned(
                top: 0,
                right: 8,
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _LanguageButton(onSelected: _changeLanguage),
                      IconButton(
                        tooltip: L10n.t('home.logout'),
                        icon: const Icon(
                          Icons.logout_rounded,
                          color: Color(0xFF4A2C8F),
                        ),
                        onPressed: _logout,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          // 2) Tarjeta de iconos, superpuesta a la imagen
          Transform.translate(
            offset: const Offset(0, -overlap),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: kCardShadow,
                ),
                child: Row(
                  children: [
                    _MenuItem(
                      illustration: const BookIllustration(),
                      label: L10n.t('menu.devotional'),
                      background: kMenuDevocional,
                      onTap: _openDevocional,
                    ),
                    _MenuItem(
                      illustration: const HelpIllustration(),
                      label: L10n.t('menu.help'),
                      background: kMenuAyuda,
                      onTap: () => _openInfo(
                        L10n.t('menu.help'),
                        _api.fetchHelp,
                        Icons.help_rounded,
                        kTitleReto,
                      ),
                    ),
                    _MenuItem(
                      illustration: const TrophyIllustration(),
                      label: L10n.t('menu.awards'),
                      background: kMenuPremios,
                      onTap: () => _openInfo(
                        L10n.t('menu.awards'),
                        _api.fetchAwards,
                        Icons.emoji_events_rounded,
                        kTitlePreguntas,
                      ),
                    ),
                    _MenuItem(
                      illustration: const PiggyIllustration(),
                      label: L10n.t('menu.donation'),
                      background: kMenuDonacion,
                      onTap: () => _openInfo(
                        L10n.t('menu.donation'),
                        _api.fetchDonations,
                        Icons.favorite_rounded,
                        kTitleOracion,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // Lo que sigue compensa el desplazamiento de -overlap.
          Transform.translate(
            offset: const Offset(0, -overlap),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 16),
                  _VoiceCard(
                    playing: _playing,
                    loading: _audioLoading,
                    title: _audio?.title,
                    progress: _duration.inMilliseconds > 0
                        ? (_position.inMilliseconds / _duration.inMilliseconds)
                              .clamp(0.0, 1.0)
                        : 0,
                    onToggle: _togglePlay,
                  ),
                  const SizedBox(height: 16),
                  _VerseCard(
                    label: L10n.t('home.verse_label'),
                    verse: _verse?.verse ?? '...',
                    description: _verse?.description,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    L10n.t('home.devotional_today'),
                    style: sectionTitleStyle(kTitleDevocional),
                  ),
                  const SizedBox(height: 12),
                  _TopicCard(
                    topic: widget.topic,
                    onTap: _openDevocional,
                    imageCacheManager: widget.imageCacheManager,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    L10n.t('home.questions_title'),
                    style: sectionTitleStyle(kTitlePreguntas),
                  ),
                  const SizedBox(height: 12),
                  _TopicCard(
                    topic: widget.topic,
                    onTap: _openPreguntas,
                    subtitle: L10n.t('home.questions_subtitle'),
                    tooltip: L10n.t('tooltip.open_questions'),
                    icon: Icons.quiz_rounded,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    L10n.t('home.prayer_title'),
                    style: sectionTitleStyle(kTitleOracion),
                  ),
                  const SizedBox(height: 12),
                  _TopicCard(
                    topic: widget.topic,
                    onTap: _openOracion,
                    subtitle: L10n.t('home.prayer_subtitle'),
                    tooltip: L10n.t('tooltip.open_prayer'),
                    icon: Icons.volunteer_activism_rounded,
                    iconColors: const [Color(0xFFF48FB1), Color(0xFFD6336C)],
                  ),
                  const SizedBox(height: 24),
                  Text(L10n.t('home.challenge_title'), style: sectionTitleStyle(kTitleReto)),
                  const SizedBox(height: 12),
                  _TopicCard(
                    topic: widget.topic,
                    onTap: _openReto,
                    subtitle: L10n.t('home.challenge_subtitle'),
                    tooltip: L10n.t('tooltip.open_challenge'),
                    icon: Icons.flag_rounded,
                    iconColors: const [Color(0xFF4DB6AC), Color(0xFF00897B)],
                  ),
                  const SizedBox(height: overlap),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    // Mientras se cambia de idioma: velo con indicador que bloquea los toques.
    return Stack(
      children: [
        content,
        if (_changingLanguage) ...[
          const Positioned.fill(
            child: ModalBarrier(dismissible: false, color: Colors.black26),
          ),
          const Positioned.fill(
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      ],
    );
  }
}

class _MenuItem extends StatelessWidget {
  final CustomPainter illustration;
  final String label;
  final Color background;
  final VoidCallback onTap;

  const _MenuItem({
    required this.illustration,
    required this.label,
    required this.background,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Semantics(
          button: true,
          label: label,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Ilustración 3D a todo color sobre cuadro pastel redondeado,
              // con degradado suave y borde blanco (como el modelo).
              Container(
                width: 76,
                height: 76,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color.lerp(background, Colors.white, 0.6)!,
                      background,
                    ],
                  ),
                  border: Border.all(color: Colors.white, width: 2),
                  boxShadow: [
                    BoxShadow(
                      color: Color.lerp(
                        background,
                        Colors.black,
                        0.25,
                      )!.withValues(alpha: 0.35),
                      blurRadius: 12,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                child: CustomPaint(
                  size: const Size.square(60),
                  painter: illustration,
                ),
              ),
              const SizedBox(height: 8),
              Text(label, style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceCard extends StatelessWidget {
  final bool playing;
  final bool loading;
  final String? title;
  final double progress;
  final VoidCallback onToggle;

  const _VoiceCard({
    required this.playing,
    required this.loading,
    required this.title,
    required this.progress,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final primary = Theme.of(context).colorScheme.primary;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: kBrandGradient,
        borderRadius: BorderRadius.circular(28),
        boxShadow: kCardShadow,
      ),
      child: Row(
        children: [
          IconButton.filled(
            onPressed: onToggle,
            tooltip: playing
                ? L10n.t('tooltip.pause')
                : L10n.t('tooltip.listen'),
            style: IconButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: primary,
              fixedSize: const Size(56, 56),
            ),
            icon: loading
                ? const SizedBox(
                    width: 26,
                    height: 26,
                    child: CircularProgressIndicator(strokeWidth: 3),
                  )
                : Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 32,
                  ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  L10n.t('home.voice_title'),
                  style: text.titleMedium?.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 2),
                Text(
                  title ?? L10n.t('home.tap_to_listen'),
                  style: text.bodyMedium?.copyWith(color: Colors.white70),
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    color: Colors.white,
                    backgroundColor: const Color(0x55FFFFFF),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _VerseCard extends StatelessWidget {
  final String label;
  final String verse;
  final String? description;

  const _VerseCard({
    required this.label,
    required this.verse,
    this.description,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final primary = Theme.of(context).colorScheme.primary;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28),
        boxShadow: kCardShadow,
      ),
      child: Row(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: const BoxDecoration(
              color: kTileDevocional,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.auto_stories_rounded, color: primary),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: text.labelLarge?.copyWith(color: primary)),
                const SizedBox(height: 2),
                Text(verse, style: text.titleLarge),
                if (description != null && description!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    description!,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyMedium?.copyWith(color: kOnSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TopicCard extends StatelessWidget {
  final TopicResponse topic;
  final VoidCallback onTap;

  final String? subtitle;
  final BaseCacheManager? imageCacheManager;
  final String? tooltip;

  /// Si se indica, reemplaza la miniatura por un icono sobre fondo de color.
  final IconData? icon;

  /// Degradado del icono (solo aplica cuando [icon] no es nulo).
  final List<Color> iconColors;

  const _TopicCard({
    required this.topic,
    required this.onTap,
    this.subtitle,
    this.imageCacheManager,
    this.tooltip,
    this.icon,
    this.iconColors = const [Color(0xFFFFB74D), Color(0xFFF57C00)],
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final thumb = topic.scenes.isNotEmpty ? topic.scenes.first.imageUrl : null;
    final placeholder = Image.asset(
      'assets/images/placeholder.jpg',
      fit: BoxFit.cover,
    );

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(28),
        boxShadow: kCardShadow,
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(28),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: SizedBox(
                  width: 88,
                  height: 88,
                  child: icon != null
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: iconColors,
                            ),
                          ),
                          child: Icon(icon, size: 48, color: Colors.white),
                        )
                      : thumb == null
                      ? placeholder
                      : CachedNetworkImage(
                          imageUrl: thumb,
                          cacheManager:
                              imageCacheManager ?? sceneImagesCacheManager,
                          fit: BoxFit.cover,
                          placeholder: (_, _) => placeholder,
                          errorWidget: (_, _, _) => placeholder,
                        ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      topic.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      // Misma fuente manuscrita de los títulos, en morado
                      // oscuro (onSurface del tema)
                      style: sectionTitleStyle(
                        const Color(0xFF2B2350),
                      ).copyWith(fontSize: 22),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle ?? L10n.t('home.scenes_count', {'n': topic.scenes.length}),
                      style: text.bodyMedium?.copyWith(
                        color: kOnSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: onTap,
                tooltip: tooltip ?? L10n.t('tooltip.open_devotional'),
                style: IconButton.styleFrom(
                  backgroundColor: scheme.primary,
                  fixedSize: const Size(56, 56),
                ),
                icon: const Icon(Icons.play_arrow_rounded, size: 32),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// Botón de la cabecera del Home para elegir el idioma.
class _LanguageButton extends StatelessWidget {
  final ValueChanged<String> onSelected;

  const _LanguageButton({required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: L10n.t('home.language'),
      icon: const Icon(Icons.language_rounded, color: Color(0xFF4A2C8F)),
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final e in L10n.languages.entries)
          CheckedPopupMenuItem<String>(
            value: e.key,
            checked: e.key == L10n.lang,
            child: Text(e.value),
          ),
      ],
    );
  }
}

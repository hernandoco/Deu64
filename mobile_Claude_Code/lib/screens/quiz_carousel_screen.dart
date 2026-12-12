import 'package:flutter/material.dart';
import '../l10n/l10n.dart';

import '../api.dart';
import '../models.dart';
import 'result_screen.dart';

class QuizCarouselScreen extends StatefulWidget {
  final String topicId;
  const QuizCarouselScreen({super.key, required this.topicId});

  @override
  State<QuizCarouselScreen> createState() => _QuizCarouselScreenState();
}

class _QuizCarouselScreenState extends State<QuizCarouselScreen> {
  final _pageCtrl = PageController();
  int _index = 0;

  bool _loading = true;
  String? _error;
  List<Question> _questions = [];

  // null = sin responder, 0/1/... = opción elegida
  List<int?> _selected = [];

  int get _score {
    int s = 0;
    for (int i = 0; i < _questions.length; i++) {
      final sel = _selected[i];
      if (sel == null) continue;
      if (_questions[i].options[sel].isCorrect) s++;
    }
    return s;
  }

  @override
  void initState() {
    super.initState();
    _loadQuestions();
  }

  // 12-dic-2026: si falla se guarda el detalle técnico solo para el log; la
  // pantalla muestra un mensaje claro y el botón Reintentar.
  Future<void> _loadQuestions() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = ApiClient();
      final resp = await api.fetchQuestions(widget.topicId);
      if (!mounted) return;
      setState(() {
        _questions = resp.questions;
        _selected = List<int?>.filled(_questions.length, null);
        _loading = false;
      });
    } catch (e) {
      debugPrint('Quiz: no se pudieron cargar las preguntas: $e');
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  void _prev() {
    if (_index <= 0) return;
    _pageCtrl.previousPage(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOut,
    );
  }

  void _next() {
    if (_index < _questions.length - 1) {
      _pageCtrl.nextPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeInOut,
      );
    } else {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ResultScreen(score: _score, total: _questions.length),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: Text(L10n.t('quiz.title'))),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.wifi_off_rounded, size: 56),
                const SizedBox(height: 16),
                Text(L10n.t('quiz.error'), textAlign: TextAlign.center),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: _loadQuestions,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(L10n.t('common.retry')),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_questions.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(L10n.t('quiz.title'))),
        body: Center(child: Text(L10n.t('quiz.empty'))),
      );
    }

    final isFirst = _index == 0;
    final isLast = _index == _questions.length - 1;
//    final selectedCurrent = _selected[_index];// ya no se necesita porque se puede devolver

    return Scaffold(
      appBar: AppBar(
        title: Text(L10n.t('quiz.progress', {'i': _index + 1, 'total': _questions.length})),
      ),
      body: PageView.builder(
        controller: _pageCtrl,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: _questions.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (_, i) {
          final q = _questions[i];
          final sel = _selected[i];

          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Pregunta y opciones con scroll: su largo depende de preguntas.json
                Expanded(
                  child: ListView(
                    children: [
                      Text(
                        q.question,
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (q.recommendation.isNotEmpty)
                        Text(
                          q.recommendation,
                          style: const TextStyle(color: Colors.black54),
                        ),
                      const SizedBox(height: 16),
                      // RadioGroup maneja la opción seleccionada (reemplaza
                      // groupValue/onChanged en cada RadioListTile, obsoletos)
                      RadioGroup<int>(
                        groupValue: sel,
                        onChanged: (v) {
                          setState(() => _selected[i] = v);
                        },
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: List.generate(q.options.length, (optIndex) {
                            final opt = q.options[optIndex];
                            return Card(
                              child: RadioListTile<int>(
                                value: optIndex,
                                title: Text(opt.text),
                              ),
                            );
                          }),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Botones Anterior / Siguiente
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton(
                        onPressed: isFirst ? null : _prev,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: Colors.red.shade200,
                          disabledForegroundColor: Colors.white70,
                        ),
                        child: Text(L10n.t('quiz.prev')),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton(
                        // Solo exigir selección para avanzar desde la pregunta actual //cambiado para devolver sin responder 
                        //onPressed: selectedCurrent == null ? null : _next,
                        onPressed: _next,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.orange,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: Colors.orange.shade200,
                          disabledForegroundColor: Colors.white70,
                        ),
                        child: Text(isLast ? L10n.t('quiz.finish') : L10n.t('quiz.next')),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }
}
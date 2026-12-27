import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'error_memory_service.dart';
import 'location_agent_service.dart';
import 'runtime_introspection_service.dart';
import 'system_monitor_service.dart';
import 'terminal_service.dart';

/// Uma nota interna da IA ("diário do pensamento").
class SelfNote {
  final DateTime timestamp;
  final String severity; // info | aviso | erro | ideia
  final String source;
  final String text;

  const SelfNote({
    required this.timestamp,
    required this.severity,
    required this.source,
    required this.text,
  });

  Map<String, dynamic> toJson() => {
        't': timestamp.toIso8601String(),
        's': severity,
        'c': source,
        'x': text,
      };

  static SelfNote fromJson(Map<String, dynamic> j) => SelfNote(
        timestamp: DateTime.tryParse(j['t'] as String? ?? '') ??
            DateTime.now(),
        severity: j['s'] as String? ?? 'info',
        source: j['c'] as String? ?? 'loop',
        text: j['x'] as String? ?? '',
      );

  String get when => '${_2(timestamp.hour)}:${_2(timestamp.minute)}';
  static String _2(int n) => n.toString().padLeft(2, '0');
}

/// Evento emitido ao vivo para o painel SELF//MIND (e para a app).
class SelfMindEvent {
  final DateTime timestamp;
  final String kind; // tick | note | think | think_done | think_error | state
  final String message;
  const SelfMindEvent({
    required this.timestamp,
    required this.kind,
    required this.message,
  });
}

/// A IA "viva": um loop que corre enquanto a app está aberta, independente
/// das mensagens do utilizador.
///
/// - Observador determinístico (30s): fingerprints de estado → deteta erros,
///   mudanças de serviços, km, anomalias de sistema → guarda self-notes.
/// - Reflexão (LLM, opcional, toggle): a IA pensa por dentro sobre o seu
///   próprio estado e grava observações/ideias.
class SelfAwarenessService {
  SelfAwarenessService._();
  static final SelfAwarenessService instance = SelfAwarenessService._();

  static const int defaultObserverIntervalS = 30;
  static const int defaultReflectIntervalS = 600;
  static const int _maxNotes = 300;

  /// Limiar de CPU (do SISTEMA, 0-100) a partir do qual se regista aviso.
  /// 92 = quase todos os núcleos ocupados; a app não deve reclamar por
  /// rotinas normais de sistema.
  static const int defaultCpuWarnPct = 92;

  /// Uma nota de telemetria só entra no contexto da IA durante esta janela;
  /// depois disso é esquecida (evita reclamações permanentes).
  static const Duration telemetryFreshWindow = Duration(minutes: 5);

  /// Intervalo mínimo entre dois avisos do mesmo tipo (CPU/bateria).
  static const Duration systemWarnCooldown = Duration(minutes: 10);

  /// Janela de deduplicação: nota igual (severity+source+texto) dentro
  /// desta janela atualiza a existente em vez de empilhar duplicados.
  static const Duration noteDedupeWindow = Duration(minutes: 20);

  AiService? _ai;
  final List<SelfNote> _notes = [];
  Timer? _observerTimer;
  Timer? _reflectTimer;

  bool _reflectionEnabled = false;
  int _observerIntervalS = defaultObserverIntervalS;
  int _reflectIntervalS = defaultReflectIntervalS;
  int _cpuWarnPct = defaultCpuWarnPct;
  bool _reflecting = false;
  bool _running = false;
  String? _lastReflection;
  DateTime? _lastReflectionAt;
  DateTime? _lastActivityAt;
  String _lastQuickLine = '';

  final StreamController<SelfMindEvent> _events =
      StreamController<SelfMindEvent>.broadcast();

  Stream<SelfMindEvent> get events => _events.stream;
  List<SelfNote> get notes => List.unmodifiable(_notes);
  bool get reflectionEnabled => _reflectionEnabled;
  bool get reflecting => _reflecting;
  bool get running => _running;
  String? get lastReflection => _lastReflection;
  DateTime? get lastReflectionAt => _lastReflectionAt;
  DateTime? get lastActivityAt => _lastActivityAt;
  int get observerIntervalS => _observerIntervalS;
  int get reflectIntervalS => _reflectIntervalS;
  int get cpuWarnPct => _cpuWarnPct;

  // Fingerprints para deteção de mudanças.
  int _lastTermErrors = 0;
  int _lastErrorMem = 0;
  bool _lastAcc = false;
  bool _lastTask = false;
  double _lastKm = 0;
  DateTime? _lastCpuWarnAt;
  DateTime? _lastBatteryWarnAt;

  Future<void> start(AiService ai) async {
    _ai = ai;
    await _loadPrefs();
    await _loadNotes();
    _running = true;
    _startTimers();
    _emit('state', 'viva — loop iniciado '
        '(observador/${_observerIntervalS}s, reflexão ${_reflectIntervalS}s)');
  }

  void stop() {
    _running = false;
    _observerTimer?.cancel();
    _observerTimer = null;
    _reflectTimer?.cancel();
    _reflectTimer = null;
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    _reflectionEnabled = prefs.getBool('self_reflection_enabled') ?? false;
    _observerIntervalS = prefs.getInt('self_observer_interval_s') ??
        defaultObserverIntervalS;
    _reflectIntervalS = prefs.getInt('self_reflect_interval_s') ??
        defaultReflectIntervalS;
    _cpuWarnPct = prefs.getInt('self_cpu_warn_pct') ?? defaultCpuWarnPct;
    if (_observerIntervalS < 5) _observerIntervalS = 5;
    if (_reflectIntervalS < 10) _reflectIntervalS = 10;
    if (_cpuWarnPct < 50) _cpuWarnPct = 50;
    if (_cpuWarnPct > 100) _cpuWarnPct = 100;
  }

  Future<void> setCpuWarnPct(int pct) async {
    _cpuWarnPct = pct.clamp(50, 100);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('self_cpu_warn_pct', _cpuWarnPct);
    _emit('state', 'limiar de cpu alto = $_cpuWarnPct%');
  }

  Future<File> _notesFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/self_mind_notes.json');
  }

  Future<void> _loadNotes() async {
    try {
      final f = await _notesFile();
      if (!await f.exists()) return;
      final list = jsonDecode(await f.readAsString()) as List;
      _notes
        ..clear()
        ..addAll(list.map((e) => SelfNote.fromJson((e as Map).cast<String, dynamic>())));
      _notes.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      if (_notes.length > _maxNotes) {
        _notes.removeRange(_maxNotes, _notes.length);
      }
    } catch (_) {}
  }

  Future<void> _saveNotes() async {
    try {
      final f = await _notesFile();
      await f.writeAsString(
        jsonEncode(_notes.map((n) => n.toJson()).toList()),
      );
    } catch (_) {}
  }

  void _startTimers() {
    _observerTimer?.cancel();
    _reflectTimer?.cancel();
    _observerTimer =
        Timer.periodic(Duration(seconds: _observerIntervalS), (_) => _observe());
    _reflectTimer =
        Timer.periodic(Duration(seconds: _reflectIntervalS), (_) => _reflect());
  }

  Future<void> setReflectionEnabled(bool value) async {
    _reflectionEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('self_reflection_enabled', value);
    _emit('state', value ? 'reflexão ligada' : 'reflexão desligada');
  }

  Future<void> setObserverInterval(int seconds) async {
    _observerIntervalS = seconds < 5 ? 5 : seconds;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('self_observer_interval_s', _observerIntervalS);
    _startTimers();
  }

  Future<void> setReflectInterval(int seconds) async {
    _reflectIntervalS = seconds < 10 ? 10 : seconds;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('self_reflect_interval_s', _reflectIntervalS);
    _startTimers();
  }

  Future<void> clearNotes() async {
    _notes.clear();
    await _saveNotes();
    _emit('state', 'notas internas limpas');
  }

  /// Bloco compacto injetado no contexto de cada mensagem — a IA
  /// "sente-se" continuamente sem custo de tokens relevante.
  ///
  /// Notas de telemetria (source 'sistema') não críticas são consideradas
  /// obsoletas após [telemetryFreshWindow] e deixadas de fora: caso
  /// contrário a IA reclamava do próprio CPU alto em todas as respostas.
  String contextForAI({int recentNotes = 2}) {
    final now = DateTime.now();
    final line = _lastQuickLine.isEmpty ? null : _lastQuickLine;
    final buf = StringBuffer();
    if (line != null) buf.writeln('SELF-SNAPSHOT: $line');
    final relevant = _notes.where((n) {
      if (!_isTelemetryNote(n)) return true;
      return now.difference(n.timestamp) <= telemetryFreshWindow;
    }).toList();
    if (relevant.isNotEmpty) {
      final recent = relevant.take(recentNotes);
      buf.writeln('SELF-NOTES (recentes):');
      for (final n in recent) {
        buf.writeln('- [${n.when}] ${n.severity}: ${n.text.replaceAll('\n', ' ')}');
      }
    }
    return buf.toString().trim();
  }

  static bool _isTelemetryNote(SelfNote n) =>
      n.source == 'sistema' && n.severity != 'erro';

  String notesText({int limit = 10}) {
    if (_notes.isEmpty) {
      return 'Sem notas internas guardadas ainda.';
    }
    final take = limit < 1 ? 10 : limit;
    final sb = StringBuffer('DIÁRIO INTERNO DA IA (${_notes.length} notas):');
    for (final n in _notes.take(take)) {
      sb.writeln(
        '- ${n.timestamp.toIso8601String()} [${n.severity}/${n.source}] ${n.text}',
      );
    }
    return sb.toString();
  }

  // ── Observador determinístico ─────────────────────────────────────────

  Future<void> _observe() async {
    if (!_running) return;
    _lastActivityAt = DateTime.now();
    try {
      await _collectFacts();
    } catch (_) {}
    _emit('tick', 'batimento às ${_hhmm(DateTime.now())} — tudo alinhado');
  }

  Future<void> _collectFacts() async {
    final intro = RuntimeIntrospectionService.instance;

    // Erros no terminal.
    final entries = TerminalService.instance.entries;
    int termErrors = 0;
    String? lastErrText;
    for (final e in entries) {
      final isErr = e.type == TerminalEntryType.error ||
          (e.status != null && e.status!.toUpperCase().contains('ERROR'));
      if (isErr) {
        termErrors++;
        lastErrText ??= e.text;
      }
    }
    if (termErrors > _lastTermErrors && lastErrText != null) {
      _note('erro', 'erro no terminal: '
          '${lastErrText.replaceAll('\n', ' ').trim()}', 'terminal');
    }
    _lastTermErrors = termErrors;

    // Memória de erros.
    try {
      final errMem = await ErrorMemoryService.getEntries();
      if (errMem.length > _lastErrorMem && _lastErrorMem > 0) {
        _note('info', 'nova lição de erro gravada '
            '(total agora ${errMem.length})', 'memória');
      }
      _lastErrorMem = errMem.length;
    } catch (_) {}

    // Acessibilidade.
    final screen = intro.screen;
    if (screen != null) {
      try {
        final acc = await screen.isServiceRunning();
        if (acc != _lastAcc) {
          if (!acc) {
            _note('aviso', 'perdi o serviço de acessibilidade — já não '
                'consigo ler nem clicar no ecrã', 'serviços');
          } else {
            _note('info', 'serviço de acessibilidade ficou ativo — '
                'posso voltar a ver o ecrã', 'serviços');
          }
        }
        _lastAcc = acc;
      } catch (_) {}
    }

    // Tarefa a correr.
    final task = intro.handler?.isTaskRunning ?? false;
    if (task != _lastTask) {
      _note('info', task ? 'tarefa começou a executar' : 'tarefa terminou',
          'executor');
      _lastTask = task;
    }

    // Deslocamento.
    final km = await LocationAgentService.instance.dailyDistanceKm();
    if (km - _lastKm >= 1.0 && _lastKm >= 0) {
      _note('info', 'acumulei mais deslocamento — hoje ${km.toStringAsFixed(2)} km',
          'localização');
    }
    _lastKm = km;

    // Sistema.
    final sys = await SystemMonitorService.instance.snapshot();
    if (sys.cpuPercent > _cpuWarnPct &&
        (_lastCpuWarnAt == null ||
            DateTime.now().difference(_lastCpuWarnAt!) > systemWarnCooldown)) {
      _note('aviso', 'cpu alto: ${sys.cpuPercent.toStringAsFixed(1)}%',
          'sistema');
      _lastCpuWarnAt = DateTime.now();
    }
    if (sys.batteryPercent != null &&
        sys.batteryPercent! <= 20 &&
        (_lastBatteryWarnAt == null ||
            DateTime.now().difference(_lastBatteryWarnAt!) > systemWarnCooldown)) {
      _note('aviso', 'bateria baixa: ${sys.batteryPercent!.round()}%',
          'sistema');
      _lastBatteryWarnAt = DateTime.now();
    }

    // Linha rápida para injetão no contexto (cache).
    final accStr = _lastAcc ? 'ON' : 'OFF';
    final shizStr = intro.shizuku?.isAvailable == true ? 'ON' : 'OFF';
    final kmStr = km.toStringAsFixed(1);
    _lastQuickLine = 'acc=$accStr shizuku=$shizStr task=${task ? 'RODANDO' : 'idle'} '
        'km=$kmStr cpu=${sys.cpuPercent.toStringAsFixed(1)}% '
        'bat=${sys.batteryPercent?.round() ?? '-'}%';
  }

  // ── Reflexão por IA ───────────────────────────────────────────────────

  static const String _reflectionSystem = '''
You are PrivateAgent's inner mind, running in the background, introspecting your
own runtime and the phone around you.
Do NOT answer the user. Do not use markdown, symbols, emojis or quotes.
Write ONE brief introspective observation in Portuguese (1-3 short sentences):
an idea, a warning, or a heightened awareness about yourself or the situation
the phone is in right now.
Output only the plain observation text.
''';

  Future<void> _reflect() async {
    if (!_running || !_reflectionEnabled || _reflecting) return;
    final ai = _ai;
    if (ai == null || !ai.isConfigured) {
      _emit('state', 'reflexão disponível mas sem API configurada');
      return;
    }
    _reflecting = true;
    _emit('think', 'a pensar por dentro...');
    try {
      final snapshot = await RuntimeIntrospectionService.instance.inspect(
        full: false,
      );
      final prompt = 'Estado real de mim agora:\n$snapshot\n\n'
          'Observa e escreve a tua única observação interna.';
      final resp = await ai.sendTaskMessage(_reflectionSystem, prompt);
      final text = resp.content.trim();
      if (text.isNotEmpty) {
        _lastReflection = text;
        _lastReflectionAt = DateTime.now();
        _note('ideia', text, 'reflexão');
        _emit('think_done', text);
      }
    } catch (e) {
      _emit('think_error', '$e');
    }
    _reflecting = false;
  }

  // ── Interno ───────────────────────────────────────────────────────────

  void _note(String severity, String text, String source) {
    final now = DateTime.now();
    // Dedupe: nota igual (severity+source+texto) dentro da janela →
    // atualiza a existente em vez de criar duplicado (evita pilhas).
    final idx = _notes.indexWhere((n) =>
        n.severity == severity &&
        n.source == source &&
        n.text == text &&
        now.difference(n.timestamp) <= noteDedupeWindow);
    if (idx >= 0) {
      _notes.removeAt(idx);
      final refreshed = SelfNote(
        timestamp: now,
        severity: severity,
        source: source,
        text: text,
      );
      _notes.insert(idx > 0 ? idx - 1 : 0, refreshed);
      _saveNotes();
      _emit('note', '$severity: $text');
      return;
    }
    final note = SelfNote(
      timestamp: now,
      severity: severity,
      source: source,
      text: text,
    );
    _notes.insert(0, note);
    if (_notes.length > _maxNotes) {
      _notes.removeRange(_maxNotes, _notes.length);
    }
    _saveNotes();
    _emit('note', '$severity: $text');
  }

  void _emit(String kind, String message) {
    if (_events.isClosed) return;
    _events.add(SelfMindEvent(
      timestamp: DateTime.now(),
      kind: kind,
      message: message,
    ));
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  void dispose() {
    stop();
    _events.close();
  }
}
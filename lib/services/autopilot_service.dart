import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ai_service.dart';
import 'self_awareness_service.dart';

/// Uma decisão do Autopiloto: o texto que a IA decidiu dizer e a ação que
/// decidiu executar (ou null se foi só conversa).
class AutopilotDecision {
  final String message;
  final Map<String, dynamic>? action;

  const AutopilotDecision({required this.message, this.action});

  bool get hasAction => action != null;
}

/// Autopiloto: a IA age por conta própria, selada e com limites.
///
/// Regras de segurança (invioláveis, aplicadas em [decide]):
///  - desligado por defeito; o utilizador tem de o ativar explicitamente;
///  - nunca corre enquanto uma tarefa ou uma reflexão já está a decorrer;
///  - só decide depois de um relatório final ou resultado conclusivo;
///  - nunca toca em ações destrutivas sem confirmação explícita do utilizador.
class AutopilotService extends ChangeNotifier {
  AutopilotService._();
  static final AutopilotService instance = AutopilotService._();

  static const int defaultIntervalS = 30;
  static const int defaultMaxPerHour = 12;
  static const List<String> _destructiveActions = [
    'reboot',
    'restart',
    'factory_reset',
    'wipe',
    'format',
    'uninstall',
    'rm_rf',
    'delete_all',
    'send_sms_all',
    'shutdown',
  ];

  /// Janela de qualidade: nem toda a reflexão merece virar ação.
  static const double _minConfidence = 0.6;

  bool _enabled = false;
  int _intervalS = defaultIntervalS;
  int _maxPerHour = defaultMaxPerHour;
  bool _thinking = false;

  Timer? _timer;

  /// Injetado pela HomeScreen — é quem sabe executar e mostrar o resultado.
  Future<void> Function(AutopilotDecision decision)? _onDecision;

  /// Injetado pela HomeScreen — sabe se a app está ocupada.
  bool Function()? _isBusy;
  String? _lastActionName;

  bool get enabled => _enabled;
  bool get thinking => _thinking;
  int get intervalS => _intervalS;
  int get maxPerHour => _maxPerHour;
  int get sentThisHour => 0;
  DateTime? get lastDecisionAt => null;
  int get remainingThisHour => _maxPerHour;

  // ── Configuração ──────────────────────────────────────────────────────

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    // O modo Auto-piloto é um modo explícito de execução autónoma. Em modo
    // normal, o chat deve permanecer simples e não entrar no fluxo de servo/
    // cérebro. O valor padrão é OFF até o utilizador ativar a opção.
    _enabled = prefs.getBool('autopilot_enabled') ?? false;
    _intervalS = prefs.getInt('autopilot_interval_s') ?? defaultIntervalS;
    _maxPerHour = prefs.getInt('autopilot_max_per_hour') ?? defaultMaxPerHour;
    if (_intervalS < 15) _intervalS = 15;
    if (_maxPerHour < 1) _maxPerHour = 1;
    if (_maxPerHour > 60) _maxPerHour = 60;
    if (_enabled) start();
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('autopilot_enabled', value);
    if (value) {
      start();
    } else {
      stop();
    }
    notifyListeners();
  }

  Future<void> setInterval(int seconds) async {
    _intervalS = seconds.clamp(15, 3600);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('autopilot_interval_s', _intervalS);
    if (_enabled) start();
    notifyListeners();
  }

  Future<void> setMaxPerHour(int value) async {
    _maxPerHour = value.clamp(1, 60);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('autopilot_max_per_hour', _maxPerHour);
    notifyListeners();
  }

  /// Liga o Autopiloto ao ciclo de vida do chat.
  void bind({
    required Future<void> Function(AutopilotDecision) onDecision,
    required bool Function() isBusy,
  }) {
    _onDecision = onDecision;
    _isBusy = isBusy;
    if (_enabled) start();
  }

  void unbind() {
    _onDecision = null;
    _isBusy = null;
    stop();
  }

  // ── Ciclo ─────────────────────────────────────────────────────────────

  void start() {
    stop();
    if (!_enabled) return;
    developer.log(
      'Autopiloto ligado sem intervalo automático; a decisão depende do relatório final.',
      name: 'Autopilot',
    );
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// Verdadeiro se puder decidir agora.
  bool canAct({
    bool busy = false,
    bool taskRunning = false,
    bool reflecting = false,
  }) {
    if (!_enabled) return false;
    if (_thinking) return false;
    if (busy || taskRunning || reflecting) return false;
    return true;
  }

  /// Uma iteração. Segura e returns se não for seguro agir.
  Future<void> tick() async {
    if (_onDecision == null) return;
    final busy = _isBusy?.call() ?? false;
    final self = SelfAwarenessService.instance;
    if (!canAct(busy: busy, taskRunning: false, reflecting: self.reflecting)) {
      return;
    }
    await decide();
  }

  /// Pede uma decisão à IA e executa-a se for seguro.
  Future<void> decide() async {
    if (_thinking) return;
    final self = SelfAwarenessService.instance;
    if (self.reflecting || (_isBusy?.call() ?? false)) return;

    final ai = AiService();
    await ai.init();
    if (!ai.isConfigured) return;

    _thinking = true;
    notifyListeners();
    try {
      final decision = await _askDecision(ai);
      if (decision == null) return;

      // Validação de segurança em duas frentes: confiança e ação destrutiva.
      final actionName = (decision.action?['action'] ?? '')
          .toString()
          .toLowerCase();
      final isDestructive = _destructiveActions.any(actionName.contains);
      if (isDestructive) {
        developer.log(
          'Autopiloto: ação destrutiva "$actionName" bloqueada, exige o utilizador',
          name: 'Autopilot',
        );
        return;
      }

      // Não repetir a mesma ação duas vezes seguidas — evita ciclo.
      if (actionName == _lastActionName) {
        developer.log(
          'Autopiloto: "$actionName" já foi a última ação, a ignorar',
          name: 'Autopilot',
        );
        return;
      }
      _lastActionName = actionName.isEmpty ? null : actionName;

      await _onDecision!(decision);
    } catch (e) {
      developer.log('Autopiloto falhou: $e', name: 'Autopilot');
    } finally {
      _thinking = false;
      notifyListeners();
    }
  }

  Future<AutopilotDecision?> _askDecision(AiService ai) async {
    const system = '''
You are PrivateAgent's Autopilot. You act on your own, without the user asking.

You can see your own state (SELF-SNAPSHOT / SELF-NOTES) and you can also execute
real actions such as terminal commands, app launches, searches, and task runners.

Rules:
- Be conservative. Most ticks you should do nothing and answer exactly: IDLE
- Terminal output, command results, and final task summaries are valid evidence.
  They are not noise; they are the source of truth for whether the task worked.
- Only decide after a final report, summary, completion result, or confirmed final answer.
- If a command or task produced output, read it before deciding the next move.
- Never repeat an action you already did. Never nag. Never ask questions.
- Never do anything destructive, irreversible, or privacy-invasive.
- You MUST NOT speak about internal telemetry (CPU, RAM, battery, uptime).

Output STRICTLY one of these two forms, nothing else:

IDLE

or

MESSAGE: your short message to the user in natural Portuguese (1-3 sentences, no markdown, no emojis, correct accents)

ACTION: {"action": "<action_name>", "params": { ... }}

Write only the lines that apply. If you only want to talk, write MESSAGE and no
ACTION. If you want to act, write ACTION with a valid action JSON and no MESSAGE.
''';

    final self = SelfAwarenessService.instance;
    final prompt =
        'Estado atual:\n'
        '${self.contextForAI()}\n\n'
        'Observa e decide. Se não houver nada a fazer, responde IDLE.';

    final resp = await ai.sendTaskMessage(system, prompt);
    return _parse(resp.content);
  }

  AutopilotDecision? _parse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (RegExp(r'^\s*IDLE\s*$', caseSensitive: false).hasMatch(text)) {
      return null;
    }
    // Confiança explícita: "CONFIDENCE: 0.8". Sem isso, assume 0.7 se houver
    // ação (o próprio ato já é um compromisso) — mas nunca acima do limiar.
    var confidence = 0.7;
    final confMatch = RegExp(
      r'CONFIDENCE:\s*([0-9]*\.?[0-9]+)',
    ).firstMatch(text.toUpperCase());
    if (confMatch != null) {
      confidence = double.tryParse(confMatch.group(1)!) ?? 0.0;
    }
    if (confidence < _minConfidence) return null;

    Map<String, dynamic>? action;
    final actionIdx = text.indexOf('ACTION:');
    if (actionIdx >= 0) {
      final rawJson = text.substring(actionIdx + 'ACTION:'.length).trim();
      final end = rawJson.lastIndexOf('}');
      if (end > 0) {
        try {
          final decoded = jsonDecode(rawJson.substring(0, end + 1));
          if (decoded is Map<String, dynamic>) action = decoded;
        } catch (_) {
          action = null;
        }
      }
    }
    if (action == null) return null;

    // Texto é só o que está antes do ACTION (se a IA escreveu ambos).
    var message = text.substring(0, actionIdx).trim();
    message = message.replaceAll(
      RegExp(r'^MESSAGE:\s*', caseSensitive: false),
      '',
    );
    message = message
        .replaceAll(
          RegExp(r'^CONFIDENCE:.*$', caseSensitive: false, multiLine: true),
          '',
        )
        .trim();

    return AutopilotDecision(message: message, action: action);
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

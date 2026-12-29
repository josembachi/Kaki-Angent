import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'ai_service.dart';
import 'command_memory_service.dart';
import 'termux_bridge_service.dart';
import 'kali_bridge_service.dart';
import 'terminal_service.dart';
import 'notification_service.dart';
import 'task_history_logger.dart';
import 'diagnostic_logger.dart';

/// Executor autónomo de comandos Termux/Kali — ZERO dependência de accessibility.
///
/// Fluxo: goal → AI decide comandos → executa → guarda na memória → AI vê
/// resultado → decide próximo passo → repete até terminar ou cancelar.
///
/// A memória fica viva até fechar a app.
class CommandTaskExecutor {
  final AiService _aiService;
  final TermuxBridgeService _termuxBridge;
  final KaliBridgeService _kaliBridge;
  final NotificationService _notificationService = NotificationService();

  final void Function(String message)? onProgress;
  final String? traceId;
  final String? spanId;
  final String? parentSpanId;

  bool _cancelled = false;
  Completer<void>? _cancelCompleter;

  CommandTaskExecutor({
    required AiService aiService,
    required TermuxBridgeService termuxBridge,
    required KaliBridgeService kaliBridge,
    this.onProgress,
    this.traceId,
    this.spanId,
    this.parentSpanId,
  })  : _aiService = aiService,
        _termuxBridge = termuxBridge,
        _kaliBridge = kaliBridge;

  void cancel() {
    _cancelled = true;
    if (_cancelCompleter != null && !_cancelCompleter!.isCompleted) {
      _cancelCompleter!.complete();
    }
  }

  bool get isCancelled => _cancelled;

  /// Máximo hard de iterações no loop — independente do toggle 'disable max steps'
  /// da app. Evita loops infinitos mesmo quando a IA nunca sinaliza is_complete.
  static const int _hardMaxSteps = 40;

  void _report(String msg) => onProgress?.call(msg);

  // ── Prompt do sistema para planeamento de comandos ──────────────────
  static const String _systemPrompt = '''
You are a terminal-only command executor. You run shell commands on Termux (Android) and/or Kali Linux PC.

Given a GOAL, respond with ONLY a JSON object:
{
  "commands": [
    {"cmd": "the shell command", "target": "termux"},
    {"cmd": "another command", "target": "kali"}
  ],
  "reasoning": "brief explanation",
  "is_complete": false,
  "report": "optional final summary"
}

Rules:
- "target" must be "termux" (Android shell) or "kali" (remote Linux PC).
- Use Termux for Android tasks (pkg install, ls, python, etc).
- Use Kali for PC tasks (nmap, apt install, system admin, pentest, network scan).
- Execute commands in order. Each command depends on the previous one completing.

STOP RULES (CRITICAL):
- Set "is_complete": true ONLY after inspecting previous command results and confirming the goal is achieved.
- If you provide one or more commands, those commands MUST be executed first. The app will send their real outputs back to you in the next turn.
- Do not claim completion merely because a command was dispatched.
- Avoid repeating commands unless the new output or changed state makes a repeat necessary.
- Do NOT keep running "check", "verify", or "echo" commands after the goal is clearly done. Stop and set is_complete=true.
- If you need more commands, run the SMALLEST useful set in one response, not one command per response.
- When is_complete=true, put a concise "report" summarizing what was done and the final result.
- Write ALL text (reasoning and report) in Portuguese with correct accents and cedillas (á, ç, é, ã, ó...). Never omit accents.
- If a command failed, try at most ONE corrective command. If it still fails, set is_complete=true and explain in "report" what failed and why.

NEVER output anything other than the JSON object.
''';

  // ── Parse do JSON da IA ─────────────────────────────────────────────
  String _extractJson(String text) {
    final codeBlockRegex = RegExp(r'```(?:json)?\s*(\{[\s\S]*?\})\s*```');
    final codeMatch = codeBlockRegex.firstMatch(text);
    if (codeMatch != null) return codeMatch.group(1)!;

    final actionIdx = text.indexOf('"commands"');
    if (actionIdx == -1) {
      // Fallback: first { to last }
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start != -1 && end != -1 && end > start) {
        return text.substring(start, end + 1);
      }
      return text.trim();
    }

    // Walk backwards to find opening brace
    var start = -1;
    for (var i = actionIdx; i >= 0; i--) {
      if (text[i] == '{') {
        start = i;
        break;
      }
    }
    if (start == -1) return text.trim();

    // Walk forward matching braces
    var depth = 0;
    var inString = false;
    var escape = false;
    for (var i = start; i < text.length; i++) {
      final c = text[i];
      if (escape) {
        escape = false;
        continue;
      }
      if (c == r'\') {
        escape = true;
        continue;
      }
      if (c == '"') {
        inString = !inString;
        continue;
      }
      if (inString) continue;
      if (c == '{') depth++;
      if (c == '}') {
        depth--;
        if (depth == 0) return text.substring(start, i + 1);
      }
    }
    return text.substring(start);
  }

  Map<String, dynamic>? _parseAiResponse(String response) {
    try {
      final jsonStr = _extractJson(response);
      final parsed = jsonDecode(jsonStr) as Map<String, dynamic>;
      return parsed;
    } catch (e) {
      developer.log('Parse failed: $e | Raw: $response',
          name: 'CommandTaskExecutor');
      return null;
    }
  }

  // ── Execução de um único comando ────────────────────────────────────
  Future<CommandResult> _executeSingleCommand(
      String cmd, String target) async {
    final terminal = TerminalService.instance;
    final commandTarget = target == 'kali'
        ? CommandTarget.kali
        : CommandTarget.termux;
    final terminalTarget = target == 'kali'
        ? TerminalTarget.kali
        : TerminalTarget.termux;

    unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'MULTISTEP_COMMAND_ROUTED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: 'DISPATCHED', details: {'target': target.toUpperCase(), 'command': cmd.length > 1000 ? cmd.substring(0, 1000) : cmd}));
    terminal.logCmd(terminalTarget, cmd, traceId: traceId);

    try {
      final Map<String, dynamic> result;
      if (target == 'kali') {
        result = await _kaliBridge.executeCommand(cmd, traceId: traceId);
      } else {
        result = await _termuxBridge.executeCommand(cmd, isCancellationRequested: () => _cancelled, traceId: traceId);
      }

      final status = result['status']?.toString() ?? 'error';
      final output = result['output']?.toString() ?? '';
      final returnCode = (result['return_code'] as num?)?.toInt();

      unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'MULTISTEP_COMMAND_RESULT_RECEIVED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: status.toUpperCase(), details: {'target': target.toUpperCase(), 'output_characters': output.length, 'output_preview': output.length > 1200 ? output.substring(0, 1200) : output, 'return_code': returnCode}));
      terminal.logOutput(terminalTarget, output, traceId: traceId);
      terminal.logResult(terminalTarget,
          status: status, returnCode: returnCode, traceId: traceId);

      CommandMemoryService.instance.logStep(
        command: cmd,
        output: output,
        status: status,
        returnCode: returnCode,
        target: commandTarget,
      );

      return CommandResult(
        command: cmd,
        output: output,
        status: status,
        returnCode: returnCode,
        target: target,
      );
    } catch (e) {
      final errorMsg = 'Erro: $e';
      terminal.logError(errorMsg);
      CommandMemoryService.instance.logStep(
        command: cmd,
        output: errorMsg,
        status: 'ERROR',
        target: commandTarget,
      );
      return CommandResult(
        command: cmd,
        output: errorMsg,
        status: 'ERROR',
        target: target,
      );
    }
  }

  // ── Loop principal ──────────────────────────────────────────────────
  Future<String> execute(String userGoal) async {
    _cancelled = false;
    unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'MULTISTEP_TASK_STARTED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: 'STARTED', details: {'goal': userGoal.length > 1000 ? userGoal.substring(0, 1000) : userGoal}));
    _report('Iniciando tarefa de comandos: $userGoal');

    final results = <CommandResult>[];
    final seenCommands = <String>{};
    int step = 0;
    int totalTokens = 0;
    bool isComplete = false;
    String finalReasoning = '';
    String finalReport = '';

    // Deteção de estagnação: compara o "fingerprint" da iteração anterior.
    String lastIterKey = '';
    int stalledRounds = 0;
    int consecutiveParseFails = 0;

    // Hard cap local — nunca passa disto, mesmo com disableMaxSteps.
    final stepLimit =
        _aiService.maxSteps < _hardMaxSteps ? _aiService.maxSteps : _hardMaxSteps;

    while (!_cancelled && !isComplete && step < stepLimit) {
      // 1. Construir contexto para a IA
      final memCtx = CommandMemoryService.instance.getContextForAI();
      final prevResults = results.isNotEmpty
          ? '\nRESULTADOS DOS COMANDOS ANTERIORES:\n' +
              results.map((r) =>
                  '[${r.status}] ${r.target}: ${r.command}\nOutput: ${r.output.length > 300 ? r.output.substring(0, 300) + "..." : r.output}')
                  .join('\n')
          : '';

      final prompt = '''GOAL: $userGoal

STEP: ${step + 1}/$stepLimit
${memCtx.isNotEmpty ? '\n$memCtx\n' : ''}
$prevResults

Decide the next commands to achieve the goal. If all steps are done, set is_complete=true and provide a "report".
Write reasoning and "report" in Portuguese with correct accents and cedillas (á, ç, é, ã, ó...). Never omit accents.''';

      // 2. Pedir à IA
      unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'COMMAND_RESULTS_INCLUDED_IN_AI_CONTEXT', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: 'INCLUDED', details: {'step': step + 1, 'previous_results': results.length, 'context_characters': prompt.length, 'latest_output_preview': results.isEmpty ? '' : (results.last.output.length > 800 ? results.last.output.substring(0, 800) : results.last.output)}));
      String response;
      try {
        _cancelCompleter = Completer<void>();
        unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'PLANNER_REQUEST_SENT', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: 'SENT', details: {'step': step + 1, 'prompt_characters': prompt.length}));
        final plannerStartedAt = DateTime.now();
        final aiFuture =
            _aiService.sendTaskMessage(_systemPrompt, prompt);

        final result = await Future.any([
          aiFuture.then((r) => r),
          _cancelCompleter!.future.then((_) => null),
        ]);

        if (result == null || _cancelled) {
          break;
        }

        final aiResponse = result as AiResponse;
        response = aiResponse.content;
        unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'PLANNER_RESPONSE_RECEIVED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: 'RECEIVED', durationMs: DateTime.now().difference(plannerStartedAt).inMilliseconds, details: {'step': step + 1, 'response_characters': response.length, 'response_preview': response.length > 1200 ? response.substring(0, 1200) : response}));
        totalTokens += aiResponse.totalTokens;
      } catch (e) {
        unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'PLANNER_REQUEST_FAILED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, level: 'ERROR', status: 'FAILED', details: {'step': step + 1, 'error': e.toString()}));
        _report('Erro na IA: $e');
        throw StateError('O planeador de IA falhou no passo ${step + 1}: $e');
      }

      // 3. Parse da resposta
      final parsed = _parseAiResponse(response);
      unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'PLANNER_RESPONSE_PARSED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: parsed == null ? 'INVALID' : 'SUCCESS', details: {'step': step + 1, 'commands': parsed?['commands'] is List ? (parsed!['commands'] as List).length : 0, 'is_complete': parsed?['is_complete'] == true, 'report_preview': (parsed?['report'] ?? '').toString().substring(0, (parsed?['report'] ?? '').toString().length > 800 ? 800 : (parsed?['report'] ?? '').toString().length)}));
      if (parsed == null) {
        consecutiveParseFails++;
        if (consecutiveParseFails >= 3) {
          _report('A IA devolveu três respostas inválidas. A tarefa será marcada como falhada, não como concluída.');
          throw StateError('O planeador devolveu três respostas que não são JSON válido.');
        }
        _report('Resposta da IA não é JSON válido. A tentar novamente...');
        await Future.delayed(const Duration(seconds: 2));
        step++;
        continue;
      }
      consecutiveParseFails = 0;

      final commands = parsed['commands'] as List? ?? [];
      final reasoning = parsed['reasoning'] as String? ?? '';
      final modelDeclaredComplete = parsed['is_complete'] == true;
      finalReasoning = reasoning;
      finalReport = parsed['report'] as String? ?? '';

      // A completion claim is accepted only when there are no pending commands.
      // If the model returns commands together with is_complete=true, execute
      // them and ask the model to inspect their outputs in the next iteration.
      if (commands.isEmpty) {
        if (modelDeclaredComplete && results.isNotEmpty) {
          isComplete = true;
          _report('A IA analisou os resultados e confirmou a conclusão: $reasoning');
          break;
        }
        _report('A IA não propôs comandos nem confirmou a conclusão.');
        throw StateError('O planeador não devolveu comandos nem uma confirmação válida de conclusão.');
      }
      isComplete = false;

      // 4. Executar cada comando — deteta comandos repetidos
      bool repeatedCommand = false;
      final iterCommands = <String>[];
      for (final cmdObj in commands) {
        if (_cancelled) break;

        final cmd = cmdObj['cmd'] as String? ?? '';
        final tgt = cmdObj['target'] as String? ?? 'termux';

        if (cmd.trim().isEmpty) continue;

        if (seenCommands.contains(cmd)) {
          repeatedCommand = true;
          _report('⚠️ Comando já executado antes, a ignorar repetição: $cmd');
          continue;
        }
        seenCommands.add(cmd);
        iterCommands.add(cmd);

        _report('▶️ ${tgt.toUpperCase()}: $cmd');
        final cmdResult = await _executeSingleCommand(cmd, tgt);
        results.add(cmdResult);
        unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'COMMAND_RESULT_RETURNED_TO_PLANNER_CONTEXT', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: cmdResult.status.toUpperCase(), details: {'target': tgt.toUpperCase(), 'return_code': cmdResult.returnCode, 'output_characters': cmdResult.output.length}));

        final preview = cmdResult.output.length > 200
            ? '${cmdResult.output.substring(0, 200)}...'
            : cmdResult.output;
        _report(cmdResult.status.toLowerCase() == 'success'
            ? '✅ [$cmd]\n$preview'
            : '❌ [$cmd]\n$preview');

        await Future.delayed(const Duration(milliseconds: 300));
      }

      // 5. Deteção de estagnação: 2 iterações seguidas sem progresso novo
      final iterKey = iterCommands.join(';;');
      if (iterKey.isEmpty) {
        // Nada de novo foi executado — reconta como estagnação.
        stalledRounds++;
      } else if (iterKey == lastIterKey) {
        stalledRounds++;
      } else {
        stalledRounds = 0;
        lastIterKey = iterKey;
      }

      if (repeatedCommand && iterCommands.isEmpty) {
        _report('A IA repetiu apenas comandos já executados. A tarefa será interrompida como bloqueada, sem falso sucesso.');
        throw StateError('A execução ficou bloqueada: a IA repetiu comandos sem produzir um novo passo.');
      }

      if (stalledRounds >= 2) {
        _report('A execução ficou bloqueada: duas iterações sem progresso. A tarefa será marcada como falhada.');
        throw StateError('Tarefa bloqueada: duas iterações sem progresso.');
      }

      step++;
    }

    // Limite de passos atingido sem conclusão clara
    if (!_cancelled && !isComplete) {
      _report('Limite de passos atingido ($stepLimit) sem confirmação de conclusão. A tarefa não será marcada como sucesso.');
      await TaskHistoryLogger.logTask(
        userGoal,
        'Failed',
        totalTokens,
        results.length,
        ['Execução incompleta: limite de passos atingido sem confirmação da IA.'],
      );
      throw StateError('Execução incompleta: limite de passos atingido sem confirmação da IA.');
    }

    // 6. Relatório final
    if (_cancelled) {
      final summary = CommandMemoryService.instance.getSummaryForReport();
      _report('Cancelado. Progresso:\n$summary');

      await _notificationService.showTaskCompleteNotification(
        'Comandos Cancelados',
        'Tarefa parada pelo utilizador.',
      );

      await TaskHistoryLogger.logTask(
        userGoal,
        'Cancelada',
        totalTokens,
        results.length,
        ['Cancelado pelo utilizador. Passos: ${results.length}'],
      );

      return 'Tarefa cancelada. $summary';
    }

    final summary = CommandMemoryService.instance.getSummaryForReport();
    final report = finalReport.isNotEmpty
        ? '$finalReport\n\n$summary'
        : (finalReasoning.isNotEmpty
            ? '$finalReasoning\n\n$summary'
            : summary);

    unawaited(DiagnosticLogger.instance.log('MULTISTEP_AI', 'MULTISTEP_TASK_FINISHED', traceId: traceId, spanId: spanId, parentSpanId: parentSpanId, status: isComplete ? 'COMPLETED' : 'INCOMPLETE', details: {'commands_executed': results.length, 'report_characters': report.length, 'report_preview': report.length > 1500 ? report.substring(0, 1500) : report}));
    _report('Tarefa concluída e confirmada pela IA.');

    await _notificationService.showTaskCompleteNotification(
      'Comandos Concluídos',
      'Tarefa terminada (${results.length} passos).',
    );

    await TaskHistoryLogger.logTask(
      userGoal,
      'Success',
      totalTokens,
      results.length,
      [report],
    );

    return report;
  }
}

/// Resultado de um comando executado.
class CommandResult {
  final String command;
  final String output;
  final String status;
  final int? returnCode;
  final String target;

  CommandResult({
    required this.command,
    required this.output,
    required this.status,
    this.returnCode,
    required this.target,
  });
}

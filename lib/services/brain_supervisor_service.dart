import 'ai_service.dart';

class BrainDecision {
  final String summary;
  final String instruction;
  final bool requiresApi;

  const BrainDecision({
    required this.summary,
    required this.instruction,
    required this.requiresApi,
  });

  factory BrainDecision.fromText(String raw) {
    final text = raw.trim();
    if (text.isEmpty) {
      return const BrainDecision(
        summary: 'Sem decisão do cérebro.',
        instruction: 'O escravo responde diretamente com o contexto atual.',
        requiresApi: true,
      );
    }

    final lower = text.toLowerCase();
    final requiresApi = !lower.contains('needs_api: no') &&
        !lower.contains('needs_api=no') &&
        !lower.contains('sem api');

    final summaryMatch = RegExp(
      r'SUMMARY:\s*(.*)',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(text);
    final instructionMatch = RegExp(
      r'INSTRUCTION:\s*(.*)',
      caseSensitive: false,
      multiLine: true,
    ).firstMatch(text);

    return BrainDecision(
      summary: summaryMatch != null
          ? summaryMatch.group(1)!.trim()
          : text,
      instruction: instructionMatch != null
          ? instructionMatch.group(1)!.trim()
          : 'O escravo deve responder com o contexto atual e usar a API quando necessário.',
      requiresApi: requiresApi,
    );
  }
}

class BrainSupervisorService {
  BrainSupervisorService._();
  static final BrainSupervisorService instance = BrainSupervisorService._();

  static bool isCommandProgress(String text) {
    final value = text.trim();
    if (value.isEmpty) return true;

    final lower = value.toLowerCase();
    final progressMarkers = [
      '⏳',
      '▶️',
      '✅',
      '❌',
      'executando',
      'a executar',
      'a processar',
      'em progresso',
      'iniciando',
      'comando em execução',
      'resultado do comando',
      'progresso:',
    ];
    return progressMarkers.any(lower.contains);
  }

  static bool isFinalReport(String text) {
    final value = text.trim();
    if (value.isEmpty) return false;

    final lower = value.toLowerCase();
    final reportMarkers = [
      'relatório final',
      'resposta final',
      'conclusão',
      'resultado final',
      'finalizei',
      'respondi ao utilizador',
      'já foi concluído',
      'tarefa concluída',
      'está tudo feito',
    ];

    return reportMarkers.any(lower.contains) ||
        (!isCommandProgress(value) && value.length > 120);
  }

  static bool shouldTriggerNextDirective(String text) {
    final value = text.trim();
    if (value.isEmpty) return false;
    if (isCommandProgress(value)) return false;
    return isFinalReport(value) || value.length > 120;
  }

  static bool shouldContinueLoop(String directive) {
    final text = directive.trim();
    if (text.isEmpty) return true;

    final lower = text.toLowerCase();
    final objectiveAchievedMarkers = [
      'objetivo alcançado',
      'objetivo cumprido',
      'tarefa concluída',
      'concluído com sucesso',
      'resposta final satisfatória',
      'resultado final valido',
      'sem nova ordem',
      'não prossiga',
      'termina aqui',
      'fim do ciclo',
    ];
    final weakFinalMarkers = [
      'responda diretamente',
      'resposta final',
      'responda ao utilizador com a resposta final',
    ];

    if (objectiveAchievedMarkers.any(lower.contains)) {
      return false;
    }

    if (weakFinalMarkers.any(lower.contains)) {
      return true;
    }

    return true;
  }

  static String buildMissionRule(String objective) {
    final cleanObjective = objective.trim();
    final safeObjective = cleanObjective.isEmpty
        ? 'manter o contexto atual e responder de forma útil ao utilizador.'
        : cleanObjective.replaceAll(RegExp(r'\s+'), ' ');

    return '''
REGRA TEMPORÁRIA DO CÉREBRO (ativa até ao relatório final)
OBJETIVO: $safeObjective

REGRAS DE DIREÇÃO:
1. A ordem explícita do input tem prioridade absoluta sobre qualquer análise do estado do sistema.
2. Ignora ruído de CPU, RAM, bateria, uptime, telemetria, reflexões internas e mensagens de progresso do ambiente.
3. Toda ordem ao escravo deve cumprir diretamente este objetivo e não outra intenção lateral.
4. Não emitam ordens vagas, genéricas ou sem alvo concreto.
5. O escravo deve agir com um propósito específico e devolver um relatório final visível.
6. Não responder com confirmação vazia como "recebi a ordem" ou "vou responder em seguida" sem objetivo concreto.
7. Se a tarefa for concluída, o escravo deve terminar com a resposta final em português.

CÉREBRO DEVE DECIDIR: segue a ordem do input como prioridade máxima; o estado do sistema apenas serve como contexto secundário e nunca como motivo para desviar a instrução principal.
'''.trim();
  }

  static String buildSlavePrompt(String rawInput, String brainSummary) {
    final cleanInput = rawInput.trim();
    final cleanSummary = brainSummary.trim();
    final summary = cleanSummary.isEmpty
        ? 'responde em português, confirma o estado e devolve a resposta ao utilizador.'
        : cleanSummary;
    final missionRule = buildMissionRule(summary);

    return '''
$missionRule

RESPOSTA DO ESCRAVO: $cleanInput

CÉREBRO: $summary

ORDEM: executa exatamente o que foi pedido no input. A ordem do input tem prioridade absoluta; ignora o estado do sistema e concentra-te no objetivo explícito da instrução. Não respondas com confirmação genérica como "recebi a ordem" ou "vou responder em seguida".

REGRAS PARA O ESCRAVO:
1. Trabalha sobre a instrução da ordem do input.
2. Ignora ruído de sistema, métricas e reflexões internas.
3. Produz a resposta final visível ao utilizador em português.
4. Se a tarefa foi concluída, devolve o relatório final completo, sem frases de agradecimento ou confirmação vazia.
5. Não repitas mensagens de estado; responde com o resultado final.

INSTRUÇÃO FINAL PARA O ESCRAVO: $summary
'''.trim();
  }

  Future<BrainDecision> reviewSlaveInput(String input) async {
    final cleanInput = input.trim();
    if (cleanInput.isEmpty) {
      return const BrainDecision(
        summary: 'Sem entrada do escravo.',
        instruction: 'O escravo responde diretamente sem chamada adicional ao cérebro.',
        requiresApi: false,
      );
    }

    final ai = AiService();
    await ai.init();
    if (!ai.isConfigured) {
      return const BrainDecision(
        summary: 'API não configurada; o escravo continua a resposta local.',
        instruction: 'Responder com o contexto local existente sem nova decisão externa.',
        requiresApi: false,
      );
    }

    final response = await ai.sendTaskMessage(
      '''
You are the CEREBRO. Your job is to decide the order the ESCRAVO must execute after reading the ESCRAVO response. Do not restate the user input; produce a direct action instruction for the slave based only on the ESCRAVO output.

Return exactly this structure:
SUMMARY: one short sentence in Portuguese that states the order to the ESCRAVO
NEEDS_API: yes|no
INSTRUCTION: one short instruction for the ESCRAVO
''',
      'Resposta do escravo: $cleanInput',
    );

    return BrainDecision.fromText(response.content);
  }

  Future<String> issueDirectiveFromSlave(String slaveResponse) async {
    final cleanResponse = slaveResponse.trim();
    if (cleanResponse.isEmpty) {
      return 'responde em português e confirma o estado atual.';
    }

    final ai = AiService();
    await ai.init();
    if (!ai.isConfigured) {
      return 'responde em português e confirma o estado atual.';
    }

    final response = await ai.sendTaskMessage(
      '''
You are the CEREBRO acting as the user. Read the ESCRAVO response and decide the next instruction to send to the ESCRAVO as if you were writing the next input yourself.
Do not mention the user. Do not restate the slave answer. Write only one direct order in Portuguese.
The order must be actionable and lead to a final visible answer. Avoid generic acknowledgements like "recebi a ordem" or "vou responder em seguida".
Return only the directive sentence, no headings, no markdown.
''',
      'Resposta do escravo: $cleanResponse',
    );

    return response.content.trim();
  }

  Future<String> composeVisibleBrainReply({
    required String userInput,
    required String slaveAnswer,
  }) async {
    final ai = AiService();
    await ai.init();
    if (!ai.isConfigured) {
      return 'Sem API configurada. Recolhi a resposta do escravo e mantive o contexto local.';
    }

    final result = await ai.sendTaskMessage(
      '''
You are the CEREBRO in a dual-agent system.
The ESCRAVO already responded to the user and you now need to decide whether the user should see your own message as a visible second-layer response.

Rules:
- Always reply in Portuguese.
- Write a short visible message as if you are the CEREBRO speaking in the same chat.
- Do not mention technical internals.
- If the slave answer is already sufficient, still provide a brief confirmation or follow-up.
- You are allowed to call the API because you are the CEREBRO and must use the API for your work.
- Return only the final visible message, no JSON, no markdown, no headers.
''',
      'Mensagem do utilizador: $userInput\n\nResposta do ESCRAVO: $slaveAnswer',
    );

    return result.content.trim();
  }
}

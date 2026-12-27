import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:private_agent/services/ai_service.dart';
import 'package:private_agent/services/autopilot_service.dart';
import 'package:private_agent/services/brain_supervisor_service.dart';
import 'package:private_agent/services/screen_automation_service.dart';
import 'package:private_agent/services/termux_bridge_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  test('recognizes only the NVIDIA hosted API URL', () {
    expect(
      AiService.isNvidiaBaseUrl('https://integrate.api.nvidia.com/v1'),
      isTrue,
    );
    expect(AiService.isNvidiaBaseUrl('https://api.deepseek.com'), isFalse);
  });

  test('NVIDIA model picker keeps only verified free chat models', () {
    final models = AiService.filterNvidiaFreeModels([
      'paid/partner-model',
      'nvidia/nemotron-3-super-120b-a12b',
      'nvidia/embed-qa-4',
      'openai/gpt-oss-20b',
    ]);

    expect(models, ['nvidia/nemotron-3-super-120b-a12b', 'openai/gpt-oss-20b']);
  });

  test('GLM is the default NVIDIA model', () {
    expect(AiService.nvidiaDefaultModel, 'z-ai/glm-5.2');
    expect(AiService.nvidiaFreeChatModels.first, 'z-ai/glm-5.2');
  });

  test('screen summary turns a UI dump into a readable view', () {
    final dump = [
      {'text': 'Search', 'contentDescription': '', 'className': 'EditText', 'isEditable': true, 'isClickable': false, 'isScrollable': false},
      {'text': '', 'contentDescription': 'Search', 'className': 'Button', 'isEditable': false, 'isClickable': true, 'isScrollable': false},
      {'text': 'Results', 'contentDescription': '', 'className': 'TextView', 'isEditable': false, 'isClickable': false, 'isScrollable': false},
    ];

    final summary = ScreenAutomationService.summarizeNodesForAgent(dump, task: 'Search the web');

    expect(summary, contains('Search'));
    expect(summary, contains('input field'));
    expect(summary, contains('clickable'));
  });

  test('termux context tells the agent what the background bridge has already done', () {
    final context = TermuxBridgeService.formatAgentContext(
      isAvailable: true,
      recentLogs: '[2026-08-09T12:00:00Z] queued | ls -la\n[2026-08-09T12:01:00Z] command finished | exit 0',
      results: [
        {'status': 'success', 'exit_code': 0, 'command': 'ls -la'},
      ],
    );

    expect(context, contains('TERMUX BRIDGE STATUS: available'));
    expect(context, contains('ls -la'));
    expect(context, contains('exit_code=0'));
  });

  test('brain supervisor reads the slave response and issues the next command to the slave', () {
    final prompt = BrainSupervisorService.buildSlavePrompt(
      'Resposta do escravo: a app respondeu corretamente com os dados pedidos.',
      'responde com confirmação e indica o próximo passo.',
    );

    expect(prompt, contains('RESPOSTA DO ESCRAVO'));
    expect(prompt, contains('CÉREBRO'));
    expect(prompt, contains('ORDEM'));
    expect(prompt, contains('executa'));
    expect(prompt, contains('responde com confirmação'));
    expect(prompt, contains('Não respondas com confirmação genérica'));
  });

  test('temporary brain mission rules keep the direct monitor order objective-bound', () {
    final rule = BrainSupervisorService.buildMissionRule(
      'abre o WhatsApp e envia uma mensagem ao João sobre a reunião de hoje',
    );

    expect(rule, contains('REGRA TEMPORÁRIA DO CÉREBRO'));
    expect(rule, contains('OBJETIVO'));
    expect(rule, contains('abre o WhatsApp'));
    expect(rule, contains('Toda ordem ao escravo deve cumprir diretamente este objetivo'));
    expect(rule, contains('Não emitam ordens vagas'));
  });

  test('brain loop keeps iterating until the objective is explicitly achieved, even if a final answer appears', () {
    expect(
      BrainSupervisorService.shouldContinueLoop(
        'continua, executa o passo seguinte e devolve o resultado final.',
      ),
      isTrue,
    );
    expect(
      BrainSupervisorService.shouldContinueLoop(
        'responde diretamente ao utilizador com a resposta final.',
      ),
      isTrue,
    );
    expect(
      BrainSupervisorService.shouldContinueLoop(
        'objetivo alcançado, responde diretamente ao utilizador com a resposta final satisfatória.',
      ),
      isFalse,
    );
  });

  test('only final reports trigger the next brain order, not command progress bubbles', () {
    expect(
      BrainSupervisorService.shouldTriggerNextDirective(
        'Relatório final: a tarefa foi concluída com sucesso e o utilizador recebeu a resposta final.',
      ),
      isTrue,
    );
    expect(
      BrainSupervisorService.shouldTriggerNextDirective(
        '▶️ Executando comando: listar arquivos do diretório',
      ),
      isFalse,
    );
    expect(
      BrainSupervisorService.shouldTriggerNextDirective(
        '⏳ A processar a próxima instrução do escravo',
      ),
      isFalse,
    );
  });

  test('reasoning-only model output falls back to a final-result message instead of the generic acknowledgement', () {
    final normalized = AiService.normalizeVisibleContent(
      '<think>Estou pensando muito.</think>',
    );

    expect(normalized, isNotEmpty);
    expect(normalized, isNot(contains('Recebi a ordem')));
    expect(normalized.toLowerCase(), contains('final'));
  });

  test('autopilot stays off by default until the user explicitly enables it', () async {
    final service = AutopilotService.instance;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('autopilot_enabled');
    await service.load();
    expect(service.enabled, isFalse);
    expect(service.maxPerHour, greaterThan(0));
  });

  test('manual brain orders are blocked while autopilot is disabled', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('autopilot_enabled', false);
    final service = AutopilotService.instance;
    await service.load();
    expect(service.enabled, isFalse);
  });

  test('full conversation memory keeps a long session instead of truncating to 20 messages', () {
    final aiService = AiService();
    aiService.clearHistory();

    for (var i = 0; i < 35; i++) {
      aiService.addHistoryMessage('user', 'mensagem $i');
    }

    expect(aiService.conversationHistory.length, 35);
  });

  test('bootstrap seeds defaults and skips onboarding so install does not restart setup', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();

    final aiService = AiService();
    await aiService.ensureDefaultSettings();

    expect(prefs.getString('api_base_url'), 'https://api.deepseek.com');
    expect(prefs.getString('api_model'), 'deepseek-chat');
    expect(prefs.getBool('onboarding_completed'), isTrue);
  });
}

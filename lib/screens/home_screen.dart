import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui';
import 'package:flutter/material.dart';
import '../models/chat_message.dart';
import '../models/agent_action.dart';
import '../services/ai_service.dart';
import '../services/action_handler.dart';
import '../services/live_voice_service.dart';
import '../services/diagnostic_logger.dart';
import '../services/visual_memory_service.dart';
import '../services/speech_friendly_text.dart';
import '../widgets/message_bubble.dart';
import 'package:flutter_callkit_incoming/entities/android_params.dart';
import 'package:flutter_callkit_incoming/entities/call_event.dart';
import 'package:flutter_callkit_incoming/entities/call_kit_params.dart';
import 'package:flutter_callkit_incoming/entities/ios_params.dart';
import 'package:flutter_callkit_incoming/entities/notification_params.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:uuid/uuid.dart';
import '../services/telegram_service.dart';
import '../services/chat_history_service.dart';
import '../services/notification_service.dart';
import 'terminal_screen.dart';
import 'call_screen.dart';
import 'settings_screen.dart';
import 'task_history_screen.dart';
import '../widgets/hacker_header.dart';
import '../widgets/voice_buffer_meter.dart';
import 'monitor_screen.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:permission_handler/permission_handler.dart';
import '../main.dart';
import '../config/feature_flags.dart';
import '../services/self_source_service.dart';
import '../services/runtime_introspection_service.dart';
import '../services/self_awareness_service.dart';
import '../services/autopilot_service.dart';
import '../services/sync_service.dart';
import '../services/system_monitor_service.dart';
import '../services/brain_supervisor_service.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final AiService _aiService = AiService();
  final ActionHandler _actionHandler = ActionHandler();
  final LiveVoiceService _liveVoiceService = LiveVoiceService();
  final NotificationService _notificationService = NotificationService();
  late final TelegramService _telegramService;

  final List<ChatMessage> _messages = [];
  bool _isLoading = false;
  bool _isListening = false;
  String _activityStatus = '';
  final List<String> _activityEvents = [];

  // Scroll-to-bottom: show the ↓ button only when the user scrolled up
  bool _showScrollDown = false;
  bool _autoScrollOnce = false;

  // Unified single agent — no more chat/agent toggle
  // Live voice state (previously in LiveScreen)
  bool _isLive = false;
  bool _isMuted = false;
  bool _outputMuted = false;
  int _micSession = 0; // Contador para cancelar arranques pendentes do mic.
  bool _isSpeaking = false;
  String _currentTranscript = '';
  String _liveStatus = 'Pronto.';
  StreamSubscription<Map<String, dynamic>>? _liveSubscription;
  StreamSubscription<CallEvent?>? _callkitSubscription;
  String _currentCallId = '';

  // Chat Session state tracking
  String _sessionId = DateTime.now().millisecondsSinceEpoch.toString();
  String _sessionTitle = '';

  AppLifecycleState _appLifecycleState = AppLifecycleState.resumed;
  Timer? _overlayHistoryTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Show the ↓ button when the user is away from the bottom; auto-open at the
    // last message once the list has its real height.
    _scrollController.addListener(_onScrollChanged);
    _textController.addListener(_onTextChanged);
    _telegramService = TelegramService(_actionHandler, _aiService);
    _initServices();
    _loadMainSession(); // Sessão principal — sempre restaura ao abrir a app
    _startOverlayHistorySync();
    // Register as the handler for overlay bubble tasks
    onOverlayTask = (task) => _sendMessage(task);
  }

  /// Sessão principal: id fixo "main". Restaura ao abrir; cria se não existir.
  static const String mainSessionId = 'main_session';

  Future<void> _loadMainSession() async {
    try {
      final sessions = await ChatHistoryService.loadSessions();
      final main = sessions.where((s) => s.id == mainSessionId).toList();
      if (main.isNotEmpty && mounted) {
        setState(() {
          _sessionId = mainSessionId;
          _sessionTitle = main.first.title;
          _messages.clear();
          for (final m in main.first.messages) {
            _messages.add(ChatMessage.fromJson(m));
          }
          _aiService.clearHistory();
          for (final m in _messages) {
            if (m.actionResult != null) continue;
            _aiService.addHistoryMessage(m.role, m.content);
          }
        });
        _scrollToBottom();
      } else if (mounted) {
        // Primeira vez — sessão principal nova
        setState(() => _sessionId = mainSessionId);
      }
    } catch (_) {}
  }

  Future<void> _initServices() async {
    // Subscrever primeiro: o serviço nativo pode emitir eventos enquanto os
    // restantes serviços estão a inicializar.
    _liveSubscription ??= _liveVoiceService.events.listen(
      _handleLiveEvent,
      onError: (Object error, StackTrace stack) {
        developer.log('Live voice event stream failed', error: error, stackTrace: stack);
        if (mounted) setState(() => _liveStatus = 'Ligação de voz interrompida.');
      },
    );
    _callkitSubscription ??= FlutterCallkitIncoming.onEvent.listen(
      _handleCallkitEvent,
    );

    await _aiService.init();
    await _notificationService.requestPermission();
    await _telegramService.init();
    await _actionHandler.shizuku.checkAvailability();
    await _actionHandler.kaliBridge.loadConfig();

    // Fase 3 — Self-awareness: liga a IA ao seu próprio código/runtime.
    RuntimeIntrospectionService.instance.configure(
      aiService: _aiService,
      shizuku: _actionHandler.shizuku,
      screen: _actionHandler.screenAutomation,
      termux: _actionHandler.termuxBridge,
      kali: _actionHandler.kaliBridge,
      telegram: _telegramService,
      handler: _actionHandler,
    );
    await SelfSourceService.instance.init();
    await RuntimeIntrospectionService.instance.init();
    await SelfAwarenessService.instance.start(_aiService);

    // Autopiloto — desligado por defeito; ligado pelo utilizador nas Settings.
    await AutopilotService.instance.load();
    AutopilotService.instance.bind(
      onDecision: _runAutopilotDecision,
      isBusy: () => _isLoading || _actionHandler.isTaskRunning,
    );

    // GUI do PC — sincronização bidirecional através do hub no servidor.
    await SyncService.instance.load();
    SyncService.instance.bind(
      collectState: _collectSyncState,
      onIncomingChat: (text) async => _sendMessage(text),
      onIncomingAction: _handleGuiAction,
    );

    final running = await _liveVoiceService.isServiceRunning();
    if (mounted) {
      setState(() {
        _isLive = running;
        _liveStatus = running ? 'Live ativo' : 'Pronto.';
      });
    }
  }

  /// Abre o ecrã de chamada full-screen na mesma app.
  Future<void> _openCallScreen({required bool isLive}) async {
    unawaited(DiagnosticLogger.instance.log('UI', 'CALL_SCREEN_OPEN_REQUESTED', details: {'mode': isLive ? 'live' : 'listen'}));
    // Só avançar quando o serviço nativo confirmar que recebeu o pedido de arranque.
    if (mounted) {
      setState(() {
        _liveStatus = 'A iniciar microfone...';
      });
    }
    final started = isLive
        ? await _liveVoiceService.startLiveSession()
        : await _liveVoiceService.startCallkitListen();
    if (!started) {
      if (mounted) {
        setState(() {
          _isLive = false;
          _isListening = false;
          _liveStatus = 'Não foi possível iniciar o serviço de voz.';
        });
      }
      await _endCallKit(silent: true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _isLive = isLive;
      _isListening = !isLive;
      _liveStatus = 'Serviço iniciado. A preparar microfone...';
    });
    Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (_, __, ___) => CallScreen(
          liveVoiceService: _liveVoiceService,
          apiKey: _aiService.apiKey,
          baseUrl: _aiService.baseUrl,
          model: _aiService.model,
          finalStream: _liveVoiceService.events,
          onTranscript: (text) {
            setState(() => _currentTranscript = text);
          },
        ),
        transitionsBuilder: (_, animation, __, child) {
          return FadeTransition(opacity: animation, child: child);
        },
        transitionDuration: const Duration(milliseconds: 250),
      ),
    ).then((_) {
      // Ao sair do CallScreen (Desligar), limpa estado
      _endCallKit(silent: true);
      setState(() {
        _isListening = false;
        _isLive = false;
        _liveStatus = 'Pronto.';
      });
    });
  }

  Future<void> _handleCallkitEvent(CallEvent? event) async {
    if (event == null) return;
    switch (event.event) {
      case Event.actionCallAccept:
        if (_currentCallId.isNotEmpty) {
          FlutterCallkitIncoming.setCallConnected(_currentCallId);
          final extra = event.body is Map ? event.body['extra'] as Map? : null;
          final isLive = extra?['isLive'] == true;
          // Abre o CallScreen na mesma app (sem nova aba) — mic + timer + UI
          await _openCallScreen(isLive: isLive);
        }
        break;
      case Event.actionCallDecline:
      case Event.actionCallEnded:
      case Event.actionCallTimeout:
        _liveVoiceService.stopSingleListen();
        _liveVoiceService.stopLiveSession();
        _endCallKit(silent: true);
        setState(() {
          _isListening = false;
          _isLive = false;
          _liveStatus = 'Chamada terminada.';
        });
        break;
      case Event.actionCallToggleMute:
        _liveVoiceService.toggleMute();
        break;
      case Event.actionCallToggleHold:
        _liveVoiceService.toggleMute();
        break;
      default:
        break;
    }
  }

  Future<void> _showCallKit({
    required String caller,
    required bool isLive,
  }) async {
    _currentCallId = Uuid().v4();
    final params = CallKitParams(
      id: _currentCallId,
      nameCaller: caller,
      appName: 'PrivateAgent',
      handle: 'voice',
      type: 0,
      duration: 30000,
      textAccept: 'Atender',
      textDecline: 'Desligar',
      missedCallNotification: NotificationParams(showNotification: false),
      extra: {'isLive': isLive},
      android: AndroidParams(
        isCustomNotification: false,
        isShowLogo: false,
        isShowFullLockedScreen: false,
        ringtonePath: 'system_ringtone_default',
        backgroundColor: '#0C0A15',
        backgroundUrl: '',
        actionColor: '#6366F1',
      ),
      ios: IOSParams(handleType: 'generic'),
    );
    await FlutterCallkitIncoming.showCallkitIncoming(params);
  }

  Future<void> _endCallKit({bool silent = false}) async {
    if (_currentCallId.isEmpty) return;
    try {
      await FlutterCallkitIncoming.endCall(_currentCallId);
    } catch (_) {}
    _currentCallId = '';
  }

  void _handleLiveEvent(Map<String, dynamic> event) {
    final type = event['event']?.toString() ?? 'unknown';
    switch (type) {
      case 'session_started':
        setState(() {
          _isLive = true;
          _liveStatus = 'Live iniciado. A preparar microfone...';
          _isMuted = event['muted'] == true;
        });
        break;
      case 'microphone_ready':
        setState(() {
          _liveStatus = 'A ouvir...';
        });
        break;
      case 'session_stopped':
        setState(() {
          _isLive = false;
          _isSpeaking = false;
          _currentTranscript = '';
          _liveStatus = 'Live terminado.';
        });
        break;
      case 'speech_partial':
        setState(() {
          _currentTranscript = event['text']?.toString() ?? '';
        });
        break;
      case 'speech_final':
        final text = event['text']?.toString() ?? '';
        if (text.isNotEmpty) {
          // Se há tarefa a correr, ordem de voz tem prioridade
          if (_isLoading && _actionHandler.isTaskRunning) {
            _actionHandler.userVoiceOverride(text);
            setState(() => _liveStatus = 'Ordem recebida: $text');
          } else {
            _sendMessage(text);
          }
        }
        setState(() {
          _currentTranscript = '';
          // Chamada contínua — mantém microfone ligado como no ChatGPT
          // _isListening permanece true até usuário tocar no mic novamente
          _liveStatus = 'Processando...';
        });
        break;
      case 'speaking_started':
        setState(() {
          _isSpeaking = true;
          _liveStatus = 'Falando...';
        });
        break;
      case 'speaking_finished':
        setState(() {
          _isSpeaking = false;
          _liveStatus = _isLive ? 'Aguardando...' : 'Pronto.';
        });
        break;
      case 'muted_changed':
        setState(() {
          _isMuted = event['muted'] == true;
          _liveStatus = _isMuted ? 'Microfone mudo.' : 'Chamada ativa';
        });
        break;
      case 'output_muted_changed':
        setState(() {
          _outputMuted = event['muted'] == true;
        });
        break;
      case 'single_listen_stopped':
        setState(() {
          _isListening = false;
          _liveStatus = 'Pronto.';
        });
        break;
      case 'speech_error':
        setState(() {
          _isListening = false;
          _liveStatus = 'Erro no microfone: ' + (event['code']?.toString() ?? 'falha desconhecida');
        });
        break;
      case 'panic_triggered':
        _stopLive();
        break;
      default:
        break;
    }
  }

  Future<void> _toggleLive() async {
    unawaited(DiagnosticLogger.instance.log('UI', 'LIVE_BUTTON_TAPPED', details: {'currently_live': _isLive}));
    if (_isLive) {
      await _stopLive();
      return;
    }
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      setState(() => _liveStatus = 'Permissão de microfone necessária.');
      return;
    }
    await _showCallKit(caller: 'PrivateAgent Live', isLive: true);
    setState(() => _liveStatus = 'Tocando...');
  }

  Future<void> _stopLive() async {
    await _liveVoiceService.stopLiveSession();
    await _endCallKit();
    setState(() {
      _isLive = false;
      _isSpeaking = false;
      _currentTranscript = '';
      _liveStatus = 'Live parado.';
    });
  }

  Future<void> _saveSession() async {
    if (_messages.isEmpty) return;

    // Set first user message as session title if not set
    if (_sessionTitle.isEmpty) {
      final firstUserMsg = _messages.firstWhere(
        (m) => m.isUser,
        orElse: () => ChatMessage(role: 'user', content: 'New Chat'),
      );
      _sessionTitle = firstUserMsg.content.length > 28
          ? '${firstUserMsg.content.substring(0, 25)}...'
          : firstUserMsg.content;
    }

    final session = ChatSession(
      id: _sessionId,
      title: _sessionTitle,
      timestamp: DateTime.now(),
      messages: _messages.map((m) => m.toJson()).toList(),
    );

    await ChatHistoryService.saveSession(session);
  }

  /// Deteta se o usuário quer que a IA veja a tela.
  bool _wantsVision(String lowerText) {
    final triggers = [
      'o que ves',
      'o que vês',
      'oque ves',
      'o que vês',
      'o que ve',
      'o que vê',
      'oque ve',
      'o que você vê',
      'o que estas a ver',
      'o que estás a ver',
      'o que está na tela',
      'o que está no ecrã',
      'o que está na tela',
      'olha a tela',
      'vê a tela',
      'vê o ecrã',
      'what do you see',
      'look at screen',
      'descreve a tela',
      'descreve o ecrã',
      'captura a tela',
    ];
    return triggers.any(lowerText.contains);
  }

  /// Captura screenshot + descrição via modelo multimodal + guarda na memória visual.
  Future<String> _captureVisionContext({required String userQuestion}) async {
    try {
      final shot = await _actionHandler.screenAutomation.takeScreenshot();
      if (shot == null || shot.isEmpty) {
        _liveVoiceService.speakText(
          SpeechFriendly.toSpeechFriendly('Não consegui capturar a tela.'),
        );
        return '';
      }
      final desc = await VisualMemoryService().describeScreenshot(
        screenshotBase64: shot,
        apiKey: _aiService.apiKey,
        baseUrl: _aiService.baseUrl,
        model: _aiService.model,
        question:
            'O usuário perguntou: "$userQuestion". Descreve o ecrã respondendo à pergunta. '
            'Máximo 4 frases, em português.',
      );
      if (desc == null || desc.isEmpty) {
        final msg =
            'Não consegui analisar a imagem — verifica se o modelo suporta visão.';
        _liveVoiceService.speakText(SpeechFriendly.toSpeechFriendly(msg));
        return msg;
      }
      await VisualMemoryService().save(
        screenshotBase64: shot,
        description: desc,
        extra: {'trigger': userQuestion},
      );
      // Fala a descrição durante chamada
      _liveVoiceService.speakText(SpeechFriendly.toSpeechFriendly(desc));
      return desc;
    } catch (e) {
      developer.log('captureVisionContext falhou: $e', name: 'PrivateAgent');
      return '';
    }
  }

  Future<void> _sendMessage(String text) async {
    if (text.trim().isEmpty) return;
    final traceId = 'trace_${DateTime.now().microsecondsSinceEpoch}';
    unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'TASK_SENT_BY_USER',
      traceId: traceId, status: 'SENT',
      details: {'task': text.trim().length > 1000 ? text.trim().substring(0, 1000) : text.trim()}));
    unawaited(DiagnosticLogger.instance.log('UI', 'CHAT_SEND_TAPPED',
      traceId: traceId, details: {'characters': text.trim().length}));

    // Visão automática: se o usuário pergunta o que a IA vê, captura a tela
    // e injeta a descrição visual no contexto ANTES de enviar ao LLM.
    String visionContext = '';
    final lowerText = text.trim().toLowerCase();
    final wantsVision = _wantsVision(lowerText);
    if (wantsVision) {
      visionContext = await _captureVisionContext(userQuestion: text.trim());
      if (visionContext.isNotEmpty && mounted) {
        setState(() {
          _messages.add(
            ChatMessage(role: 'assistant', content: '👁️ $visionContext'),
          );
        });
        _scrollToBottom();
      }
    }

    final userMessage = ChatMessage(role: 'user', content: text.trim());
    setState(() {
      _messages.add(userMessage);
      _isLoading = true;
      _activityStatus = 'A enviar o pedido à IA...';
      _activityEvents.clear();
    });
    _updateOverlayState();
    _textController.clear();
    _scrollToBottom();
    await _saveSession();

    // Add empty placeholder assistant message for streaming
    final assistantMessage = ChatMessage(role: 'assistant', content: '');
    setState(() {
      _messages.add(assistantMessage);
    });
    final assistantIndex = _messages.length - 1;

    try {
      final promptText = visionContext.isNotEmpty
          ? '${text.trim()}\n\n[Contexto visual do ecrã agora]: $visionContext'
          : text.trim();

      unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'TASK_DELIVERED_TO_AI',
        traceId: traceId, status: 'SENT', details: {'input_characters': promptText.length}));
      if (mounted) {
        setState(() => _activityStatus = 'A receber resposta da IA...');
      }
      final aiRequestStartedAt = DateTime.now();
      final stream = _aiService
          .sendMessageStream(promptText)
          .timeout(
            const Duration(seconds: 90),
            onTimeout: (sink) {
              sink.addError(
                TimeoutException(
                  'The model did not return visible text within 90 seconds.',
                ),
              );
              sink.close();
            },
          );
      String accumulated = '';

      await for (final chunk in stream) {
        accumulated += chunk;
        if (mounted) {
          setState(() {
            _messages[assistantIndex] = ChatMessage(
              role: 'assistant',
              content: accumulated,
            );
          });
          _scrollToBottom();
        }
      }
      await _saveSession();
      unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'AI_RESPONSE_RECEIVED',
        traceId: traceId, status: 'RECEIVED',
        durationMs: DateTime.now().difference(aiRequestStartedAt).inMilliseconds,
        details: {'response_characters': accumulated.length,
          'response_preview': accumulated.length > 1200 ? accumulated.substring(0, 1200) : accumulated}));
      if (mounted) {
        setState(() => _activityStatus = 'A interpretar a resposta...');
      }

      // Check if it's an action
      final action = _aiService.parseAction(accumulated);

      if (action != null) {
        unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'AI_ACTION_PARSED',
          traceId: traceId, status: 'SUCCESS', details: {'action': action.action}));
        // Extract the AI's conversational text (everything outside the {...})
        // and show it in the chat — the user sees the explanation AND the execution.
        final jsonStart = accumulated.indexOf('{');
        final aiText =
            (jsonStart > 0 ? accumulated.substring(0, jsonStart) : '')
                .replaceAll(RegExp(r'```[a-z]*'), '')
                .trim();
        setState(() {
          _messages.removeAt(assistantIndex);
          if (aiText.isNotEmpty) {
            _messages.add(ChatMessage(role: 'assistant', content: aiText));
          }
        });
        _scrollToBottom();

        if (mounted) {
          setState(() => _activityStatus = 'A preparar a execução: ${action.action.replaceAll('_', ' ')}');
        }
        await _showTaskProgressOverlay('Starting: ${text.trim()}');

        // Execute the action (pass aiService for multi-step tasks)
        unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'TASK_DISPATCHED_TO_EXECUTOR',
          traceId: traceId, status: 'DISPATCHED', details: {'action': action.action}));
        final result = await _actionHandler.execute(
          action,
          aiService: _aiService,
          traceId: traceId,
          onProgress: (msg) {
            developer.log('Task progress: $msg', name: 'PrivateAgent');
            _sendOverlayEvent('OVERLAY_PROGRESS', msg);
            _recordActivity(msg);
          },
        );

        unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'EXECUTION_RESULT_RETURNED_TO_CHAT',
          traceId: traceId, status: result.success ? 'SUCCESS' : 'FAILED',
          details: {'action': action.action, 'result_characters': (result.details ?? '').length,
            'result_preview': (result.details ?? '').length > 1200 ? result.details!.substring(0, 1200) : (result.details ?? '')}));
        setState(() {
          _messages.add(
            ChatMessage(
              role: 'assistant',
              content: result.success
                  ? (action.response.isNotEmpty
                        ? action.response
                        : (result.details ?? 'Done.'))
                  : (action.response.isNotEmpty
                        ? '${action.response}\n\n⚠️ ${result.details}'
                        : '⚠️ ${result.details}'),
              actionResult: result,
            ),
          );
        });

        // Relatório completo no chat — IA resume o resultado da tarefa executada
        if (mounted) {
          setState(() => _activityStatus = 'A verificar o resultado e a preparar o relatório...');
        }
        try {
          final reportPrompt =
              '''
O utilizador pediu: "${text.trim()}"
Ação executada: ${action.action}
Resultado (sucesso=${result.success}):
${result.details ?? '(sem detalhes)'}

Se o resultado contiver logs de diagnóstico (JSON com timestamp, trace_id, module, event, status e details), trata-o como evidência técnica da execução. Reconstrói a sequência cronológica usando os eventos e não inventes etapas ausentes. Identifica o destino (Termux, Kali Linux, automação Android ou desconhecido), comandos e códigos de saída quando disponíveis, se o output chegou ao terminal e se foi devolvido à IA para análise. Distingue explicitamente sucesso confirmado, falha confirmada e etapa sem confirmação nos logs. Se não houver logs suficientes, diz exactamente o que não foi possível confirmar.

Responde ao utilizador em português natural, sem símbolos nem emojis, com um relatório curto e claro do que aconteceu:
- O que foi feito
- Resultado principal (inclui trechos importantes do output se houver)
- Se falhou, explica o motivo e sugere correção
Escreve SEMPRE o relatório com acentuação e cedilhas corretas (ex.: ação, execução, conclusão, não, já, você).
Não uses JSON. Responde apenas texto.''';
          unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'EXECUTION_RESULT_SENT_TO_AI_FOR_ANALYSIS',
            traceId: traceId, status: 'SENT',
            details: {'success': result.success, 'result_characters': (result.details ?? '').length,
              'result_preview': (result.details ?? '').length > 1200 ? result.details!.substring(0, 1200) : (result.details ?? '')}));
          final reportStartedAt = DateTime.now();
          final report = await _aiService.sendMessage(reportPrompt);
          unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'AI_ANALYSIS_RESPONSE_RECEIVED',
            traceId: traceId, status: report.trim().isNotEmpty ? 'RECEIVED' : 'EMPTY',
            durationMs: DateTime.now().difference(reportStartedAt).inMilliseconds,
            details: {'report_characters': report.trim().length,
              'report_preview': report.trim().length > 1500 ? report.trim().substring(0, 1500) : report.trim()}));
          if (mounted && report.trim().isNotEmpty) {
            setState(() {
              _messages.add(
                ChatMessage(role: 'assistant', content: report.trim()),
              );
            });
            _scrollToBottom();
            unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'PERSONALIZED_REPORT_RENDERED_IN_CHAT',
              traceId: traceId, status: 'SUCCESS', details: {'message_characters': report.trim().length}));
            await _liveVoiceService.speakText(
              SpeechFriendly.toSpeechFriendly(report.trim()),
            );
          }
        } catch (e) {
          unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'AI_RESULT_ANALYSIS_FAILED',
            traceId: traceId, level: 'ERROR', status: 'FAILED', details: {'error': e.toString()}));
          developer.log('Relatório falhou: $e', name: 'PrivateAgent');
        }

        _sendOverlayEvent(
          'OVERLAY_TASK_FINISHED',
          result.success
              ? (result.details ?? 'Tarefa completa.')
              : 'Tarefa falhou: ${result.details ?? 'Erro desconhecido'}',
        );
        if (action.action != 'execute_task') {
          await _notificationService.showTaskCompleteNotification(
            result.success ? 'Tarefa Concluída' : 'Tarefa Falhou',
            result.details ??
                (result.success
                    ? 'Agente terminou o objetivo.'
                    : 'Agente não conseguiu completar a tarefa.'),
          );
        }
        await _saveSession();
      } else {
        unawaited(DiagnosticLogger.instance.log('CHAT_FLOW', 'AI_TEXT_RESPONSE_RENDERED',
          traceId: traceId, status: 'SUCCESS', details: {'response_characters': accumulated.length}));
        if (AutopilotService.instance.enabled) {
          final candidateText = accumulated.trim();
          if (BrainSupervisorService.shouldTriggerNextDirective(candidateText)) {
            String currentSlaveText = candidateText;

            const int maxBrainCycles = 25;
            for (var cycle = 0; cycle < maxBrainCycles; cycle++) {
              final brainDirective = await BrainSupervisorService.instance
                  .issueDirectiveFromSlave(currentSlaveText);

              if (brainDirective.trim().isEmpty) {
                break;
              }

              if (mounted) {
                _recordActivity('Cérebro: nova instrução recebida.');
                setState(() {
                  _messages.add(
                    ChatMessage(
                      role: 'assistant',
                      content: 'CÉREBRO: decisão -> ${brainDirective.trim()}',
                      authoredBy: 'cerebro',
                    ),
                  );
                });
                _scrollToBottom();
              }

              final followUpPrompt = BrainSupervisorService.buildSlavePrompt(
                currentSlaveText,
                brainDirective.trim(),
              );
              final followUpStream = _aiService
                  .sendMessageStream(followUpPrompt)
                  .timeout(
                    const Duration(seconds: 90),
                    onTimeout: (sink) {
                      sink.addError(
                        TimeoutException(
                          'The model did not return visible text within 90 seconds.',
                        ),
                      );
                      sink.close();
                    },
                  );

              String followUpAccumulated = '';
              await for (final chunk in followUpStream) {
                followUpAccumulated += chunk;
              }

              final normalizedFollowUp = followUpAccumulated.trim();
              if (normalizedFollowUp.isEmpty) {
                break;
              }

              if (mounted) {
                setState(() {
                  _messages.add(
                    ChatMessage(
                      role: 'assistant',
                      content: normalizedFollowUp,
                    ),
                  );
                });
                _scrollToBottom();
              }

              currentSlaveText = normalizedFollowUp;
              if (!BrainSupervisorService.shouldContinueLoop(brainDirective)) {
                break;
              }
            }

            await _saveSession();
          }
        }

        // Plain text response — usa LiveVoiceService TTS também para chat simples (sem notificação da app)
        await _liveVoiceService.speakText(
          SpeechFriendly.toSpeechFriendly(accumulated.trim()),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          if (_messages.isNotEmpty && _messages.length > assistantIndex) {
            _messages.removeAt(assistantIndex);
          }
          _messages.add(
            ChatMessage(
              role: 'assistant',
              content: 'Error: ${e.toString().replaceFirst('Exception: ', '')}',
            ),
          );
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _activityStatus = '';
          _activityEvents.clear();
        });
        _scrollToBottom();
        _updateOverlayState();
      }
    }
  }

  /// Executa uma decisão do Autopiloto. Tudo o que a IA faz sozinha entra no
  /// chat com [ChatMessage.authoredBy] = 'autopiloto' para ficar selado.
  Future<void> _runAutopilotDecision(AutopilotDecision decision) async {
    if (!mounted || _isLoading || _actionHandler.isTaskRunning) return;

    final actionJson = decision.action;
    if (actionJson == null) return;

    final action = AgentAction.fromJson({
      ...actionJson,
      'response': decision.message,
    });
    if (!AgentAction.availableActions.contains(action.action)) {
      developer.log(
        'Autopiloto: ação desconhecida "${action.action}" descartada',
        name: 'Autopilot',
      );
      return;
    }

    if (decision.message.trim().isNotEmpty) {
      setState(() {
        _messages.add(
          ChatMessage(
            role: 'assistant',
            content: decision.message.trim(),
            authoredBy: 'autopiloto',
          ),
        );
      });
      _scrollToBottom();
    }

    _sendOverlayEvent('OVERLAY_PROGRESS', 'Autopiloto: ${action.action}');
    final result = await _actionHandler.execute(
      action,
      aiService: _aiService,
      onProgress: (msg) {
        _sendOverlayEvent('OVERLAY_PROGRESS', msg);
      },
    );

    if (!mounted) return;
    setState(() {
      _messages.add(
        ChatMessage(
          role: 'assistant',
          content: result.success
              ? (action.response.isNotEmpty
                    ? action.response
                    : (result.details ?? 'Feito.'))
              : '⚠️ ${result.details ?? 'Ação falhou.'}',
          actionResult: result,
          authoredBy: 'autopiloto',
        ),
      );
    });
    _scrollToBottom();
    await _saveSession();
    _sendOverlayEvent(
      'OVERLAY_TASK_FINISHED',
      result.success ? 'Autopiloto: feito.' : 'Autopiloto: falhou.',
    );

    // O Autopiloto vê a própria resposta — reage ao resultado e decide de novo.
    try {
      final follow = await _aiService.sendTaskMessage(
        _autopilotFollowSystem,
        'A tua decisão foi executada com sucesso=${result.success}.\n'
        'Resultado: ${result.details ?? '(sem detalhes)'}\n'
        'Se isto criou algum problema, diz o que fazer a seguir em uma frase. '
        'Se estiver tudo bem, responde exatamente: OK',
      );
      final text = follow.content.trim();
      if (mounted && text.isNotEmpty && text.toUpperCase() != 'OK') {
        setState(() {
          _messages.add(
            ChatMessage(
              role: 'assistant',
              content: text,
              authoredBy: 'autopiloto',
            ),
          );
        });
        _scrollToBottom();
        await _saveSession();
      }
    } catch (e) {
      developer.log('Autopiloto follow-up falhou: $e', name: 'Autopilot');
    }
  }

  static const String _autopilotFollowSystem = '''
You are PrivateAgent's Autopilot, reviewing the result of an action you just ran
on your own. Reply in natural Portuguese, one short sentence, no markdown, no
emojis, correct accents. If everything went well, reply exactly: OK
''';

  /// Fotografia do estado que o telemóvel empurra para o hub do PC.
  Future<Map<String, dynamic>> _collectSyncState() async {
    Map<String, dynamic> system = {};
    try {
      final m = await SystemMonitorService.instance.snapshot();
      system = {
        'cpuPercent': m.cpuPercent,
        'ramPercent': m.ramPercent,
        'ramUsedMb': m.ramUsedMb,
        'ramTotalMb': m.ramTotalMb,
        'batteryPercent': m.batteryPercent,
      };
    } catch (_) {}

    final autopilot = AutopilotService.instance;
    final notes = SelfAwarenessService.instance.notes
        .take(50)
        .map(
          (n) => {
            'severity': n.severity,
            'source': n.source,
            'text': n.text,
            'timestamp': n.timestamp.toIso8601String(),
          },
        )
        .toList();

    return {
      'status': {
        'system': system,
        'autopilot': {
          'enabled': autopilot.enabled,
          'sentThisHour': autopilot.sentThisHour,
          'maxPerHour': autopilot.maxPerHour,
          'thinking': autopilot.thinking,
        },
        'task': {
          'running': _actionHandler.isTaskRunning,
          'label': _isLoading ? 'a processar' : null,
        },
      },
      'messages': _messages.map((m) {
        final j = m.toJson();
        j['author'] = m.isAutopilot ? 'autopiloto' : m.role;
        return j;
      }).toList(),
      'selfNotes': notes,
    };
  }

  /// Executa uma ação enviada pela GUI do PC.
  Future<void> _handleGuiAction(
    String actionName,
    Map<String, dynamic> params,
  ) async {
    if (!mounted || _isLoading || _actionHandler.isTaskRunning) return;
    final action = AgentAction(
      action: actionName,
      params: params,
      response: '',
    );
    if (!AgentAction.availableActions.contains(actionName)) return;

    setState(() {
      _messages.add(
        ChatMessage(
          role: 'user',
          content: '[PC] ação: $actionName',
          authoredBy: 'pc',
        ),
      );
    });
    _scrollToBottom();

    final result = await _actionHandler.execute(
      action,
      aiService: _aiService,
      onProgress: (msg) => _sendOverlayEvent('OVERLAY_PROGRESS', msg),
    );

    if (!mounted) return;
    setState(() {
      _messages.add(
        ChatMessage(
          role: 'assistant',
          content: result.success
              ? (result.details ?? 'Feito.')
              : '⚠️ ${result.details ?? 'Ação falhou.'}',
          actionResult: result,
          authoredBy: 'pc',
        ),
      );
    });
    _scrollToBottom();
    await _saveSession();
  }

  Future<void> _showTaskProgressOverlay(String message) async {
    if (!FeatureFlags.floatingOverlayEnabled) return;
    if (!await FlutterOverlayWindow.isPermissionGranted()) return;

    // Never cover PrivateAgent itself. The lifecycle observer will create the
    // overlay after an automated action moves this app to the background.
    if (_appLifecycleState != AppLifecycleState.paused) return;

    if (!await FlutterOverlayWindow.isActive()) {
      await FlutterOverlayWindow.showOverlay(
        enableDrag: true,
        overlayTitle: 'PrivateAgent',
        overlayContent: 'Performing task...',
        flag: OverlayFlag.focusPointer,
        alignment: OverlayAlignment.centerRight,
        visibility: NotificationVisibility.visibilitySecret,
        positionGravity: PositionGravity.auto,
        startPosition: const OverlayPosition(0, 200),
        width: 56,
        height: 56,
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    // Keep the overlay minimized during automation. The user can still tap the
    // bubble to open the full conversation whenever they choose.
    _sendOverlayEvent('OVERLAY_TASK_STARTED', message);
  }

  void _sendOverlayEvent(String type, String message) {
    if (!FeatureFlags.floatingOverlayEnabled) return;
    final safeMessage = message.replaceAll('|', ' ');
    unawaited(
      FlutterOverlayWindow.shareData(
        '$type|$safeMessage',
      ).timeout(const Duration(seconds: 2)).catchError((Object _) {}),
    );
  }

  Future<void> _sendOverlayHistorySnapshot() async {
    if (!FeatureFlags.floatingOverlayEnabled) return;
    final history = base64Encode(
      utf8.encode(
        jsonEncode(_messages.map((message) => message.toJson()).toList()),
      ),
    );
    try {
      await FlutterOverlayWindow.shareData(
        'OVERLAY_HISTORY|$history',
      ).timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  void _scrollToBottom() {
    // After a short delay so the layout (real maxScrollExtent) is available.
    Future.delayed(const Duration(milliseconds: 80), () {
      if (!mounted || !_scrollController.hasClients) return;
      try {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      } catch (_) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final atBottom = (pos.maxScrollExtent - pos.pixels) < 120.0; // near the end
    if (_showScrollDown == atBottom) {
      // First layout with real content: open the app already at the last message
      if (!_autoScrollOnce && pos.maxScrollExtent > 0) {
        _autoScrollOnce = true;
        try {
          _scrollController.jumpTo(pos.maxScrollExtent);
        } catch (_) {}
      }
      setState(() => _showScrollDown = !atBottom);
    }
  }

  void _jumpToBottom() {
    _autoScrollOnce = true;
    _scrollToBottom();
  }

  Future<void> _toggleVoice() async {
    unawaited(DiagnosticLogger.instance.log('UI', 'VOICE_BUTTON_TAPPED', details: {'live': _isLive, 'listening': _isListening}));
    // Chamada tipo ChatGPT — abre CallScreen DIRETO (sem depender da notificação CallKit)
    if (_isLive) {
      await _liveVoiceService.toggleMute();
      return;
    }
    if (_isListening) {
      _liveVoiceService.stopSingleListen();
      await _endCallKit();
      setState(() => _isListening = false);
      return;
    }
    // Aguarda a confirmação do serviço antes de abrir a interface de chamada.
    await _openCallScreen(isLive: false);
  }

  void _onTextChanged() {
    // Rebuild para alternar entre o botão mic (caixa vazia) e o enviar.
    if (!mounted) return;
    setState(() {});
  }

  /// Mudo das respostas de voz da IA (indica estado local e envia ao serviço).
  Future<void> _toggleOutputMute() async {
    final next = !_outputMuted;
    unawaited(DiagnosticLogger.instance.log('UI', 'OUTPUT_MUTE_TOGGLED', details: {'muted': next}));
    setState(() => _outputMuted = next);
    await _liveVoiceService.setOutputMuted(next);
  }

  /// Ditado estilo WhatsApp (press-and-hold): precionar grava; largar envia.
  /// O envio acontece via speech_final publicado pelo serviço ao parar (release).
  Future<void> _micPressed() async {
    unawaited(DiagnosticLogger.instance.log('UI', 'MIC_BUTTON_PRESSED'));
    if (_isLoading) return;
    final session = ++_micSession;
    if (_isListening) {
      await _liveVoiceService.stopSingleListen();
      setState(() => _isListening = false);
      return;
    }
    final mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      setState(() => _liveStatus = 'Permissão de microfone necessária.');
      return;
    }
    // Limpa estado antigo do serviço antes de iniciar (evita "vermelho mas
    // sem transcrição" por isListening/isCallkitListen preso no reconhecedor).
    await _liveVoiceService.stopSingleListen();
    // Se largou entretanto, abandona o arranque.
    if (session != _micSession) return;
    await _liveVoiceService.startSingleListen();
    if (session != _micSession) {
      // Largou antes do arranque terminar — pára imediatamente.
      await _liveVoiceService.stopSingleListen();
      return;
    }
    setState(() {
      _isListening = true;
      _liveStatus = 'Falando… solta para enviar';
    });
  }

  Future<void> _micReleased() async {
    unawaited(DiagnosticLogger.instance.log('UI', 'MIC_BUTTON_RELEASED'));
    // Invalida qualquer arranque pendente (toque/largada rápida).
    _micSession++;
    await _liveVoiceService.stopSingleListen();
    setState(() {
      _isListening = false;
      _liveStatus = 'Enviando…';
    });
  }

  void _startNewChat() {
    setState(() {
      _sessionId = DateTime.now().millisecondsSinceEpoch.toString();
      _sessionTitle = '';
      _messages.clear();
      _aiService.clearHistory();
    });
  }

  void _loadChatSession(ChatSession session) {
    setState(() {
      _sessionId = session.id;
      _sessionTitle = session.title;
      _messages.clear();
      for (final m in session.messages) {
        _messages.add(ChatMessage.fromJson(m));
      }

      _aiService.clearHistory();
      for (final m in _messages) {
        if (m.actionResult != null) continue;
        _aiService.addHistoryMessage(m.role, m.content);
      }
    });
    _scrollToBottom();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SelfAwarenessService.instance.stop();
    _overlayHistoryTimer?.cancel();
    _liveSubscription?.cancel();
    _callkitSubscription?.cancel();
    _textController.removeListener(_onTextChanged);
    if (_currentCallId.isNotEmpty) {
      FlutterCallkitIncoming.endAllCalls();
    }
    _textController.dispose();
    _scrollController.dispose();
    _telegramService.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _appLifecycleState = state;
    });
    if (state == AppLifecycleState.resumed) {
      _startOverlayHistorySync();
      unawaited(_handleAppForegrounded());
    } else {
      _overlayHistoryTimer?.cancel();
      _updateOverlayState();
    }
  }

  void _startOverlayHistorySync() {
    _overlayHistoryTimer?.cancel();
    if (!FeatureFlags.floatingOverlayEnabled) return;
    unawaited(_importOverlayChatHistory());
    _overlayHistoryTimer = Timer.periodic(const Duration(milliseconds: 500), (
      _,
    ) {
      if (_appLifecycleState == AppLifecycleState.resumed) {
        unawaited(_importOverlayChatHistory());
      }
    });
  }

  Future<void> _handleAppForegrounded() async {
    await _updateOverlayState();
    await _importOverlayChatHistory();
  }

  Future<void> _importOverlayChatHistory() async {
    if (!FeatureFlags.floatingOverlayEnabled) return;
    if (_importingOverlayHistory) return;
    _importingOverlayHistory = true;
    try {
      final handoff = await ChatHistoryService.consumeOverlayMessages();
      if (!mounted || handoff.isEmpty) return;

      final imported = handoff.map(ChatMessage.fromJson).toList();
      for (final message in imported) {
        if (message.actionResult == null) {
          _aiService.addHistoryMessage(message.role, message.content);
        }
      }
      setState(() {
        _messages.addAll(imported);
      });
      _scrollToBottom();
      await _saveSession();
    } finally {
      _importingOverlayHistory = false;
    }
  }

  int _overlayUpdateGeneration = 0;
  bool _importingOverlayHistory = false;

  Future<void> _updateOverlayState() async {
    if (!FeatureFlags.floatingOverlayEnabled) return;
    final generation = ++_overlayUpdateGeneration;
    final isBackground = _appLifecycleState == AppLifecycleState.paused;
    final shouldBeActive = isBackground;

    bool granted = await FlutterOverlayWindow.isPermissionGranted();
    if (!granted || generation != _overlayUpdateGeneration) return;

    bool active = await FlutterOverlayWindow.isActive();
    if (generation != _overlayUpdateGeneration) return;
    if (shouldBeActive && !active) {
      await Future.delayed(const Duration(milliseconds: 200));
      if (generation != _overlayUpdateGeneration) return;
      if (_appLifecycleState != AppLifecycleState.paused) return;
      if (await FlutterOverlayWindow.isActive()) return;
      await FlutterOverlayWindow.showOverlay(
        enableDrag: true,
        overlayTitle: "PrivateAgent",
        overlayContent: _isLoading
            ? "Performing task..."
            : "Floating Assistant",
        flag: OverlayFlag.focusPointer,
        alignment: OverlayAlignment.centerRight,
        visibility: NotificationVisibility.visibilitySecret,
        positionGravity: PositionGravity.auto,
        startPosition: const OverlayPosition(0, 200),
        width: 56,
        height: 56,
      );
      if (_isLoading && _appLifecycleState == AppLifecycleState.paused) {
        // Give the overlay isolate time to attach its listener, then send the
        // full active conversation. A second snapshot makes cold starts
        // reliable without duplicating messages because the overlay replaces
        // its list atomically.
        await Future<void>.delayed(const Duration(milliseconds: 250));
        await _sendOverlayHistorySnapshot();
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (_isLoading && _appLifecycleState == AppLifecycleState.paused) {
          await _sendOverlayHistorySnapshot();
        }
      }
    } else if (shouldBeActive && active && _isLoading) {
      await _sendOverlayHistorySnapshot();
    } else if (!shouldBeActive && active) {
      try {
        await FlutterOverlayWindow.shareData(
          'OVERLAY_RESET|',
        ).timeout(const Duration(milliseconds: 150));
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (generation != _overlayUpdateGeneration) return;
      if (_appLifecycleState == AppLifecycleState.paused) return;
      await FlutterOverlayWindow.closeOverlay();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor: isFutureMode()
          ? FutureColors.bg
          : (isDark ? const Color(0xFF050A0F) : const Color(0xFF14171E)),
      appBar: AppBar(
        title: Text(
          'KALI AGENT',
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: 2,
            color: Theme.of(context).colorScheme.primary,
            shadows: [
              Shadow(
                color: Theme.of(
                  context,
                ).colorScheme.primary.withValues(alpha: 0.4),
                blurRadius: 8,
              ),
            ],
          ),
        ),
        backgroundColor: Colors.transparent,
        scrolledUnderElevation: 0,
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.menu_rounded),
            tooltip: 'Menu',
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        actions: [
          // Monitorização em tempo real
          IconButton(
            icon: const Icon(Icons.monitor_heart_outlined),
            tooltip: 'System monitor',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const MonitorScreen(),
                ),
              );
            },
          ),
          // Unified live voice toggle — same chat, no separate screen
          IconButton(
            icon: Icon(
              _isLive ? Icons.live_tv_rounded : Icons.live_tv_outlined,
              color: _isLive ? Colors.greenAccent : null,
            ),
            tooltip: _isLive ? 'Stop live voice' : 'Live voice',
            onPressed: _toggleLive,
          ),
          IconButton(
            icon: const Icon(Icons.terminal),
            tooltip: 'Terminal',
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => TerminalScreen(
                    termuxBridge: _actionHandler.termuxBridge,
                    kaliBridge: _actionHandler.kaliBridge,
                  ),
                ),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: 'New chat',
            onPressed: _isLoading ? null : _startNewChat,
          ),
          // Settings Action
          IconButton(
            icon: const Icon(Icons.settings_rounded),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    aiService: _aiService,
                    shizukuService: _actionHandler.shizuku,
                    screenAutomationService: _actionHandler.screenAutomation,
                    telegramService: _telegramService,
                    kaliBridge: _actionHandler.kaliBridge,
                  ),
                ),
              );
              await _actionHandler.shizuku.checkAvailability();
              if (mounted) setState(() {});
            },
          ),
        ],
      ),
      drawer: _buildDrawer(context, isDark),
      body: Stack(
        children: [
          // Background mesh glows
          _buildBackgroundGlows(isDark),

          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 100, sigmaY: 100),
              child: Container(color: Colors.transparent),
            ),
          ),

          Column(
            children: [
              // Cabeçalho hacker com monitorização em tempo real
              HackerHeader(
                compact: true,
                onTap: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const MonitorScreen(),
                    ),
                  );
                },
              ),

              // Pill selector — live voice status (só aparece durante live)
              if (_isLive) _buildModeSelector(isDark),

              // API key warning banner
              if (!_aiService.isConfigured)
                Container(
                  margin: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.orangeAccent.withOpacity(0.15),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Colors.orangeAccent.withOpacity(0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.orange,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'API not configured. Tap Settings to add details.',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => SettingsScreen(
                                aiService: _aiService,
                                shizukuService: _actionHandler.shizuku,
                                screenAutomationService:
                                    _actionHandler.screenAutomation,
                                telegramService: _telegramService,
                                kaliBridge: _actionHandler.kaliBridge,
                              ),
                            ),
                          );
                          if (mounted) setState(() {});
                        },
                        child: const Text('Configure'),
                      ),
                    ],
                  ),
                ),

              // Chat content area (mensagens + buffer de voz à direita)
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Stack(
                        children: [
                          _messages.isEmpty
                              ? _buildEmptyState(isDark)
                              : ListView.builder(
                                  controller: _scrollController,
                                  physics: const BouncingScrollPhysics(),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 6,
                                  ),
                                  itemCount: _messages.length,
                                  itemBuilder: (context, index) {
                                    return MessageBubble(
                                      message: _messages[index],
                                    );
                                  },
                                ),
                          // Floating scroll-to-bottom button (↓)
                          if (_showScrollDown)
                            Positioned(
                              right: 12,
                              bottom: 8,
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  onTap: _jumpToBottom,
                                  customBorder: const CircleBorder(),
                                  child: Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: isFutureMode()
                                          ? FutureColors.surfaceHigh
                                          : (isDark
                                                ? const Color(0xFF2A2D3A)
                                                : Colors.white),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.black.withOpacity(0.25),
                                          blurRadius: 8,
                                          offset: const Offset(0, 2),
                                        ),
                                      ],
                                      border: Border.all(
                                        color: isFutureMode()
                                            ? FutureColors.border.withValues(
                                                alpha: 0.4,
                                              )
                                            : Colors.greenAccent.withOpacity(
                                                0.4,
                                              ),
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.keyboard_arrow_down,
                                      color: isFutureMode()
                                          ? FutureColors.border
                                          : Colors.greenAccent,
                                      size: 30,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (_isLive || _isListening || _isSpeaking || _outputMuted)
                      VoiceBufferMeter(
                        isSpeaking: _isSpeaking,
                        isListening: _isListening,
                        outputMuted: _outputMuted,
                        onToggleMute: _toggleOutputMute,
                      ),
                  ],
                ),
              ),

              if (_isLoading) _buildActivityPanel(),

              // Custom Input bar
              _buildInputBar(isDark),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDrawer(BuildContext context, bool isDark) {
    final drawerBg = isFutureMode()
        ? FutureColors.surface
        : (isDark ? const Color(0xFF0B0F19) : const Color(0xFFF8FAFC));
    final textStyle = TextStyle(
      color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF475569),
      fontWeight: FontWeight.w600,
      fontSize: 13.5,
    );
    final headerStyle = TextStyle(
      color: isDark ? Colors.white : const Color(0xFF1E293B),
      fontSize: 17,
      fontWeight: FontWeight.w900,
      letterSpacing: -0.5,
    );

    return Drawer(
      backgroundColor: drawerBg,
      child: Column(
        children: [
          // Drawer Header
          Container(
            padding: const EdgeInsets.only(
              top: 60,
              bottom: 20,
              left: 24,
              right: 24,
            ),
            alignment: Alignment.centerLeft,
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset(
                    'assets/kali_ai_agent.png',
                    width: 30,
                    height: 30,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.two_k,
                      color: Theme.of(context).colorScheme.primary,
                      size: 26,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text('Kali Agent', style: headerStyle),
              ],
            ),
          ),

          // New Chat Button
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primary,
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Theme.of(
                      context,
                    ).colorScheme.primary.withOpacity(0.2),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () {
                    Navigator.pop(context); // Close drawer
                    _startNewChat();
                  },
                  borderRadius: BorderRadius.circular(16),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.add_comment_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'New Chat',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),

          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'CHAT HISTORY',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Theme.of(context).primaryColor,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ),

          // Chat Sessions List
          Expanded(
            child: FutureBuilder<List<ChatSession>>(
              future: ChatHistoryService.loadSessions(),
              builder: (context, snapshot) {
                if (!snapshot.hasData || snapshot.data!.isEmpty) {
                  return Center(
                    child: Text(
                      'No recent chats',
                      style: TextStyle(
                        color: isDark ? Colors.grey[800] : Colors.grey[400],
                        fontSize: 12,
                      ),
                    ),
                  );
                }

                final sessions = snapshot.data!;
                return ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: sessions.length,
                  itemBuilder: (context, index) {
                    final session = sessions[index];
                    final isCurrent = session.id == _sessionId;

                    return Container(
                      margin: const EdgeInsets.symmetric(
                        vertical: 2,
                        horizontal: 8,
                      ),
                      decoration: BoxDecoration(
                        color: isCurrent
                            ? Theme.of(
                                context,
                              ).colorScheme.primary.withOpacity(0.08)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                        border: isCurrent
                            ? Border.all(
                                color: Theme.of(
                                  context,
                                ).colorScheme.primary.withOpacity(0.15),
                              )
                            : null,
                      ),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 0,
                        ),
                        dense: true,
                        leading: Icon(
                          Icons.chat_bubble_outline_rounded,
                          size: 15,
                          color: isCurrent
                              ? Theme.of(context).colorScheme.primary
                              : (isDark ? Colors.grey[600] : Colors.grey[500]),
                        ),
                        title: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textStyle.copyWith(
                            fontWeight: isCurrent
                                ? FontWeight.bold
                                : FontWeight.w500,
                            color: isCurrent
                                ? (isDark
                                      ? Colors.white
                                      : const Color(0xFF1E293B))
                                : null,
                          ),
                        ),
                        trailing: IconButton(
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 16,
                            color: Colors.redAccent.withOpacity(0.7),
                          ),
                          onPressed: () async {
                            await ChatHistoryService.deleteSession(session.id);
                            if (isCurrent) {
                              _startNewChat();
                            }
                            (context as Element)
                                .markNeedsBuild(); // Re-trigger build refresh
                          },
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          _loadChatSession(session);
                        },
                      ),
                    );
                  },
                );
              },
            ),
          ),

          const Divider(indent: 16, endIndent: 16, height: 20),

          // Section TASKS & SETTINGS
          ListTile(
            horizontalTitleGap: 8,
            leading: Icon(
              Icons.history_rounded,
              color: isDark ? Colors.grey[400] : Colors.grey[600],
              size: 20,
            ),
            title: Text('Task History', style: textStyle),
            onTap: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const TaskHistoryScreen()),
              );
            },
          ),
          ListTile(
            horizontalTitleGap: 8,
            leading: Icon(
              Icons.settings_rounded,
              color: isDark ? Colors.grey[400] : Colors.grey[600],
              size: 20,
            ),
            title: Text('Settings', style: textStyle),
            onTap: () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => SettingsScreen(
                    aiService: _aiService,
                    shizukuService: _actionHandler.shizuku,
                    screenAutomationService: _actionHandler.screenAutomation,
                    telegramService: _telegramService,
                    kaliBridge: _actionHandler.kaliBridge,
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _buildBackgroundGlows(bool isDark) {
    return Positioned.fill(
      child: Stack(
        children: [
          Positioned(
            top: -150,
            left: -50,
            child: Container(
              width: 400,
              height: 400,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isFutureMode()
                        ? const Color(0xFF00E5FF).withOpacity(0.22)
                        : (isDark
                              ? const Color(0xFF6366F1).withOpacity(0.24)
                              : const Color(0xFF4F46E5).withOpacity(0.12)),
                    isFutureMode()
                        ? const Color(0xFF00E5FF).withOpacity(0)
                        : (isDark
                              ? const Color(0xFF6366F1).withOpacity(0)
                              : const Color(0xFF4F46E5).withOpacity(0)),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 50,
            right: -100,
            child: Container(
              width: 350,
              height: 350,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    isFutureMode()
                        ? const Color(0xFF00B3FF).withOpacity(0.2)
                        : (isDark
                              ? const Color(0xFF38BDF8).withOpacity(0.18)
                              : const Color(0xFF0EA5E9).withOpacity(0.09)),
                    isFutureMode()
                        ? const Color(0xFF00B3FF).withOpacity(0)
                        : (isDark
                              ? const Color(0xFF38BDF8).withOpacity(0)
                              : const Color(0xFF0EA5E9).withOpacity(0)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildModeSelector(bool isDark) {
    // Unified single agent — show Agent badge + live status
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isFutureMode()
              ? FutureColors.surface
              : (isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0)),
          borderRadius: BorderRadius.circular(30),
          border: Border.all(
            color: isFutureMode()
                ? FutureColors.border.withOpacity(0.4)
                : Theme.of(context).colorScheme.onSurface.withOpacity(0.06),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_isLive) ...[
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _isSpeaking
                      ? const Color(0xFF3B82F6).withOpacity(0.2)
                      : Colors.greenAccent.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: _isSpeaking
                        ? const Color(0xFF3B82F6)
                        : Colors.greenAccent,
                    width: 1,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _isMuted
                          ? Icons.mic_off_rounded
                          : (_isSpeaking
                                ? Icons.hearing_rounded
                                : Icons.mic_rounded),
                      size: 12,
                      color: _isMuted
                          ? Colors.orangeAccent
                          : (_isSpeaking
                                ? const Color(0xFF3B82F6)
                                : Colors.greenAccent),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _isMuted ? 'Muted' : (_isSpeaking ? 'Speaking' : 'Live'),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: _isMuted
                            ? Colors.orangeAccent
                            : (_isSpeaking
                                  ? const Color(0xFF3B82F6)
                                  : Colors.greenAccent),
                      ),
                    ),
                  ],
                ),
              ),
              if (_currentTranscript.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  _currentTranscript,
                  style: TextStyle(
                    fontSize: 11,
                    color: isDark ? Colors.white70 : Colors.black54,
                  ),
                ),
              ],
            ],
            if (_isLive) ...[
              const SizedBox(width: 6),
              InkWell(
                onTap: _toggleLive,
                child: const Icon(
                  Icons.close_rounded,
                  size: 14,
                  color: Colors.redAccent,
                ),
              ),
              const SizedBox(width: 2),
              InkWell(
                onTap: () async {
                  if (_isLive) {
                    final muted = await _liveVoiceService.toggleMute();
                    if (!muted) setState(() {});
                  }
                },
                child: Icon(
                  _isMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                  size: 14,
                  color: Colors.grey,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool isDark) {
    final time = DateTime.now();
    String timeGreeting = 'Hello';
    if (time.hour >= 5 && time.hour < 12) {
      timeGreeting = 'Hello, good morning.';
    } else if (time.hour >= 12 && time.hour < 17) {
      timeGreeting = 'Hello, good afternoon.';
    } else if (time.hour >= 17 && time.hour < 22) {
      timeGreeting = 'Hello, good evening.';
    } else {
      timeGreeting = 'Hello.';
    }

    final suggestions = [
      'Write a professional email',
      'Explain quantum computing simply',
      'Open YouTube and search for cats',
      'executa ls no termux',
      'Set volume to 80%',
      'What\'s on my screen?',
    ];

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    timeGreeting,
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w300,
                      color: isDark
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFF64748B),
                      letterSpacing: -1.5,
                      height: 1.1,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'How can I help you?',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
                      letterSpacing: -1.5,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 48),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'SUGGESTIONS',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: isDark
                      ? const Color(0xFF94A3B8)
                      : const Color(0xFF475569),
                  letterSpacing: 1.5,
                ),
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 52,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                itemCount: suggestions.length,
                itemBuilder: (context, index) {
                  final suggestion = suggestions[index];
                  return Container(
                    margin: const EdgeInsets.only(right: 12),
                    child: InkWell(
                      onTap: () => _sendMessage(suggestion),
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: isFutureMode()
                              ? FutureColors.surface
                              : (isDark
                                    ? const Color(0xFF151D30)
                                    : Colors.white),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: isFutureMode()
                                ? FutureColors.border.withOpacity(0.4)
                                : (isDark
                                      ? const Color(0xFF243049).withOpacity(0.4)
                                      : const Color(0xFFE2E8F0)),
                            width: 1.2,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(
                                isDark ? 0.1 : 0.02,
                              ),
                              blurRadius: 8,
                              offset: const Offset(0, 3),
                            ),
                          ],
                        ),
                        child: Center(
                          child: Text(
                            suggestion,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: isDark
                                  ? const Color(0xFFF8FAFC)
                                  : const Color(0xFF1E293B),
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _recordActivity(String message) {
    final clean = message.trim();
    if (clean.isEmpty || !mounted) return;
    setState(() {
      _activityStatus = clean;
      _activityEvents.add(clean);
      if (_activityEvents.length > 4) _activityEvents.removeAt(0);
    });
  }

  Widget _buildActivityPanel() {
    final accent = Theme.of(context).colorScheme.primary;
    final muted = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.62);
    final recent = _activityEvents.skip(_activityEvents.length > 3 ? _activityEvents.length - 3 : 0);
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  valueColor: AlwaysStoppedAnimation<Color>(accent),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  _activityStatus.isEmpty ? 'A processar pedido...' : _activityStatus,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: 'Cancelar tarefa em execução',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(width: 34, height: 34),
                onPressed: _actionHandler.isTaskRunning
                    ? () {
                        _actionHandler.cancelTask();
                        _recordActivity('Cancelamento solicitado...');
                      }
                    : null,
                icon: const Icon(Icons.stop_circle_outlined, color: Colors.redAccent, size: 20),
              ),
            ],
          ),
          if (_activityEvents.length > 1)
            ...recent.map((event) => Padding(
              padding: const EdgeInsets.only(left: 24, top: 2),
              child: Text(
                event,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10, color: muted),
              ),
            )),
        ],
      ),
    );
  }

  Widget _buildInputBar(bool isDark) {
    final hasText = _textController.text.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
      decoration: const BoxDecoration(color: Colors.transparent),
      child: Row(
        children: [
          // Modo voz (dedicated icon)
          AnimatedContainer(
            duration: const Duration(milliseconds: 300),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _isListening
                  ? Colors.redAccent
                  : Theme.of(context).cardTheme.color,
              border: Border.all(
                color: _isListening
                    ? Colors.redAccent
                    : isFutureMode()
                    ? FutureColors.border.withValues(alpha: 0.4)
                    : Theme.of(context).colorScheme.onSurface.withOpacity(0.08),
                width: 1.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(isDark ? 0.2 : 0.03),
                  blurRadius: 8,
                  offset: const Offset(0, 4),
                ),
                if (_isListening)
                  BoxShadow(
                    color: Colors.redAccent.withOpacity(0.4),
                    blurRadius: 12,
                    spreadRadius: 2,
                  ),
              ],
            ),
            child: IconButton(
              icon: Icon(
                _isListening
                    ? Icons.hearing_rounded
                    : Icons.record_voice_over_rounded,
                color: _isListening
                    ? Colors.white
                    : Theme.of(context).colorScheme.primary,
              ),
              onPressed: _isLoading ? null : _toggleVoice,
            ),
          ),
          const SizedBox(width: 10),

          // Custom Text input container
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Theme.of(context).cardTheme.color,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: isFutureMode()
                      ? FutureColors.border.withValues(alpha: 0.4)
                      : Theme.of(
                          context,
                        ).colorScheme.onSurface.withOpacity(0.08),
                  width: 1.2,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(isDark ? 0.2 : 0.03),
                    blurRadius: 8,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _textController,
                      minLines: 1,
                      maxLines: 4,
                      keyboardType: TextInputType.multiline,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        hintText: _isListening
                            ? (_currentTranscript.isNotEmpty
                                  ? _currentTranscript
                                  : 'Falando… solta para enviar')
                            : 'Escreve uma mensagem ou dá uma ordem...',
                        hintStyle: TextStyle(
                          fontSize: 13,
                          color: isDark ? Colors.grey[600] : Colors.grey[400],
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 12,
                        ),
                        border: InputBorder.none,
                      ),
                      textInputAction: TextInputAction.send,
                      onSubmitted: _isLoading
                          ? null
                          : (text) => _sendMessage(text),
                    ),
                  ),

                  // Send (com texto) / Mic (caixa vazia) — estilo WhatsApp
                  if (hasText)
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      child: IconButton(
                        icon: const Icon(
                          Icons.send_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        onPressed: _isLoading
                            ? null
                            : () => _sendMessage(_textController.text),
                      ),
                    )
                  else
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _isListening
                            ? Colors.redAccent
                            : Theme.of(context).colorScheme.primary,
                        boxShadow: [
                          if (_isListening)
                            BoxShadow(
                              color: Colors.redAccent.withOpacity(0.4),
                              blurRadius: 10,
                              spreadRadius: 1,
                            ),
                        ],
                      ),
                      child: SizedBox(
                        // Área de toque fixa e generosa: o botão pode crescer
                        // sem perder o tracking do dedo durante a gravação.
                        width: 72,
                        height: 72,
                        child: Center(
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            // Press-and-hold: pressionar grava, largar envia.
                            onTapDown: _isLoading ? null : (_) => _micPressed(),
                            onTapUp: _isLoading ? null : (_) => _micReleased(),
                            onTapCancel: _isLoading ? null : _micReleased,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              width: _isListening ? 64 : 48,
                              height: _isListening ? 64 : 48,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: _isListening
                                    ? Colors.redAccent
                                    : Theme.of(context).colorScheme.primary,
                                shape: BoxShape.circle,
                                boxShadow: [
                                  if (_isListening)
                                    BoxShadow(
                                      color: Colors.redAccent.withOpacity(0.42),
                                      blurRadius: 16,
                                      spreadRadius: 4,
                                    ),
                                ],
                              ),
                              child: Icon(
                                _isListening
                                    ? Icons.mic_rounded
                                    : Icons.mic_none_rounded,
                                size: _isListening ? 24 : 20,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

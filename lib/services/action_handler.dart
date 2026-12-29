import 'dart:async';
import 'dart:convert';
import 'diagnostic_logger.dart';
import 'diagnostic_trace.dart';
import '../models/agent_action.dart';
import '../models/chat_message.dart';
import 'app_launcher_service.dart';
import 'contacts_service.dart';
import 'communication_service.dart';
import 'alarm_service.dart';
import 'system_control_service.dart';
import 'shizuku_service.dart';
import 'screen_automation_service.dart';
import 'task_executor.dart';
import 'command_task_executor.dart';
import 'agent_job_manager.dart';
import 'command_memory_service.dart';
import 'ai_service.dart';
import 'termux_bridge_service.dart';
import 'kali_bridge_service.dart';
import 'web_search_service.dart';
import 'terminal_service.dart';
import 'termux_bootstrap_service.dart';
import 'location_agent_service.dart';
import 'self_source_service.dart';
import 'runtime_introspection_service.dart';
import 'self_awareness_service.dart';

class ActionHandler {
  final AppLauncherService _appLauncher = AppLauncherService();
  final ContactsService _contacts = ContactsService();
  final CommunicationService _communication = CommunicationService();
  final AlarmService _alarm = AlarmService();
  final SystemControlService _systemControl = SystemControlService();
  final ShizukuService _shizuku = ShizukuService();
  final ScreenAutomationService _screenAutomation = ScreenAutomationService();
  final TermuxBridgeService _termuxBridge = TermuxBridgeService();
  final KaliBridgeService _kaliBridge = KaliBridgeService();
  final TermuxBootstrapService _termuxBootstrap = TermuxBootstrapService();

  ShizukuService get shizuku => _shizuku;
  ScreenAutomationService get screenAutomation => _screenAutomation;
  TermuxBridgeService get termuxBridge => _termuxBridge;
  KaliBridgeService get kaliBridge => _kaliBridge;

  /// The currently running task executor, if any (Task A — accessibility)
  TaskExecutor? _currentExecutor;

  /// The currently running command executor, if any (Task B — commands)
  CommandTaskExecutor? _currentCommandExecutor;
  AgentJobManager? _activeJobManager;
  String? _activeJobId;

  /// Execute an action and return the result
  Future<AgentActionResult> execute(
    AgentAction action, {
    AiService? aiService,
    String? traceId,
    void Function(String)? onProgress,
  }) async {
    final actionStartedAt = DateTime.now();
    final activeTrace = traceId == null || traceId.isEmpty
        ? DiagnosticTrace.start()
        : DiagnosticTrace.fromTraceId(traceId);
    final activeTraceId = activeTrace.traceId;
    await activeTrace.log('ACTION_ENGINE', 'ACTION_TRACE_STARTED', status: 'STARTED', details: {'action': action.action});
    unawaited(DiagnosticLogger.instance.log('ACTION_ENGINE', 'ACTION_RECEIVED_BY_EXECUTOR', traceId: activeTraceId, status: 'RECEIVED', details: {'action': action.action}));
    unawaited(DiagnosticLogger.instance.log('ACTION_ENGINE', 'ACTION_STARTED',
      traceId: activeTraceId, details: {'action': action.action}));
    try {
      onProgress?.call('A iniciar ação: ${action.action.replaceAll('_', ' ')}');
      String result;
      bool actionSucceeded = true;

      switch (action.action) {
        case 'open_app':
          result = await _appLauncher.openApp(
            action.params['app_name'] as String? ?? '',
          );
          break;

        case 'launch_package':
          final packageName = action.params['package_name'] as String? ?? '';
          result = await _appLauncher.openPackage(packageName);
          break;

        case 'make_call':
          result = await _communication.makeCall(
            contactName: action.params['contact_name'] as String?,
            phoneNumber: action.params['phone_number'] as String?,
          );
          break;

        case 'send_sms':
          result = await _communication.sendSms(
            contactName: action.params['contact_name'] as String?,
            phoneNumber: action.params['phone_number'] as String?,
            message: action.params['message'] as String? ?? '',
          );
          break;

        case 'search_contact':
          result = await _contacts.searchAndFormat(
            action.params['query'] as String? ?? '',
          );
          break;

        case 'set_alarm':
          result = await _alarm.setAlarm(
            hour: (action.params['hour'] as num?)?.toInt() ?? 0,
            minute: (action.params['minute'] as num?)?.toInt() ?? 0,
            label: action.params['label'] as String?,
          );
          break;

        case 'set_timer':
          result = await _alarm.setTimer(
            seconds: (action.params['seconds'] as num?)?.toInt() ?? 60,
            label: action.params['label'] as String?,
          );
          break;

        case 'set_volume':
          result = await _systemControl.setVolume(
            (action.params['level'] as num?)?.toInt() ?? 50,
          );
          break;

        case 'set_brightness':
          result = await _systemControl.setBrightness(
            (action.params['level'] as num?)?.toInt() ?? 50,
          );
          break;

        case 'run_adb_command':
          result = await _shizuku.runCommand(
            action.params['command'] as String? ?? '',
          );
          break;

        case 'web_search':
          final webQuery = action.params['query'] as String? ?? '';
          TerminalService.instance.logInfo('🌐 Pesquisa web: $webQuery');
          final webResult = await WebSearchService().search(webQuery);
          TerminalService.instance.logInfo(
            webResult.success
                ? '🌐 ${webResult.hits.length} resultados'
                : '🌐 Falha: ${webResult.error}',
          );
          result = webResult.toContextString();
          break;

        case 'ensure_termux_runtime':
          final bootstrap = await _termuxBootstrap.ensureRuntime();
          final terminal = TerminalService.instance;
          terminal.logInfo('Instalacao do runtime Termux: ${bootstrap['status']}');
          terminal.logOutput(
            TerminalTarget.termux,
            bootstrap['message']?.toString() ?? '',
          );
          result = bootstrap['message']?.toString() ??
              (bootstrap['success'] == true
                  ? 'Runtime Termux preparado.'
                  : 'Nao foi possivel preparar o runtime Termux.');
          break;

        case 'run_termux_command':
          final command = action.params['command'] as String? ?? '';
          final terminal = TerminalService.instance;
          unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'COMMAND_ROUTED_TO_TERMUX', traceId: activeTraceId, status: 'DISPATCHED', details: {'command': command.length > 1000 ? command.substring(0, 1000) : command}));
          terminal.logCmd(TerminalTarget.termux, command, traceId: activeTraceId);
          var termuxResult = await _termuxBridge.executeCommand(command, traceId: activeTraceId);
          var termuxStatus = termuxResult['status']?.toString() ?? 'error';
          if (termuxStatus == 'error' &&
              termuxResult['output']
                      ?.toString()
                      .toLowerCase()
                      .contains('servidor termux nao esta acessivel') ==
                  true) {
            unawaited(DiagnosticLogger.instance.log('TERMUX_RUNTIME', 'RUNTIME_BOOTSTRAP_STARTED', traceId: activeTraceId, status: 'STARTED'));
          terminal.logInfo('Runtime Termux offline: preparando automaticamente...');
            final bootstrap = await _termuxBootstrap.ensureRuntime();
            terminal.logOutput(
              TerminalTarget.termux,
              bootstrap['message']?.toString() ?? '', traceId: activeTraceId,
            );
            unawaited(DiagnosticLogger.instance.log('TERMUX_RUNTIME', 'RUNTIME_BOOTSTRAP_FINISHED', traceId: activeTraceId, status: bootstrap['success'] == true ? 'SUCCESS' : 'FAILED'));
            if (bootstrap['success'] == true) {
              termuxResult = await _termuxBridge.executeCommand(command, traceId: activeTraceId);
            }
          }
          final tStatus = termuxResult['status']?.toString() ?? 'error';
          final tExitCode = (termuxResult['return_code'] as num?)?.toInt();
          actionSucceeded = ['success', 'completed'].contains(tStatus.toLowerCase()) && (tExitCode == null || tExitCode == 0);
          final tOutput = termuxResult['output']?.toString() ?? '';
          unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'TERMUX_RESULT_RECEIVED_BY_APP', traceId: activeTraceId, status: actionSucceeded ? 'SUCCESS' : 'FAILED', details: {'output_characters': tOutput.length, 'output_preview': tOutput.length > 1200 ? tOutput.substring(0, 1200) : tOutput, 'return_code': termuxResult['return_code']}));
          terminal.logOutput(TerminalTarget.termux, tOutput, traceId: activeTraceId);
          terminal.logResult(
            TerminalTarget.termux,
            traceId: activeTraceId,
            status: actionSucceeded ? tStatus : 'ERROR',
            returnCode: (termuxResult['return_code'] as num?)?.toInt(),
          );
          CommandMemoryService.instance.logStep(
            command: command,
            output: tOutput,
            status: tStatus,
            returnCode: (termuxResult['return_code'] as num?)?.toInt(),
            target: CommandTarget.termux,
          );
          result = tOutput.isNotEmpty ? tOutput : tStatus;
          break;

        case 'run_kali_command':
          final kaliCommand = action.params['command'] as String? ?? '';
          final terminal = TerminalService.instance;
          unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'COMMAND_ROUTED_TO_KALI', traceId: activeTraceId, status: 'DISPATCHED', details: {'command': kaliCommand.length > 1000 ? kaliCommand.substring(0, 1000) : kaliCommand}));
          terminal.logCmd(TerminalTarget.kali, kaliCommand, traceId: activeTraceId);
          final kaliResult = await _kaliBridge.executeCommand(kaliCommand, traceId: activeTraceId);
          final kStatus = kaliResult['status']?.toString() ?? 'error';
          final kExitCode = (kaliResult['return_code'] as num?)?.toInt();
          actionSucceeded = ['success', 'completed'].contains(kStatus.toLowerCase()) && (kExitCode == null || kExitCode == 0);
          final kOutput = kaliResult['output']?.toString() ?? '';
          unawaited(DiagnosticLogger.instance.log('EXECUTION_ROUTE', 'KALI_RESULT_RECEIVED_BY_APP', traceId: activeTraceId, status: actionSucceeded ? 'SUCCESS' : 'FAILED', details: {'output_characters': kOutput.length, 'output_preview': kOutput.length > 1200 ? kOutput.substring(0, 1200) : kOutput, 'return_code': kaliResult['return_code']}));
          terminal.logOutput(TerminalTarget.kali, kOutput, traceId: activeTraceId);
          terminal.logResult(
            TerminalTarget.kali,
            traceId: activeTraceId,
            status: actionSucceeded ? kStatus : 'ERROR',
            returnCode: (kaliResult['return_code'] as num?)?.toInt(),
          );
          CommandMemoryService.instance.logStep(
            command: kaliCommand,
            output: kOutput,
            status: kStatus,
            returnCode: (kaliResult['return_code'] as num?)?.toInt(),
            target: CommandTarget.kali,
          );
          result = kOutput.isNotEmpty ? kOutput : kStatus;
          break;

        case 'send_email':
          result = await _communication.sendEmail(
            to: action.params['to'] as String? ?? '',
            subject: action.params['subject'] as String?,
            body: action.params['body'] as String?,
          );
          break;

        case 'open_url':
          result = await _appLauncher.openUrl(
            action.params['url'] as String? ?? '',
          );
          break;

        // ─── Screen Automation Actions ────────────────────────

        case 'read_screen':
          result = await _screenAutomation.getScreenDescription();
          break;

        case 'click_element':
          final text = action.params['text'] as String? ?? '';
          final success = await _screenAutomation.clickByText(text);
          result = success ? 'Clicou em "$text"' : 'Não foi possível encontrar "$text" para clicar';
          break;

        case 'type_on_screen':
          final text = action.params['text'] as String? ?? '';
          final hint = action.params['field_hint'] as String?;
          final success = await _screenAutomation.typeText(text, fieldHint: hint);
          result = success ? 'Digitou "$text"' : 'Não foi possível digitar no campo';
          break;

        case 'scroll_screen':
          final direction = action.params['direction'] as String? ?? 'down';
          final success = await _screenAutomation.scroll(direction);
          result = success ? 'Rolou $direction' : 'Não foi possível rolar';
          break;

        case 'press_back':
          final success = await _screenAutomation.pressBack();
          result = success ? 'Pressionou voltar' : 'Não foi possível pressionar voltar';
          break;

        // ─── Multi-Step Task Execution ────────────────────────

        case 'execute_task':
          final goal = action.params['goal'] as String? ?? action.response;
          final requestedMode = (action.params['mode'] ?? 'auto').toString().toLowerCase();
          if (!['auto', 'commands', 'ui'].contains(requestedMode)) {
            throw ArgumentError('Modo de execução inválido: $requestedMode');
          }
          if (aiService == null) {
            result = 'AI service not available for task execution.';
            break;
          }
          // Cada tarefa multi-etapas é registada em SQLite antes de executar.
          final manager = AgentJobManager(
            traceId: activeTraceId,
            runner: (taskGoal, report, isCancellationRequested) async {
              final accessibilityOn = await _screenAutomation.isServiceRunning();
              // Shell/package/script/system tasks belong to the command runtime.
              // Accessibility availability must never silently reroute them into
              // the screen automation executor.
              final useUiExecutor = requestedMode == 'ui' ||
                  (requestedMode == 'auto' && accessibilityOn);
              if (useUiExecutor) {
                if (!accessibilityOn) {
                  throw StateError('A tarefa exige controlo do ecrã, mas o serviço de acessibilidade está desligado.');
                }
                final executor = TaskExecutor(
                  aiService: aiService,
                  screenService: _screenAutomation,
                  appLauncher: _appLauncher,
                  shizukuService: _shizuku,
                  onProgress: (message) => report(message),
                  traceId: activeTraceId,
                );
                _currentExecutor = executor;
                final watcher = Timer.periodic(const Duration(milliseconds: 250), (_) {
                  if (isCancellationRequested()) executor.cancel();
                });
                try {
                  return await executor.executeTask(taskGoal);
                } finally {
                  watcher.cancel();
                  _currentExecutor = null;
                }
              }
              final commandTrace = activeTrace.child();
              final executor = CommandTaskExecutor(
                aiService: aiService,
                termuxBridge: _termuxBridge,
                kaliBridge: _kaliBridge,
                onProgress: (message) => report(message),
                traceId: commandTrace.traceId,
                spanId: commandTrace.spanId,
                parentSpanId: commandTrace.parentSpanId,
              );
              _currentCommandExecutor = executor;
              final watcher = Timer.periodic(const Duration(milliseconds: 250), (_) {
                if (isCancellationRequested()) executor.cancel();
              });
              try {
                return await executor.execute(taskGoal);
              } finally {
                watcher.cancel();
                _currentCommandExecutor = null;
              }
            },
          );
          await manager.initialize();
          final task = await manager.createTask(goal, metadata: {'source': 'chat_action'});
          _activeJobManager = manager;
          _activeJobId = task.id;
          try {
            await manager.startTask(task.id);
            final completed = await manager.waitForTask(
              task.id,
              timeout: const Duration(minutes: 31),
            );
            actionSucceeded = completed.status == AgentTaskStatus.completed;
            unawaited(DiagnosticLogger.instance.log('BACKGROUND_JOB', 'BACKGROUND_TASK_FINAL_STATUS', traceId: activeTraceId, level: actionSucceeded ? 'INFO' : 'ERROR', status: completed.status.name.toUpperCase(), operationId: task.id, details: {'progress': completed.progress}));
            result = completed.result ?? completed.error ?? completed.status.name;
          } finally {
            _activeJobManager = null;
            _activeJobId = null;
            await manager.dispose();
          }
          break;

        // ─── Location Actions (Fase 2) ──────────────────────────────

        case 'get_location':
          result = await LocationAgentService.instance.getLocationSummary();
          break;

        case 'nearby_places':
          final category =
              action.params['category'] as String? ?? 'restaurant';
          final rawRadius = (action.params['radius_m'] as num?)?.toInt() ?? 1500;
          final radius = rawRadius.clamp(100, 10000);
          final places = await LocationAgentService.instance
              .nearby(category: category, radiusM: radius);
          final list =
              LocationAgentService.instance.formatNearbyList(places);
          result = list.isNotEmpty
              ? list
              : 'Não encontrei lugares da categoria "$category" num raio de '
                  '$radius metros da tua localização.';
          break;

        case 'start_location_tracking':
          result =
              await LocationAgentService.instance.startTracking();
          break;

        case 'stop_location_tracking':
          result = await LocationAgentService.instance.stopTracking();
          break;

        // ─── Read-only diagnostic tools for the AI ───────────────────
        case 'read_diagnostic_logs':
          final logLimit = ((action.params['limit'] as num?)?.toInt() ?? 80).clamp(1, 100).toInt();
          final logModule = action.params['module']?.toString();
          final requestedTrace = action.params['trace_id']?.toString();
          final onlyFailures = action.params['failures_only'] == true;
          final diagnosticRecords = await DiagnosticLogger.instance.read(
            limit: logLimit,
            traceId: requestedTrace,
            module: logModule,
            failuresOnly: onlyFailures,
          );
          result = jsonEncode({
            'count': diagnosticRecords.length,
            'filters': {'trace_id': requestedTrace, 'module': logModule, 'failures_only': onlyFailures},
            'logs': diagnosticRecords,
          });
          break;

        case 'inspect_diagnostic_trace':
          var requestedTrace = action.params['trace_id']?.toString() ?? '';
          if (requestedTrace.isEmpty) {
            final recent = await DiagnosticLogger.instance.read(limit: 250);
            for (final record in recent) {
              final candidate = (record['trace_id'] ?? '').toString();
              if (candidate.isNotEmpty && candidate != traceId) {
                requestedTrace = candidate;
                break;
              }
            }
          }
          if (requestedTrace.length > 160) {
            actionSucceeded = false;
            result = 'O trace_id indicado é inválido.';
            break;
          }
          final traceRecords = requestedTrace.isEmpty
              ? await DiagnosticLogger.instance.read(limit: 100)
              : await DiagnosticLogger.instance.read(limit: 100, traceId: requestedTrace);
          final relatedFailures = await DiagnosticLogger.instance.read(
            limit: 60,
            failuresOnly: true,
          );
          final compactRecords = traceRecords.map((record) {
            final details = Map<String, dynamic>.from(
              record['details'] is Map ? record['details'] as Map : const {},
            );
            for (final entry in details.entries.toList()) {
              final value = entry.value;
              if (value is String && value.length > 500) {
                details[entry.key] = value.substring(0, 500);
              }
            }
            return <String, dynamic>{...record, 'details': details};
          }).toList();
          result = jsonEncode({
            'trace_id': requestedTrace.isEmpty ? null : requestedTrace,
            'correlation': requestedTrace.isEmpty ? 'trace_id_unavailable_recent_logs_only' : 'trace_id_matched',
            'count': compactRecords.length,
            'logs': compactRecords,
            'recent_failures': relatedFailures
                .where((record) => requestedTrace.isEmpty || record['trace_id'] == requestedTrace)
                .take(20).toList(),
          });
          break;

        case 'diagnose_recent_failures':
          final failureLimit = ((action.params['limit'] as num?)?.toInt() ?? 100).clamp(1, 250);
          final failureRecords = await DiagnosticLogger.instance.read(
            limit: failureLimit,
            failuresOnly: true,
          );
          result = jsonEncode({
            'failure_count': failureRecords.length,
            'failures': failureRecords,
          });
          break;

        // ─── Self Actions (Fase 3 — ler/sentir o próprio código) ─────

        case 'read_own_source':
          final file = action.params['file'] as String? ?? '';
          final offset = (action.params['offset_chars'] as num?)?.toInt() ?? 0;
          result = await SelfSourceService.instance.readFile(file, offset: offset);
          break;

        case 'list_source_tree':
          result = await SelfSourceService.instance
              .listTree(action.params['path'] as String? ?? '');
          break;

        case 'inspect_runtime':
          final scope = (action.params['scope'] as String? ?? 'quick')
              .toLowerCase();
          result = await RuntimeIntrospectionService.instance
              .inspect(full: scope == 'full');
          break;

        case 'read_self_notes':
          final limit = (action.params['limit'] as num?)?.toInt() ?? 10;
          result = SelfAwarenessService.instance.notesText(limit: limit);
          break;

        case 'clear_self_notes':
          await SelfAwarenessService.instance.clearNotes();
          result = 'Diário interno limpo.';
          break;

        default:
          result = action.response;
      }

      onProgress?.call('Ação concluída: ${action.action.replaceAll('_', ' ')}');
      unawaited(DiagnosticLogger.instance.log('ACTION_ENGINE', 'ACTION_RESULT_RETURNED_TO_ORCHESTRATOR', traceId: activeTraceId, status: actionSucceeded ? 'SUCCESS' : 'FAILED', details: {'action': action.action, 'result_characters': result.length, 'result_preview': result.length > 1200 ? result.substring(0, 1200) : result}));
      unawaited(DiagnosticLogger.instance.log('ACTION_ENGINE', 'ACTION_COMPLETED',
        traceId: activeTraceId, status: actionSucceeded ? 'SUCCESS' : 'FAILED', durationMs: DateTime.now().difference(actionStartedAt).inMilliseconds,
        details: {'action': action.action}));
      return AgentActionResult(
        actionType: action.action,
        success: actionSucceeded,
        details: result,
      );
    } catch (e) {
      unawaited(DiagnosticLogger.instance.log('ACTION_ENGINE', 'ACTION_FAILED', traceId: activeTraceId, level: 'ERROR', status: 'FAILED',
        durationMs: DateTime.now().difference(actionStartedAt).inMilliseconds,
        details: {'action': action.action, 'error': e.toString()}));
      onProgress?.call('Erro na ação ${action.action}: $e');
      return AgentActionResult(
        actionType: action.action,
        success: false,
        details: 'Error: $e',
      );
    }
  }

  /// Cancel the currently running task (any executor)
  void cancelTask() {
    _currentExecutor?.cancel();
    _currentCommandExecutor?.cancel();
    final manager = _activeJobManager;
    final id = _activeJobId;
    if (manager != null && id != null) unawaited(manager.requestCancel(id));
  }

  /// Usuário deu ordem/cancelamento por voz durante execução
  void userVoiceOverride(String text) {
    _currentExecutor?.userOverride(text);
    // CommandTaskExecutor não suporta override por voz — apenas cancel
  }

  bool get isTaskRunning =>
      _currentExecutor != null || _currentCommandExecutor != null;
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_realtime_channel.dart';
import 'diagnostic_logger.dart';

/// Client for the persistent SQLite runtime hosted by Termux.
class TermuxBridgeService {
  static const String serverHost = '127.0.0.1';
  static const int serverPort = 8765;
  static const Duration requestTimeout = Duration(minutes: 30);
  static const String _tokenKey = 'termux_server_token';

  String _token = '';
  AgentRealtimeChannel? _realtime;
  StreamSubscription<Map<String, dynamic>>? _realtimeSubscription;
  final StreamController<Map<String, dynamic>> _runtimeEvents =
      StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get realtimeEvents => _runtimeEvents.stream;
  String get _baseUrl => 'http://$serverHost:$serverPort';
  Map<String, String> get _headers => {
    'Content-Type': 'application/json',
    if (_token.isNotEmpty) 'X-Auth-Token': _token,
  };

  Future<void> loadConfig() async {
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString(_tokenKey) ?? '';
  }

  Future<void> connectRealtime() async {
    await loadConfig();
    if (_token.isEmpty) throw StateError('Token do runtime Termux não configurado.');
    if (_realtime?.isConnected == true) return;
    await _realtimeSubscription?.cancel();
    await _realtime?.dispose();
    _realtime = AgentRealtimeChannel(
      uri: Uri.parse('ws://$serverHost:$serverPort/ws/events'),
      headers: {'X-Auth-Token': _token},
    );
    _realtimeSubscription = _realtime!.events.listen((event) {
      final eventName = (event['event'] ?? event['type'] ?? 'runtime_event').toString();
      unawaited(DiagnosticLogger.instance.log('TERMUX_RUNTIME', eventName,
        status: 'RECEIVED', details: {
          if (event['job_id'] != null) 'job_id': event['job_id'].toString(),
        }));
      _runtimeEvents.add(event);
    }, onError: (Object error) {
      unawaited(DiagnosticLogger.instance.log('TERMUX_RUNTIME', 'WEBSOCKET_ERROR', level: 'ERROR', status: 'FAILED', details: {'error': error.toString()}));
    });
    await _realtime!.connect();
  }

  Future<void> dispose() async {
    await _realtimeSubscription?.cancel();
    await _realtime?.dispose();
    await _runtimeEvents.close();
  }

  Future<void> saveToken(String value) async {
    _token = value.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, _token);
  }

  static String formatAgentContext({
    required bool isAvailable,
    required String recentLogs,
    List<Map<String, dynamic>> results = const [],
  }) {
    final buffer = StringBuffer();
    buffer.writeln('TERMUX BRIDGE STATUS: ' + (isAvailable ? 'available' : 'offline'));
    if (recentLogs.trim().isNotEmpty) {
      buffer.writeln('RECENT LOGS:');
      buffer.writeln(recentLogs.trim());
    }
    for (final result in results.take(5)) {
      buffer.writeln('status=' + (result['status'] ?? 'unknown').toString() +
        ' exit_code=' + (result['exit_code'] ?? 'unknown').toString() +
        ' command=' + (result['command'] ?? '').toString());
    }
    return buffer.toString();
  }

  Future<bool> isServerRunning() async {
    try {
      final response = await http.get(Uri.parse(_baseUrl + '/health'))
          .timeout(const Duration(seconds: 3));
      return response.statusCode == 200 && jsonDecode(response.body)['online'] == true;
    } catch (_) { return false; }
  }

  Future<Map<String, dynamic>> executeCommand(String command, {bool Function()? isCancellationRequested, String? traceId}) async {
    final trimmed = command.trim();
    final startedAt = DateTime.now();
    unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'TERMUX_COMMAND_REQUESTED', traceId: traceId, status: 'SENT', details: {'command': trimmed.length > 1000 ? trimmed.substring(0, 1000) : trimmed}));
    if (trimmed.isEmpty) return {'status': 'error', 'output': 'Comando vazio.'};
    try {
      await connectRealtime();
      if (_token.isEmpty) {
        return {'status': 'error', 'output': 'Token do runtime Termux não configurado nas definições.'};
      }
      final created = await http.post(Uri.parse(_baseUrl + '/api/jobs'),
        headers: _headers, body: jsonEncode({'command': trimmed, if (traceId != null) 'trace_id': traceId}))
        .timeout(const Duration(seconds: 10));
      if (created.statusCode != 202) {
        return {'status': 'error', 'output': 'Não foi possível criar a tarefa (HTTP ' +
          created.statusCode.toString() + '): ' + created.body};
      }
      final jobId = jsonDecode(created.body)['id']?.toString();
      unawaited(DiagnosticLogger.instance.log('TERMUX_RUNTIME', 'TASK_ACCEPTED_BY_RUNTIME', traceId: traceId, status: 'ACCEPTED', traceId: traceId, operationId: jobId));
      if (jobId == null || jobId.isEmpty) {
        return {'status': 'error', 'output': 'O runtime não devolveu um identificador de tarefa.'};
      }
      final deadline = DateTime.now().add(requestTimeout);
      while (DateTime.now().isBefore(deadline)) {
        if (isCancellationRequested?.call() == true) {
          await http.post(Uri.parse(_baseUrl + '/api/jobs/' + jobId + '/cancel'), headers: _headers)
              .timeout(const Duration(seconds: 5));
          return {'status': 'cancelled', 'output': 'Tarefa cancelada pelo utilizador.', 'job_id': jobId, 'command': trimmed};
        }
        final response = await http.get(Uri.parse(_baseUrl + '/api/jobs/' + jobId),
          headers: _headers).timeout(const Duration(seconds: 10));
        if (response.statusCode != 200) {
          return {'status': 'error', 'output': 'Erro ao consultar tarefa ' + jobId +
            ': HTTP ' + response.statusCode.toString()};
        }
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final state = data['status']?.toString() ?? 'unknown';
        if (['completed', 'failed', 'cancelled', 'interrupted'].contains(state)) {
          final exitCode = (data['exit_code'] as num?)?.toInt();
          final commandSucceeded = state == 'completed' && (exitCode == null || exitCode == 0);
          final parts = [data['stdout'] ?? '', data['stderr'] ?? '', data['error'] ?? '']
              .map((v) => v.toString()).where((v) => v.trim().isNotEmpty);
          unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'TERMUX_COMMAND_FINISHED',
            level: commandSucceeded ? 'INFO' : 'ERROR', status: commandSucceeded ? 'SUCCESS' : (state == 'completed' ? 'EXIT_CODE_NONZERO' : state.toUpperCase()),
            traceId: traceId, operationId: jobId, durationMs: DateTime.now().difference(startedAt).inMilliseconds,
            details: {'exit_code': data['exit_code'], 'stdout_characters': (data['stdout'] ?? '').toString().length, 'stderr_characters': (data['stderr'] ?? '').toString().length, 'output_preview': parts.join('\\n').length > 1200 ? parts.join('\\n').substring(0, 1200) : parts.join('\\n')}));
          return {
            'status': commandSucceeded ? 'SUCCESS' : 'ERROR',
            'output': parts.join('\n'),
            'return_code': exitCode ?? (commandSucceeded ? 0 : -1),
            'job_id': jobId,
            'command': trimmed,
          };
        }
        await Future.delayed(const Duration(seconds: 1));
      }
      return {'status': 'error', 'output': 'Timeout ao aguardar a tarefa ' + jobId +
        '. A tarefa pode continuar no servidor.'};
    } on SocketException catch (error) {
      unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'TERMUX_COMMAND_NETWORK_ERROR', level: 'ERROR', status: 'FAILED', durationMs: DateTime.now().difference(startedAt).inMilliseconds, details: {'error': error.message}));
      return {'status': 'error', 'output': 'Servidor Termux não acessível em ' + _baseUrl + '.'};
    } on TimeoutException {
      return {'status': 'error', 'output': 'Timeout na comunicação com o runtime Termux.'};
    } catch (e) {
      return {'status': 'error', 'output': 'Erro de comunicação: ' + e.toString()};
    }
  }

  Future<Map<String, dynamic>> getServerStatus() async {
    try {
      final response = await http.get(Uri.parse(_baseUrl + '/health'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) return jsonDecode(response.body);
      return {'online': false};
    } catch (_) { return {'online': false}; }
  }

  Future<List<Map<String, dynamic>>> getHistory() async {
    try {
      await loadConfig();
      final response = await http.get(Uri.parse(_baseUrl + '/api/jobs'), headers: _headers)
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is List) {
          return data.map((e) {
            final row = Map<String, dynamic>.from(e);
            final parts = [row['stdout'] ?? '', row['stderr'] ?? '', row['error'] ?? '']
                .map((v) => v.toString()).where((v) => v.trim().isNotEmpty);
            return {...row, 'command': row['command'] ?? '', 'output': parts.join('\n'),
              'timestamp': row['created_at'] ?? '', 'return_code': row['exit_code'] ?? -1};
          }).toList();
        }
      }
      return [];
    } catch (_) { return []; }
  }

  Future<bool> clearHistory() async => false;

  Future<String> getAgentContextSummary() async {
    if (!await isServerRunning()) return 'TERMUX RUNTIME: offline. Inicie o agent_runtime.py no Termux.';
    final history = await getHistory();
    final buffer = StringBuffer('TERMUX RUNTIME: online (SQLite + job queue, port ' +
      serverPort.toString() + ')');
    if (history.isNotEmpty) {
      buffer.writeln('\nRECENT JOBS:');
      for (final entry in history.take(5)) {
        buffer.writeln('[' + (entry['status'] ?? 'unknown').toString() + '] ' +
          (entry['command'] ?? '').toString());
        final output = entry['output'].toString().trim();
        if (output.isNotEmpty) buffer.writeln(output);
      }
    }
    return buffer.toString();
  }
}

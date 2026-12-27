import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'diagnostic_logger.dart';

/// Service that communicates with the Kali Linux Background Server
/// running on the user's PC (same WiFi network) via HTTP.
///
/// The user starts the server on the Kali machine:
///   python3 ~/Private-Agent/kali-server/server.py
///   (default: listens on 0.0.0.0:8765, token in X-Auth-Token)
///
/// The app talks to the PC's IP over the LAN.
class KaliBridgeService {
  static const int defaultPort = 8765;
  static const String defaultToken = '';

  String _host = '';
  int _port = defaultPort;
  String _token = defaultToken;

  // Sem timeout — comandos longos podem demorar
  static const Duration requestTimeout = Duration(minutes: 30);

  String get host => _host;
  int get port => _port;
  String get token => _token;

  /// Base URL público (usado também pelo serviço de sincronização da GUI).
  String get baseUrl => _baseUrl;

  /// Base URL. Se o host já contém um scheme (http:// ou https://),
  /// é uma URL completa (ex: túnel ngrok) e a porta não é forçada.
  String get _baseUrl {
    final h = _host.trim();
    if (h.contains('://')) {
      return h.replaceAll(RegExp(r'/+$'), '');
    }
    return 'http://$h:$_port';
  }

  // ── Configuração persistente ────────────────────────────
  Future<void> loadConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _host = prefs.getString('kali_host') ?? _host;
      _port = prefs.getInt('kali_port') ?? _port;
      _token = prefs.getString('kali_token') ?? _token;
    } catch (_) {}
  }

  Future<void> saveConfig({String? host, int? port, String? token}) async {
    if (host != null) _host = host.trim();
    if (port != null) _port = port;
    if (token != null && token.trim().isNotEmpty) _token = token.trim();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('kali_host', _host);
      await prefs.setInt('kali_port', _port);
      await prefs.setString('kali_token', _token);
    } catch (_) {}
  }

  /// Check if the Kali server is reachable
  Future<bool> isServerRunning() async {
    try {
      final response = await http
          .get(
            Uri.parse('$_baseUrl/api/status'),
            headers: {'X-Auth-Token': _token},
          )
          .timeout(const Duration(seconds: 4));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return data['online'] == true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Execute a command on the Kali PC and return the result.
  ///
  /// Returns a map with:
  ///   - status: "SUCCESS" | "ERROR" | "blocked" | "error"
  ///   - output: the command output
  ///   - return_code: the exit code
  Future<Map<String, dynamic>> executeCommand(String command, {String? traceId}) async {
    final trimmed = command.trim();
    final startedAt = DateTime.now();
    unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'KALI_COMMAND_REQUESTED', traceId: traceId, status: 'SENT', details: {'command': trimmed.length > 1000 ? trimmed.substring(0, 1000) : trimmed}));
    unawaited(DiagnosticLogger.instance.log('KALI_RUNTIME', 'COMMAND_SENT_TO_KALI_SERVER', traceId: traceId, status: 'SENT'));
    if (trimmed.isEmpty) {
      return {'status': 'error', 'output': 'Comando vazio.'};
    }

    try {
      final response = await http
          .post(
            Uri.parse('$_baseUrl/api/run'),
            headers: {
              'Content-Type': 'application/json',
              'X-Auth-Token': _token,
            },
            body: jsonEncode({'command': trimmed}),
          )
          .timeout(requestTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final returnCode = (data['return_code'] as num?)?.toInt();
        final reportedStatus = (data['status'] ?? 'UNKNOWN').toString().toLowerCase();
        final commandSucceeded = ['success', 'completed'].contains(reportedStatus) && (returnCode == null || returnCode == 0);
        unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'KALI_COMMAND_RESPONSE_RECEIVED',
          traceId: traceId, level: commandSucceeded ? 'INFO' : 'ERROR', status: commandSucceeded ? 'SUCCESS' : 'FAILED',
          durationMs: DateTime.now().difference(startedAt).inMilliseconds,
          details: {'return_code': data['return_code'], 'output_characters': (data['output'] ?? '').toString().length, 'output_preview': (data['output'] ?? '').toString().length > 1200 ? (data['output'] ?? '').toString().substring(0, 1200) : (data['output'] ?? '').toString()}));
        return {
          'status': commandSucceeded ? 'SUCCESS' : 'ERROR',
          'output': data['output'] ?? '',
          'return_code': returnCode ?? (commandSucceeded ? 0 : -1),
          'command': trimmed,
        };
      } else if (response.statusCode == 401) {
        return {
          'status': 'error',
          'output':
              'Kali server rejeitou (401). Token de autenticacao errado ou '
              'falta (X-Auth-Token).',
        };
      } else {
        return {
          'status': 'error',
          'output': 'Servidor Kali retornou status ${response.statusCode}.',
        };
      }
    } on SocketException catch (error) {
      unawaited(DiagnosticLogger.instance.log('COMMAND_ENGINE', 'KALI_COMMAND_NETWORK_ERROR', level: 'ERROR', status: 'FAILED', durationMs: DateTime.now().difference(startedAt).inMilliseconds, details: {'error': error.message}));
      return {
        'status': 'error',
        'output':
            'Nao foi possivel contactar o servidor Kali em $_baseUrl. '
            'Verifique se o PC esta na mesma rede e se o server.py esta a correr.',
      };
    } on TimeoutException {
      return {
        'status': 'error',
        'output': 'Timeout: o comando demorou demais e foi cancelado.',
      };
    } catch (e) {
      return {'status': 'error', 'output': 'Erro de comunicacao: $e'};
    }
  }

  /// Get server status and stats
  Future<Map<String, dynamic>> getServerStatus() async {
    try {
      final response = await http
          .get(
            Uri.parse('$_baseUrl/api/status'),
            headers: {'X-Auth-Token': _token},
          )
          .timeout(const Duration(seconds: 4));
      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      }
      return {'online': false};
    } catch (_) {
      return {'online': false};
    }
  }

  /// Get command history from the Kali server
  Future<List<Map<String, dynamic>>> getHistory() async {
    try {
      final response = await http
          .get(
            Uri.parse('$_baseUrl/api/history'),
            headers: {'X-Auth-Token': _token},
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is List) {
          return data.map((e) => Map<String, dynamic>.from(e)).toList();
        }
      }
      return [];
    } catch (_) {
      return [];
    }
  }

  /// Called by TaskExecutor to get Kali context for the AI agent.
  Future<String> getAgentContextSummary() async {
    final running = await isServerRunning();
    if (!running) {
      return 'KALI SERVER: offline. Commands cannot be executed. '
          'Start server.py on the Kali PC and make sure it is on the same network.';
    }

    final status = await getServerStatus();
    final stats = status['stats'] ?? {};
    final os = status['os'] ?? 'Kali Linux';

    final buffer = StringBuffer();
    buffer.writeln('KALI SERVER: online at $_baseUrl ($os)');
    buffer.writeln(
      'STATS: ${stats['total'] ?? 0} total, '
      '${stats['success'] ?? 0} success, '
      '${stats['blocked'] ?? 0} blocked',
    );

    final history = await getHistory();
    if (history.isNotEmpty) {
      buffer.writeln('RECENT COMMANDS (com output completo):');
      for (final entry in history.take(5)) {
        final status = entry['status'] ?? 'unknown';
        final cmd = entry['command'] ?? '';
        final ts = entry['timestamp'] ?? '';
        final out = entry['output'] ?? '';
        buffer.writeln('[$status] $cmd ($ts)');
        final outputStr = out.toString().trim();
        if (outputStr.isNotEmpty) {
          buffer.writeln('  OUTPUT:\n  ${outputStr.split('\n').join('\n  ')}');
        } else {
          buffer.writeln('  OUTPUT: (sem saída)');
        }
      }
    } else {
      buffer.writeln('RECENT COMMANDS: none');
    }

    return buffer.toString();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;

/// Service that communicates with the Termux Background Server
/// running in Termux on the same device.
///
/// The user starts the server in Termux:
///   python ~/termux-comand-center/server.py
///
/// Then the app communicates via HTTP on 127.0.0.1:8765
class TermuxBridgeService {
  static const String serverHost = '127.0.0.1';
  static const int serverPort = 8765;
  // Sem timeout — comandos longos (pkg install etc) podem demorar minutos
  static const Duration requestTimeout = Duration(minutes: 30);

  String get _baseUrl => 'http://$serverHost:$serverPort';

  static String formatAgentContext({
    required bool isAvailable,
    required String recentLogs,
    List<Map<String, dynamic>> results = const [],
  }) {
    final buffer = StringBuffer();
    buffer.writeln('TERMUX BRIDGE STATUS: ${isAvailable ? 'available' : 'offline'}');
    if (recentLogs.trim().isNotEmpty) {
      buffer.writeln('RECENT LOGS:');
      buffer.writeln(recentLogs.trim());
    }
    if (results.isNotEmpty) {
      buffer.writeln('LAST RESULTS:');
      for (final result in results.take(5)) {
        final status = result['status'] ?? 'unknown';
        final command = result['command'] ?? '';
        final exitCode = result['exit_code'] ?? 'unknown';
        buffer.writeln('status=$status exit_code=$exitCode command=${command.isEmpty ? '(empty)' : command}');
      }
    }
    return buffer.toString();
  }

  /// Check if the Termux server is reachable
  Future<bool> isServerRunning() async {
    try {
      final response = await http
          .get(Uri.parse('$_baseUrl/api/status'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return data['online'] == true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Execute a command in Termux and return the result.
  ///
  /// Returns a map with:
  ///   - status: "SUCCESS" | "ERROR" | "blocked" | "error"
  ///   - output: the command output
  ///   - return_code: the exit code
  Future<Map<String, dynamic>> executeCommand(String command) async {
    final trimmed = command.trim();
    if (trimmed.isEmpty) {
      return {
        'status': 'error',
        'output': 'Comando vazio.',
      };
    }

    try {
      final response = await http
          .post(
            Uri.parse('$_baseUrl/api/run'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'command': trimmed}),
          )
          .timeout(requestTimeout);

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        return {
          'status': data['status'] ?? 'error',
          'output': data['output'] ?? '',
          'return_code': data['return_code'] ?? -1,
          'command': trimmed,
        };
      } else {
        return {
          'status': 'error',
          'output': 'Servidor retornou status ${response.statusCode}.',
        };
      }
    } on SocketException {
      return {
        'status': 'error',
        'output':
            'Servidor Termux nao esta acessivel. '
            'Inicie o servidor no Termux: python ~/termux-comand-center/server.py',
      };
    } on TimeoutException {
      return {
        'status': 'error',
        'output': 'Timeout: o comando demorou mais de 60 segundos.',
      };
    } catch (e) {
      return {
        'status': 'error',
        'output': 'Erro de comunicacao: $e',
      };
    }
  }

  /// Get server status and stats
  Future<Map<String, dynamic>> getServerStatus() async {
    try {
      final response = await http
          .get(Uri.parse('$_baseUrl/api/status'))
          .timeout(const Duration(seconds: 3));
      if (response.statusCode == 200) {
        return jsonDecode(response.body);
      }
      return {'online': false};
    } catch (_) {
      return {'online': false};
    }
  }

  /// Get command history from the server
  Future<List<Map<String, dynamic>>> getHistory() async {
    try {
      final response = await http
          .get(Uri.parse('$_baseUrl/api/history'))
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is List) {
          return data
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
      return [];
    } catch (_) {
      return [];
    }
  }

  /// Clear command history on the server
  Future<bool> clearHistory() async {
    try {
      final response = await http
          .delete(Uri.parse('$_baseUrl/api/history'))
          .timeout(const Duration(seconds: 5));
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Called by TaskExecutor to get Termux context for the AI agent.
  /// Provides server status and recent command history.
  Future<String> getAgentContextSummary() async {
    final running = await isServerRunning();
    if (!running) {
      return 'TERMUX SERVER: offline. Commands cannot be executed.';
    }

    final status = await getServerStatus();
    final stats = status['stats'] ?? {};
    final history = await getHistory();

    final buffer = StringBuffer();
    buffer.writeln('TERMUX SERVER: online (port $serverPort)');
    buffer.writeln(
      'STATS: ${stats['total'] ?? 0} total, '
      '${stats['success'] ?? 0} success, '
      '${stats['blocked'] ?? 0} blocked',
    );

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

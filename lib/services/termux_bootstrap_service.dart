import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class TermuxBootstrapService {
  static const MethodChannel _channel =
      MethodChannel('com.privateagent/termux_bootstrap');

  Future<bool> isTermuxInstalled() async {
    try {
      return await _channel.invokeMethod<bool>('isTermuxInstalled') ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isServerRunning({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    try {
      final response =
          await http.get(Uri.parse('http://127.0.0.1:8765/api/status')).timeout(timeout);
      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> ensureRuntime() async {
    if (!await isTermuxInstalled()) {
      return {
        'success': false,
        'status': 'termux_missing',
        'message': 'Termux nao esta instalado neste dispositivo.',
      };
    }

    if (await isServerRunning()) {
      return {
        'success': true,
        'status': 'already_running',
        'message': 'O servidor Kali/Termux ja esta em execucao.',
      };
    }

    final server = await rootBundle.loadString('assets/termux/server.py');
    final runtime = await rootBundle.loadString('assets/termux/termux_runtime.py');
    final serverBase64 = base64Encode(utf8.encode(server));
    final runtimeBase64 = base64Encode(utf8.encode(runtime));

    final script = r'''
set -e
mkdir -p "$HOME/termux-comand-center"
mkdir -p "$HOME/.agent/results" "$HOME/.agent/logs"
if ! command -v python3 >/dev/null 2>&1; then
  pkg update -y >/dev/null 2>&1 || true
  pkg install -y python >/dev/null 2>&1
fi
printf '%s' __SERVER_BASE64__ | base64 -d > "$HOME/termux-comand-center/server.py"
printf '%s' __RUNTIME_BASE64__ | base64 -d > "$HOME/termux-comand-center/termux_runtime.py"
chmod 700 "$HOME/termux-comand-center/server.py"
cd "$HOME/termux-comand-center"
if curl -fsS http://127.0.0.1:8765/api/status >/dev/null 2>&1; then
  echo "server already running"
else
  nohup python3 server.py >"$HOME/.agent/termux_server.log" 2>&1 &
  echo "server pid=$!"
fi
''';

    final bootScript = script
        .replaceFirst('__SERVER_BASE64__', serverBase64)
        .replaceFirst('__RUNTIME_BASE64__', runtimeBase64);

    try {
      await _channel.invokeMethod<bool>(
        'runBootstrap',
        {'script': bootScript},
      );
    } on PlatformException catch (error) {
      return {
        'success': false,
        'status': 'launch_failed',
        'message': error.message ?? error.code,
      };
    }

    for (var attempt = 0; attempt < 10; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (await isServerRunning(timeout: const Duration(seconds: 1))) {
        return {
          'success': true,
          'status': 'started',
          'message': 'Servidor Kali/Termux instalado e iniciado.',
        };
      }
    }

    return {
      'success': false,
      'status': 'start_timeout',
      'message':
          'O Termux recebeu o bootstrap, mas o servidor nao respondeu em 5 segundos.',
    };
  }
}

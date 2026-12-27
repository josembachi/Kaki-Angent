import 'dart:async';

/// Alvo de execução no terminal.
enum TerminalTarget { termux, kali }

/// Tipo de linha no terminal.
enum TerminalEntryType {
  cmd, // comando enviado (IA ou manual)
  output, // saída bruta do servidor
  result, // status final + código de saída
  info, // informação/separador
  error, // erro de comunicação/serviço
}

/// Uma linha do terminal (tudo em memória — some ao fechar a app).
class TerminalEntry {
  final DateTime timestamp;
  final TerminalTarget? target;
  final TerminalEntryType type;
  final String text;
  final String? status;
  final int? returnCode;
  final String? traceId;

  TerminalEntry({
    required this.timestamp,
    this.target,
    required this.type,
    required this.text,
    this.status,
    this.returnCode,
    this.traceId,
  });

  String get targetLabel {
    switch (target) {
      case TerminalTarget.termux:
        return 'TERMUX';
      case TerminalTarget.kali:
        return 'KALI';
      case null:
        return '';
    }
  }
}

/// Registo global do terminal (vivo + manual).
///
/// Singleton voluntariamente em memória: **nada é persistido** — ao fechar a
/// app o terminal reinicia vazio. `ActionHandler` e `TaskExecutor` publicam
/// aqui o que executam em nome da IA; a tela Terminal subscreve-se ao stream.
class TerminalService {
  TerminalService._();
  static final TerminalService instance = TerminalService._();

  final List<TerminalEntry> _entries = [];
  final StreamController<List<TerminalEntry>> _controller =
      StreamController<List<TerminalEntry>>.broadcast();

  /// Máximo de linhas guardadas (evita memória infinita em sessões longas).
  static const int _maxEntries = 2000;

  List<TerminalEntry> get entries => List.unmodifiable(_entries);
  Stream<List<TerminalEntry>> get stream => _controller.stream;
  bool get isEmpty => _entries.isEmpty;

  static String _two(int n) => n.toString().padLeft(2, '0');
  static String _fmt(DateTime t) =>
      '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

  static String getTimestamp(TerminalEntry entry) => _fmt(entry.timestamp);

  void _add(TerminalEntry entry) {
    _entries.add(entry);
    if (_entries.length > _maxEntries) {
      _entries.removeRange(0, _entries.length - _maxEntries);
    }
    if (!_controller.isClosed) {
      _controller.add(List.unmodifiable(_entries));
    }
  }

  /// Comando enviado (pela IA ou pelo utilizador no manual).
  void logCmd(TerminalTarget target, String command, {String? traceId}) {
    _add(TerminalEntry(
      timestamp: DateTime.now(),
      target: target,
      type: TerminalEntryType.cmd,
      text: command,
      traceId: traceId,
    ));
  }

  /// Output bruto do servidor.
  void logOutput(TerminalTarget target, String output, {String? traceId}) {
    if (output.trim().isEmpty) return;
    _add(TerminalEntry(
      timestamp: DateTime.now(),
      target: target,
      type: TerminalEntryType.output,
      text: output,
      traceId: traceId,
    ));
  }

  /// Estado final de um comando (SUCCESS/ERROR/blocked + return_code).
  void logResult(TerminalTarget target, {required String status, int? returnCode, String? traceId}) {
    _add(TerminalEntry(
      timestamp: DateTime.now(),
      target: target,
      type: TerminalEntryType.result,
      text: status,
      status: status,
      returnCode: returnCode,
      traceId: traceId,
    ));
  }

  /// Linha informativa.
  void logInfo(String text) {
    _add(TerminalEntry(
      timestamp: DateTime.now(),
      type: TerminalEntryType.info,
      text: text,
    ));
  }

  /// Erro (servidor offline, timeout, comunicação...).
  void logError(String text) {
    _add(TerminalEntry(
      timestamp: DateTime.now(),
      type: TerminalEntryType.error,
      text: text,
    ));
  }

  /// Limpa o terminal (botão da tela).
  void clear() {
    _entries.clear();
    if (!_controller.isClosed) {
      _controller.add(List.unmodifiable(_entries));
    }
  }

  void dispose() {
    _controller.close();
  }
}
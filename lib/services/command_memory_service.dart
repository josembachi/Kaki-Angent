import 'dart:async';

/// Alvo de um comando executado.
enum CommandTarget { termux, kali }

/// Um passo executado pelo CommandTaskExecutor.
class CommandStep {
  final DateTime timestamp;
  final String command;
  final String output;
  final String status; // SUCCESS / ERROR
  final int? returnCode;
  final CommandTarget target;

  CommandStep({
    required this.timestamp,
    required this.command,
    required this.output,
    required this.status,
    this.returnCode,
    required this.target,
  });

  bool get isSuccess => status.toLowerCase() == 'success';

  String get targetLabel =>
      target == CommandTarget.termux ? 'TERMUX' : 'KALI';
}

/// Memória de sessão de comandos — tudo em memória, apaga ao fechar a app.
///
/// Guarda cada passo executado pelo CommandTaskExecutor (e por comandos
/// directos via ActionHandler). A IA pode consultar o contexto via
/// `getContextForAI()` para saber o que já foi feito antes de decidir o próximo
/// passo. Limpa-se automaticamente ao fechar a app (singleton em memória).
class CommandMemoryService {
  CommandMemoryService._();
  static final CommandMemoryService instance = CommandMemoryService._();

  final List<CommandStep> _steps = [];
  final StreamController<List<CommandStep>> _controller =
      StreamController<List<CommandStep>>.broadcast();

  static const int _maxSteps = 200;

  List<CommandStep> get steps => List.unmodifiable(_steps);
  Stream<List<CommandStep>> get stream => _controller.stream;
  bool get isEmpty => _steps.isEmpty;
  int get length => _steps.length;

  void _emit() {
    if (!_controller.isClosed) {
      _controller.add(List.unmodifiable(_steps));
    }
  }

  /// Regista um passo de comando executado.
  void logStep({
    required String command,
    required String output,
    required String status,
    int? returnCode,
    required CommandTarget target,
  }) {
    _steps.add(CommandStep(
      timestamp: DateTime.now(),
      command: command,
      output: output,
      status: status,
      returnCode: returnCode,
      target: target,
    ));
    if (_steps.length > _maxSteps) {
      _steps.removeRange(0, _steps.length - _maxSteps);
    }
    _emit();
  }

  /// Contexto formatado para a IA ver o que já foi feito na sessão.
  ///
  /// Inclui os últimos 10 passos com comando + output truncado.
  String getContextForAI() {
    if (_steps.isEmpty) return '';

    final recent = _steps.length > 10
        ? _steps.sublist(_steps.length - 10)
        : _steps;

    final sb = StringBuffer();
    sb.writeln('COMANDOS EXECUTADOS NESTA SESSÃO (${_steps.length} total):');
    for (var i = 0; i < recent.length; i++) {
      final s = recent[i];
      final outPreview = s.output.length > 200
          ? '${s.output.substring(0, 200)}...'
          : s.output;
      sb.writeln(
        '${i + 1}. [${s.targetLabel}] ${s.isSuccess ? '✅' : '❌'} ${s.command}'
        '${outPreview.isNotEmpty ? '\n   Output: $outPreview' : ''}',
      );
    }
    return sb.toString();
  }

  /// Resumo dos passos para relatório de cancelamento.
  String getSummaryForReport() {
    if (_steps.isEmpty) return 'Nenhum comando executado.';

    final sb = StringBuffer();
    final ok = _steps.where((s) => s.isSuccess).length;
    final fail = _steps.length - ok;
    sb.writeln('Passos executados: ${_steps.length} ($ok OK, $fail falharam)');
    for (final s in _steps) {
      final icon = s.isSuccess ? '✅' : '❌';
      sb.writeln('$icon [${s.targetLabel}] ${s.command}');
      if (s.output.isNotEmpty) {
        final preview = s.output.length > 150
            ? '${s.output.substring(0, 150)}...'
            : s.output;
        sb.writeln('   $preview');
      }
    }
    return sb.toString();
  }

  void clear() {
    _steps.clear();
    _emit();
  }

  void dispose() {
    _controller.close();
  }
}

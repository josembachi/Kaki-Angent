import 'dart:math';

import 'diagnostic_logger.dart';

/// Causal context shared by one user operation and its nested work.
class DiagnosticTrace {
  DiagnosticTrace._({
    required this.traceId,
    required this.spanId,
    this.parentSpanId,
    this.taskId,
  });

  final String traceId;
  final String spanId;
  final String? parentSpanId;
  final String? taskId;

  static final Random _random = Random.secure();

  static String _id() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  factory DiagnosticTrace.fromTraceId(String traceId, {String? taskId}) => DiagnosticTrace._(
        traceId: traceId,
        spanId: _id().substring(0, 16),
        taskId: taskId,
      );

  factory DiagnosticTrace.start({String? taskId}) => DiagnosticTrace._(
        traceId: _id(),
        spanId: _id().substring(0, 16),
        taskId: taskId,
      );

  DiagnosticTrace child({String? taskId}) => DiagnosticTrace._(
        traceId: traceId,
        spanId: _id().substring(0, 16),
        parentSpanId: spanId,
        taskId: taskId ?? this.taskId,
      );

  Future<void> log(
    String module,
    String event, {
    String level = 'INFO',
    String status = 'INFO',
    int? durationMs,
    Map<String, Object?> details = const {},
  }) =>
      DiagnosticLogger.instance.log(
        module,
        event,
        level: level,
        status: status,
        traceId: traceId,
        spanId: spanId,
        parentSpanId: parentSpanId,
        taskId: taskId,
        durationMs: durationMs,
        details: details,
      );
}

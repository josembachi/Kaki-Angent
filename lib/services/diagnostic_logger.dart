import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Bounded, local-only diagnostic journal. Never stores raw audio or credentials.
class DiagnosticLogger {
  DiagnosticLogger._();
  static final DiagnosticLogger instance = DiagnosticLogger._();
  static const int _maxBytes = 1024 * 1024;
  static const int _maxLines = 2500;
  Future<void> _queue = Future<void>.value();

  Future<File> get _file async {
    final dir = await getApplicationSupportDirectory();
    return File(p.join(dir.path, 'kali_agent_diagnostics.jsonl'));
  }

  String _redact(String value) {
    var text = value;
    text = text.replaceAll(RegExp(r'(authorization\\s*[:=]\\s*bearer\\s+)\\S+', caseSensitive: false), r'$1[REDACTED]');
    text = text.replaceAll(RegExp(r'(api[_-]?key|access[_-]?token|refresh[_-]?token|password|passwd|secret|client[_-]?secret)(\\s*[:=]\\s*)[^\\s,;]+', caseSensitive: false), r'$1$2[REDACTED]');
    text = text.replaceAll(RegExp(r'\\b(sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\\b'), '[REDACTED_TOKEN]');
    text = text.replaceAll(RegExp(r'(https?://[^:/\\s]+:)[^@/\\s]+(@)', caseSensitive: false), r'$1[REDACTED]$2');
    text = text.replaceAll(RegExp(r'(-u\\s+[^:\\s]+:)[^\\s]+', caseSensitive: false), r'$1[REDACTED]');
    return text.length > 1200 ? text.substring(0, 1200) : text;
  }

  Future<void> log(String module, String event, {String level = 'INFO',
      String status = 'INFO', String? traceId, String? spanId,
      String? parentSpanId, String? taskId, String? operationId,
      int? durationMs, Map<String, Object?> details = const {}}) {
    final next = _queue.then((_) async {
      try {
        final file = await _file;
        final safeDetails = <String, Object?>{};
        for (final entry in details.entries) {
          final key = entry.key;
          final value = entry.value;
          if (RegExp(r'audio|transcript|message_body|screenshot|password|token|secret|api.?key', caseSensitive: false).hasMatch(key)) {
            safeDetails[key] = '[OMITTED]';
          } else if (value is String) {
            safeDetails[key] = _redact(value);
          } else if (value is num || value is bool || value == null) {
            safeDetails[key] = value;
          } else {
            safeDetails[key] = _redact(value.toString());
          }
        }
        final record = jsonEncode({
          'timestamp': DateTime.now().toUtc().toIso8601String(),
          'level': level, 'module': _redact(module), 'event': _redact(event),
          'status': status,
          if (traceId != null) 'trace_id': traceId,
          if (spanId != null) 'span_id': spanId,
          if (parentSpanId != null) 'parent_span_id': parentSpanId,
          if (taskId != null) 'task_id': taskId,
          if (operationId != null) 'operation_id': operationId,
          if (durationMs != null) 'duration_ms': durationMs,
          'details': safeDetails,
        });
        await file.writeAsString('$record\\n', mode: FileMode.append, flush: false);
        await _trim(file);
      } catch (_) {
        // Diagnostics must never interrupt the application being diagnosed.
      }
    });
    _queue = next;
    return next;
  }

  Future<void> _trim(File file) async {
    if (!await file.exists()) return;
    final length = await file.length();
    final lines = await file.readAsLines();
    if (length <= _maxBytes && lines.length <= _maxLines) return;
    final retained = lines.length > _maxLines
        ? lines.sublist(lines.length - _maxLines) : lines;
    var output = retained.join('\\n');
    while (utf8.encode(output).length > _maxBytes && output.isNotEmpty) {
      final cut = output.indexOf('\\n');
      if (cut < 0) break;
      output = output.substring(cut + 1);
    }
    await file.writeAsString(output.isEmpty ? '' : '$output\\n', flush: true);
  }

  Future<List<Map<String, dynamic>>> read({int limit = 250, String? traceId,
      String? spanId, String? taskId, String? module, bool failuresOnly = false}) async {
    await _queue;
    try {
      final file = await _file;
      if (!await file.exists()) return [];
      final lines = await file.readAsLines();
      final records = lines.where((line) => line.trim().isNotEmpty).toList()
        .reversed.map((line) => jsonDecode(line) as Map<String, dynamic>);
      return records.where((record) {
        if (traceId != null && traceId.isNotEmpty && record['trace_id'] != traceId) return false;
        if (spanId != null && spanId.isNotEmpty && record['span_id'] != spanId) return false;
        if (taskId != null && taskId.isNotEmpty && record['task_id'] != taskId) return false;
        if (module != null && module.isNotEmpty &&
            (record['module'] ?? '').toString().toLowerCase() != module.toLowerCase()) return false;
        if (failuresOnly) {
          final level = (record['level'] ?? '').toString().toUpperCase();
          final status = (record['status'] ?? '').toString().toUpperCase();
          if (level != 'ERROR' && !['FAILED', 'ERROR', 'EXIT_CODE_NONZERO', 'INTERRUPTED', 'CANCELLED'].contains(status)) return false;
        }
        return true;
      }).take(limit.clamp(1, 500).toInt()).toList();
    } catch (_) { return []; }
  }

  Future<void> clear() async {
    final next = _queue.then((_) async {
      try {
        final file = await _file;
        if (await file.exists()) await file.delete();
      } catch (_) {}
    });
    _queue = next;
    await next;
  }
}

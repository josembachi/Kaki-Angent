import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'diagnostic_logger.dart';

class TaskHistoryLogger {
  static Future<Directory> get _fallbackDirectory async {
    final fallbackDir = Directory('${Directory.systemTemp.path}/private_agent_task_logs');
    if (!await fallbackDir.exists()) {
      await fallbackDir.create(recursive: true);
    }
    return fallbackDir;
  }

  static Future<Directory> get _documentsDirectory async {
    try {
      return await getApplicationDocumentsDirectory();
    } catch (_) {
      return _fallbackDirectory;
    }
  }

  static Future<File> get _localFile async {
    final directory = await _documentsDirectory;
    return File('${directory.path}/task_history.jsonl');
  }

  static Future<File> get backgroundObservationsFile async {
    final directory = await _documentsDirectory;
    return File('${directory.path}/task_observations.jsonl');
  }

  static Future<File> get backgroundErrorsFile async {
    final directory = await _documentsDirectory;
    return File('${directory.path}/task_errors.jsonl');
  }

  static Future<void> _appendBounded(
    File file,
    Map<String, dynamic> data, {
    int maxBytes = 1024 * 1024,
    int maxLines = 1000,
  }) async {
    await file.writeAsString('${jsonEncode(data)}\n', mode: FileMode.append);
    final currentBytes = await file.length();
    final lines = await file.readAsLines();
    if (currentBytes <= maxBytes && lines.length <= maxLines) return;
    final retained = lines.length > maxLines
        ? lines.sublist(lines.length - maxLines)
        : lines;
    while (retained.length > 1 &&
        utf8.encode(retained.join('\n')).length > maxBytes) {
      retained.removeAt(0);
    }
    await file.writeAsString(retained.join('\n') + (retained.isEmpty ? '' : '\n'));
  }

  /// Appends a task execution record to the history file
  static Future<void> logTask(String goal, String status, int totalTokens, int steps, List<String> trace) async {
    try {
      final file = await _localFile;
      
      final data = {
        "goal": goal.trim(),
        "status": status, // "Success", "Failed", "Cancelled"
        "total_tokens": totalTokens,
        "steps_taken": steps,
        "trace": trace.take(300).map((entry) => entry.length > 1000 ? entry.substring(0, 1000) : entry).toList(),
        "timestamp": DateTime.now().toIso8601String(),
      };
      
      await _appendBounded(file, data);
      await DiagnosticLogger.instance.log('TASK_HISTORY', 'TASK_RECORDED', details: {'status': status, 'steps': steps, 'tokens': totalTokens});
    } catch (e) {
      print('Failed to write task history: $e');
    }
  }

  /// Persists a screen observation and optional screenshot for later review.
  static Future<void> logObservation(
    String goal,
    String stepId,
    String screenDump,
    String? screenshotBase64, {
    String? packageName,
  }) async {
    try {
      final file = await backgroundObservationsFile;
      final data = {
        'goal': goal.trim().substring(0, goal.trim().length > 2000 ? 2000 : goal.trim().length),
        'step': stepId,
        'package_name': packageName ?? 'unknown',
        'screen_dump': screenDump.length > 32768 ? screenDump.substring(0, 32768) : screenDump,
        'screenshot_base64': (screenshotBase64 ?? '').length > 262144 ? (screenshotBase64 ?? '').substring(0, 262144) : (screenshotBase64 ?? ''),
        'timestamp': DateTime.now().toIso8601String(),
      };
      await _appendBounded(file, data, maxBytes: 2 * 1024 * 1024, maxLines: 30);
      await DiagnosticLogger.instance.log('BACKGROUND_AUTOMATION', 'SCREEN_OBSERVATION_RECORDED', details: {'step': stepId, 'package': packageName ?? 'unknown'});
    } catch (e) {
      print('Failed to write background observation: $e');
    }
  }

  /// Persists structured errors with the latest context so the agent can reason.
  static Future<void> logError(
    String goal,
    String stepId,
    String summary,
    String details, {
    String? screenshotBase64,
    String? packageName,
  }) async {
    try {
      final file = await backgroundErrorsFile;
      final data = {
        'goal': goal.trim(),
        'step': stepId,
        'package_name': packageName ?? 'unknown',
        'summary': summary.length > 2000 ? summary.substring(0, 2000) : summary,
        'details': details.length > 32768 ? details.substring(0, 32768) : details,
        'screenshot_base64': (screenshotBase64 ?? '').length > 262144 ? (screenshotBase64 ?? '').substring(0, 262144) : (screenshotBase64 ?? ''),
        'timestamp': DateTime.now().toIso8601String(),
      };
      await _appendBounded(file, data, maxBytes: 1024 * 1024, maxLines: 100);
      await DiagnosticLogger.instance.log('BACKGROUND_AUTOMATION', 'EXECUTION_ERROR_RECORDED', level: 'ERROR', status: 'FAILED', details: {'step': stepId, 'summary': summary, 'package': packageName ?? 'unknown'});
    } catch (e) {
      print('Failed to write background error log: $e');
    }
  }

  /// Reads the entire task history file for previewing
  static Future<List<Map<String, dynamic>>> readHistory() async {
    try {
      final file = await _localFile;
      if (!await file.exists()) return [];

      final lines = await file.readAsLines();
      return lines
          .where((line) => line.trim().isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .toList()
          .reversed
          .toList(); // newest first
    } catch (e) {
      print('Failed to read task history: $e');
      return [];
    }
  }

  /// Clears the task history file
  static Future<void> clearHistory() async {
    try {
      final file = await _localFile;
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e) {
      print('Failed to clear task history: $e');
    }
  }

  /// Clears the background observation and error logs.
  static Future<void> clearBackgroundLogs() async {
    try {
      final observationFile = await backgroundObservationsFile;
      if (await observationFile.exists()) {
        await observationFile.delete();
      }

      final errorFile = await backgroundErrorsFile;
      if (await errorFile.exists()) {
        await errorFile.delete();
      }
    } catch (e) {
      print('Failed to clear background logs: $e');
    }
  }

  /// Calculates analytics from task history
  static Future<Map<String, dynamic>> getAnalytics() async {
    final history = await readHistory();
    if (history.isEmpty) {
      return {
        'totalTasks': 0,
        'successRate': 0.0,
        'successCount': 0,
        'failedCount': 0,
      };
    }

    int successCount = 0;
    int failedCount = 0;

    for (final task in history) {
      if (task['status'] == 'Success') {
        successCount++;
      } else if (task['status'] == 'Failed' || task['status'] == 'Cancelled') {
        failedCount++;
      }
    }

    return {
      'totalTasks': history.length,
      'successRate': successCount / history.length,
      'successCount': successCount,
      'failedCount': failedCount,
    };
  }
}

import 'dart:async';
import 'dart:convert';
import 'agent_task_database.dart';
import 'diagnostic_logger.dart';

enum AgentTaskStatus { queued, running, waiting, completed, failed, cancelled, interrupted }

class AgentTask {
  final String id, goal;
  final AgentTaskStatus status;
  final double progress;
  final String? currentStep, result, error;
  final DateTime createdAt;
  const AgentTask({required this.id, required this.goal, required this.status,
    required this.progress, required this.createdAt, this.currentStep, this.result, this.error});

  factory AgentTask.fromMap(Map<String, Object?> row) => AgentTask(
    id: row['id']! as String, goal: row['goal']! as String,
    status: AgentTaskStatus.values.firstWhere((s) => s.name == row['status'],
      orElse: () => AgentTaskStatus.interrupted),
    progress: (row['progress'] as num?)?.toDouble() ?? 0,
    currentStep: row['current_step'] as String?, result: row['result'] as String?,
    error: row['error'] as String?, createdAt: DateTime.parse(row['created_at']! as String));
}

class AgentTaskEvent {
  final String taskId, type, message;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  const AgentTaskEvent({required this.taskId, required this.type, required this.message,
    required this.payload, required this.createdAt});
}

/// Durable job coordinator. A runner can wrap the existing CommandTaskExecutor.
class AgentJobManager {
  AgentJobManager({required Future<String> Function(String goal,
    void Function(String message, {double? progress}) report,
    bool Function() isCancellationRequested) runner,
    AgentTaskDatabase? database, String? traceId})
      : _runner = runner, _database = database ?? AgentTaskDatabase.instance,
        _traceId = traceId;

  final Future<String> Function(String, void Function(String, {double? progress}), bool Function()) _runner;
  final AgentTaskDatabase _database;
  final String? _traceId;
  final Map<String, Completer<void>> _cancellations = {};
  final _events = StreamController<AgentTaskEvent>.broadcast();
  Stream<AgentTaskEvent> get events => _events.stream;

  String _newId() => DateTime.now().microsecondsSinceEpoch.toString() +
      '-' + DateTime.now().millisecond.toString();

  Future<void> initialize() async {
    await _database.recoverInterruptedTasks();
  }

  Future<AgentTask> createTask(String goal, {Map<String, dynamic> metadata = const {}}) async {
    final clean = goal.trim();
    if (clean.isEmpty) throw ArgumentError('O objectivo não pode estar vazio.');
    final id = _newId(), now = DateTime.now().toUtc().toIso8601String();
    await _database.insertTask({'id': id, 'goal': clean, 'status': 'queued',
      'created_at': now, 'updated_at': now, 'progress': 0.0,
      'metadata_json': jsonEncode(metadata)});
    await _emit(id, 'queued', 'Tarefa adicionada à fila.');
    return (await getTask(id))!;
  }

  Future<void> startTask(String id) async {
    final row = await _database.getTask(id);
    if (row == null) throw StateError('Tarefa não encontrada: ' + id);
    final status = row['status'] as String;
    if (status != 'queued') {
      throw StateError('Não é possível iniciar tarefa no estado ' + status);
    }
    final now = DateTime.now().toUtc().toIso8601String();
    await _database.updateTask(id, {'status': 'running', 'started_at': now,
      'updated_at': now, 'finished_at': null, 'error': null, 'cancel_requested': 0,
      'attempt': ((row['attempt'] as int?) ?? 0) + 1});
    final cancel = Completer<void>();
    _cancellations[id] = cancel;
    await _emit(id, 'started', 'Execução iniciada.');
    unawaited(_run(id, row['goal']! as String, cancel));
  }

  Future<void> _run(String id, String goal, Completer<void> cancel) async {
    try {
      final result = await _runner(goal, (message, {progress}) {
        unawaited(_report(id, message, progress: progress));
      }, () => cancel.isCompleted);
      final row = await _database.getTask(id);
      final wasCancelled = cancel.isCompleted || (row != null && row['cancel_requested'] == 1);
      final now = DateTime.now().toUtc().toIso8601String();
      await _database.updateTask(id, {'status': wasCancelled ? 'cancelled' : 'completed',
        'result': result, 'progress': wasCancelled ? (row == null ? 0 : row['progress'] ?? 0) : 1.0,
        'updated_at': now, 'finished_at': now});
      await _emit(id, wasCancelled ? 'cancelled' : 'completed',
        wasCancelled ? 'Tarefa cancelada.' : 'Tarefa concluída.');
    } catch (error) {
      final now = DateTime.now().toUtc().toIso8601String();
      await _database.updateTask(id, {'status': 'failed', 'error': error.toString(),
        'updated_at': now, 'finished_at': now});
      await _emit(id, 'failed', 'Falha: ' + error.toString());
    } finally { _cancellations.remove(id); }
  }

  Future<void> requestCancel(String id) async {
    final row = await _database.getTask(id);
    if (row == null) throw StateError('Tarefa não encontrada.');
    if (row['status'] != 'running' && row['status'] != 'queued') return;
    await _database.updateTask(id, {'cancel_requested': 1,
      'updated_at': DateTime.now().toUtc().toIso8601String()});
    final signal = _cancellations[id];
    if (signal != null && !signal.isCompleted) signal.complete();
    if (row['status'] == 'queued') {
      await _database.updateTask(id, {'status': 'cancelled',
        'finished_at': DateTime.now().toUtc().toIso8601String()});
    }
    await _emit(id, 'cancel_requested', 'Cancelamento solicitado.');
  }

  Future<void> _report(String id, String message, {double? progress}) async {
    final values = <String, Object?>{'updated_at': DateTime.now().toUtc().toIso8601String(),
      'current_step': message};
    if (progress != null) values['progress'] = progress.clamp(0.0, 1.0);
    await _database.updateTask(id, values);
    await _emit(id, 'progress', message,
      payload: progress == null ? {} : {'progress': progress.clamp(0.0, 1.0)});
  }

  Future<void> _emit(String id, String type, String message,
      {Map<String, dynamic> payload = const {}}) async {
    await _database.appendEvent(taskId: id, type: type, message: message,
      payloadJson: jsonEncode(payload));
    unawaited(DiagnosticLogger.instance.log('BACKGROUND_JOB', type,
      level: type == 'failed' ? 'ERROR' : 'INFO', status: type.toUpperCase(),
      traceId: _traceId, taskId: id, operationId: id, details: {'task_event': type}));
    _events.add(AgentTaskEvent(taskId: id, type: type, message: message,
      payload: payload, createdAt: DateTime.now().toUtc()));
  }

  Future<AgentTask?> getTask(String id) async {
    final row = await _database.getTask(id);
    return row == null ? null : AgentTask.fromMap(row);
  }
  Future<List<AgentTask>> listTasks({AgentTaskStatus? status, int limit = 100}) async =>
    (await _database.listTasks(status: status?.name, limit: limit)).map(AgentTask.fromMap).toList();
  Future<AgentTask> waitForTask(String id, {Duration timeout = const Duration(minutes: 30)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final task = await getTask(id);
      if (task == null) throw StateError('Tarefa não encontrada: ' + id);
      if ([AgentTaskStatus.completed, AgentTaskStatus.failed,
        AgentTaskStatus.cancelled, AgentTaskStatus.interrupted].contains(task.status)) {
        return task;
      }
      await Future.delayed(const Duration(milliseconds: 400));
    }
    throw TimeoutException('Tempo limite ao aguardar a tarefa ' + id, timeout);
  }

  Future<List<Map<String, Object?>>> getEvents(String id) => _database.listEvents(id);
  Future<void> dispose() => _events.close();
}

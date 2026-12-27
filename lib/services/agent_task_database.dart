import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

class AgentTaskDatabase {
  AgentTaskDatabase._();
  static final AgentTaskDatabase instance = AgentTaskDatabase._();
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dir = await getApplicationSupportDirectory();
    _database = await openDatabase(
      p.join(dir.path, 'kali_agent_tasks.db'),
      version: 1,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        await db.execute('PRAGMA journal_mode = WAL');
        await db.execute('PRAGMA busy_timeout = 5000');
      },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE agent_tasks (
            id TEXT PRIMARY KEY, goal TEXT NOT NULL, status TEXT NOT NULL,
            created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
            started_at TEXT, finished_at TEXT, progress REAL NOT NULL DEFAULT 0,
            current_step TEXT, result TEXT, error TEXT,
            cancel_requested INTEGER NOT NULL DEFAULT 0,
            attempt INTEGER NOT NULL DEFAULT 0,
            metadata_json TEXT NOT NULL DEFAULT '{}'
          )
        ''');
        await db.execute('CREATE INDEX idx_agent_tasks_status ON agent_tasks(status)');
        await db.execute('CREATE INDEX idx_agent_tasks_updated ON agent_tasks(updated_at)');
        await db.execute('''
          CREATE TABLE agent_task_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL,
            event_type TEXT NOT NULL, message TEXT NOT NULL,
            payload_json TEXT NOT NULL DEFAULT '{}', created_at TEXT NOT NULL,
            FOREIGN KEY(task_id) REFERENCES agent_tasks(id) ON DELETE CASCADE
          )
        ''');
        await db.execute('CREATE INDEX idx_task_events_task ON agent_task_events(task_id, id)');
      },
    );
    return _database!;
  }

  Future<void> insertTask(Map<String, Object?> task) async {
    await (await database).insert('agent_tasks', task);
  }
  Future<Map<String, Object?>?> getTask(String id) async {
    final rows = await (await database).query('agent_tasks', where: 'id = ?', whereArgs: [id], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }
  Future<List<Map<String, Object?>>> listTasks({String? status, int limit = 100}) async =>
      (await database).query('agent_tasks', where: status == null ? null : 'status = ?',
        whereArgs: status == null ? null : [status], orderBy: 'created_at DESC', limit: limit);
  Future<int> updateTask(String id, Map<String, Object?> values) async =>
      (await database).update('agent_tasks', values, where: 'id = ?', whereArgs: [id]);

  Future<void> appendEvent({required String taskId, required String type,
    required String message, String payloadJson = '{}'}) async {
    final db = await database;
    await db.insert('agent_task_events', {
      'task_id': taskId, 'event_type': type, 'message': message,
      'payload_json': payloadJson, 'created_at': DateTime.now().toUtc().toIso8601String(),
    });
    await db.rawDelete('DELETE FROM agent_task_events WHERE id NOT IN (SELECT id FROM agent_task_events ORDER BY id DESC LIMIT 5000)');
  }

  Future<List<Map<String, Object?>>> listEvents(String taskId, {int limit = 500}) async =>
      (await database).query('agent_task_events', where: 'task_id = ?', whereArgs: [taskId],
        orderBy: 'id ASC', limit: limit);

  /// Mark unfinished work for inspection. Never replay a possibly non-idempotent
  /// command automatically after process death.
  Future<int> recoverInterruptedTasks() async => (await database).update('agent_tasks', {
    'status': 'interrupted',
    'updated_at': DateTime.now().toUtc().toIso8601String(),
    'error': 'Processo terminou antes de a tarefa confirmar a conclusão.',
  }, where: "status IN ('queued', 'running', 'waiting')");

  /// Remove diagnostic event rows while preserving task records and results.
  Future<void> clearTaskEvents() async {
    await (await database).delete('agent_task_events');
  }

  Future<void> close() async {
    final db = _database;
    _database = null;
    await db?.close();
  }
}

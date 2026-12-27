import 'dart:async';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../main.dart';
import '../services/task_history_logger.dart';
import '../services/agent_task_database.dart';
import '../services/diagnostic_logger.dart';

class TaskHistoryScreen extends StatefulWidget {
  const TaskHistoryScreen({super.key});

  @override
  State<TaskHistoryScreen> createState() => _TaskHistoryScreenState();
}

class _TaskHistoryScreenState extends State<TaskHistoryScreen> {
  List<Map<String, dynamic>> _history = [];
  List<Map<String, Object?>> _durableTasks = [];
  Map<String, dynamic>? _analytics;
  List<Map<String, dynamic>> _diagnosticLogs = [];
  bool _isLoading = true;
  Timer? _diagnosticRefreshTimer;

  @override
  void initState() {
    super.initState();
    _loadHistory();
    _diagnosticRefreshTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshDiagnosticLogs());
  }

  @override
  void dispose() {
    _diagnosticRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshDiagnosticLogs() async {
    final logs = await DiagnosticLogger.instance.read(limit: 100);
    if (mounted) setState(() => _diagnosticLogs = logs);
  }

  Future<void> _loadHistory() async {
    setState(() => _isLoading = true);
    final history = await TaskHistoryLogger.readHistory();
    final analytics = await TaskHistoryLogger.getAnalytics();
    final durableTasks = await AgentTaskDatabase.instance.listTasks(limit: 100);
    final diagnosticLogs = await DiagnosticLogger.instance.read(limit: 100);
    setState(() {
      _history = history;
      _durableTasks = durableTasks;
      _analytics = analytics;
      _diagnosticLogs = diagnosticLogs;
      _isLoading = false;
    });
  }

  Future<void> _clearHistory() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Task History'),
        content: const Text('Are you sure you want to delete all task history?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await TaskHistoryLogger.clearHistory();
      _loadHistory();
    }
  }

  Future<void> _clearDiagnosticLogs() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Limpar logs do sistema?'),
        content: const Text('Serão apagados apenas os logs técnicos. O histórico e as tarefas em execução serão preservados.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancelar')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('Limpar', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm == true) {
      await DiagnosticLogger.instance.clear();
      await TaskHistoryLogger.clearBackgroundLogs();
      await AgentTaskDatabase.instance.clearTaskEvents();
      await _loadHistory();
    }
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'Success':
        return Colors.green;
      case 'Failed':
        return Colors.red;
      case 'Cancelled':
        return Colors.orange;
      default:
        return Colors.grey;
    }
  }

  IconData _getStatusIcon(String status) {
    switch (status) {
      case 'Success':
        return Icons.check_circle;
      case 'Failed':
        return Icons.cancel;
      case 'Cancelled':
        return Icons.stop_circle;
      default:
        return Icons.info;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Task History (${_history.length + _durableTasks.length})'),
        actions: [
          IconButton(
            tooltip: 'Limpar logs do sistema',
            icon: const Icon(Icons.cleaning_services_outlined),
            onPressed: _clearDiagnosticLogs,
          ),
          IconButton(
            icon: const Icon(Icons.delete),
            onPressed: _history.isEmpty ? null : _clearHistory,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _history.isEmpty && _durableTasks.isEmpty && _diagnosticLogs.isEmpty
              ? const Center(child: Text('No task history found.'))
              : Column(
                  children: [
                    Card(
                      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: ExpansionTile(
                        leading: const Icon(Icons.monitor_heart_outlined),
                        title: const Text('Logs do sistema', style: TextStyle(fontWeight: FontWeight.bold)),
                        subtitle: Text('${_diagnosticLogs.length} eventos recentes • armazenamento limitado'),
                        children: [
                          if (_diagnosticLogs.isEmpty)
                            const ListTile(title: Text('Ainda não existem logs de diagnóstico.'))
                          else
                            SizedBox(
                              height: 260,
                              child: ListView(
                                children: _diagnosticLogs.take(40).map((entry) {
                              final details = entry['details'] is Map ? entry['details'] as Map : const {};
                              final isError = entry['level'] == 'ERROR';
                              return ListTile(
                                dense: true,
                                leading: Icon(isError ? Icons.error_outline : Icons.circle,
                                  size: 16, color: isError ? Colors.red : Colors.blueGrey),
                                title: Text('${entry['module'] ?? 'SYSTEM'} • ${entry['event'] ?? 'EVENT'}',
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                                subtitle: Text('${entry['timestamp'] ?? ''}  trace: ${entry['trace_id'] ?? '-'}  ${details.entries.map((e) => '${e.key}: ${e.value}').join(' • ')}',
                                  style: const TextStyle(fontSize: 11)),
                              );
                                }).toList(),
                              ),
                            ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: TextButton.icon(
                                onPressed: _clearDiagnosticLogs,
                                icon: const Icon(Icons.delete_outline),
                                label: const Text('Limpar logs'),
                                style: TextButton.styleFrom(foregroundColor: Colors.red),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_analytics != null && _analytics!['totalTasks'] > 0)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                        child: Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16.0),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceAround,
                              children: [
                                _buildStatColumn('Total', _analytics!['totalTasks'].toString(), isDark: Theme.of(context).brightness == Brightness.dark),
                                _buildStatColumn('Success', _analytics!['successCount'].toString(), color: Colors.green, isDark: Theme.of(context).brightness == Brightness.dark),
                                _buildStatColumn('Failed', _analytics!['failedCount'].toString(), color: Colors.red, isDark: Theme.of(context).brightness == Brightness.dark),
                                _buildStatColumn('Rate', '${(_analytics!['successRate'] * 100).toStringAsFixed(1)}%', isDark: Theme.of(context).brightness == Brightness.dark),
                              ],
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: _durableTasks.length + _history.length,
                        padding: const EdgeInsets.all(16),
                        itemBuilder: (context, index) {
                          if (index < _durableTasks.length) {
                            final job = _durableTasks[index];
                            final status = job['status']?.toString() ?? 'unknown';
                            final color = status == 'completed' ? Colors.green
                                : status == 'failed' ? Colors.red
                                : status == 'interrupted' ? Colors.orange
                                : status == 'running' ? Colors.blue : Colors.grey;
                            final created = DateTime.tryParse(job['created_at']?.toString() ?? '');
                            final progress = (job['progress'] as num?)?.toDouble() ?? 0;
                            return Card(
                              margin: const EdgeInsets.only(bottom: 12),
                              child: ExpansionTile(
                                leading: Icon(
                                  status == 'completed' ? Icons.check_circle
                                      : status == 'failed' ? Icons.error
                                      : status == 'interrupted' ? Icons.pause_circle
                                      : status == 'running' ? Icons.sync : Icons.pending,
                                  color: color,
                                ),
                                title: Text(job['goal']?.toString() ?? 'Agent task',
                                  style: const TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(status.toUpperCase() +
                                      (created == null ? '' : ' • ' + DateFormat('MMM d, HH:mm').format(created))),
                                    const SizedBox(height: 6),
                                    LinearProgressIndicator(value: progress, color: color),
                                  ],
                                ),
                                children: [
                                  ListTile(title: const Text('Task ID'), subtitle: SelectableText(job['id'].toString())),
                                  if ((job['current_step'] ?? '').toString().isNotEmpty)
                                    ListTile(title: const Text('Última etapa'), subtitle: Text(job['current_step'].toString())),
                                  if ((job['result'] ?? '').toString().isNotEmpty)
                                    ListTile(title: const Text('Resultado'), subtitle: SelectableText(job['result'].toString())),
                                  if ((job['error'] ?? '').toString().isNotEmpty)
                                    ListTile(title: const Text('Erro / recuperação'), subtitle: SelectableText(job['error'].toString())),
                                  if (status == 'interrupted')
                                    const Padding(
                                      padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                                      child: Text('Esta tarefa foi interrompida. Não foi repetida automaticamente para evitar duplicar comandos.'),
                                    ),
                                ],
                              ),
                            );
                          }
                          final task = _history[index - _durableTasks.length];
                          final date = DateTime.tryParse(task['timestamp'] ?? '');
                          final dateStr = date != null
                              ? DateFormat('MMM d, y h:mm a').format(date)
                              : 'Unknown Date';
                          final status = task['status'] as String? ?? 'Unknown';

                          return Card(
                            margin: const EdgeInsets.only(bottom: 16),
                            child: ExpansionTile(
                              leading: Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: _getStatusColor(status).withOpacity(0.12),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  _getStatusIcon(status),
                                  color: _getStatusColor(status),
                                  size: 24,
                                ),
                              ),
                              title: Text(
                                task['goal'] ?? 'Unknown Goal',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 8.0),
                                child: Row(
                                  children: [
                                    Text(dateStr, style: const TextStyle(fontSize: 12)),
                                    const Spacer(),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Text(
                                        '${task['total_tokens'] ?? 0} tokens',
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              children: [
                                Padding(
                                  padding: const EdgeInsets.all(16.0),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: _getStatusColor(status).withOpacity(0.12),
                                              borderRadius: BorderRadius.circular(8),
                                              border: Border.all(color: _getStatusColor(status).withOpacity(0.3)),
                                            ),
                                            child: Text(
                                              status.toUpperCase(),
                                              style: TextStyle(
                                                color: _getStatusColor(status),
                                                fontWeight: FontWeight.w800,
                                                fontSize: 10,
                                                letterSpacing: 0.5,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Text(
                                            'Steps taken: ${task['steps_taken'] ?? 0}',
                                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 20),
                                      const Text(
                                        'Execution Trace:',
                                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                      ),
                                      const SizedBox(height: 8),
                                      ...((task['trace'] as List<dynamic>?) ?? []).map((t) => Container(
                                        margin: const EdgeInsets.only(bottom: 6),
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).colorScheme.surfaceContainerHighest,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          '• $t',
                                          style: TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 12,
                                            color: Theme.of(context).colorScheme.onSurface.withOpacity(0.85),
                                          ),
                                        ),
                                      )),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildStatColumn(String label, String value, {Color? color, required bool isDark}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isFutureMode()
            ? FutureColors.surface
            : (isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9)),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isFutureMode()
              ? FutureColors.border.withOpacity(0.4)
              : Theme.of(context).colorScheme.onSurface.withOpacity(0.06),
        ),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: color ?? (isDark ? Colors.white : const Color(0xFF1E293B)),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

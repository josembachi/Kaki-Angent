import 'dart:convert';
import 'dart:developer' as developer;
import 'package:shared_preferences/shared_preferences.dart';

/// Memória de erros: a IA aprende com falhas para não repeti-las.
/// Guarda pares (erro → lição) e injeta no prompt do agent.
class ErrorMemoryService {
  static const String _prefsKey = 'error_memory_entries';
  static const int _maxEntries = 50;

  /// Registra uma falha e a lição aprendida.
  static Future<void> recordError({
    required String context,
    required String error,
    required String lesson,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final entries = await getEntries();
      // Evita duplicados exatos
      final exists = entries.any(
        (e) => e['context'] == context && e['error'] == error,
      );
      if (!exists) {
        entries.insert(0, {
          'context': context,
          'error': error,
          'lesson': lesson,
          'timestamp': DateTime.now().toIso8601String(),
          'failures': 1,
        });
        if (entries.length > _maxEntries) {
          entries.removeRange(_maxEntries, entries.length);
        }
        await prefs.setString(_prefsKey, jsonEncode(entries));
        developer.log('Erro registrado: $lesson', name: 'ErrorMemory');
      } else {
        await _incrementFailure(context, error);
      }
    } catch (e) {
      developer.log('recordError falhou: $e', name: 'ErrorMemory');
    }
  }

  static Future<void> _incrementFailure(
    String context,
    String error,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final entries = await getEntries();
      for (final e in entries) {
        if (e['context'] == context && e['error'] == error) {
          e['failures'] = ((e['failures'] as int?) ?? 1) + 1;
          break;
        }
      }
      entries.sort((a, b) =>
          ((b['failures'] as int?) ?? 0).compareTo((a['failures'] as int?) ?? 0));
      await prefs.setString(_prefsKey, jsonEncode(entries));
    } catch (_) {}
  }

  /// Lista todas as lições aprendidas (mais frequentes primeiro).
  static Future<List<Map<String, dynamic>>> getEntries() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return [];
      final list = (jsonDecode(raw) as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
      list.sort((a, b) =>
          ((b['failures'] as int?) ?? 0).compareTo((a['failures'] as int?) ?? 0));
      return list;
    } catch (_) {
      return [];
    }
  }

  /// Constrói bloco de contexto com as top lições para injetar no prompt.
  /// Só devolve erros relevantes ao [currentGoal] (match por palavra).
  static Future<String> buildLessonsContext({String? currentGoal}) async {
    try {
      final entries = await getEntries();
      if (entries.isEmpty) return '';

      Iterable<Map<String, dynamic>> selected = entries;
      if (currentGoal != null && currentGoal.isNotEmpty) {
        final goalWords =
            currentGoal.toLowerCase().split(RegExp(r'\W+')).where((w) => w.length >= 4).toSet();
        final relevant = entries.where((e) {
          final text =
              '${e['context']} ${e['error']} ${e['lesson']}'.toLowerCase();
          return goalWords.any(text.contains);
        }).toList();
        // Se há relevantes usa-os; senão usa os mais frequentes
        if (relevant.isNotEmpty) {
          selected = relevant.take(5);
        } else {
          selected = entries.take(3);
        }
      } else {
        selected = entries.take(5);
      }

      if (selected.isEmpty) return '';
      final buffer = StringBuffer();
      buffer.writeln('LIÇÕES APRENDIDAS COM ERROS ANTERIORES (não repitas estes erros):');
      var i = 1;
      for (final e in selected) {
        final failures = e['failures'] ?? 1;
        buffer.writeln('$i. Contexto: ${e['context']}');
        buffer.writeln('   Erro: ${e['error']}');
        buffer.writeln('   Lição: ${e['lesson']} (falhou $failures×)');
        i++;
      }
      return buffer.toString();
    } catch (_) {
      return '';
    }
  }

  /// Limpa toda a memória de erros.
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKey);
  }
}

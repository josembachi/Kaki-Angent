import 'chat_history_service.dart';

/// Memória única que gerencia todas as sessões.
/// Permite ao agent lembrar de qualquer conversa passada, não só da atual.
class UnifiedMemoryService {
  static const int _defaultLimit = 5;
  static const int _maxCharsPerMemory = 300;

  /// Busca mensagens relevantes em todas as sessões para a query atual.
  static Future<List<Map<String, dynamic>>> searchMemory(
    String query, {
    int limit = _defaultLimit,
  }) async {
    final normalizedQuery = query.trim().toLowerCase();
    if (normalizedQuery.isEmpty) return [];

    final sessions = await ChatHistoryService.loadSessions();
    if (sessions.isEmpty) return [];

    final queryWords = _tokenize(normalizedQuery);
    if (queryWords.isEmpty) return [];

    final scored = <_ScoredMessage>[];

    for (final session in sessions) {
      for (final msg in session.messages) {
        final content = (msg['content'] as String? ?? '').trim();
        if (content.isEmpty) continue;

        final lowerContent = content.toLowerCase();
        final contentWords = _tokenize(lowerContent);

        // Score: substring exato + overlap de palavras + recência
        double score = 0;

        // 1. Match exato de substring
        if (lowerContent.contains(normalizedQuery)) {
          score += 10;
        }

        // 2. Overlap de palavras
        final overlap = queryWords.where(contentWords.contains).length;
        score += overlap * 3;

        // 3. Título da sessão contém query
        if (session.title.toLowerCase().contains(normalizedQuery)) {
          score += 5;
        }

        // 4. Recência: sessões mais novas têm leve bônus (0-2)
        final daysAgo = DateTime.now().difference(session.timestamp).inDays;
        score += (30 - daysAgo.clamp(0, 30)) * 0.05;

        if (score > 0) {
          scored.add(_ScoredMessage(
            score: score,
            sessionId: session.id,
            sessionTitle: session.title,
            timestamp: session.timestamp,
            role: msg['role'] as String? ?? 'unknown',
            content: content,
          ));
        }
      }
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    return scored.take(limit).map((s) => {
      'sessionId': s.sessionId,
      'sessionTitle': s.sessionTitle,
      'timestamp': s.timestamp.toIso8601String(),
      'role': s.role,
      'content': _truncate(s.content, _maxCharsPerMemory),
      'score': s.score,
    }).toList();
  }

  /// Formata memórias relevantes como contexto para o prompt do agent.
  static Future<String> buildMemoryContext(String currentQuery) async {
    final memories = await searchMemory(currentQuery, limit: 5);
    if (memories.isEmpty) return '';

    final buffer = StringBuffer();
    buffer.writeln('Memórias relevantes de conversas passadas:');
    for (final m in memories) {
      final title = m['sessionTitle'] as String;
      final role = m['role'] as String;
      final content = m['content'] as String;
      final ts = (m['timestamp'] as String).substring(0, 10);
      buffer.writeln('[$ts Session "$title"] $role: $content');
    }
    return buffer.toString();
  }

  /// Retorna todas as mensagens de todas as sessões achatadas (para debug/UI).
  static Future<List<Map<String, dynamic>>> loadAllMessages() async {
    final sessions = await ChatHistoryService.loadSessions();
    final all = <Map<String, dynamic>>[];
    for (final s in sessions) {
      for (final m in s.messages) {
        all.add({
          'sessionId': s.id,
          'sessionTitle': s.title,
          'timestamp': s.timestamp.toIso8601String(),
          ...m,
        });
      }
    }
    all.sort((a, b) => (b['timestamp'] as String).compareTo(a['timestamp'] as String));
    return all;
  }

  static List<String> _tokenize(String text) {
    return text
        .split(RegExp(r'\W+'))
        .where((w) => w.length >= 3)
        .map((w) => w.toLowerCase())
        .toList();
  }

  static String _truncate(String text, int max) {
    if (text.length <= max) return text;
    return '${text.substring(0, max)}...';
  }
}

class _ScoredMessage {
  final double score;
  final String sessionId;
  final String sessionTitle;
  final DateTime timestamp;
  final String role;
  final String content;

  _ScoredMessage({
    required this.score,
    required this.sessionId,
    required this.sessionTitle,
    required this.timestamp,
    required this.role,
    required this.content,
  });
}

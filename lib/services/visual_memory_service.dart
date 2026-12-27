import 'dart:convert';
import 'dart:io';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Memória visual persistente: guarda screenshots + descrições da IA.
/// Usa o modelo multimodal (gemma4:31b via Ollama) para descrever imagens.
class VisualMemoryService {
  static final VisualMemoryService _instance = VisualMemoryService._internal();
  factory VisualMemoryService() => _instance;
  VisualMemoryService._internal();

  Directory? _memoryDir;

  Future<Directory> get memoryDir async {
    if (_memoryDir != null) return _memoryDir!;
    final docs = await getApplicationDocumentsDirectory();
    _memoryDir = Directory('${docs.path}/visual_memory');
    await _memoryDir!.create(recursive: true);
    return _memoryDir!;
  }

  /// Analisa um screenshot (Base64) com o modelo multimodal e devolve a descrição.
  ///
  /// [provider] - 'groq' (padrão, gratuito, 30 RPM) ou 'ollama' (se tiver modelo vision local)
  /// [model] - modelo a usar (ex: 'meta-llama/llama-4-scout-17b-16e-instruct' para Groq)
  Future<String?> describeScreenshot({
    required String screenshotBase64,
    required String apiKey,
    required String baseUrl,
    required String model,
    String provider = 'groq', // 'groq' | 'ollama'
    String? question,
  }) async {
    if (provider == 'groq') {
      return _describeWithGroq(
        screenshotBase64: screenshotBase64,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        question: question,
      );
    } else {
      return _describeWithOllama(
        screenshotBase64: screenshotBase64,
        apiKey: apiKey,
        baseUrl: baseUrl,
        model: model,
        question: question,
      );
    }
  }

  Future<String?> _describeWithGroq({
    required String screenshotBase64,
    required String apiKey,
    required String baseUrl,
    required String model,
    String? question,
  }) async {
    try {
      final prompt = '''
Analisa este screenshot de telemóvel e responde à pergunta do usuário.
Responde em português, de forma concisa (máx 4 frases).
Foca no que é relevante para a pergunta.
Pergunta: ${question ?? 'Descreve o que está na tela: app aberta, elementos visíveis principais, e o que se pode fazer aqui.'}
''';

      // Groq usa endpoint OpenAI-compatible
      final baseUrlClean = baseUrl.replaceAll(RegExp(r'/+$'), '');
      final url = '$baseUrlClean/openai/v1/chat/completions';
      
      final response = await http
          .post(
            Uri.parse(url),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $apiKey',
            },
            body: jsonEncode({
              'model': model,
              'messages': [
                {
                  'role': 'user',
                  'content': [
                    {'type': 'text', 'text': prompt},
                    {
                      'type': 'image_url',
                      'image_url': {
                        'url': 'data:image/jpeg;base64,$screenshotBase64',
                      },
                    },
                  ],
                },
              ],
              'max_tokens': 300,
              'temperature': 0.3,
            }),
          )
          .timeout(const Duration(seconds: 60));

      if (response.statusCode != 200) {
        developer.log(
          'Groq Vision erro ${response.statusCode}: ${response.body}',
          name: 'VisualMemory',
        );
        return null;
      }

      final data = jsonDecode(response.body);
      final content = data['choices']?[0]?['message']?['content'];
      return content is String ? content.trim() : null;
    } catch (e) {
      developer.log('Groq Vision erro: $e', name: 'VisualMemory');
      return null;
    }
  }

  Future<String?> _describeWithOllama({
    required String screenshotBase64,
    required String apiKey,
    required String baseUrl,
    required String model,
    String? question,
  }) async {
    // Mantido para compatibilidade, mas Ollama.com não suporta vision
    return null;
  }

  /// Guarda screenshot + descrição na memória visual. Devolve o id do registo.
  Future<String?> save({
    required String screenshotBase64,
    required String description,
    Map<String, dynamic>? extra,
  }) async {
    try {
      final dir = await memoryDir;
      final id = DateTime.now().millisecondsSinceEpoch.toString();
      // Guarda imagem
      final imgFile = File('${dir.path}/$id.jpg');
      await imgFile.writeAsBytes(base64Decode(screenshotBase64));
      // Guarda metadados + descrição
      final metaFile = File('${dir.path}/$id.json');
      await metaFile.writeAsString(jsonEncode({
        'id': id,
        'timestamp': DateTime.now().toIso8601String(),
        'description': description,
        ...?extra,
      }));
      return id;
    } catch (e) {
      developer.log('save visual falhou: $e', name: 'VisualMemory');
      return null;
    }
  }

  /// Lista as últimas memórias visuais (mais recentes primeiro).
  Future<List<Map<String, dynamic>>> list({int limit = 20}) async {
    try {
      final dir = await memoryDir;
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      final out = <Map<String, dynamic>>[];
      for (final f in files.take(limit)) {
        try {
          out.add(Map<String, dynamic>.from(jsonDecode(await f.readAsString())));
        } catch (_) {}
      }
      return out;
    } catch (_) {
      return [];
    }
  }

  /// Busca textual nas descrições visuais guardadas.
  Future<List<Map<String, dynamic>>> search(String query, {int limit = 5}) async {
    final all = await list(limit: 200);
    final q = query.toLowerCase();
    final scored = <Map<String, dynamic>>[];
    for (final m in all) {
      final desc = (m['description'] as String? ?? '').toLowerCase();
      if (desc.contains(q)) {
        scored.add(m);
      }
      if (scored.length >= limit) break;
    }
    return scored;
  }

  /// Apaga memórias mais antigas que [days] dias (chamar periodicamente).
  Future<void> pruneOld({int days = 30}) async {
    try {
      final dir = await memoryDir;
      final cutoff = DateTime.now().subtract(Duration(days: days));
      for (final f in dir.listSync().whereType<File>()) {
        final stat = await f.stat();
        if (stat.modified.isBefore(cutoff)) {
          await f.delete();
        }
      }
    } catch (_) {}
  }
}

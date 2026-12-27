import 'dart:convert';
import 'package:http/http.dart' as http;

/// Resultado individual de uma pesquisa web.
class WebSearchHit {
  final String title;
  final String url;
  final String snippet;

  WebSearchHit({required this.title, required this.url, required this.snippet});
}

/// Resultado formatado da pesquisa (texto pronto para context da IA).
class WebSearchResult {
  final String query;
  final List<WebSearchHit> hits;
  final bool success;
  final String error;

  WebSearchResult({
    required this.query,
    required this.hits,
    this.success = true,
    this.error = '',
  });

  WebSearchResult.failed(String query, String error)
      : query = query,
        hits = const [],
        success = false,
        error = error;

  bool get isEmpty => hits.isEmpty;

  /// Texto limpo para injetar no contexto da IA (mantém só o essencial).
  String toContextString() {
    if (!success) return 'ERRO na pesquisa web: $error';
    if (isEmpty) return 'Nenhum resultado encontrado para "$query".';

    final sb = StringBuffer();
    sb.writeln('Resultados de pesquisa web para "$query":');
    for (var i = 0; i < hits.length; i++) {
      final h = hits[i];
      sb.writeln('${i + 1}. ${h.title}');
      sb.writeln('   URL: ${h.url}');
      if (h.snippet.isNotEmpty) {
        sb.writeln('   ${h.snippet}');
      }
    }
    return sb.toString();
  }
}

/// Serviço de pesquisa web gratuito (sem chave de API).
///
/// Usa o endpoint HTML público do DuckDuckGo e extrai título/URL/resumo.
/// Ideal para pesquisa em segundo plano alimentada à IA sem custos.
class WebSearchService {
  static const String _ddgEndpoint = 'https://html.duckduckgo.com/html/';
  static const String _userAgent =
      'Mozilla/5.0 (Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/126.0 Safari/537.36 Mobile';

  static const int maxResults = 6;

  /// Faz uma pesquisa web e devolve os resultados estruturados.
  Future<WebSearchResult> search(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return WebSearchResult.failed(query, 'Consulta vazia.');
    }

    try {
      final response = await http
          .get(
            Uri.parse('$_ddgEndpoint?q=${Uri.encodeQueryComponent(trimmed)}'),
            headers: {'User-Agent': _userAgent},
          )
          .timeout(const Duration(seconds: 20));

      if (response.statusCode != 200) {
        return WebSearchResult.failed(
          trimmed,
          'DuckDuckGo retornou status ${response.statusCode}.',
        );
      }

      final html = response.body;
      final hits = _parseHtml(html);
      return WebSearchResult(query: trimmed, hits: hits);
    } catch (e) {
      return WebSearchResult.failed(trimmed, 'Falha de rede: $e');
    }
  }

  /// Extrai {title, url, snippet} do HTML do DuckDuckGo.
  List<WebSearchHit> _parseHtml(String html) {
    final hits = <WebSearchHit>[];

    // Cada resultado vive dentro de <div class="result result__...">.
    final resultBlocks = _splitBlocks(
      html,
      RegExp(r'<div\s+class="[^"]*result\b', caseSensitive: false),
      RegExp(r'</div>\s*</div>'),
    );

    for (final block in resultBlocks) {
      if (hits.length >= maxResults) break;

      final titleMatch = RegExp(
        r'class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>',
        caseSensitive: false,
      ).firstMatch(block);

      final snippetMatch = RegExp(
        r'class="[^"]*result__snippet[^"]*"[^>]*>(.*?)</a>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(block);

      if (titleMatch == null) continue;

      final rawHref = titleMatch.group(1) ?? '';
      final title = _stripTags(titleMatch.group(2) ?? '').trim();
      if (title.isEmpty) continue;

      final url = _decodeDdgUrl(rawHref);
      final snippet = snippetMatch != null
          ? _stripTags(snippetMatch.group(1) ?? '').trim()
          : '';

      hits.add(WebSearchHit(title: title, url: url, snippet: snippet));
    }

    return hits;
  }

  /// Divide o HTML em blocos de resultado usando aberturas/fechamentos.
  List<String> _splitBlocks(String html, RegExp open, RegExp close) {
    final blocks = <String>[];
    final matches = open.allMatches(html);
    for (final m in matches) {
      final searchStart = m.start;
      final next = open.matchAsPrefix(html, searchStart + 1);
      final nextStart = next != null ? next.start : -1;
      final end = nextStart != -1 ? nextStart : html.length;
      final window = html.substring(searchStart, end);
      final closeMatch = close.firstMatch(window);
      final endIdx = closeMatch != null
          ? closeMatch.start + closeMatch.group(0)!.length
          : window.length;
      final block = window.substring(0, endIdx > window.length ? window.length : endIdx);
      if (block.isNotEmpty) blocks.add(block);
    }
    return blocks;
  }

  /// Remove tags HTML e descodifica entidades.
  String _stripTags(String raw) {
    final noTags = raw.replaceAll(RegExp(r'<[^>]+>'), '');
    try {
      return const Utf8Decoder().convert(
        const AsciiCodec().encode(noTags),
      );
    } catch (_) {
      return noTags;
    }
  }

  /// DuckDuckGo redireciona via //duckduckgo.com/l/?uddg=<url>. Extrai a URL real.
  String _decodeDdgUrl(String href) {
    final raw = href.trim();
    final uddg = RegExp(r'uddg=([^&]+)').firstMatch(raw);
    if (uddg != null) {
      try {
        return Uri.decodeComponent(uddg.group(1)!);
      } catch (_) {
        return raw;
      }
    }
    if (raw.startsWith('//')) {
      return 'https:$raw';
    }
    return raw;
  }
}
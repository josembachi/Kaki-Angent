import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:shared_preferences/shared_preferences.dart';

/// Leitura do PRÓPRIO código da IA.
///
/// O projeto é empacotado no build num único asset JSON em
/// `assets/self_src.json` (ver `tools/bundle_self_src.py`). A IA pode listar
/// a árvore e ler qualquer ficheiro de si mesma — o seu "eu de código".
class SelfSourceService {
  SelfSourceService._();
  static final SelfSourceService instance = SelfSourceService._();

  static const String _assetKey = 'assets/self_src.json';
  static const int defaultMaxChars = 24000;

  bool _enabled = true;
  Map<String, String> _files = const {};

  bool get enabled => _enabled;

  int get totalFiles => _files.length;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _enabled = prefs.getBool('self_source_enabled') ?? true;
    try {
      final raw = await rootBundle.loadString(_assetKey);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final files = decoded['files'] as Map<String, dynamic>?;
      if (files != null) {
        _files = Map<String, String>.fromEntries(
          files.entries.map((e) => MapEntry(e.key, e.value as String)),
        );
      }
    } catch (_) {
      _files = const {};
    }
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('self_source_enabled', value);
  }

  /// Normaliza e valida um caminho relativo (sem `..`, sem escapes).
  String _clean(String path) {
    var p = path.replaceAll('\\', '/');
    while (p.startsWith('/')) {
      p = p.substring(1);
    }
    if (p.split('/').any((s) => s == '..')) return '';
    if (p.contains('\u0000')) return '';
    return p;
  }

  /// Listagem de um diretório virtual (ex.: "lib", "android/app").
  /// path vazio → raiz do projeto.
  Future<String> listTree(String path) async {
    if (_files.isEmpty) {
      return 'Árvore do próprio código indisponível (assets não empacotados? '
          'Corre tools/bundle_self_src.py antes do build).';
    }
    final clean = _clean(path);
    final base = clean.isEmpty ? '' : '$clean/';

    final under = _files.keys.where((p) {
      if (clean.isEmpty) return true;
      return p == clean || p.startsWith(base);
    }).toList();

    final children = <String>{};
    for (final r in under) {
      if (r == clean) continue;
      final rest = clean.isEmpty ? r : r.substring(base.length);
      final first = rest.split('/').first;
      if (first.isNotEmpty) children.add(first);
    }

    final sb = StringBuffer();
    final label = clean.isEmpty ? '/' : clean;
    sb.writeln('SELF SOURCE — $label  (${under.length} ficheiros)');
    if (children.isEmpty) {
      sb.writeln('(vazio)');
      return sb.toString();
    }

    final sorted = children.toList()..sort();
    for (final c in sorted) {
      final n = _files.keys
          .where((p) => p.startsWith('$base$c/'))
          .length;
      final isFolder = n > 0;
      final full = '$base$c';
      if (isFolder) {
        sb.writeln("- $c/  (dir, $n ficheiros)");
      } else {
        final size = _files[full]?.length;
        sb.writeln("- $c  (ficheiro, ${size ?? '?'} chars)");
      }
    }
    sb.writeln('Total no snapshot: ${_files.length} ficheiros.');
    return sb.toString();
  }

  /// Lê o conteúdo de um ficheiro do próprio código.
  Future<String> readFile(
    String path, {
    int offset = 0,
    int maxChars = defaultMaxChars,
  }) async {
    if (!_enabled) {
      return 'Leitura do próprio código está desativada nas definições.';
    }
    final clean = _clean(path);
    if (clean.isEmpty) {
      return 'Caminho inválido (não pode conter "..").';
    }
    final content = _files[clean];
    if (content == null) {
      return 'Não encontrei "$clean" no meu código. Usa list_source_tree para ver os ficheiros disponíveis.';
    }
    final start = offset > 0 ? offset.clamp(0, content.length) : 0;
    final end = (start + maxChars).clamp(start, content.length);
    final chunk = content.substring(start, end);
    final sb = StringBuffer();
    final total = content.length;
    final displayTotal = total > 999999 ? null : total;
    sb.writeln(
      '[self_src/$clean — ${displayTotal ?? '${total} chars'}, caracteres $start-${end - 1}]',
    );
    sb.write(chunk);
    if (end < content.length) {
      sb.writeln(
        '[... mais ${content.length - end} chars. Usa offset_chars=$end para continuar.]',
      );
    }
    return sb.toString();
  }
}
/// Converte texto para uma forma "falada" — sem símbolos, emojis ou markdown —
/// ideal para leitura por TTS/leitores de ecrã.
class SpeechFriendly {
  static final RegExp _urls = RegExp(
    r'https?://\S+|www\.\S+|<[^>]+>',
    caseSensitive: false,
  );
  static final RegExp _mdLinks = RegExp(r'\[([^\]]+)\]\([^)]*\)');
  static final RegExp _mdFences = RegExp(r'```|`');
  static final RegExp _mdMarkers = RegExp(r'[*_#]{1,6}');
  static final RegExp _whitespace = RegExp(r'\s+');
  static final RegExp _keepOnly = RegExp(
    r'''[^A-Za-z0-9\s.,!?;:'"()\-À-ÿ]''',
  );

  static String toSpeechFriendly(String input) {
    if (input.isEmpty) return input;

    var s = input;
    // Remove URLs e tags HTML.
    s = s.replaceAll(_urls, '');
    // Links markdown [texto](url) → texto.
    s = s.replaceAllMapped(_mdLinks, (m) => m[1] ?? '');
    // Fences e marcadores de markdown.
    s = s.replaceAll(_mdFences, '');
    s = s.replaceAll(_mdMarkers, '');
    // Expande símbolos comuns para palavras faladas.
    s = s.replaceAll('&', ' e ');
    s = s.replaceAll('%', ' por cento ');
    s = s.replaceAll('/', ' barra ');
    s = s.replaceAll('@', ' arroba ');
    s = s.replaceAll('+', ' mais ');
    s = s.replaceAll('=', ' igual a ');
    // Remove todos os restantes símbolos/emojis (mantém letras, números e
    // pontuação básica).
    s = s.replaceAll(_keepOnly, '');
    // Normaliza espaços extras.
    s = s.replaceAll(_whitespace, ' ').trim();
    return s;
  }
}
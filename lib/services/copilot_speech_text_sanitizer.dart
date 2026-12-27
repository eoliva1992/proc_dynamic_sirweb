/// Limpiador y segmentador de texto Markdown pensado para síntesis de voz (TTS).
///
/// Convierte respuestas técnicas de Copilot (con encabezados, negritas,
/// bloques de código SQL/PLSQL, tablas Markdown y bloques internos de protocolo)
/// en prosa natural lista para leer en voz alta.
class CopilotSpeechTextSanitizer {
  const CopilotSpeechTextSanitizer._();

  static final RegExp _fencedBlockRegex = RegExp(
    r'```([a-zA-Z0-9_+-]*)\s*\n([\s\S]*?)```',
    multiLine: true,
  );
  static final RegExp _imageRegex = RegExp(r'!\[([^\]]*)\]\([^)]*\)');
  static final RegExp _linkRegex = RegExp(r'\[([^\]]+)\]\([^)]*\)');
  static final RegExp _headingRegex = RegExp(
    r'^\s{0,3}#{1,6}\s+',
    multiLine: true,
  );
  static final RegExp _blockquoteRegex = RegExp(
    r'^\s{0,3}>\s?',
    multiLine: true,
  );
  static final RegExp _hrRegex = RegExp(
    r'^\s*(?:[-*_]\s*){3,}$',
    multiLine: true,
  );
  static final RegExp _bulletRegex = RegExp(
    r'^\s*(?:[-*+]|\d+[.)])\s+',
    multiLine: true,
  );
  static final RegExp _inlineCodeRegex = RegExp(r'`([^`]+)`');
  static final RegExp _boldItalicRegex = RegExp(r'\*{1,3}([^*]+)\*{1,3}');
  static final RegExp _underscoreEmphasisRegex = RegExp(
    r'(?<!\w)_{1,3}([^_]+)_{1,3}(?!\w)',
  );
  static final RegExp _strikeRegex = RegExp(r'~~([^~]+)~~');
  static final RegExp _htmlTagRegex = RegExp(r'<[^>]+>');
  static final RegExp _urlRegex = RegExp(r'https?://\S+');
  static final RegExp _tableSeparatorRegex = RegExp(
    r'^\s*\|?\s*:?-{2,}:?\s*(?:\|\s*:?-{2,}:?\s*)+\|?\s*$',
  );

  /// Limpia [markdown] para obtener texto natural apto para lectura por voz.
  ///
  /// - Omite bloques internos `copilot-ask-question` y `copilot-enable-tools`.
  /// - Reemplaza bloques de código cercados por un aviso breve.
  /// - Resume tablas extensas (> 2 filas de datos) para no saturar la escucha.
  static String sanitize(String markdown) {
    if (markdown.trim().isEmpty) return '';

    var text = markdown.replaceAll('\r\n', '\n');

    // 1. Reemplazar bloques cercados (código y bloques internos de protocolo).
    text = text.replaceAllMapped(_fencedBlockRegex, (m) {
      final lang = (m.group(1) ?? '').trim().toLowerCase();
      if (lang == 'copilot-ask-question' || lang == 'copilot-enable-tools') {
        return '';
      }
      final body = (m.group(2) ?? '').trim();
      if (body.isEmpty) return '';
      final label = _friendlyLanguageName(lang);
      return label == null
          ? '\nBloque de código omitido.\n'
          : '\nBloque de código $label omitido.\n';
    });

    // 2. Procesar tablas Markdown GFM.
    text = _processMarkdownTables(text);

    // 3. Limpiar sintaxis Markdown inline y de bloque.
    text = text
        .replaceAll(_imageRegex, '')
        .replaceAllMapped(_linkRegex, (m) => m.group(1) ?? '')
        .replaceAll(_hrRegex, '\n')
        .replaceAll(_headingRegex, '')
        .replaceAll(_blockquoteRegex, '')
        .replaceAll(_bulletRegex, '')
        .replaceAllMapped(_inlineCodeRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_boldItalicRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_underscoreEmphasisRegex, (m) => m.group(1) ?? '')
        .replaceAllMapped(_strikeRegex, (m) => m.group(1) ?? '')
        .replaceAll(_htmlTagRegex, ' ')
        .replaceAll(_urlRegex, 'enlace');

    // 4. Normalizar espacios y saltos de línea para pausas naturales.
    final lines = text
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'[ \t]+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);

    return lines.join('\n').trim();
  }

  /// Divide [text] en fragmentos de hasta [maxChunkChars] caracteres respetando
  /// límites de párrafo y oración para reducir la latencia al primer audio.
  static List<String> splitIntoChunks(String text, {int maxChunkChars = 420}) {
    final cleaned = text.trim();
    if (cleaned.isEmpty) return const <String>[];
    if (cleaned.length <= maxChunkChars) return <String>[cleaned];

    final chunks = <String>[];
    final paragraphs = cleaned
        .split('\n')
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty);

    final current = StringBuffer();

    void flushCurrent() {
      final value = current.toString().trim();
      if (value.isNotEmpty) {
        chunks.add(value);
      }
      current.clear();
    }

    for (final paragraph in paragraphs) {
      if (paragraph.length <= maxChunkChars) {
        final candidateLen = current.isEmpty
            ? paragraph.length
            : current.length + 1 + paragraph.length;
        if (candidateLen <= maxChunkChars) {
          if (current.isNotEmpty) current.write(' ');
          current.write(paragraph);
        } else {
          flushCurrent();
          current.write(paragraph);
        }
        continue;
      }

      // Párrafo largo: dividir por oraciones.
      final sentences = paragraph
          .split(RegExp(r'(?<=[.!?…])\s+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty);

      for (final sentence in sentences) {
        if (sentence.length <= maxChunkChars) {
          final candidateLen = current.isEmpty
              ? sentence.length
              : current.length + 1 + sentence.length;
          if (candidateLen <= maxChunkChars) {
            if (current.isNotEmpty) current.write(' ');
            current.write(sentence);
          } else {
            flushCurrent();
            current.write(sentence);
          }
        } else {
          // Oración muy larga sin puntuación: partir por palabras.
          flushCurrent();
          final words = sentence.split(RegExp(r'\s+'));
          for (final word in words) {
            final candidateLen = current.isEmpty
                ? word.length
                : current.length + 1 + word.length;
            if (candidateLen > maxChunkChars && current.isNotEmpty) {
              flushCurrent();
            }
            if (current.isNotEmpty) current.write(' ');
            current.write(word);
          }
          flushCurrent();
        }
      }
    }

    flushCurrent();
    return List<String>.unmodifiable(chunks);
  }

  static String? _friendlyLanguageName(String lang) {
    return switch (lang) {
      'sql' || 'plsql' || 'oracle' => 'SQL',
      'dart' => 'Dart',
      'json' => 'JSON',
      'yaml' || 'yml' => 'YAML',
      'xml' => 'XML',
      'html' => 'HTML',
      'js' || 'javascript' => 'JavaScript',
      'ts' || 'typescript' => 'TypeScript',
      'cs' || 'csharp' => 'C Sharp',
      'ps1' || 'powershell' => 'PowerShell',
      'bash' || 'sh' || 'shell' => 'de consola',
      _ => null,
    };
  }

  static String _processMarkdownTables(String input) {
    final lines = input.split('\n');
    final out = <String>[];
    var i = 0;

    while (i < lines.length) {
      if (i + 1 < lines.length &&
          lines[i].contains('|') &&
          _tableSeparatorRegex.hasMatch(lines[i + 1])) {
        final headerCells = _splitTableRow(lines[i]);
        final dataRows = <List<String>>[];
        var j = i + 2;
        while (j < lines.length &&
            lines[j].trim().isNotEmpty &&
            lines[j].contains('|')) {
          dataRows.add(_splitTableRow(lines[j]));
          j++;
        }

        if (dataRows.length > 2) {
          out.add('Tabla con ${dataRows.length} filas omitida.');
        } else if (dataRows.isNotEmpty) {
          for (final row in dataRows) {
            final pairs = <String>[];
            for (var c = 0; c < row.length; c++) {
              final value = row[c];
              if (value.isEmpty) continue;
              final header = c < headerCells.length ? headerCells[c] : '';
              pairs.add(header.isNotEmpty ? '$header: $value' : value);
            }
            if (pairs.isNotEmpty) {
              out.add('${pairs.join(', ')}.');
            }
          }
        }
        i = j;
        continue;
      }

      out.add(lines[i]);
      i++;
    }

    return out.join('\n');
  }

  static List<String> _splitTableRow(String line) {
    var trimmed = line.trim();
    if (trimmed.startsWith('|')) trimmed = trimmed.substring(1);
    if (trimmed.endsWith('|')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed.split('|').map((c) => c.trim()).toList(growable: false);
  }
}

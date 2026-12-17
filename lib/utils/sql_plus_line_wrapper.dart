/// Utilidades de formateo para evitar superar los límites de longitud de línea
/// de SQL*Plus:
/// - `SP2-0027`: Input is too long (> 4999 characters) - line ignored
/// - `SP2-0341`: line overflow during variable substitution (> 3000 characters)
library;

/// Longitud máxima segura por línea en scripts destinados a SQL*Plus.
/// Mantiene un margen holgado por debajo del límite de 3000 chars (`SP2-0341`).
const int kSqlPlusSafeMaxLineLength = 1800;

/// Longitud máxima segura (en caracteres ya escapados) por trozo `TO_CLOB('...')`
/// para evitar tanto `ORA-01704` (literal > 4000 bytes) como `SP2-0341` / `SP2-0027`.
const int kSqlPlusSafeClobChunkSize = 1500;

/// Devuelve la longitud de la última línea de [text].
int sqlLastLineLength(String text) {
  final idx = text.lastIndexOf('\n');
  return idx == -1 ? text.length : text.length - idx - 1;
}

/// Une [items] con [separator], insertando un salto de línea + [indent]
/// únicamente cuando agregar el siguiente elemento haría superar [maxLineLength].
///
/// Para tablas con pocas columnas mantiene la salida en una sola línea.
String joinSqlItemsWrapped(
  Iterable<String> items, {
  int maxLineLength = kSqlPlusSafeMaxLineLength,
  String separator = ', ',
  String indent = '    ',
  int firstLinePrefixLength = 0,
}) {
  final buf = StringBuffer();
  var currentLen = firstLinePrefixLength;
  var first = true;
  final sepTrimmed = separator.trimRight();

  for (final item in items) {
    final firstNl = item.indexOf('\n');
    final itemFirstLineLen = firstNl == -1 ? item.length : firstNl;

    if (first) {
      if (firstLinePrefixLength > indent.length &&
          firstLinePrefixLength + itemFirstLineLen > maxLineLength) {
        buf.write('\n$indent$item');
        currentLen = firstNl == -1
            ? indent.length + item.length
            : sqlLastLineLength(item);
      } else {
        buf.write(item);
        currentLen = firstNl == -1
            ? firstLinePrefixLength + item.length
            : sqlLastLineLength(item);
      }
      first = false;
      continue;
    }

    if (currentLen + separator.length + itemFirstLineLen > maxLineLength) {
      buf.write('$sepTrimmed\n$indent$item');
      currentLen = firstNl == -1
          ? indent.length + item.length
          : sqlLastLineLength(item);
    } else {
      buf.write('$separator$item');
      currentLen = firstNl == -1
          ? currentLen + separator.length + item.length
          : sqlLastLineLength(item);
    }
  }

  return buf.toString();
}

/// Formatea una cadena para SQL/SQL*Plus.
///
/// Si la cadena (ya escapada con `''`) supera [chunkSize], la divide en trozos
/// `TO_CLOB('...')` cuya longitud escapada nunca excede [chunkSize], unidos en
/// líneas separadas con `||` para evitar `ORA-01704`, `SP2-0027` y `SP2-0341`.
String formatSqlStringOrClobWrapped(
  String str, {
  bool isClob = false,
  int chunkSize = kSqlPlusSafeClobChunkSize,
  String indent = '    ',
}) {
  final effectiveChunk = chunkSize < 2 ? 2 : chunkSize;
  final escapedAll = str.replaceAll("'", "''");

  if (escapedAll.length <= effectiveChunk) {
    return isClob ? "TO_CLOB('$escapedAll')" : "'$escapedAll'";
  }

  final parts = <String>[];
  final chunkBuf = StringBuffer();
  var escapedLen = 0;

  for (var i = 0; i < str.length; i++) {
    final ch = str[i];
    final addLen = ch == "'" ? 2 : 1;
    if (escapedLen > 0 && escapedLen + addLen > effectiveChunk) {
      parts.add("TO_CLOB('${chunkBuf.toString()}')");
      chunkBuf.clear();
      escapedLen = 0;
    }
    chunkBuf.write(ch == "'" ? "''" : ch);
    escapedLen += addLen;
  }

  if (chunkBuf.isNotEmpty) {
    parts.add("TO_CLOB('${chunkBuf.toString()}')");
  }

  return parts.join('\n$indent|| ');
}

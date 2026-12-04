/// Resolución de ubicaciones de error (línea y columna absolutas en el editor)
/// para sentencias PL/SQL, DML, DDL y consultas SQL ejecutadas en el Ejecutor SQL.
library;

import '../models/sql_execution.dart';

final _reOra06550 = RegExp(
  r'ORA-06550:\s*(?:line|l[íi]nea)\s*(\d+)\s*,\s*(?:column|col(?:umna)?)\s*(\d+)\s*:?\s*(.*)',
  caseSensitive: false,
);

final _reSlashLineCol = RegExp(
  r'^\s*(\d+)\s*/\s*(\d+)\s+(.+)$',
  multiLine: true,
);

/// En bloques PL/SQL anónimos, Oracle reporta errores de ejecución con:
/// `ORA-06512: at line 6` o `ORA-06512: en línea 6` (sin nombre de paquete/procedimiento entre comillas).
final _reOra06512Anon = RegExp(
  r'ORA-06512:\s*(?:at|en)\s+(?:line|l[íi]nea)\s+(\d+)\b',
  caseSensitive: false,
);

final _reGenericLineCol = RegExp(
  r'\b(?:at\s+)?(?:line|l[íi]nea)\s+(\d+)(?:[,\s]+(?:col(?:umn)?|columna|position|posici[óo]n)\s+(\d+))?\b',
  caseSensitive: false,
);

/// Convierte una posición relativa (1-based) dentro de `stmt` a coordenadas
/// absolutas (1-based) dentro del documento del editor.
({int line, int column}) mapRelativeToDocumentPosition(
  SqlStatement stmt, {
  required int relativeLine,
  required int relativeColumn,
}) {
  final relLine = relativeLine > 0 ? relativeLine : 1;
  final relCol = relativeColumn > 0 ? relativeColumn : 1;
  final docLine = stmt.startLine + relLine; // stmt.startLine es 0-based
  final docCol = relLine == 1
      ? ((stmt.startColumn > 0 ? stmt.startColumn : 1) - 1) + relCol
      : relCol;
  return (line: docLine, column: docCol);
}

/// Convierte un offset de caracteres (0-based) dentro de [sql] en línea y
/// columna relativas (ambas 1-based).
({int line, int column}) offsetToRelativeLineColumn(String sql, int offset) {
  if (sql.isEmpty || offset <= 0) return (line: 1, column: 1);
  final clamped = offset.clamp(0, sql.length);
  var line = 1;
  var col = 1;
  for (var i = 0; i < clamped; i++) {
    if (sql.codeUnitAt(i) == 0x0A) {
      line++;
      col = 1;
    } else if (sql.codeUnitAt(i) != 0x0D) {
      col++;
    }
  }
  return (line: line, column: col);
}

/// Resuelve errores de compilación DDL (`List<SqlDdlError>`) a posiciones
/// absolutas (1-based) dentro del documento.
List<SqlResolvedError> resolveDdlCompilationErrors(
  SqlStatement stmt,
  List<SqlDdlError> errors,
) {
  if (errors.isEmpty) return const [];
  final resolved = <SqlResolvedError>[];
  for (final err in errors) {
    var relLine = err.line;
    var relCol = err.position;
    final text = (err.text != null && err.text!.trim().isNotEmpty)
        ? err.text!.trim()
        : 'Error de compilación en Oracle';

    // Si un SqlDdlError vino sin línea explícita, intentamos extraerla de su texto.
    if (relLine == null || relLine <= 0) {
      final parsedFromText = _extractRelativeLocationsFromMessage(text);
      if (parsedFromText.isNotEmpty) {
        relLine = parsedFromText.first.line;
        relCol ??= parsedFromText.first.column;
      }
    }

    final mapped = mapRelativeToDocumentPosition(
      stmt,
      relativeLine: relLine ?? 1,
      relativeColumn: relCol ?? 1,
    );
    resolved.add(
      SqlResolvedError(line: mapped.line, column: mapped.column, message: text),
    );
  }
  return resolved;
}

/// Resuelve cualquier excepción o error ocurrido al ejecutar [stmt] (PL/SQL,
/// DML, DDL, SELECT o EXPLAIN PLAN) a una o más ubicaciones absolutas en el
/// documento del editor.
///
/// Siempre retorna al menos un [SqlResolvedError]: si Oracle/backend no indicó
/// línea ni offset específico (ej. `ORA-00942` en un DML), apunta al inicio
/// exacto de [stmt] dentro del script.
List<SqlResolvedError> resolveStatementExecutionErrors(
  SqlStatement stmt,
  Object error, {
  String? executedSql,
}) {
  final sqlForOffset = executedSql ?? stmt.text;

  if (error is SqlStatementExecutionException) {
    if (error.errors.isNotEmpty) {
      return resolveDdlCompilationErrors(stmt, error.errors);
    }
    if (error.line != null && error.line! > 0) {
      final mapped = mapRelativeToDocumentPosition(
        stmt,
        relativeLine: error.line!,
        relativeColumn: error.column ?? 1,
      );
      return [
        SqlResolvedError(
          line: mapped.line,
          column: mapped.column,
          message: _cleanMessage(error.message),
        ),
      ];
    }
    if (error.errorOffset != null && error.errorOffset! >= 0) {
      final rel = offsetToRelativeLineColumn(sqlForOffset, error.errorOffset!);
      final mapped = mapRelativeToDocumentPosition(
        stmt,
        relativeLine: rel.line,
        relativeColumn: rel.column,
      );
      return [
        SqlResolvedError(
          line: mapped.line,
          column: mapped.column,
          message: _cleanMessage(error.message),
        ),
      ];
    }
  }

  final rawMessage = _cleanMessage(error.toString());
  final extracted = _extractRelativeLocationsFromMessage(rawMessage);
  if (extracted.isNotEmpty) {
    return [
      for (final item in extracted)
        () {
          final mapped = mapRelativeToDocumentPosition(
            stmt,
            relativeLine: item.line,
            relativeColumn: item.column,
          );
          return SqlResolvedError(
            line: mapped.line,
            column: mapped.column,
            message: item.message,
          );
        }(),
    ];
  }

  final fallback = mapRelativeToDocumentPosition(
    stmt,
    relativeLine: 1,
    relativeColumn: 1,
  );
  return [
    SqlResolvedError(
      line: fallback.line,
      column: fallback.column,
      message: rawMessage.isNotEmpty ? rawMessage : 'Error de ejecución SQL',
    ),
  ];
}

String _cleanMessage(String msg) =>
    msg.replaceFirst(RegExp(r'^Exception:\s*'), '').trim();

List<({int line, int column, String message})>
_extractRelativeLocationsFromMessage(String message) {
  if (message.trim().isEmpty) return const [];

  // 1. Errores de compilación/sintaxis PL/SQL: "ORA-06550: line X, column Y:\nPLS-..."
  final ora6550Matches = _reOra06550.allMatches(message).toList();
  if (ora6550Matches.isNotEmpty) {
    final lines = message.split('\n');
    final results = <({int line, int column, String message})>[];
    for (var i = 0; i < lines.length; i++) {
      final m = _reOra06550.firstMatch(lines[i]);
      if (m == null) continue;
      final ln = int.tryParse(m.group(1)!) ?? 1;
      final col = int.tryParse(m.group(2)!) ?? 1;
      final inlineRest = (m.group(3) ?? '').trim();
      var detail = inlineRest;
      if (detail.isEmpty && i + 1 < lines.length) {
        final nextLine = lines[i + 1].trim();
        if (!_reOra06550.hasMatch(nextLine)) {
          detail = nextLine;
        }
      }
      // Ignorar líneas secundarias genéricas "PL/SQL: Statement ignored" si ya
      // se capturó el error raíz en la misma línea o anterior, salvo que sea el único.
      results.add((
        line: ln,
        column: col,
        message: detail.isNotEmpty ? detail : lines[i].trim(),
      ));
    }
    final primary = results
        .where((r) => !r.message.toUpperCase().contains('STATEMENT IGNORED'))
        .toList();
    return primary.isNotEmpty ? primary : results;
  }

  // 2. Formato tabular "LINE/COL  PLS-00103: ..."
  final slashMatches = _reSlashLineCol.allMatches(message).toList();
  if (slashMatches.isNotEmpty) {
    final results = <({int line, int column, String message})>[];
    for (final m in slashMatches) {
      final detail = m.group(3)!.trim();
      results.add((
        line: int.tryParse(m.group(1)!) ?? 1,
        column: int.tryParse(m.group(2)!) ?? 1,
        message: detail,
      ));
    }
    final primary = results
        .where((r) => !r.message.toUpperCase().contains('STATEMENT IGNORED'))
        .toList();
    return primary.isNotEmpty ? primary : results;
  }

  // 3. Errores runtime en bloque PL/SQL anónimo: "ORA-01476: ...\nORA-06512: at line 6"
  //    En un stack trace de Oracle, el ÚLTIMO `ORA-06512: at line N` sin nombre de objeto
  //    corresponde a la línea del bloque anónimo invocado desde el editor.
  final anonMatches = _reOra06512Anon.allMatches(message).toList();
  if (anonMatches.isNotEmpty) {
    final outerAnon = anonMatches.last;
    final ln = int.tryParse(outerAnon.group(1)!) ?? 1;
    final firstLine = message.split('\n').first.trim();
    return [
      (
        line: ln,
        column: 1,
        message: firstLine.isNotEmpty ? firstLine : message,
      ),
    ];
  }

  // 4. Patrón genérico "... at line N, column M" (evitando referencias a paquetes externos `"SCHEMA.OBJ", line N`)
  for (final lineText in message.split('\n')) {
    if (lineText.contains('"') &&
        RegExp(
          r'"[^"]+"\s*,\s*(?:line|l[íi]nea)\s+\d+',
          caseSensitive: false,
        ).hasMatch(lineText)) {
      continue;
    }
    final m = _reGenericLineCol.firstMatch(lineText);
    if (m != null) {
      final ln = int.tryParse(m.group(1)!) ?? 1;
      final col = int.tryParse(m.group(2) ?? '') ?? 1;
      return [
        (line: ln, column: col, message: message.split('\n').first.trim()),
      ];
    }
  }

  return const [];
}

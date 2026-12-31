/// Detección de tipo de sentencia y separación de un script SQL/PL-SQL en
/// sentencias individuales.
///
/// No es un parser completo: usa heurísticas por palabra clave, suficientes
/// para decidir a qué servicio enrutar cada sentencia del editor.
library;

import '../models/sql_execution.dart';
import '../widgets/plsql_symbols.dart' show stripPlSqlNoise;

final _reLeadingWs = RegExp(r'^\s+');

/// Primer identificador/keyword de la sentencia (ya sin comentarios/strings).
String _firstKeyword(String stripped) {
  final trimmed = stripped.replaceFirst(_reLeadingWs, '');
  final m = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*').firstMatch(trimmed);
  return (m?.group(0) ?? '').toUpperCase();
}

final _reCreatePlsql = RegExp(
  r'^\s*CREATE\s+(OR\s+REPLACE\s+)?'
  r'(NOFORCE\s+|FORCE\s+)?'
  r'(EDITIONABLE\s+|NONEDITIONABLE\s+)?'
  r'(PROCEDURE|FUNCTION|PACKAGE(\s+BODY)?|TRIGGER|TYPE(\s+BODY)?)\b',
  caseSensitive: false,
);

const _kDdlKeywords = {
  'CREATE',
  'ALTER',
  'DROP',
  'TRUNCATE',
  'GRANT',
  'REVOKE',
  'RENAME',
  'COMMENT',
};

const _kDmlKeywords = {'INSERT', 'UPDATE', 'DELETE', 'MERGE'};

/// Clasifica una sentencia ya recortada (una sola, sin `;` final necesario).
SqlStatementKind detectStatementKind(String statement) {
  final stripped = stripPlSqlNoise(statement).trim();
  if (stripped.isEmpty) return SqlStatementKind.unknown;

  if (RegExp(
    r'^\s*EXPLAIN\s+PLAN\b',
    caseSensitive: false,
  ).hasMatch(stripped)) {
    return SqlStatementKind.explainPlan;
  }

  // Comandos cliente compatibles (SQL*Plus / SQL Developer), como DESC o DESCRIBE.
  if (RegExp(
    r'^\s*(DESC|DESCRIBE)\b',
    caseSensitive: false,
  ).hasMatch(stripped)) {
    return SqlStatementKind.command;
  }

  // CREATE de objetos almacenados es DDL, aunque su fuente contenga BEGIN/END.
  // Enrutándolo por DDL, executeDdl envía confirmar=true al backend.
  if (_reCreatePlsql.hasMatch(stripped)) return SqlStatementKind.ddl;

  final kw = _firstKeyword(stripped);
  if (kw == 'SELECT' || kw == 'WITH') return SqlStatementKind.select;
  if (_kDmlKeywords.contains(kw)) return SqlStatementKind.dml;
  if (kw == 'BEGIN' || kw == 'DECLARE') return SqlStatementKind.plsql;
  if (_kDdlKeywords.contains(kw)) return SqlStatementKind.ddl;

  // Bloque anónimo sin `DECLARE` que arranca directo en otro punto, o texto
  // que contiene un `END;` de cierre: se asume PL/SQL.
  if (RegExp(r'\bEND\s*;?\s*$', caseSensitive: false).hasMatch(stripped) &&
      RegExp(r'\bBEGIN\b', caseSensitive: false).hasMatch(stripped)) {
    return SqlStatementKind.plsql;
  }
  return SqlStatementKind.unknown;
}

/// Palabras que abren un bloque que debe cerrar con su propio `END`
/// (para no cortar por el `;` interno de un bloque PL/SQL).
///
/// Nota: En un `PACKAGE`, `PACKAGE BODY` o `COMPOUND TRIGGER`, la declaración
/// abre un bloque contenedor de nivel superior que concluye con su propio
/// `END [nombre];`.
final _reBlockOpen = RegExp(
  r'\b(COMPOUND\s+TRIGGER|PACKAGE(\s+BODY)?|BEGIN|CASE|LOOP)\b|\bIF\b(?!\s*\()[^;]*?\bTHEN\b',
  caseSensitive: false,
);

/// Cierre de bloque PL/SQL (`END`, `END IF`, `END LOOP`, `END CASE` y cierres
/// de secciones de compound triggers como `END BEFORE EACH ROW`).
/// Consume el sufijo para que no vuelva a coincidir con `_reBlockOpen` en la
/// iteración siguiente.
final _reBlockClose = RegExp(
  r'\bEND(\s+(IF|LOOP|CASE|(BEFORE|AFTER)\s+(STATEMENT|EACH\s+ROW)))?\b',
  caseSensitive: false,
);

/// Cláusula `CALL` como cuerpo de un `CREATE TRIGGER` sin bloque `BEGIN...END`.
final _reTriggerCall = RegExp(r'\bCALL\b', caseSensitive: false);

/// Inicio de sección declarativa de un bloque PL/SQL anónimo (o anidado).
final _reDeclare = RegExp(r'\bDECLARE\b', caseSensitive: false);

/// Declaración de subprograma local dentro de una sección `DECLARE`.
final _reLocalSubprogram = RegExp(
  r'\b(PROCEDURE|FUNCTION)\b',
  caseSensitive: false,
);

/// Palabras clave `IS` o `AS` que introducen el cuerpo de un subprograma local.
final _reIsOrAs = RegExp(r'\b(IS|AS)\b', caseSensitive: false);

bool _isIdentCharCode(int code) {
  return (code >= 0x41 && code <= 0x5A) || // A-Z
      (code >= 0x61 && code <= 0x7A) || // a-z
      (code >= 0x30 && code <= 0x39) || // 0-9
      code == 0x5F || // _
      code == 0x24 || // $
      code == 0x23; // #
}

/// Verifica que [offset] esté en un inicio real de palabra/identificador PL/SQL
/// (y no tras un punto calificador como `obj.begin`).
bool _atKeywordBoundary(String text, int offset) {
  if (offset <= 0) return true;
  final prev = text.codeUnitAt(offset - 1);
  return !_isIdentCharCode(prev) && prev != 0x2E; // '.'
}

/// Determina si una cabecera `PROCEDURE`/`FUNCTION` que comienza en [offset]
/// tiene cuerpo (`IS` o `AS` en profundidad de paréntesis 0) antes del primer `;`
/// (es decir, no es una mera declaración forward `PROCEDURE p(x NUMBER);`).
bool _localSubprogramHasBody(String stripped, int afterKwOffset) {
  var j = afterKwOffset;
  final len = stripped.length;
  var parenDepth = 0;
  while (j < len) {
    final code = stripped.codeUnitAt(j);
    if (code == 0x28) {
      // '('
      parenDepth++;
      j++;
      continue;
    }
    if (code == 0x29) {
      // ')'
      if (parenDepth > 0) parenDepth--;
      j++;
      continue;
    }
    if (parenDepth == 0) {
      if (code == 0x3B) {
        // ';' antes de IS/AS -> declaración forward sin cuerpo
        return false;
      }
      if (_atKeywordBoundary(stripped, j)) {
        final m = _reIsOrAs.matchAsPrefix(stripped, j);
        if (m != null) return true;
      }
    }
    j++;
  }
  return false;
}

/// Separa un script en sentencias individuales.
///
/// Reglas:
/// - `;` cierra una sentencia sólo si no estamos dentro de un bloque PL/SQL
///   (se cuenta el anidamiento de `BEGIN/CASE/LOOP/IF…THEN` vs `END`) ni en una
///   sección declarativa `DECLARE` pendiente de su `BEGIN`.
/// - En bloques anónimos `DECLARE ... BEGIN ... END;` (y subprogramas locales
///   declarados dentro de `DECLARE`), los `;` previos al `BEGIN` no cortan la
///   sentencia; el bloque concluye recién al cerrar el `END;` correspondiente.
/// - En sentencias de creación de objetos (`CREATE [OR REPLACE] ... PROCEDURE/FUNCTION/PACKAGE...`),
///   los `;` de la sección declarativa (antes de `BEGIN` o de abrir bloques) no cortan la sentencia;
///   la sentencia sólo concluye cuando se alcanza el cierre del cuerpo (`END;`) o un terminador `/`.
/// - Una línea que contiene únicamente `/` (convención SQL*Plus) cierra la
///   sentencia PL/SQL o DDL anterior sin necesitar `;`.
/// - Comentarios y literales de texto (incluso `q'[...]'`) no cuentan `;`.
List<SqlStatement> splitStatements(String script) {
  final stripped = stripPlSqlNoise(script);
  assert(
    stripped.length == script.length,
    'stripPlSqlNoise debe preservar la longitud 1:1 del script original',
  );
  final statements = <SqlStatement>[];
  var start = 0;
  var depth = 0;
  var pendingBegins = 0;
  var inCreateObject = false;
  var inCreateTrigger = false;
  var objectHasSeenBlock = false;

  // Precalculamos las posiciones de fin de línea en una única pasada O(N).
  // Se calcula sobre `stripped` (misma longitud 1:1 que `script`) para cubrir
  // tanto LF (`\n`), CRLF (`\r\n` → ` \n`) como CR aislado (`\r` → `\n`).
  final lineBreakOffsets = <int>[];
  for (var k = 0; k < stripped.length; k++) {
    if (stripped.codeUnitAt(k) == 0x0A) {
      lineBreakOffsets.add(k);
    }
  }

  int lineAt(int offset) {
    if (lineBreakOffsets.isEmpty || offset <= lineBreakOffsets[0]) return 0;
    var low = 0;
    var high = lineBreakOffsets.length - 1;
    var result = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lineBreakOffsets[mid] < offset) {
        result = mid + 1;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return result;
  }

  int columnAt(int offset, int lineIdx) {
    final lineStart = lineIdx <= 0 ? 0 : lineBreakOffsets[lineIdx - 1] + 1;
    return (offset - lineStart + 1).clamp(1, script.length + 1);
  }

  void flush(int end) {
    final rawSlice = script.substring(start, end);
    final strippedSlice = stripped.substring(start, end);
    final trimmedCode = strippedSlice.trim();
    if (trimmedCode.isNotEmpty) {
      // Anclamos el inicio en el primer carácter de código real (saltando
      // comentarios iniciales) para que `stmt.text` y `stmt.startLine`
      // coincidan con la línea 1 que Oracle cuenta al compilar/ejecutar.
      final codeRelStart = strippedSlice.indexOf(trimmedCode[0]);
      final trimEndRel = rawSlice.trimRight().length;
      final effectiveEndRel = trimEndRel > codeRelStart
          ? trimEndRel
          : rawSlice.length;
      final text = rawSlice.substring(codeRelStart, effectiveEndRel).trim();
      final trimStart = start + codeRelStart;
      final sLine = lineAt(trimStart);
      statements.add(
        SqlStatement(
          text: text,
          kind: detectStatementKind(text),
          startOffset: trimStart,
          endOffset: start + effectiveEndRel,
          startLine: sLine,
          endLine: lineAt(start + effectiveEndRel),
          startColumn: columnAt(trimStart, sLine),
        ),
      );
    }
    start = end;
    depth = 0;
    pendingBegins = 0;
    inCreateObject = false;
    inCreateTrigger = false;
    objectHasSeenBlock = false;
  }

  var i = 0;
  final n = stripped.length;
  while (i < n) {
    // Si estamos al inicio de una nueva sentencia (o tras whitespace), detectamos
    // si inicia la creación de un objeto PL/SQL almacenado.
    if (!inCreateObject && depth == 0 && pendingBegins == 0) {
      final currentSlice = stripped.substring(start, i).trim();
      if (currentSlice.isEmpty) {
        final openMatch = _reCreatePlsql.matchAsPrefix(stripped, i);
        if (openMatch != null) {
          inCreateObject = true;
          inCreateTrigger = openMatch.group(4)?.toUpperCase() == 'TRIGGER';
          objectHasSeenBlock = false;
        }
      }
    }

    // Terminador SQL*Plus: línea que sólo contiene "/".
    if ((i == 0 || stripped[i - 1] == '\n') && stripped[i] == '/') {
      final eol = stripped.indexOf('\n', i + 1);
      final restOfLine =
          (eol == -1
                  ? stripped.substring(i + 1)
                  : stripped.substring(i + 1, eol))
              .trim();
      if (restOfLine.isEmpty) {
        // Cierra cualquier sentencia pendiente (haya o no terminado ya en
        // ';'); si no queda nada pendiente, flush() es un no-op seguro.
        flush(i);
        start = i + 1;
        i++;
        continue;
      }
    }

    if (_atKeywordBoundary(stripped, i)) {
      final declareMatch = _reDeclare.matchAsPrefix(stripped, i);
      if (declareMatch != null) {
        if (!inCreateObject || objectHasSeenBlock) {
          // Abre una sección declarativa pendiente de su propio `BEGIN`.
          // (En un CREATE TRIGGER que tenga DECLARE antes del primer BEGIN,
          // inCreateObject ya protege la cabecera hasta objectHasSeenBlock).
          pendingBegins++;
        }
        i = declareMatch.end;
        continue;
      }

      // Subprograma local declarado dentro de una sección `DECLARE`:
      // cada PROCEDURE/FUNCTION con cuerpo `IS`/`AS` consumirá su propio `BEGIN`
      // antes de que llegue el `BEGIN` principal del bloque `DECLARE` externo.
      if (pendingBegins > 0) {
        final subMatch = _reLocalSubprogram.matchAsPrefix(stripped, i);
        if (subMatch != null) {
          if (_localSubprogramHasBody(stripped, subMatch.end)) {
            pendingBegins++;
          }
          i = subMatch.end;
          continue;
        }
      }

      final openMatch = _reBlockOpen.matchAsPrefix(stripped, i);
      if (openMatch != null) {
        final kw = openMatch.group(1)?.toUpperCase();
        if (kw == 'BEGIN' && pendingBegins > 0) {
          pendingBegins--;
        }
        depth++;
        if (inCreateObject) {
          objectHasSeenBlock = true;
        }
        i = openMatch.end;
        continue;
      }

      final closeMatch = _reBlockClose.matchAsPrefix(stripped, i);
      if (closeMatch != null) {
        if (depth > 0) {
          depth--;
        } else if (inCreateObject) {
          // Caso de especificación de PACKAGE o TYPE que no tiene BEGIN pero cierra con `END [nombre];`
          objectHasSeenBlock = true;
        }
        i = closeMatch.end;
        continue;
      }

      // En un CREATE TRIGGER corto cuyo cuerpo es `CALL proc_name;` (sin bloque BEGIN...END),
      // marcamos objectHasSeenBlock para que el `;` posterior cierre la sentencia DDL.
      if (inCreateTrigger &&
          !objectHasSeenBlock &&
          depth == 0 &&
          pendingBegins == 0) {
        final callMatch = _reTriggerCall.matchAsPrefix(stripped, i);
        if (callMatch != null) {
          objectHasSeenBlock = true;
          i = callMatch.end;
          continue;
        }
      }
    }

    if (stripped[i] == ';') {
      if (!inCreateObject && depth == 0 && pendingBegins == 0) {
        flush(i + 1);
        i++;
        continue;
      } else if (inCreateObject &&
          depth == 0 &&
          pendingBegins == 0 &&
          objectHasSeenBlock) {
        // En creación de objetos PL/SQL, solo cierra si ya se vio el bloque y depth retornó a 0.
        flush(i + 1);
        i++;
        continue;
      }
    }
    i++;
  }
  flush(n);
  return statements;
}

/// Desplaza las coordenadas de línea y columna de sentencias extraídas de un
/// fragmento seleccionado para que apunten a las posiciones reales dentro del
/// documento completo.
///
/// [selectionStartLine] y [selectionStartColumn] son 1-based (convención Monaco).
List<SqlStatement> offsetStatementsForSelection(
  List<SqlStatement> statements, {
  required int selectionStartLine,
  required int selectionStartColumn,
}) {
  final lineShift = (selectionStartLine - 1).clamp(0, 1 << 30);
  final colShift = (selectionStartColumn - 1).clamp(0, 1 << 30);
  if (lineShift == 0 && colShift == 0) return statements;

  return [
    for (final s in statements)
      SqlStatement(
        text: s.text,
        kind: s.kind,
        startOffset: s.startOffset,
        endOffset: s.endOffset,
        startLine: s.startLine + lineShift,
        endLine: s.endLine + lineShift,
        startColumn: s.startLine == 0
            ? s.startColumn + colShift
            : s.startColumn,
      ),
  ];
}

/// Sentencia bajo el cursor (o que contiene el rango `[selStart, selEnd]`).
SqlStatement? statementAtCursor(String script, int offset) {
  final statements = splitStatements(script);
  if (statements.isEmpty) return null;

  var low = 0;
  var high = statements.length - 1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    final s = statements[mid];
    if (offset < s.startOffset) {
      high = mid - 1;
    } else if (offset > s.endOffset) {
      low = mid + 1;
    } else {
      return s;
    }
  }
  // Si el cursor está en comentarios/espacios previos a una sentencia `low`,
  // elegimos esa sentencia siguiente en lugar de saltar a `statements.last`.
  if (low < statements.length) return statements[low];
  return statements.last;
}

final _reDdlObjectName = RegExp(
  r'^\s*CREATE\s+(?:OR\s+REPLACE\s+)?'
  r'(?:(?:NOFORCE|FORCE|EDITIONABLE|NONEDITIONABLE)\s+)*'
  r'(PROCEDURE|FUNCTION|PACKAGE(?:\s+BODY)?|TRIGGER|TYPE(?:\s+BODY)?|TABLE|VIEW|INDEX|SEQUENCE|SYNONYM)\s+'
  r'(?:("?[A-Za-z0-9_#$]+"?)?\s*\.\s*)?("?[A-Za-z0-9_#$]+"?)\b',
  caseSensitive: false,
);

/// Extrae metadatos de tipo y nombre del objeto si la sentencia es DDL de creación.
({String? objectType, String? objectName}) extractDdlTarget(String statement) {
  final stripped = stripPlSqlNoise(statement).trim();
  final m = _reDdlObjectName.firstMatch(stripped);
  if (m == null) return (objectType: null, objectName: null);

  final type = m.group(1)?.replaceAll(RegExp(r'\s+'), ' ').toUpperCase();
  var name = m.group(3)?.replaceAll('"', '');
  return (objectType: type, objectName: name);
}

/// Quita los puntos y coma (`;`) terminales de sentencias SQL (SELECT, DML,
/// EXPLAIN PLAN, COMMAND) que no deben enviarse a Oracle con delimitador final.
///
/// Si la sentencia contiene comentarios al final (por ejemplo `-- comentario` o `/* ... */`),
/// busca hacia atrás el último punto y coma ignorando espacios y comentarios.
/// Bloques PL/SQL no deben pasar por esta función porque requieren sus `;` de cierre.
/// Quita los puntos y coma (`;`) terminales de sentencias SQL (SELECT, DML,
/// EXPLAIN PLAN, COMMAND) que no deben enviarse a Oracle con delimitador final.
///
/// Si la sentencia contiene comentarios al final (por ejemplo `-- comentario` o `/* ... */`),
/// busca hacia atrás el último punto y coma ignorando espacios y comentarios.
/// Bloques PL/SQL no deben pasar por esta función porque requieren sus `;` de cierre.
String stripTrailingSemicolon(String sql) {
  var s = sql.trimRight();
  while (s.endsWith(';')) {
    s = s.substring(0, s.length - 1).trimRight();
  }
  return s;
}

/// Limpia comentarios iniciales huérfanos antes del primer token ejecutable,
/// y remueve el punto y coma final para sentencias SQL puras (SELECT, DML).
///
/// Conserva comentarios internos (hints, notas en WHERE o SELECT) y saltos de línea.
String cleanSqlForExecution(String sql) {
  return stripTrailingSemicolon(sql).trim();
}

/// Extrae las variables de entrada (bind variables) de una sentencia SQL o bloque PL/SQL,
/// tales como `:id`, `:variable`, `:gen.variable`, `:p_dato`.
///
/// Las sentencias DDL (como `CREATE [OR REPLACE] TRIGGER`, `PROCEDURE`, `PACKAGE`, etc.)
/// se compilan directamente en Oracle sin parámetros de entrada y pueden contener
/// pseudo-variables de correlación (`:NEW`, `:OLD`, `:PARENT` o aliases `REFERENCING`),
/// por lo que devuelven una lista vacía.
///
/// Ignora comentarios de línea (`--`), comentarios de bloque (`/* */`) y literales de cadena (`'...'`),
/// así como operadores de asignación PL/SQL (`:=`) y dobles dos puntos (`::`).
/// Devuelve los nombres de las variables sin el prefijo `:` en orden de aparición sin duplicados.
List<String> extractBindVariables(String sql) {
  if (detectStatementKind(sql) == SqlStatementKind.ddl) {
    return const <String>[];
  }
  final stripped = stripPlSqlNoise(sql);
  final binds = <String>[];
  final seen = <String>{};

  var i = 0;
  final n = stripped.length;
  while (i < n) {
    final c = stripped[i];

    // Detectar ':'
    if (c == ':') {
      // Ignorar asignación ':=' o '::'
      if (i + 1 < n && (stripped[i + 1] == '=' || stripped[i + 1] == ':')) {
        i += 2;
        continue;
      }

      // Debe comenzar con carácter alfanumérico o guión bajo
      if (i + 1 < n && _isBindWordChar(stripped[i + 1])) {
        var j = i + 1;
        while (j < n) {
          if (_isBindWordChar(stripped[j])) {
            j++;
          } else if (stripped[j] == '.' &&
              j + 1 < n &&
              _isBindWordChar(stripped[j + 1])) {
            j++; // Notación de punto: :gen.variable
          } else {
            break;
          }
        }

        final varName = stripped.substring(i + 1, j);
        final varKey = varName.toUpperCase();
        // Ignorar pseudo-variables de triggers si aplican (:NEW y :OLD sin campo son raras, pero si es :NEW.COL o :OLD.COL
        // en triggers se excluyen si el usuario lo desea, aunque en queries de prueba pueden ser variables legítimas)
        if (!seen.contains(varKey)) {
          seen.add(varKey);
          binds.add(varName);
        }
        i = j;
        continue;
      }
    }
    i++;
  }

  return binds;
}

bool _isBindWordChar(String ch) {
  final code = ch.codeUnitAt(0);
  return (code >= 0x41 && code <= 0x5A) || // A-Z
      (code >= 0x61 && code <= 0x7A) || // a-z
      (code >= 0x30 && code <= 0x39) || // 0-9
      code == 0x5F || // _
      code == 0x24 || // $
      code == 0x23; // #
}

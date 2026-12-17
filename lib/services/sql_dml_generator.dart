/// Generación de sentencias INSERT/UPDATE/MERGE a partir de filas de un
/// `SqlQueryResult` (resultado de un SELECT ejecutado en el editor).
library;

import '../models/sql_execution.dart';
import '../utils/sql_plus_line_wrapper.dart';

/// Tipos de dato que se tratan como numéricos (sin comillas) al generar SQL.
bool _isNumericType(String dataType) {
  final t = dataType.toUpperCase();
  return t.contains('NUMBER') ||
      t.contains('FLOAT') ||
      t.contains('INT') ||
      t.contains('DECIMAL');
}

/// Tipos de fecha/hora, que requieren `TO_DATE`/`TO_TIMESTAMP` explícito:
/// el literal entre comillas simples queda sujeto al `NLS_DATE_FORMAT` de la
/// sesión y casi nunca coincide con el string recibido (ORA-01861).
bool _isDateType(String dataType) {
  final t = dataType.toUpperCase();
  return t.contains('DATE') || t.contains('TIMESTAMP');
}

String _sqlLiteral(dynamic value, String dataType) {
  if (value == null) return 'NULL';
  if (_isNumericType(dataType)) return value.toString();
  if (_isDateType(dataType)) return _dateLiteral(value, dataType);

  final isClob = dataType.toUpperCase().contains('CLOB');
  return formatSqlStringOrClobWrapped(value.toString(), isClob: isClob);
}

/// Normaliza el valor a `YYYY-MM-DD HH24:MI:SS[.FF6]` o `DD/MM/YYYY HH24:MI:SS`
/// y lo envuelve en `TO_DATE`/`TO_TIMESTAMP` con la máscara correspondiente,
/// para que no dependa del NLS de la sesión.
String _dateLiteral(dynamic value, String dataType) {
  if (value == null) return 'NULL';
  var s = value.toString().trim();
  if (s.isEmpty) return 'NULL';

  s = s.replaceFirst('T', ' ');
  final zIdx = s.indexOf('Z');
  if (zIdx != -1) s = s.substring(0, zIdx);
  final tzIdx = RegExp(r'[+-]\d{2}:\d{2}$').firstMatch(s)?.start;
  if (tzIdx != null) s = s.substring(0, tzIdx);

  final dotIdx = s.indexOf('.');
  var datePart = (dotIdx != -1 ? s.substring(0, dotIdx) : s).trim();
  if (datePart.isEmpty) return 'NULL';

  // Separar fecha y hora
  String dOnly;
  String tOnly;
  final parts = datePart
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) {
    return 'NULL';
  } else if (parts.length == 1) {
    if (parts[0].contains(':')) {
      // Solo viene hora, sin parte de fecha válida (ej: ' 00:00:00') -> tratarse como NULL
      return 'NULL';
    }
    dOnly = parts[0];
    tOnly = '00:00:00';
  } else {
    // Al menos 2 tokens (ej. '01/01/2013' y '00:00:00')
    if (parts[0].contains(':') && !parts[1].contains(':')) {
      tOnly = parts[0];
      dOnly = parts[1];
    } else {
      dOnly = parts[0];
      tOnly = parts[1];
    }
  }

  // Validar que la parte de fecha tenga al menos año/mes/día con separador '-' o '/'
  if (!dOnly.contains('-') && !dOnly.contains('/')) {
    return 'NULL';
  }

  final isSlash = dOnly.contains('/');
  final formatMask = isSlash ? 'DD/MM/YYYY' : 'YYYY-MM-DD';

  if (dataType.toUpperCase().contains('TIMESTAMP')) {
    final frac = (dotIdx != -1 ? s.substring(dotIdx + 1) : '')
        .padRight(6, '0')
        .substring(0, 6);
    return "TO_TIMESTAMP('$dOnly $tOnly.$frac', '$formatMask HH24:MI:SS.FF6')";
  }
  return "TO_DATE('$dOnly $tOnly', '$formatMask HH24:MI:SS')";
}

/// `INSERT INTO tabla (COL1, COL2) VALUES (v1, v2);` por cada fila indicada.
String generateInsert(
  String table,
  SqlQueryResult result,
  List<int> rowIndexes,
) {
  final insertPrefix = 'INSERT INTO $table (';
  final cols = joinSqlItemsWrapped(
    result.columns.map((c) => c.name),
    firstLinePrefixLength: insertPrefix.length,
  );
  final header = '$insertPrefix$cols)';
  final headerLastLen = sqlLastLineLength(header);
  final valuesOnNewLine =
      header.contains('\n') ||
      headerLastLen + ' VALUES ('.length >= kSqlPlusSafeMaxLineLength;
  final valuesPrefix = valuesOnNewLine ? '\nVALUES (' : ' VALUES (';
  final buf = StringBuffer();
  for (final idx in rowIndexes) {
    final row = result.rows[idx];
    final values = joinSqlItemsWrapped(
      [
        for (var i = 0; i < result.columns.length; i++)
          _sqlLiteral(row[i], result.columns[i].dataType),
      ],
      firstLinePrefixLength: valuesOnNewLine
          ? 'VALUES ('.length
          : headerLastLen + ' VALUES ('.length,
    );
    buf.writeln('$header$valuesPrefix$values);');
  }
  return buf.toString().trimRight();
}

/// `UPDATE tabla SET COL1 = v1 WHERE KEY1 = k1;` por cada fila indicada.
///
/// Las columnas en [keyColumns] se usan en el `WHERE` y se excluyen del `SET`.
String generateUpdate(
  String table,
  SqlQueryResult result,
  List<int> rowIndexes,
  List<String> keyColumns,
) {
  final keys = keyColumns.map((k) => k.toUpperCase()).toSet();
  final buf = StringBuffer();
  for (final idx in rowIndexes) {
    final row = result.rows[idx];
    final setParts = <String>[];
    final whereParts = <String>[];
    for (var i = 0; i < result.columns.length; i++) {
      final col = result.columns[i];
      final literal = _sqlLiteral(row[i], col.dataType);
      if (keys.contains(col.name.toUpperCase())) {
        whereParts.add('${col.name} = $literal');
      } else {
        setParts.add('${col.name} = $literal');
      }
    }
    if (whereParts.isEmpty) continue;
    final updatePrefix = 'UPDATE $table SET ';
    final setStr = joinSqlItemsWrapped(
      setParts,
      firstLinePrefixLength: updatePrefix.length,
    );
    final setSection = '$updatePrefix$setStr';
    final setLastLen = sqlLastLineLength(setSection);
    final singleLineWhere = whereParts.join(' AND ');
    final whereOnNewLine =
        setSection.contains('\n') ||
        setLastLen + ' WHERE '.length + singleLineWhere.length + 1 >
            kSqlPlusSafeMaxLineLength;
    final whereStr = joinSqlItemsWrapped(
      whereParts,
      separator: ' AND ',
      firstLinePrefixLength: whereOnNewLine
          ? 'WHERE '.length
          : setLastLen + ' WHERE '.length,
    );
    buf.writeln(
      whereOnNewLine
          ? '$setSection\nWHERE $whereStr;'
          : '$setSection WHERE $whereStr;',
    );
  }
  return buf.toString().trimRight();
}

/// `MERGE INTO tabla t USING (...) s ON (...) WHEN MATCHED THEN UPDATE ...
/// WHEN NOT MATCHED THEN INSERT ...;` por cada fila indicada.
String generateMerge(
  String table,
  SqlQueryResult result,
  List<int> rowIndexes,
  List<String> keyColumns,
) {
  final keys = keyColumns.map((k) => k.toUpperCase()).toSet();
  final buf = StringBuffer();
  for (final idx in rowIndexes) {
    final row = result.rows[idx];
    final selectParts = <String>[];
    final onParts = <String>[];
    final updateParts = <String>[];
    for (var i = 0; i < result.columns.length; i++) {
      final col = result.columns[i];
      final literal = _sqlLiteral(row[i], col.dataType);
      selectParts.add('$literal AS ${col.name}');
      if (keys.contains(col.name.toUpperCase())) {
        onParts.add('t.${col.name} = s.${col.name}');
      } else {
        updateParts.add('t.${col.name} = s.${col.name}');
      }
    }
    if (onParts.isEmpty) continue;
    final insertPrefix = 'WHEN NOT MATCHED THEN INSERT (';
    final cols = joinSqlItemsWrapped(
      result.columns.map((c) => c.name),
      firstLinePrefixLength: insertPrefix.length,
    );
    final insertHeader = '$insertPrefix$cols)';
    final insertLastLen = sqlLastLineLength(insertHeader);
    final valuesOnNewLine =
        insertHeader.contains('\n') ||
        insertLastLen + ' VALUES ('.length >= kSqlPlusSafeMaxLineLength;
    final valuesPrefix = valuesOnNewLine ? '\n  VALUES (' : ' VALUES (';
    final sourceCols = joinSqlItemsWrapped(
      result.columns.map((c) => 's.${c.name}'),
      firstLinePrefixLength: valuesOnNewLine
          ? '  VALUES ('.length
          : insertLastLen + ' VALUES ('.length,
    );

    final selectStr = joinSqlItemsWrapped(
      selectParts,
      firstLinePrefixLength: 'USING (SELECT '.length,
    );
    final usingLine = 'USING (SELECT $selectStr';
    final usingSuffix =
        sqlLastLineLength(usingLine) + ' FROM DUAL) s'.length >
            kSqlPlusSafeMaxLineLength
        ? '\n  FROM DUAL) s'
        : ' FROM DUAL) s';

    final onStr = joinSqlItemsWrapped(
      onParts,
      separator: ' AND ',
      firstLinePrefixLength: 'ON ('.length,
    );

    // Si todas las columnas son clave no hay nada para el UPDATE SET: ese
    // WHEN MATCHED se omite (si no, queda "UPDATE SET ;", SQL inválido).
    final whenMatched = updateParts.isEmpty
        ? ''
        : 'WHEN MATCHED THEN UPDATE SET ${joinSqlItemsWrapped(updateParts, firstLinePrefixLength: 'WHEN MATCHED THEN UPDATE SET '.length)}\n';
    buf.writeln(
      'MERGE INTO $table t\n'
      '$usingLine$usingSuffix\n'
      'ON ($onStr)\n'
      '$whenMatched'
      '$insertHeader$valuesPrefix$sourceCols);',
    );
  }
  return buf.toString().trimRight();
}

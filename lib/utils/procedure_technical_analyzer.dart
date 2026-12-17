import 'dart:convert';

import '../models/procedimiento.dart';
import '../models/variable_dinamica.dart';
import '../widgets/plsql_symbols.dart';
import '../widgets/plsql_tables.dart';

/// Variable dinámica detectada en el fuente de una regla de negocio.
class DetectedDynamicVariable {
  final String name;
  final String? description;
  final int occurrences;

  const DetectedDynamicVariable({
    required this.name,
    this.description,
    required this.occurrences,
  });
}

/// Resumen técnico estático calculado a partir de un [Procedimiento].
class ProcedureTechnicalSummary {
  final String cdProcedimiento;
  final int totalLines;
  final int effectiveLines;
  final int commentLines;
  final int blankLines;
  final int charCount;
  final int utf8Bytes;
  final String fingerprint;
  final String languageLabel;
  final List<String> referencedTables;
  final List<DetectedDynamicVariable> dynamicVariables;
  final List<String> qualifiedCalls;
  final List<PlSqlSymbol> localSymbols;

  const ProcedureTechnicalSummary({
    required this.cdProcedimiento,
    required this.totalLines,
    required this.effectiveLines,
    required this.commentLines,
    required this.blankLines,
    required this.charCount,
    required this.utf8Bytes,
    required this.fingerprint,
    required this.languageLabel,
    required this.referencedTables,
    required this.dynamicVariables,
    required this.qualifiedCalls,
    required this.localSymbols,
  });

  String get formattedSize {
    if (utf8Bytes < 1024) return '$utf8Bytes B';
    final kb = utf8Bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024).toStringAsFixed(2)} MB';
  }

  /// Genera un bloque de texto estructurado listo para copiar al portapapeles.
  String toClipboardSummary({
    required Procedimiento procedimiento,
    required String ambiente,
    required String configDescription,
    bool hasUnsavedChanges = false,
  }) {
    final ultimoUsuario = (procedimiento.cdUsuario?.trim().isNotEmpty ?? false)
        ? procedimiento.cdUsuario!.trim()
        : '-';
    final fechaModif =
        (procedimiento.feModificacion?.trim().isNotEmpty ?? false)
        ? procedimiento.feModificacion!.trim()
        : '-';

    final buf = StringBuffer()
      ..writeln('=== DETALLES TÉCNICOS DE REGLA DE NEGOCIO ===')
      ..writeln('Procedimiento      : ${procedimiento.cdProcedimiento}')
      ..writeln('Ambiente           : $ambiente')
      ..writeln('Versión            : ${procedimiento.version}')
      ..writeln(
        'Estado             : ${procedimiento.activo ? 'Activo (1)' : 'Inactivo (0)'}',
      )
      ..writeln(
        'Configuración      : ${procedimiento.inConfiguracion} ($configDescription)',
      )
      ..writeln('Lenguaje           : $languageLabel')
      ..writeln('Último usuario     : $ultimoUsuario')
      ..writeln('Última modificación: $fechaModif')
      ..writeln('Tabla destino      : SIR.PROCEDIMIENTODINAMICO');

    if (hasUnsavedChanges) {
      buf.writeln(
        'Fuente analizado   : Borrador en editor (cambios sin guardar)',
      );
    }

    buf
      ..writeln('')
      ..writeln('--- Métricas del código ---')
      ..writeln(
        'Líneas             : $totalLines (efectivas: $effectiveLines, comentarios: $commentLines, vacías: $blankLines)',
      )
      ..writeln('Caracteres         : $charCount')
      ..writeln('Tamaño UTF-8       : $formattedSize ($utf8Bytes bytes)')
      ..writeln('Huella (FNV-1a)    : $fingerprint');

    if (referencedTables.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln(
          '--- Tablas SQL referenciadas (${referencedTables.length}) ---',
        )
        ..writeln(referencedTables.join(', '));
    }

    if (dynamicVariables.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln('--- Variables dinámicas (${dynamicVariables.length}) ---');
      for (final v in dynamicVariables) {
        final desc = (v.description != null && v.description!.isNotEmpty)
            ? ' — ${v.description}'
            : '';
        buf.writeln('• ${v.name} (x${v.occurrences})$desc');
      }
    }

    if (qualifiedCalls.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln('--- Llamadas / paquetes (${qualifiedCalls.length}) ---')
        ..writeln(qualifiedCalls.join(', '));
    }

    if (localSymbols.isNotEmpty) {
      buf
        ..writeln('')
        ..writeln('--- Símbolos locales (${localSymbols.length}) ---');
      for (final s in localSymbols) {
        buf.writeln('• ${s.name} (${s.detail})');
      }
    }

    return buf.toString().trimRight();
  }
}

final _reQualifiedCall = RegExp(
  r'\b([A-Za-z_][A-Za-z0-9_$#]*)\s*\.\s*([A-Za-z_][A-Za-z0-9_$#]*)\s*\(',
);

final _reIdentifier = RegExp(r'\b[A-Za-z_][A-Za-z0-9_$#]*\b');

const _kNonPackagePrefixes = {
  'SQL',
  'OLD',
  'NEW',
  'T',
  'S',
  'SYS',
  'DUAL',
  'THIS',
  'WINDOW',
  'DOCUMENT',
  'CONSOLE',
  'MATH',
  'JSON',
  'OBJECT',
  'ARRAY',
  'STRING',
  'NUMBER',
  'DATE',
  'PROMISE',
};

const _kNonCallMembers = {
  'COUNT',
  'FIRST',
  'LAST',
  'NEXT',
  'PRIOR',
  'EXISTS',
  'EXTEND',
  'TRIM',
  'DELETE',
  'NEXTVAL',
  'CURRVAL',
};

/// Calcula una huella hexadecimal determinista de 16 caracteres (64-bit FNV-1a)
/// sin depender de paquetes criptográficos externos.
String computeCodeFingerprint(String code) {
  final bytes = utf8.encode(code);
  // FNV-1a 64-bit usando BigInt para portabilidad exacta (VM y Web).
  var hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final prime = BigInt.parse('100000001b3', radix: 16);
  final mask64 = (BigInt.one << 64) - BigInt.one;
  for (final b in bytes) {
    hash = (hash ^ BigInt.from(b)) & mask64;
    hash = (hash * prime) & mask64;
  }
  return hash.toRadixString(16).padLeft(16, '0').toUpperCase();
}

/// Analiza un [Procedimiento] de forma pura (sin I/O ni red).
ProcedureTechnicalSummary analyzeProcedureTechnicalDetails(
  Procedimiento proc, {
  List<VariableDinamica> knownVariables = const [],
}) {
  final code = proc.deTexto;
  final isJs = proc.inConfiguracion.trim().toUpperCase() == 'J';
  final languageLabel = isJs ? 'JavaScript' : 'PL/SQL';

  final lines = code.isEmpty ? const <String>[] : code.split('\n');
  final stripped = isJs ? _stripJsNoise(code) : stripPlSqlNoise(code);
  final strippedLines = code.isEmpty ? const <String>[] : stripped.split('\n');

  var blankLines = 0;
  var commentLines = 0;
  var effectiveLines = 0;

  for (var i = 0; i < lines.length; i++) {
    final rawTrimmed = lines[i].trim();
    if (rawTrimmed.isEmpty) {
      blankLines++;
      continue;
    }
    final cleanTrimmed = i < strippedLines.length
        ? strippedLines[i].trim()
        : rawTrimmed;
    if (cleanTrimmed.isEmpty) {
      commentLines++;
    } else {
      effectiveLines++;
    }
  }

  final tableAliasMap = isJs
      ? const <String, String>{}
      : extractSqlTables(code);
  final referencedTables = tableAliasMap.values.toSet().toList()..sort();

  // Contar identificadores en el código limpio para detectar variables dinámicas.
  final idCounts = <String, int>{};
  for (final m in _reIdentifier.allMatches(stripped)) {
    final token = m.group(0)!.toUpperCase();
    idCounts[token] = (idCounts[token] ?? 0) + 1;
  }

  final knownByUpper = <String, VariableDinamica>{};
  for (final v in knownVariables) {
    final key = v.cdVariable.trim().toUpperCase();
    if (key.isNotEmpty) {
      knownByUpper.putIfAbsent(key, () => v);
    }
  }

  final detectedVars = <DetectedDynamicVariable>[];
  for (final entry in knownByUpper.entries) {
    final count = idCounts[entry.key];
    if (count != null && count > 0) {
      detectedVars.add(
        DetectedDynamicVariable(
          name: entry.value.cdVariable.trim(),
          description: entry.value.deVariable.trim().isEmpty
              ? null
              : entry.value.deVariable.trim(),
          occurrences: count,
        ),
      );
    }
  }
  detectedVars.sort(
    (a, b) => a.name.toUpperCase().compareTo(b.name.toUpperCase()),
  );

  // Extraer llamadas calificadas PAQUETE.MIEMBRO(...) evitando alias de tablas.
  final tableAliasesUpper = tableAliasMap.keys
      .map((k) => k.toUpperCase())
      .toSet();
  final callsSet = <String>{};
  for (final m in _reQualifiedCall.allMatches(stripped)) {
    final owner = m.group(1)!.toUpperCase();
    final member = m.group(2)!.toUpperCase();
    if (_kNonPackagePrefixes.contains(owner)) continue;
    if (_kNonCallMembers.contains(member)) continue;
    if (tableAliasesUpper.contains(owner)) continue;
    callsSet.add('$owner.$member');
  }
  final qualifiedCalls = callsSet.toList()..sort();

  final localSymbols = isJs ? const <PlSqlSymbol>[] : parsePlSqlSymbols(code);

  final utf8Bytes = utf8.encode(code).length;

  return ProcedureTechnicalSummary(
    cdProcedimiento: proc.cdProcedimiento,
    totalLines: lines.length,
    effectiveLines: effectiveLines,
    commentLines: commentLines,
    blankLines: blankLines,
    charCount: code.length,
    utf8Bytes: utf8Bytes,
    fingerprint: computeCodeFingerprint(code),
    languageLabel: languageLabel,
    referencedTables: referencedTables,
    dynamicVariables: detectedVars,
    qualifiedCalls: qualifiedCalls,
    localSymbols: localSymbols,
  );
}

String _stripJsNoise(String code) {
  final out = StringBuffer();
  var i = 0;
  final n = code.length;
  while (i < n) {
    final c = code[i];
    final next = i + 1 < n ? code[i + 1] : '';
    if (c == '/' && next == '/') {
      while (i < n && code[i] != '\n') {
        out.write(' ');
        i++;
      }
      continue;
    }
    if (c == '/' && next == '*') {
      while (i < n && !(code[i] == '*' && i + 1 < n && code[i + 1] == '/')) {
        out.write(code[i] == '\n' ? '\n' : ' ');
        i++;
      }
      if (i < n) {
        out.write('  ');
        i += 2;
      }
      continue;
    }
    if (c == "'" || c == '"' || c == '`') {
      final quote = c;
      out.write(' ');
      i++;
      while (i < n) {
        if (code[i] == r'\' && i + 1 < n) {
          out.write(code[i + 1] == '\n' ? ' \n' : '  ');
          i += 2;
          continue;
        }
        if (code[i] == quote) {
          out.write(' ');
          i++;
          break;
        }
        out.write(code[i] == '\n' ? '\n' : ' ');
        i++;
      }
      continue;
    }
    out.write(c);
    i++;
  }
  return out.toString();
}

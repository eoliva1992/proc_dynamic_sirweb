/// Modelo de datos para configuraciones de extracción de base de datos en YAML (Reverse SQL).
/// Representa la estructura de:
/// ```yaml
/// dbconfig:
///   tables:
///     - dml: merge # merge | insert | update | delete
///       name: procedimientodinamico
///       columns: ...
///       sql: ...
///       pk_add: true
///       ignore_pk: ...
///       ins:
///         campo1: 1,2,3,4
///       filters:
///         cd_procedimiento: "= 'VALOR'"
/// ```
library;

enum ReverseSqlDml {
  merge,
  insert,
  update,
  delete;

  String get value => name;

  static ReverseSqlDml fromString(String? val) {
    switch (val?.trim().toLowerCase()) {
      case 'insert':
        return ReverseSqlDml.insert;
      case 'update':
        return ReverseSqlDml.update;
      case 'delete':
        return ReverseSqlDml.delete;
      case 'merge':
      default:
        return ReverseSqlDml.merge;
    }
  }
}

enum ReverseSqlScopeKind {
  inValue,
  filters,
  notIns,
  exists,
  sql;

  String get badge {
    switch (this) {
      case ReverseSqlScopeKind.inValue:
        return 'IN';
      case ReverseSqlScopeKind.filters:
        return 'FILTERS';
      case ReverseSqlScopeKind.notIns:
        return 'NOT IN';
      case ReverseSqlScopeKind.exists:
        return 'EXISTS';
      case ReverseSqlScopeKind.sql:
        return 'SQL';
    }
  }
}

/// Representa una condición individual (un valor de `ins`, o las secciones
/// `filters`, `not_ins`, `exists`, `sql`) para asignar columnas a actualizar
/// de forma independiente en operaciones `MERGE` y `UPDATE`.
class ReverseSqlColumnScope {
  /// Clave estable persistida en `columns_by_scope` del YAML
  /// (ej. `in:cd_ramo=1`, `filters`, `not_ins`, `exists`, `sql`).
  final String scopeKey;

  /// Tipo de condición de origen.
  final ReverseSqlScopeKind kind;

  /// Etiqueta legible que identifica inequívocamente a qué condición corresponde.
  final String label;

  /// Para alcances `inValue`, nombre de la columna del `IN`.
  final String? inColumn;

  /// Para alcances `inValue`, valor individual del `IN` tal como aparece en la lista.
  final String? inValue;

  const ReverseSqlColumnScope({
    required this.scopeKey,
    required this.kind,
    required this.label,
    this.inColumn,
    this.inValue,
  });

  /// Construye una copia de [base] acotada exclusivamente a este alcance
  /// para ejecutar detecciones de columnas modificadas sobre sus filas.
  ReverseSqlTableConfig buildScopedTable(ReverseSqlTableConfig base) {
    switch (kind) {
      case ReverseSqlScopeKind.inValue:
        final nextIns = Map<String, String>.from(base.ins);
        if (inColumn != null && inValue != null) {
          nextIns[inColumn!] = inValue!;
        }
        return base.copyWith(ins: nextIns);
      case ReverseSqlScopeKind.filters:
        return base.copyWith(
          ins: const {},
          notIns: const {},
          exists: const [],
          sql: '',
        );
      case ReverseSqlScopeKind.notIns:
        return base.copyWith(
          ins: const {},
          filters: const {},
          exists: const [],
          sql: '',
        );
      case ReverseSqlScopeKind.exists:
        return base.copyWith(
          ins: const {},
          filters: const {},
          notIns: const {},
          sql: '',
        );
      case ReverseSqlScopeKind.sql:
        return base.copyWith(
          ins: const {},
          filters: const {},
          notIns: const {},
          exists: const [],
        );
    }
  }
}

class ReverseSqlTableConfig {
  final ReverseSqlDml dml;
  final String name;
  final String? columns;
  final Map<String, String> columnsByScope;
  final String? sql;
  final bool? pkAdd;
  final String? pkColumns;
  final String? ignorePk;
  final bool? splitFile;
  final Map<String, String> ins;
  final Map<String, String> notIns;
  final Map<String, String> betweens;
  final List<String> exists;
  final String? orderBy;
  final int? limit;
  final Map<String, String> filters;
  final Map<String, String> setColumns;

  const ReverseSqlTableConfig({
    required this.dml,
    required this.name,
    this.columns,
    this.columnsByScope = const {},
    this.sql,
    this.pkAdd = true,
    this.pkColumns,
    this.ignorePk,
    this.splitFile = false,
    this.ins = const {},
    this.notIns = const {},
    this.betweens = const {},
    this.exists = const [],
    this.orderBy,
    this.limit,
    this.filters = const {},
    this.setColumns = const {},
  });

  /// Indica si la operación DML admite configuración de llaves de búsqueda
  /// (`pk_add`, `pk_columns`, `ignore_pk`). Aplica para `merge`, `update` y `delete`.
  bool get supportsPkSelection => dml != ReverseSqlDml.insert;

  /// Devuelve la lista ordenada y sin duplicados (insensible a mayúsculas)
  /// de las columnas configuradas en `pk_columns`.
  List<String> get parsedPkColumns {
    final raw = pkColumns?.trim() ?? '';
    if (raw.isEmpty) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final part in raw.split(',')) {
      final clean = part.trim();
      if (clean.isEmpty) continue;
      final upper = clean.toUpperCase();
      if (seen.add(upper)) {
        result.add(clean);
      }
    }
    return result;
  }

  ReverseSqlTableConfig copyWith({
    ReverseSqlDml? dml,
    String? name,
    String? columns,
    Map<String, String>? columnsByScope,
    String? sql,
    bool? pkAdd,
    String? pkColumns,
    String? ignorePk,
    bool? splitFile,
    Map<String, String>? ins,
    Map<String, String>? notIns,
    Map<String, String>? betweens,
    List<String>? exists,
    String? orderBy,
    int? limit,
    Map<String, String>? filters,
    Map<String, String>? setColumns,
  }) {
    return ReverseSqlTableConfig(
      dml: dml ?? this.dml,
      name: name ?? this.name,
      columns: columns ?? this.columns,
      columnsByScope: columnsByScope != null
          ? Map.from(columnsByScope)
          : this.columnsByScope,
      sql: sql ?? this.sql,
      pkAdd: pkAdd ?? this.pkAdd,
      pkColumns: pkColumns ?? this.pkColumns,
      ignorePk: ignorePk ?? this.ignorePk,
      splitFile: splitFile ?? this.splitFile,
      ins: ins != null ? Map.from(ins) : this.ins,
      notIns: notIns != null ? Map.from(notIns) : this.notIns,
      betweens: betweens != null ? Map.from(betweens) : this.betweens,
      exists: exists != null ? List.from(exists) : this.exists,
      orderBy: orderBy ?? this.orderBy,
      limit: limit ?? this.limit,
      filters: filters != null ? Map.from(filters) : this.filters,
      setColumns: setColumns != null ? Map.from(setColumns) : this.setColumns,
    );
  }

  /// Normaliza una clave de alcance para comparación insensible a mayúsculas
  /// y espacios sobrantes alrededor de `=`.
  static String normalizeScopeKey(String raw) {
    final trimmed = raw.trim();
    if (trimmed.toLowerCase().startsWith('in:')) {
      final body = trimmed.substring(3);
      final eqIdx = body.indexOf('=');
      if (eqIdx > 0) {
        final col = body.substring(0, eqIdx).trim().toLowerCase();
        final val = _stripOuterSingleQuotes(body.substring(eqIdx + 1).trim());
        return 'in:$col=$val';
      }
    }
    return trimmed.toLowerCase();
  }

  static String _stripOuterSingleQuotes(String value) {
    var s = value.trim();
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      final inner = s.substring(1, s.length - 1);
      if (!inner.contains("'")) {
        return inner.trim();
      }
    }
    return s;
  }

  /// Devuelve el listado ordenado de alcances activos de esta tabla
  /// (cada valor individual de `ins`, más `filters`, `not_ins`, `exists` y `sql`
  /// cuando tienen contenido válido).
  List<ReverseSqlColumnScope> resolveColumnScopes() {
    final scopes = <ReverseSqlColumnScope>[];
    final seenKeys = <String>{};

    // 1. Un alcance por cada valor individual en `ins`
    ins.forEach((col, rawVal) {
      final colTrim = col.trim();
      final valTrim = rawVal.trim();
      if (colTrim.isEmpty || valTrim.isEmpty) return;

      final items = ReverseSqlConfig.splitInItems(valTrim);
      for (final item in items) {
        final cleanItem = item.trim();
        if (cleanItem.isEmpty) continue;
        final normalizedVal = _stripOuterSingleQuotes(cleanItem);
        final key = 'in:${colTrim.toLowerCase()}=$normalizedVal';
        if (seenKeys.add(key)) {
          scopes.add(
            ReverseSqlColumnScope(
              scopeKey: key,
              kind: ReverseSqlScopeKind.inValue,
              label: '$colTrim = $cleanItem',
              inColumn: colTrim,
              inValue: cleanItem,
            ),
          );
        }
      }
    });

    // 2. Alcance para `filters`
    final validFilters = filters.entries
        .where((e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty)
        .toList();
    if (validFilters.isNotEmpty) {
      final summary = validFilters
          .take(2)
          .map((e) => '${e.key.trim()} ${e.value.trim()}')
          .join(', ');
      final extra = validFilters.length > 2
          ? ' (+${validFilters.length - 2})'
          : '';
      scopes.add(
        ReverseSqlColumnScope(
          scopeKey: 'filters',
          kind: ReverseSqlScopeKind.filters,
          label: '$summary$extra',
        ),
      );
    }

    // 3. Alcance para `not_ins`
    final validNotIns = notIns.entries
        .where((e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty)
        .toList();
    if (validNotIns.isNotEmpty) {
      final summary = validNotIns
          .take(2)
          .map((e) => '${e.key.trim()} NOT IN (${e.value.trim()})')
          .join(', ');
      final extra = validNotIns.length > 2
          ? ' (+${validNotIns.length - 2})'
          : '';
      scopes.add(
        ReverseSqlColumnScope(
          scopeKey: 'not_ins',
          kind: ReverseSqlScopeKind.notIns,
          label: '$summary$extra',
        ),
      );
    }

    // 4. Alcance para `exists`
    final validExists = exists
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (validExists.isNotEmpty) {
      final first = validExists.first;
      final preview = first.length > 48 ? '${first.substring(0, 48)}…' : first;
      final extra = validExists.length > 1
          ? ' (+${validExists.length - 1})'
          : '';
      scopes.add(
        ReverseSqlColumnScope(
          scopeKey: 'exists',
          kind: ReverseSqlScopeKind.exists,
          label: '$preview$extra',
        ),
      );
    }

    // 5. Alcance para `sql` directo
    final customSql = sql?.trim() ?? '';
    if (customSql.isNotEmpty) {
      final preview = customSql.length > 48
          ? '${customSql.substring(0, 48)}…'
          : customSql;
      scopes.add(
        ReverseSqlColumnScope(
          scopeKey: 'sql',
          kind: ReverseSqlScopeKind.sql,
          label: preview,
        ),
      );
    }

    return scopes;
  }

  /// Obtiene las columnas configuradas para [scopeKey] haciendo coincidencia
  /// normalizada en `columnsByScope`.
  String? columnsForScope(String scopeKey) {
    final target = normalizeScopeKey(scopeKey);
    for (final entry in columnsByScope.entries) {
      if (normalizeScopeKey(entry.key) == target) {
        return entry.value;
      }
    }
    return null;
  }
}

class ReverseSqlConfig {
  final List<ReverseSqlTableConfig> tables;

  const ReverseSqlConfig({this.tables = const []});

  ReverseSqlConfig copyWith({List<ReverseSqlTableConfig>? tables}) {
    return ReverseSqlConfig(tables: tables ?? this.tables);
  }

  /// Agrupa secuencialmente las tablas según `split_file`:
  /// - Cada tabla con `splitFile == true` genera su propio grupo independiente.
  /// - Las tablas contiguas con `splitFile != true` se agrupan en un único archivo lote.
  List<List<ReverseSqlTableConfig>> get fileGroups {
    final groups = <List<ReverseSqlTableConfig>>[];
    for (final table in tables) {
      if (table.splitFile == true) {
        groups.add([table]);
      } else {
        if (groups.isNotEmpty && groups.last.first.splitFile != true) {
          groups.last.add(table);
        } else {
          groups.add([table]);
        }
      }
    }
    return groups;
  }

  /// Cantidad de tablas marcadas explícitamente con `split_file: true`.
  int get splitFileCount => tables.where((t) => t.splitFile == true).length;

  /// Cantidad total de archivos `.sql` independientes que genera este `.yaml`.
  int get generatedFileCount {
    final groups = fileGroups;
    return groups.isEmpty ? 1 : groups.length;
  }

  /// Reordena una tabla de [oldIndex] a [newIndex] respetando el comportamiento estándar de ReorderableListView.
  ReverseSqlConfig reorderTable(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= tables.length) return this;
    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }
    if (targetIndex < 0 ||
        targetIndex >= tables.length ||
        targetIndex == oldIndex) {
      return this;
    }
    final updated = List<ReverseSqlTableConfig>.from(tables);
    final movedItem = updated.removeAt(oldIndex);
    updated.insert(targetIndex, movedItem);
    return copyWith(tables: updated);
  }

  /// Mueve una tabla hacia arriba (decrementa su índice de ejecución).
  ReverseSqlConfig moveTableUp(int index) {
    if (index <= 0 || index >= tables.length) return this;
    final updated = List<ReverseSqlTableConfig>.from(tables);
    final temp = updated[index];
    updated[index] = updated[index - 1];
    updated[index - 1] = temp;
    return copyWith(tables: updated);
  }

  /// Mueve una tabla hacia abajo (incrementa su índice de ejecución).
  ReverseSqlConfig moveTableDown(int index) {
    if (index < 0 || index >= tables.length - 1) return this;
    final updated = List<ReverseSqlTableConfig>.from(tables);
    final temp = updated[index];
    updated[index] = updated[index + 1];
    updated[index + 1] = temp;
    return copyWith(tables: updated);
  }

  /// Genera el contenido YAML con la plantilla y comentarios estándar requeridos.
  String toYaml() {
    final sb = StringBuffer();
    sb.writeln(
      '#Debe llevar las reglas de la configuración Yaml. Para mas información https://www.redhat.com/es/topics/automation/what-is-yaml',
    );
    sb.writeln('dbconfig:');
    sb.writeln('  tables:');

    if (tables.isEmpty) {
      sb.writeln(
        '#    - dml: #merge | insert | update | delete, (required | string)',
      );
      sb.writeln('#      name: #TableName, (required | string)');
      sb.writeln(
        '#      columns: #Especificar columnas (Solo para update/merge), (opcional | string)',
      );
      sb.writeln(
        '#      columns_by_scope: #Columnas a actualizar por cada condición (ins, filters, not_ins, exists, sql)',
      );
      sb.writeln('#        "in:campo1=val1": "col_a, col_b"');
      sb.writeln('#        filters: "col_c"');
      sb.writeln(
        '#      sql: #Query personalizado sin saltos de lineas, (opcional | string)',
      );
      sb.writeln(
        '#      pk_add:  #Completa la PrimaryKey (Solo para merge/update/delete), (opcional | bool)',
      );
      sb.writeln(
        '#      pk_columns: #Columnas clave específicas cuando pk_add es false (Solo para merge/update/delete), (opcional | string)',
      );
      sb.writeln(
        '#      ignore_pk: #Ignora la PrimaryKey (opcional | string). Ej: cd_campo1, cd_campo2',
      );
      sb.writeln('#      ins: #Representación del IN');
      sb.writeln('#        campo1:');
      sb.writeln('#          - val1');
      sb.writeln('#          - val2');
      sb.writeln('#      not_ins: #Representación del NOT IN (opcional)');
      sb.writeln('#        campo1:');
      sb.writeln('#          - val3');
      sb.writeln('#      betweens: #Representación del BETWEEN (opcional)');
      sb.writeln("#        f_alta: \"'2026-01-01' AND '2026-12-31'\"");
      sb.writeln('#      exists: #Subconsultas EXISTS / NOT EXISTS (opcional)');
      sb.writeln(
        '#        - "SELECT 1 FROM otra_tabla WHERE campo = tabla.campo"',
      );
      sb.writeln(
        '#      order_by: "f_alta DESC" #Ordenamiento de extracción (opcional)',
      );
      sb.writeln('#      limit: 100 #Límite de registros a extraer (opcional)');
      sb.writeln('#      filters: #Representación del Where y And');
      sb.writeln(
        "#        cd_procedimiento: \"= 'SUGIERE_DIRECCION_MATRIZ_TRP'\"",
      );
      sb.writeln("#        campo2: like '%prueba%'");
      sb.writeln(
        '#      set_columns: #Modifica columnas al generar INSERT/MERGE/UPDATE (opcional)',
      );
      sb.writeln("#        campo1: \"'VALOR'\"");
      sb.writeln('#        campo2: SYSDATE');
      return sb.toString();
    }

    for (var i = 0; i < tables.length; i++) {
      final t = tables[i];
      sb.writeln(
        '    - dml: ${t.dml.value} #merge | insert | update | delete, (required | string)',
      );
      sb.writeln('      name: ${t.name} #TableName, (required | string)');

      if (t.columns != null && t.columns!.trim().isNotEmpty) {
        final colComment = t.dml == ReverseSqlDml.insert
            ? '#Especificar columnas a incluir en INSERT, (opcional | string)'
            : '#Especificar columnas (Solo para update/merge), (opcional | string)';
        sb.writeln('      columns: ${t.columns!.trim()} $colComment');
      }
      if (t.columnsByScope.isNotEmpty) {
        final validScopes = t.columnsByScope.entries
            .where((e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty)
            .toList();
        if (validScopes.isNotEmpty) {
          sb.writeln(
            '      columns_by_scope: #Columnas a actualizar por condición (ins, filters, not_ins, exists, sql)',
          );
          for (final entry in validScopes) {
            final cleanKey = entry.key.trim();
            final cleanVal = entry.value.trim();
            final formattedKey =
                cleanKey.contains(':') || cleanKey.contains(' ')
                ? '"$cleanKey"'
                : cleanKey;
            if (cleanVal.startsWith('"') && cleanVal.endsWith('"')) {
              sb.writeln('        $formattedKey: $cleanVal');
            } else {
              sb.writeln('        $formattedKey: "$cleanVal"');
            }
          }
        }
      }
      if (t.sql != null && t.sql!.trim().isNotEmpty) {
        sb.writeln(
          '      sql: ${t.sql!.trim()} #Query personalizado sin saltos de lineas, (opcional | string)',
        );
      }
      if (t.supportsPkSelection) {
        if (t.pkAdd != null) {
          sb.writeln(
            '      pk_add: ${t.pkAdd!} #Completa la PrimaryKey, (opcional | bool)',
          );
        }
        if (t.pkAdd == false &&
            t.pkColumns != null &&
            t.pkColumns!.trim().isNotEmpty) {
          sb.writeln(
            '      pk_columns: ${t.pkColumns!.trim()} #Columnas clave de búsqueda cuando pk_add es false, (opcional | string)',
          );
        }
        if (t.ignorePk != null && t.ignorePk!.trim().isNotEmpty) {
          sb.writeln(
            '      ignore_pk: ${t.ignorePk!.trim()} #Ignora la PrimaryKey (opcional | string)',
          );
        }
      }
      if (t.splitFile != null && t.splitFile == true) {
        sb.writeln(
          '      split_file: true #Genera la tabla en un script nuevo (P2, P3...), (opcional | bool)',
        );
      }

      if (t.ins.isNotEmpty) {
        final validIns = t.ins.entries.where(
          (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
        );
        if (validIns.isNotEmpty) {
          sb.writeln('      ins: #Representación del IN (optional | string)');
          for (final entry in validIns) {
            final colKey = entry.key.trim();
            final items = splitInItems(entry.value);
            if (items.length > 1) {
              sb.writeln('        $colKey:');
              for (final it in items) {
                sb.writeln('          - ${_formatYamlListItem(it)}');
              }
            } else if (items.length == 1) {
              final rawVal = items.first;
              sb.writeln('        $colKey:');
              sb.writeln('          - ${_formatYamlListItem(rawVal)}');
            } else {
              sb.writeln('        $colKey: ${entry.value.trim()}');
            }
          }
        }
      }

      if (t.notIns.isNotEmpty) {
        final validNotIns = t.notIns.entries.where(
          (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
        );
        if (validNotIns.isNotEmpty) {
          sb.writeln('      not_ins: #Representación del NOT IN (opcional)');
          for (final entry in validNotIns) {
            final colKey = entry.key.trim();
            final items = splitInItems(entry.value);
            if (items.length > 1) {
              sb.writeln('        $colKey:');
              for (final it in items) {
                sb.writeln('          - ${_formatYamlListItem(it)}');
              }
            } else if (items.length == 1) {
              final rawVal = items.first;
              sb.writeln('        $colKey:');
              sb.writeln('          - ${_formatYamlListItem(rawVal)}');
            } else {
              sb.writeln('        $colKey: ${entry.value.trim()}');
            }
          }
        }
      }

      if (t.betweens.isNotEmpty) {
        final validBetweens = t.betweens.entries.where(
          (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
        );
        if (validBetweens.isNotEmpty) {
          sb.writeln('      betweens: #Representación del BETWEEN (opcional)');
          for (final entry in validBetweens) {
            final colKey = entry.key.trim();
            final val = entry.value.trim();
            if (val.startsWith('"') && val.endsWith('"')) {
              sb.writeln('        $colKey: $val');
            } else {
              sb.writeln('        $colKey: "$val"');
            }
          }
        }
      }

      if (t.exists.isNotEmpty) {
        final validExists = t.exists.where((e) => e.trim().isNotEmpty).toList();
        if (validExists.isNotEmpty) {
          sb.writeln(
            '      exists: #Subconsultas EXISTS / NOT EXISTS (opcional)',
          );
          for (final ex in validExists) {
            final trimmedEx = ex.trim();
            sb.writeln('        - "$trimmedEx"');
          }
        }
      }

      if (t.orderBy != null && t.orderBy!.trim().isNotEmpty) {
        final cleanOrder = t.orderBy!.trim();
        if (cleanOrder.startsWith('"') && cleanOrder.endsWith('"')) {
          sb.writeln('      order_by: $cleanOrder #Ordenamiento de extracción');
        } else {
          sb.writeln(
            '      order_by: "$cleanOrder" #Ordenamiento de extracción',
          );
        }
      }

      if (t.limit != null && t.limit! > 0) {
        sb.writeln('      limit: ${t.limit} #Límite de registros a extraer');
      }

      if (t.filters.isNotEmpty) {
        sb.writeln('      filters: #Representación del Where y And');
        t.filters.forEach((k, v) {
          final trimmedKey = k.trim();
          if (trimmedKey.isEmpty) return;
          final trimmedVal = v.trim();
          if (trimmedVal.startsWith('"') && trimmedVal.endsWith('"')) {
            sb.writeln('        $trimmedKey: $trimmedVal');
          } else {
            sb.writeln('        $trimmedKey: "$trimmedVal"');
          }
        });
      }

      if (t.setColumns.isNotEmpty) {
        sb.writeln(
          '      set_columns: #Modifica columnas al generar INSERT/MERGE/UPDATE',
        );
        t.setColumns.forEach((k, v) {
          final trimmedKey = k.trim();
          if (trimmedKey.isEmpty) return;
          final trimmedVal = v.trim();
          if (trimmedVal.startsWith('"') && trimmedVal.endsWith('"')) {
            sb.writeln('        $trimmedKey: $trimmedVal');
          } else {
            sb.writeln('        $trimmedKey: "$trimmedVal"');
          }
        });
      }

      if (i < tables.length - 1) {
        sb.writeln();
      }
    }

    return sb.toString();
  }

  /// Parsea un texto YAML extrayendo las tablas y sus propiedades.
  /// Es tolerante con comentarios, orden de atributos y variaciones de espacios.
  static ReverseSqlConfig parseYaml(String yamlText) {
    final lines = yamlText.split(RegExp(r'\r?\n'));
    final tables = <ReverseSqlTableConfig>[];

    ReverseSqlDml currentDml = ReverseSqlDml.merge;
    String currentName = '';
    String? currentColumns;
    Map<String, String> currentColumnsByScope = {};
    String? currentSql;
    bool? currentPkAdd;
    String? currentPkColumns;
    String? currentIgnorePk;
    bool? currentSplitFile;
    Map<String, String> currentIns = {};
    Map<String, String> currentNotIns = {};
    Map<String, String> currentBetweens = {};
    List<String> currentExists = [];
    String? currentOrderBy;
    int? currentLimit;
    Map<String, String> currentFilters = {};
    Map<String, String> currentSetColumns = {};
    String?
    currentSection; // 'ins' | 'not_ins' | 'betweens' | 'exists' | 'filters' | 'set_columns' | 'columns_by_scope'
    String?
    currentListKey; // Para listas YAML dentro de 'ins' o 'not_ins' (ej. 'campo:\n  - item1')
    final currentListItems = <String>[];

    void commitListKey() {
      if (currentListKey != null && currentListItems.isNotEmpty) {
        if (currentSection == 'not_ins') {
          currentNotIns[currentListKey!] = currentListItems.join(', ');
        } else {
          currentIns[currentListKey!] = currentListItems.join(', ');
        }
        currentListItems.clear();
      }
      currentListKey = null;
    }

    void commitCurrentTable() {
      commitListKey();
      if (currentName.isNotEmpty) {
        tables.add(
          ReverseSqlTableConfig(
            dml: currentDml,
            name: currentName,
            columns: currentColumns,
            columnsByScope: currentColumnsByScope,
            sql: currentSql,
            pkColumns: currentPkColumns,
            pkAdd: currentPkAdd,
            ignorePk: currentIgnorePk,
            splitFile: currentSplitFile ?? false,
            ins: currentIns,
            notIns: currentNotIns,
            betweens: currentBetweens,
            exists: currentExists,
            orderBy: currentOrderBy,
            limit: currentLimit,
            filters: currentFilters,
            setColumns: currentSetColumns,
          ),
        );
      }
      currentDml = ReverseSqlDml.merge;
      currentName = '';
      currentColumns = null;
      currentColumnsByScope = {};
      currentSql = null;
      currentPkColumns = null;
      currentPkAdd = null;
      currentIgnorePk = null;
      currentSplitFile = null;
      currentIns = {};
      currentNotIns = {};
      currentBetweens = {};
      currentExists = [];
      currentOrderBy = null;
      currentLimit = null;
      currentFilters = {};
      currentSetColumns = {};
      currentSection = null;
    }

    for (final rawLine in lines) {
      final lineNoComment = _stripComment(rawLine);
      final trimmed = lineNoComment.trim();

      if (trimmed.isEmpty) continue;

      final leadingSpaces = _countLeadingSpaces(lineNoComment);

      // 1. Detección PRIORITARIA de inicio de tabla (- dml: ..., - name: ..., o - suelto).
      // En YAML estándar bajo `tables:`, los elementos de tabla inician con `- ` a nivel <= 4 espacios.
      if (trimmed.startsWith('- ') && leadingSpaces <= 4) {
        commitCurrentTable();
        final rest = trimmed.substring(2).trim();
        final cIdx = rest.indexOf(':');
        if (cIdx != -1) {
          final firstKey = rest.substring(0, cIdx).trim();
          final firstVal = rest.substring(cIdx + 1).trim();
          if (firstKey == 'dml') {
            currentDml = ReverseSqlDml.fromString(firstVal);
          } else if (firstKey == 'name') {
            currentName = _cleanQuotes(firstVal);
          }
        }
        currentSection = null;
        continue;
      }

      if (trimmed == '-' && leadingSpaces <= 4) {
        commitCurrentTable();
        currentSection = null;
        continue;
      }

      // 2. Control de salida de subsecciones por retroceso de indentación
      if ((currentSection == 'ins' || currentSection == 'not_ins') &&
          currentListKey != null) {
        if (leadingSpaces <= 8 && !trimmed.startsWith('- ')) {
          commitListKey();
        }
      }

      if (currentSection != null &&
          leadingSpaces <= 6 &&
          !trimmed.startsWith('- ')) {
        commitListKey();
        if (leadingSpaces <= 4) {
          currentSection = null;
        }
      }

      // 3. Ítems de lista dentro de subsecciones:
      // a) Lista bajo 'ins' o 'not_ins' (ej. "          - val")
      if ((currentSection == 'ins' || currentSection == 'not_ins') &&
          currentListKey != null &&
          leadingSpaces > 6 &&
          trimmed.startsWith('- ')) {
        final itemRaw = trimmed.substring(2).trim();
        final sqlItem = _formatSqlInElement(itemRaw);
        if (sqlItem.isNotEmpty) {
          currentListItems.add(sqlItem);
        }
        continue;
      }

      // b) Lista bajo 'exists' (ej. "        - \"SELECT 1 FROM ...\"")
      if (currentSection == 'exists' && trimmed.startsWith('- ')) {
        final exRaw = trimmed.substring(2).trim();
        final cleanEx = _cleanQuotes(exRaw);
        if (cleanEx.isNotEmpty) {
          currentExists.add(cleanEx);
        }
        continue;
      }

      final colonIdx = _findKeyValueSeparator(trimmed);
      if (colonIdx == -1) continue;

      final key = _cleanQuotes(trimmed.substring(0, colonIdx).trim());
      final val = trimmed.substring(colonIdx + 1).trim();

      // Si la clave es un atributo directo conocido de la tabla (dml, name, filters, etc.)
      // y la indentación es <= 6, cerrar la subsección previa
      if (currentSection != null && leadingSpaces <= 6) {
        if (key == 'dml' ||
            key == 'name' ||
            key == 'filters' ||
            key == 'columns' ||
            key == 'columns_by_scope' ||
            key == 'sql' ||
            key == 'pk_columns' ||
            key == 'pk_add' ||
            key == 'ignore_pk' ||
            key == 'split_file' ||
            key == 'order_by' ||
            key == 'limit' ||
            key == 'ins' ||
            key == 'not_ins' ||
            key == 'betweens' ||
            key == 'exists' ||
            key == 'filters' ||
            key == 'set_columns') {
          commitListKey();
          currentSection = null;
        }
      }

      // Detectar subsecciones (solo a nivel de propiedad de tabla: leadingSpaces <= 6)
      if (leadingSpaces <= 6) {
        if (key == 'ins') {
          commitListKey();
          currentSection = 'ins';
          continue;
        }
        if (key == 'not_ins') {
          commitListKey();
          currentSection = 'not_ins';
          continue;
        }
        if (key == 'betweens') {
          commitListKey();
          currentSection = 'betweens';
          continue;
        }
        if (key == 'exists') {
          commitListKey();
          currentSection = 'exists';
          continue;
        }
        if (key == 'filters') {
          commitListKey();
          currentSection = 'filters';
          continue;
        }
        if (key == 'set_columns') {
          commitListKey();
          currentSection = 'set_columns';
          continue;
        }
        if (key == 'columns_by_scope') {
          commitListKey();
          currentSection = 'columns_by_scope';
          continue;
        }
      }

      // Si estamos dentro de subsecciones
      if (currentSection == 'ins' || currentSection == 'not_ins') {
        if (leadingSpaces >= 6) {
          commitListKey();
          if (val.isEmpty) {
            currentListKey = key;
          } else {
            final normalized = _normalizeInlineIns(val);
            if (currentSection == 'not_ins') {
              currentNotIns[key] = normalized;
            } else {
              currentIns[key] = normalized;
            }
          }
          continue;
        } else {
          commitListKey();
          currentSection = null;
        }
      } else if (currentSection == 'betweens') {
        if (leadingSpaces >= 6) {
          currentBetweens[key] = _cleanQuotes(val);
          continue;
        } else {
          currentSection = null;
        }
      } else if (currentSection == 'filters') {
        if (leadingSpaces >= 6) {
          currentFilters[key] = _cleanQuotes(val);
          continue;
        } else {
          currentSection = null;
        }
      } else if (currentSection == 'set_columns') {
        if (leadingSpaces >= 6) {
          currentSetColumns[key] = _cleanQuotes(val);
          continue;
        } else {
          currentSection = null;
        }
      } else if (currentSection == 'columns_by_scope') {
        if (leadingSpaces >= 6) {
          final cleanedVal = _cleanQuotes(val);
          if (key.isNotEmpty && cleanedVal.isNotEmpty) {
            currentColumnsByScope[key] = cleanedVal;
          }
          continue;
        } else {
          currentSection = null;
        }
      }

      // Propiedades de la tabla
      switch (key) {
        case 'dml':
          currentDml = ReverseSqlDml.fromString(val);
          break;
        case 'name':
          currentName = _cleanQuotes(val);
          break;
        case 'columns':
          currentColumns = _cleanQuotes(val);
          break;
        case 'sql':
          currentSql = _cleanQuotes(val);
          break;
        case 'pk_add':
          currentPkAdd = val.toLowerCase() == 'true';
          break;
        case 'pk_columns':
          currentPkColumns = _cleanQuotes(val);
          break;
        case 'ignore_pk':
          currentIgnorePk = _cleanQuotes(val);
          break;
        case 'split_file':
          currentSplitFile = val.toLowerCase() == 'true';
          break;
        case 'order_by':
          currentOrderBy = _cleanQuotes(val);
          break;
        case 'limit':
          currentLimit = int.tryParse(val.trim());
          break;
      }
    }

    commitCurrentTable();

    return ReverseSqlConfig(tables: tables);
  }

  static String _stripComment(String line) {
    var inQuotes = false;
    var quoteChar = '';
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if ((ch == '"' || ch == "'")) {
        if (!inQuotes) {
          inQuotes = true;
          quoteChar = ch;
        } else if (quoteChar == ch) {
          inQuotes = false;
        }
      } else if (ch == '#' && !inQuotes) {
        return line.substring(0, i);
      }
    }
    return line;
  }

  static int _countLeadingSpaces(String line) {
    var count = 0;
    while (count < line.length && line[count] == ' ') {
      count++;
    }
    return count;
  }

  static String _cleanQuotes(String val) {
    var s = val.trim();
    // Si está entre comillas dobles exteriores YAML ("..."), desempacamos sólo las comillas dobles exteriores
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      return s.substring(1, s.length - 1).trim();
    }
    // Si está entre comillas simples exteriores ('...'), solo quitamos si NO es una lista de elementos
    // Ejemplo de lista: 'A','B' -> no debe quitar la primera comilla y la última porque son comillas de elementos
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      final inner = s.substring(1, s.length - 1);
      if (!inner.contains("'")) {
        return inner.trim();
      }
    }
    return s.trim();
  }

  /// Encuentra el índice del separador `:` entre clave y valor YAML
  /// ignorando los `:` que estén dentro de comillas (ej. `"in:cd_ramo=1": "col_a"`).
  static int _findKeyValueSeparator(String trimmedLine) {
    var inSingle = false;
    var inDouble = false;
    for (var i = 0; i < trimmedLine.length; i++) {
      final ch = trimmedLine[i];
      if (ch == "'" && !inDouble) {
        inSingle = !inSingle;
      } else if (ch == '"' && !inSingle) {
        inDouble = !inDouble;
      } else if (ch == ':' && !inSingle && !inDouble) {
        return i;
      }
    }
    return -1;
  }

  /// Separa una cadena de elementos IN en lista de items individuales,
  /// respetando comillas y corchetes `[a, b]`.
  static List<String> splitInItems(String raw) {
    var s = raw.trim();
    if (s.startsWith('[') && s.endsWith(']') && s.length >= 2) {
      s = s.substring(1, s.length - 1).trim();
    }
    if (s.isEmpty) return const [];

    final result = <String>[];
    final current = StringBuffer();
    var inSingleQuotes = false;
    var inDoubleQuotes = false;

    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (ch == "'" && !inDoubleQuotes) {
        inSingleQuotes = !inSingleQuotes;
        current.write(ch);
      } else if (ch == '"' && !inSingleQuotes) {
        inDoubleQuotes = !inDoubleQuotes;
        current.write(ch);
      } else if (ch == ',' && !inSingleQuotes && !inDoubleQuotes) {
        final part = current.toString().trim();
        if (part.isNotEmpty) result.add(part);
        current.clear();
      } else {
        current.write(ch);
      }
    }

    final lastPart = current.toString().trim();
    if (lastPart.isNotEmpty) result.add(lastPart);

    return result;
  }

  /// Formatea un valor para ser listado en YAML estándar (`- item`).
  /// Si el valor contiene comillas simples de SQL (ej. `'VALOR'`), se preserva
  /// de forma flexible: si el usuario lo introdujo con comillas simples, se mantienen
  /// para no perder el formato explícito; si vino sin comillas, se emite limpio.
  static String _formatYamlListItem(String raw) {
    var s = raw.trim();

    // Si está entre comillas dobles externas, las quitamos
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      s = s.substring(1, s.length - 1).trim();
    }

    // Si ya viene con comillas simples explícitas ('VALOR'), respetarlas directamente
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      return s;
    }

    // Si es numérico puro, escribir tal cual
    if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(s)) {
      return s;
    }

    // Si tiene caracteres especiales de sintaxis YAML o espacios, envolver entre comillas
    if (s.contains(':') ||
        s.contains('#') ||
        s.contains('[') ||
        s.contains(']') ||
        s.contains('{') ||
        s.contains('}') ||
        s.contains(',') ||
        s.startsWith('-') ||
        s.contains(' ')) {
      return '"${s.replaceAll('"', '\\"')}"';
    }

    return s;
  }

  /// Formatea un elemento leído de YAML para la cláusula SQL IN (`'VALOR'` o `123`).
  static String _formatSqlInElement(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '';

    // Si ya viene explícitamente entre comillas simples (ej: '0123' o 'AUT_...'),
    // es explícitamente un string literal de SQL: preservarlo.
    if (s.startsWith("'") && s.endsWith("'") && s.length >= 2) {
      return s;
    }

    // Si viene entre comillas dobles (formato YAML "string"), extraerlo y entrecomillarlo en SQL
    if (s.startsWith('"') && s.endsWith('"') && s.length >= 2) {
      final inner = s.substring(1, s.length - 1).trim();
      if (inner.isEmpty) return '';
      final cleanLiteral = inner.replaceAll("'", "''");
      return "'$cleanLiteral'";
    }

    // Si es un número (entero o decimal), no lleva comillas en SQL
    if (RegExp(r'^-?\d+(\.\d+)?$').hasMatch(s)) {
      return s;
    }

    // Es un string: asegurar que esté rodeado por comillas simples de SQL
    final cleanLiteral = s.replaceAll("'", "''");
    return "'$cleanLiteral'";
  }

  /// Normaliza valores inline como `val1, val2` o `'val1', 'val2'` a formato SQL IN.
  static String _normalizeInlineIns(String raw) {
    final items = splitInItems(raw);
    if (items.isEmpty) return raw.trim();
    final formatted = items.map(_formatSqlInElement).where((e) => e.isNotEmpty);
    return formatted.join(', ');
  }
}

/// Grupo semántico de columnas para configurar un `INSERT` de `EVENTOVALOR` desde la UI.
class EventoValorColumnGroup {
  final String id;
  final String title;
  final String? subtitle;
  final List<String> columns;
  final bool isRecommendedExcluded;
  final bool isRequiredGroup;

  const EventoValorColumnGroup({
    required this.id,
    required this.title,
    this.subtitle,
    required this.columns,
    this.isRecommendedExcluded = false,
    this.isRequiredGroup = false,
  });
}

/// Resultado de validación de una configuración Reverse SQL sobre `EVENTOVALOR`.
class EventoValorConfigIssue {
  final String code;
  final String message;
  final bool isWarning;

  const EventoValorConfigIssue({
    required this.code,
    required this.message,
    this.isWarning = true,
  });
}

/// Reglas de negocio, grupos de columnas y utilidades de fecha para la tabla
/// `EVENTOVALOR` (con o sin prefijo de esquema, ej. `SIR.EVENTOVALOR`).
class EventoValorReverseSqlRules {
  EventoValorReverseSqlRules._();

  /// Columnas que deben omitirse / dejarse `NULL` en el `INSERT` para respetar
  /// el trigger de vigencia (`PROC_ACT_EVENTOVAL_FE_TERMINO`) y recálculo del índice.
  static const Set<String> recommendedExcludedColumns = {
    'FE_INICIO_REGISTRO',
    'FE_TERMINO_EVENTO',
    'FE_TERMINO_REGISTRO',
    'DE_INDICE_EVENTO',
  };

  /// Columnas obligatorias siempre en el `INSERT` de `EVENTOVALOR`.
  static const List<String> requiredColumns = [
    'VERSION',
    'CD_EVENTO',
    'FE_EFECTIVA_EVENTO',
  ];

  /// Columnas de datos que conforman el índice (`VA_DATO1`..`VA_DATO10`).
  static const List<String> indexDatoColumns = [
    'VA_DATO1',
    'VA_DATO2',
    'VA_DATO3',
    'VA_DATO4',
    'VA_DATO5',
    'VA_DATO6',
    'VA_DATO7',
    'VA_DATO8',
    'VA_DATO9',
    'VA_DATO10',
  ];

  /// Columnas usadas cuando el evento maneja rangos / intervalos.
  static const List<String> rangeColumns = [
    'MT_INTERVALO_INFERIOR_A',
    'MT_INTERVALO_SUPERIOR_A',
    'MT_INTERVALO_INFERIOR_B',
    'MT_INTERVALO_SUPERIOR_B',
    'CD_INTERVALO_INFERIOR',
    'CD_INTERVALO_SUPERIOR',
  ];

  /// Columnas usadas cuando el evento maneja baremos.
  static const List<String> baremoColumns = [
    'CD_CATEGORIA',
    'CD_PERSONA_PROVEEDOR',
    'CD_CONCEPTO',
    'CD_SUB_CONCEPTO',
  ];

  /// Columnas de valor del evento y auditoría.
  static const List<String> valueAndAuditColumns = [
    'VA_COMPONENTE',
    'VA_MINIMO_COMPONENTE',
    'VA_MAXIMO_COMPONENTE',
    'PO_DEDUCIBLE',
    'VA_COMPONENTE_ADICIONAL',
    'CD_USUARIO',
    'FE_MODIFICACION',
  ];

  /// Orden canónico de columnas físicas de `EVENTOVALOR` (fallback si el esquema
  /// aún no se ha cargado desde Oracle).
  static const List<String> canonicalColumns = [
    'VERSION',
    'CD_EVENTO',
    'DE_INDICE_EVENTO',
    'FE_EFECTIVA_EVENTO',
    'FE_TERMINO_EVENTO',
    'VA_DATO1',
    'VA_DATO2',
    'VA_DATO3',
    'VA_DATO4',
    'VA_DATO5',
    'VA_DATO6',
    'VA_DATO7',
    'VA_DATO8',
    'VA_DATO9',
    'VA_DATO10',
    'VA_COMPONENTE',
    'VA_MINIMO_COMPONENTE',
    'VA_MAXIMO_COMPONENTE',
    'MT_INTERVALO_INFERIOR_A',
    'MT_INTERVALO_SUPERIOR_A',
    'MT_INTERVALO_INFERIOR_B',
    'MT_INTERVALO_SUPERIOR_B',
    'CD_INTERVALO_INFERIOR',
    'CD_INTERVALO_SUPERIOR',
    'VA_COMPONENTE_ADICIONAL',
    'PO_DEDUCIBLE',
    'CD_CATEGORIA',
    'CD_PERSONA_PROVEEDOR',
    'CD_CONCEPTO',
    'CD_SUB_CONCEPTO',
    'FE_INICIO_REGISTRO',
    'FE_TERMINO_REGISTRO',
    'FE_MODIFICACION',
    'CD_USUARIO',
  ];

  /// Detecta si [tableName] corresponde a la tabla `EVENTOVALOR`
  /// (acepta `eventovalor`, `EVENTOVALOR`, `SIR.EVENTOVALOR`, `"SIR"."EVENTOVALOR"`).
  static bool isEventoValorTable(String? tableName) {
    if (tableName == null) return false;
    var clean = tableName.trim();
    if (clean.isEmpty) return false;
    if (clean.contains('.')) {
      clean = clean.split('.').last.trim();
    }
    clean = clean.replaceAll('"', '').replaceAll('`', '').trim();
    return clean.toUpperCase() == 'EVENTOVALOR';
  }

  /// Normaliza una lista de columnas disponibles (desde esquema o lista canónica)
  /// preservando orden sin duplicados en mayúsculas.
  static List<String> resolveAvailableColumns(
    Iterable<String>? availableColumns,
  ) {
    final source = (availableColumns != null && availableColumns.isNotEmpty)
        ? availableColumns
        : canonicalColumns;
    final seen = <String>{};
    final result = <String>[];
    for (final col in source) {
      final upper = col.trim().toUpperCase();
      if (upper.isNotEmpty && seen.add(upper)) {
        result.add(upper);
      }
    }
    return result.isNotEmpty ? result : List<String>.from(canonicalColumns);
  }

  /// Devuelve **todas** las columnas disponibles excepto las 4 excluidas recomendadas.
  static List<String> buildDefaultIncludedColumns({
    Iterable<String>? availableColumns,
  }) {
    final all = resolveAvailableColumns(availableColumns);
    return all.where((c) => !recommendedExcludedColumns.contains(c)).toList();
  }

  /// Construye los grupos de columnas para la UI de inclusión/exclusión de `EVENTOVALOR`,
  /// adaptándose a las columnas reales del esquema si están disponibles.
  static List<EventoValorColumnGroup> buildColumnGroups({
    Iterable<String>? availableColumns,
  }) {
    final all = resolveAvailableColumns(availableColumns);
    final allSet = all.toSet();
    final assigned = <String>{};

    List<String> pick(List<String> candidates) {
      final picked = <String>[];
      for (final c in candidates) {
        if (allSet.contains(c) && assigned.add(c)) {
          picked.add(c);
        }
      }
      return picked;
    }

    final req = pick(requiredColumns);
    final datos = pick(indexDatoColumns);
    final ranges = pick(rangeColumns);
    final baremos = pick(baremoColumns);
    final valAudit = pick(valueAndAuditColumns);
    final excluded = pick(const [
      'FE_INICIO_REGISTRO',
      'FE_TERMINO_EVENTO',
      'FE_TERMINO_REGISTRO',
      'DE_INDICE_EVENTO',
    ]);
    final others = all.where((c) => !assigned.contains(c)).toList();

    return [
      if (req.isNotEmpty)
        EventoValorColumnGroup(
          id: 'required',
          title: 'Obligatorios siempre',
          subtitle: 'VERSION (normalmente 0), CD_EVENTO, FE_EFECTIVA_EVENTO',
          columns: req,
          isRequiredGroup: true,
        ),
      if (datos.isNotEmpty)
        EventoValorColumnGroup(
          id: 'index_datos',
          title: 'Índice (VA_DATO1..10)',
          subtitle: 'Datos del índice según configuración en SIR.EVENTO',
          columns: datos,
        ),
      if (ranges.isNotEmpty)
        EventoValorColumnGroup(
          id: 'ranges',
          title: 'Rangos / Intervalos',
          subtitle: 'Solo si el evento usa rangos',
          columns: ranges,
        ),
      if (baremos.isNotEmpty)
        EventoValorColumnGroup(
          id: 'baremos',
          title: 'Baremos',
          subtitle: 'Solo si el evento usa baremos',
          columns: baremos,
        ),
      if (valAudit.isNotEmpty)
        EventoValorColumnGroup(
          id: 'value_audit',
          title: 'Valor del evento y auditoría',
          subtitle: 'VA_COMPONENTE, mínimos/máximos, deducible y auditoría',
          columns: valAudit,
        ),
      if (others.isNotEmpty)
        EventoValorColumnGroup(
          id: 'others',
          title: 'Otras columnas de la tabla',
          subtitle: 'Columnas adicionales del esquema',
          columns: others,
        ),
      if (excluded.isNotEmpty)
        EventoValorColumnGroup(
          id: 'recommended_excluded',
          title: 'Excluidas recomendadas (Trigger / Vigencia)',
          subtitle:
              'Dejar fuera (NULL) para que el trigger cierre el registro anterior y recalcule el índice',
          columns: excluded,
          isRecommendedExcluded: true,
        ),
    ];
  }

  /// Devuelve el conjunto de columnas activas actualmente para un `INSERT` de `EVENTOVALOR`.
  /// Si `table.columns` está vacío, retorna el conjunto por defecto (todas menos las 4 excluidas).
  static Set<String> resolveSelectedInsertColumns(
    ReverseSqlTableConfig table, {
    Iterable<String>? availableColumns,
  }) {
    final raw = table.columns?.trim() ?? '';
    if (raw.isEmpty) {
      return buildDefaultIncludedColumns(
        availableColumns: availableColumns,
      ).toSet();
    }
    return raw
        .split(',')
        .map((c) => c.trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toSet();
  }

  /// Formatea un conjunto de columnas seleccionadas en CSV preservando el orden
  /// de las columnas disponibles de la tabla.
  static String formatSelectedColumnsCsv(
    Set<String> selectedColumns, {
    Iterable<String>? availableColumns,
  }) {
    final all = resolveAvailableColumns(availableColumns);
    final ordered = <String>[];
    final added = <String>{};
    for (final col in all) {
      if (selectedColumns.contains(col) && added.add(col)) {
        ordered.add(col);
      }
    }
    for (final col in selectedColumns) {
      final upper = col.trim().toUpperCase();
      if (upper.isNotEmpty && added.add(upper)) {
        ordered.add(upper);
      }
    }
    return ordered.join(', ');
  }

  /// Aplica el preset recomendado para `EVENTOVALOR`:
  /// - Cambia `dml` a `ReverseSqlDml.merge` (si existe el mismo día hace `UPDATE`,
  ///   si es otro día o no existe hace `INSERT` disparando el trigger de vigencia).
  /// - Incluye **todas las columnas menos las 4 excluidas** en `columns`.
  /// - Elimina de `setColumns` cualquier entrada correspondiente a las 4 columnas excluidas.
  static ReverseSqlTableConfig buildRecommendedPreset(
    ReverseSqlTableConfig table, {
    Iterable<String>? availableColumns,
  }) {
    final defaultCols = buildDefaultIncludedColumns(
      availableColumns: availableColumns,
    );
    final cleanedSetCols = <String, String>{};
    table.setColumns.forEach((k, v) {
      if (!recommendedExcludedColumns.contains(k.trim().toUpperCase())) {
        cleanedSetCols[k] = v;
      }
    });
    return table.copyWith(
      dml: ReverseSqlDml.merge,
      columns: defaultCols.join(', '),
      setColumns: cleanedSetCols,
    );
  }

  /// Analiza [table] y devuelve advertencias relevantes para `EVENTOVALOR`.
  static List<EventoValorConfigIssue> detectIssues(
    ReverseSqlTableConfig table,
  ) {
    if (!isEventoValorTable(table.name)) return const [];

    final issues = <EventoValorConfigIssue>[];
    if (table.dml != ReverseSqlDml.merge && table.dml != ReverseSqlDml.insert) {
      issues.add(
        EventoValorConfigIssue(
          code: 'dml_not_recommended',
          message:
              'Para EVENTOVALOR se recomienda usar DML MERGE (actualiza si es el mismo día e inserta con trigger si es otro día o nuevo) o INSERT (actual: ${table.dml.value.toUpperCase()}).',
        ),
      );
    }

    final rawCols = table.columns?.trim() ?? '';
    if (rawCols.isNotEmpty) {
      final parsedCols = rawCols
          .split(',')
          .map((c) => c.trim().toUpperCase())
          .where((c) => c.isNotEmpty)
          .toSet();

      final includedExcluded = recommendedExcludedColumns
          .where(parsedCols.contains)
          .toList();
      if (includedExcluded.isNotEmpty) {
        issues.add(
          EventoValorConfigIssue(
            code: 'excluded_col_in_columns',
            message:
                'Has incluido en columns: ${includedExcluded.join(', ')}. Se recomienda excluirlas (dejar NULL) para no interferir con el trigger de vigencia.',
          ),
        );
      }

      if (table.dml == ReverseSqlDml.merge ||
          table.dml == ReverseSqlDml.insert) {
        final missingRequired = requiredColumns
            .where((c) => !parsedCols.contains(c))
            .toList();
        if (missingRequired.isNotEmpty) {
          issues.add(
            EventoValorConfigIssue(
              code: 'missing_required_col',
              message:
                  'Faltan columnas obligatorias para ${table.dml.value.toUpperCase()}: ${missingRequired.join(', ')}.',
            ),
          );
        }
      }
    }

    final excludedInSetCols = table.setColumns.keys
        .map((k) => k.trim().toUpperCase())
        .where(recommendedExcludedColumns.contains)
        .toSet()
        .toList();
    if (excludedInSetCols.isNotEmpty) {
      issues.add(
        EventoValorConfigIssue(
          code: 'excluded_col_in_set_columns',
          message:
              'set_columns asigna valor a ${excludedInSetCols.join(', ')}. Si se informa FE_INICIO_REGISTRO el trigger NO ejecutará PROC_ACT_EVENTOVAL_FE_TERMINO.',
        ),
      );
    }

    return issues;
  }

  /// Sugiere la próxima `FE_EFECTIVA_EVENTO` válida a partir de la fecha vigente anterior:
  /// - Siempre estrictamente posterior a [latestVigente].
  /// - Si `hoy` (truncado a fecha) es posterior a [latestVigente], sugiere `hoy`;
  ///   de lo contrario sugiere `latestVigente + 1 día`.
  static DateTime suggestNextEffectiveDate(
    DateTime latestVigente, {
    DateTime? now,
  }) {
    final current = now ?? DateTime.now();
    final todayDate = DateTime(current.year, current.month, current.day);
    final prevDate = DateTime(
      latestVigente.year,
      latestVigente.month,
      latestVigente.day,
    );
    if (todayDate.isAfter(prevDate)) {
      return todayDate;
    }
    return prevDate.add(const Duration(days: 1));
  }

  /// Formatea un [DateTime] como expresión SQL Oracle `TO_DATE('YYYY-MM-DD', 'YYYY-MM-DD')`
  /// (o con hora si [includeTime] es `true`).
  static String formatOracleDateExpr(
    DateTime date, {
    bool includeTime = false,
  }) {
    String two(int n) => n.toString().padLeft(2, '0');
    final ymd = '${date.year}-${two(date.month)}-${two(date.day)}';
    if (!includeTime) {
      return "TO_DATE('$ymd', 'YYYY-MM-DD')";
    }
    final hms = '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
    return "TO_DATE('$ymd $hms', 'YYYY-MM-DD HH24:MI:SS')";
  }

  /// Formatea un [DateTime] de manera legible `YYYY-MM-DD` (y `HH:mm:ss` si tiene hora != 00:00:00).
  static String formatDisplayDate(DateTime date) {
    String two(int n) => n.toString().padLeft(2, '0');
    final ymd = '${date.year}-${two(date.month)}-${two(date.day)}';
    if (date.hour != 0 || date.minute != 0 || date.second != 0) {
      return '$ymd ${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
    }
    return ymd;
  }

  /// Intenta interpretar una expresión Oracle o fecha texto en `DateTime` para
  /// validar en la UI si es posterior a la `FE_EFECTIVA_EVENTO` vigente.
  static DateTime? tryParseOracleDateExpr(String? raw, {DateTime? now}) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final upper = trimmed.toUpperCase();
    final current = now ?? DateTime.now();

    if (upper == 'TRUNC(SYSDATE)' || upper == 'CURRENT_DATE') {
      return DateTime(current.year, current.month, current.day);
    }
    if (upper == 'SYSDATE' || upper == 'SYSTIMESTAMP') {
      return current;
    }

    // TO_DATE('...', '...') o DATE '...' o string directo
    final ymdMatch = RegExp(
      r'(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?',
    ).firstMatch(trimmed);
    if (ymdMatch != null) {
      final y = int.parse(ymdMatch.group(1)!);
      final m = int.parse(ymdMatch.group(2)!);
      final d = int.parse(ymdMatch.group(3)!);
      final hh = ymdMatch.group(4) != null ? int.parse(ymdMatch.group(4)!) : 0;
      final mm = ymdMatch.group(5) != null ? int.parse(ymdMatch.group(5)!) : 0;
      final ss = ymdMatch.group(6) != null ? int.parse(ymdMatch.group(6)!) : 0;
      return DateTime(y, m, d, hh, mm, ss);
    }

    // DD/MM/YYYY o DD-MM-YYYY
    final dmyMatch = RegExp(
      r'(\d{1,2})[-/](\d{1,2})[-/](\d{4})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?',
    ).firstMatch(trimmed);
    if (dmyMatch != null) {
      final d = int.parse(dmyMatch.group(1)!);
      final m = int.parse(dmyMatch.group(2)!);
      final y = int.parse(dmyMatch.group(3)!);
      final hh = dmyMatch.group(4) != null ? int.parse(dmyMatch.group(4)!) : 0;
      final mm = dmyMatch.group(5) != null ? int.parse(dmyMatch.group(5)!) : 0;
      final ss = dmyMatch.group(6) != null ? int.parse(dmyMatch.group(6)!) : 0;
      return DateTime(y, m, d, hh, mm, ss);
    }

    return DateTime.tryParse(trimmed);
  }

  /// Prefijo de marcador en `set_columns['FE_EFECTIVA_EVENTO']` para activar el
  /// subquery dinámico en tiempo de ejecución con una fecha base explícita.
  ///
  /// Ejemplos:
  /// - Vacío / ausente -> subquery dinámico usando la `FE_EFECTIVA_EVENTO` de cada fila origen.
  /// - `SUBQUERY_VIGENCIA(TRUNC(SYSDATE))` -> subquery dinámico con `TRUNC(SYSDATE)` como base.
  /// - `TO_DATE('2026-12-18', 'YYYY-MM-DD')` -> fecha fija (sin subquery).
  static const String dynamicSubqueryPrefix = 'SUBQUERY_VIGENCIA';

  /// Indica si el valor de `set_columns['FE_EFECTIVA_EVENTO']` representa el
  /// modo **subquery dinámico por fila** (ausente, vacío o con prefijo `SUBQUERY_VIGENCIA`).
  static bool isDynamicSubqueryMode(String? rawOverride) {
    if (rawOverride == null) return true;
    final trimmed = rawOverride.trim();
    if (trimmed.isEmpty) return true;
    return isDynamicSubqueryToken(trimmed);
  }

  /// Indica si [raw] es explícitamente un token `SUBQUERY_VIGENCIA` o
  /// `SUBQUERY_VIGENCIA(<baseExpr>)`.
  static bool isDynamicSubqueryToken(String? raw) {
    if (raw == null) return false;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    final upper = trimmed.toUpperCase();
    if (upper == dynamicSubqueryPrefix) return true;
    return upper.startsWith('$dynamicSubqueryPrefix(') && trimmed.endsWith(')');
  }

  /// Extrae la expresión de fecha base contenida dentro de `SUBQUERY_VIGENCIA(<baseExpr>)`.
  /// Devuelve `null` si no hay fecha base personalizada (se usará la fecha de cada fila origen).
  static String? extractSubqueryBaseExpr(String? raw) {
    if (!isDynamicSubqueryToken(raw)) return null;
    final trimmed = raw!.trim();
    final openIdx = trimmed.indexOf('(');
    if (openIdx < 0 || !trimmed.endsWith(')')) return null;
    final inner = trimmed.substring(openIdx + 1, trimmed.length - 1).trim();
    return inner.isEmpty ? null : inner;
  }

  /// Formatea el valor a guardar en `set_columns['FE_EFECTIVA_EVENTO']` para el
  /// modo subquery dinámico. Si [baseExpr] está vacío devuelve `''` (para omitir
  /// la clave y usar por defecto la `FE_EFECTIVA_EVENTO` de cada fila origen).
  static String formatDynamicSubqueryToken(String? baseExpr) {
    final clean = baseExpr?.trim() ?? '';
    if (clean.isEmpty) return '';
    if (isDynamicSubqueryToken(clean)) return clean;
    return '$dynamicSubqueryPrefix($clean)';
  }

  /// Construye el subquery escalar Oracle en tiempo de ejecución para calcular
  /// `FE_EFECTIVA_EVENTO` por cada fila de `EVENTOVALOR`, alineado con
  /// `PROC_ACT_EVENTOVAL_FE_TERMINO`:
  ///
  /// - Con [reuseSameDayForMerge] = `true` (para `MERGE`): si en destino existe
  ///   un registro del **mismo día** (`TRUNC(MAX(FE_EFECTIVA_EVENTO)) = TRUNC(<base>)`),
  ///   conserva `MAX(FE_EFECTIVA_EVENTO)` para que el `MERGE` haga `UPDATE`; si
  ///   es de otro día calcula `GREATEST(<base>, MAX(FE_EFECTIVA_EVENTO) + 1)` para
  ///   que haga `INSERT` disparando el trigger; si no existe devuelve `<base>`.
  /// - Con [reuseSameDayForMerge] = `false` (para `INSERT` puro): calcula siempre
  ///   `NVL((SELECT GREATEST(<base>, MAX(FE_EFECTIVA_EVENTO) + 1) ...), <base>)`.
  static String buildRuntimeEffectiveDateSubquery({
    required String tableName,
    required String baseDateExpr,
    String? cdEventoSql,
    String? deIndiceEventoSql,
    bool deIndiceIsNull = false,
    bool reuseSameDayForMerge = true,
  }) {
    final cleanTable = tableName.trim().isEmpty
        ? 'EVENTOVALOR'
        : tableName.trim();
    final cleanBase = baseDateExpr.trim().isEmpty
        ? 'TRUNC(SYSDATE)'
        : baseDateExpr.trim();
    final whereClauses = <String>[];

    final cleanCdEvento = cdEventoSql?.trim() ?? '';
    if (cleanCdEvento.isNotEmpty && cleanCdEvento.toUpperCase() != 'NULL') {
      whereClauses.add('CD_EVENTO = $cleanCdEvento');
    }

    if (deIndiceIsNull) {
      whereClauses.add('DE_INDICE_EVENTO IS NULL');
    } else {
      final cleanIndice = deIndiceEventoSql?.trim() ?? '';
      if (cleanIndice.isNotEmpty) {
        if (cleanIndice.toUpperCase() == 'NULL') {
          whereClauses.add('DE_INDICE_EVENTO IS NULL');
        } else {
          whereClauses.add('DE_INDICE_EVENTO = $cleanIndice');
        }
      }
    }

    final wherePart = whereClauses.isNotEmpty
        ? ' WHERE ${whereClauses.join(' AND ')}'
        : '';

    if (reuseSameDayForMerge) {
      return 'NVL((SELECT CASE '
          'WHEN TRUNC(MAX(FE_EFECTIVA_EVENTO)) = TRUNC($cleanBase) '
          'THEN MAX(FE_EFECTIVA_EVENTO) '
          'ELSE GREATEST($cleanBase, MAX(FE_EFECTIVA_EVENTO) + 1) '
          'END FROM $cleanTable$wherePart), $cleanBase)';
    }

    return 'NVL((SELECT GREATEST($cleanBase, MAX(FE_EFECTIVA_EVENTO) + 1) '
        'FROM $cleanTable$wherePart), $cleanBase)';
  }
}

import 'dart:convert';

/// Tipos de artefactos `.sql` generados al exportar un ticket de pase.
enum DeployScriptArtifactType {
  rn,
  proc,
  sql,
  rsql,
  obj,
  trg,
  fun,
  pck,
  blk,
  audit;

  String get code {
    switch (this) {
      case DeployScriptArtifactType.rn:
        return 'RN';
      case DeployScriptArtifactType.proc:
        return 'PROC';
      case DeployScriptArtifactType.sql:
        return 'SQL';
      case DeployScriptArtifactType.rsql:
        return 'RSQL';
      case DeployScriptArtifactType.obj:
        return 'OBJ';
      case DeployScriptArtifactType.trg:
        return 'TRG';
      case DeployScriptArtifactType.fun:
        return 'FUN';
      case DeployScriptArtifactType.pck:
        return 'PCK';
      case DeployScriptArtifactType.blk:
        return 'BLK';
      case DeployScriptArtifactType.audit:
        return 'SCRIPT_AUDITORIA';
    }
  }

  String get label {
    switch (this) {
      case DeployScriptArtifactType.rn:
        return 'Reglas de Negocio (RN)';
      case DeployScriptArtifactType.proc:
        return 'Procedimientos (PROC)';
      case DeployScriptArtifactType.sql:
        return 'Scripts SQL (SQL)';
      case DeployScriptArtifactType.rsql:
        return 'Reverse SQL (RSQL)';
      case DeployScriptArtifactType.obj:
        return 'Objetos / Types (OBJ)';
      case DeployScriptArtifactType.trg:
        return 'Triggers (TRG)';
      case DeployScriptArtifactType.fun:
        return 'Funciones (FUN)';
      case DeployScriptArtifactType.pck:
        return 'Paquetes (PCK)';
      case DeployScriptArtifactType.blk:
        return 'Bloques Lógicos (BLK)';
      case DeployScriptArtifactType.audit:
        return 'Script de Auditoría';
    }
  }

  String get shortLabel {
    switch (this) {
      case DeployScriptArtifactType.rn:
        return 'RN';
      case DeployScriptArtifactType.proc:
        return 'PROC';
      case DeployScriptArtifactType.sql:
        return 'SQL';
      case DeployScriptArtifactType.rsql:
        return 'RSQL';
      case DeployScriptArtifactType.obj:
        return 'OBJ';
      case DeployScriptArtifactType.trg:
        return 'TRG';
      case DeployScriptArtifactType.fun:
        return 'FUN';
      case DeployScriptArtifactType.pck:
        return 'PCK';
      case DeployScriptArtifactType.blk:
        return 'BLK';
      case DeployScriptArtifactType.audit:
        return 'AUDIT';
    }
  }

  /// Indica si a este tipo de script se le aplica la transformación de
  /// terminadores `;` cuando `SET SQLTERMINATOR` está en `OFF` o con carácter personalizado.
  bool get supportsSqlTerminatorTransform {
    switch (this) {
      case DeployScriptArtifactType.sql:
      case DeployScriptArtifactType.rsql:
      case DeployScriptArtifactType.audit:
        return true;
      case DeployScriptArtifactType.rn:
      case DeployScriptArtifactType.proc:
      case DeployScriptArtifactType.obj:
      case DeployScriptArtifactType.trg:
      case DeployScriptArtifactType.fun:
      case DeployScriptArtifactType.pck:
      case DeployScriptArtifactType.blk:
        return false;
    }
  }

  static DeployScriptArtifactType? fromCategory(String category) {
    switch (category.trim().toUpperCase()) {
      case 'RN':
        return DeployScriptArtifactType.rn;
      case 'PROC':
      case 'PROCEDIMIENTO':
        return DeployScriptArtifactType.proc;
      case 'SQL':
        return DeployScriptArtifactType.sql;
      case 'RSQL':
        return DeployScriptArtifactType.rsql;
      case 'OBJ':
      case 'OBJETO':
        return DeployScriptArtifactType.obj;
      case 'TRG':
      case 'TRIGGER':
        return DeployScriptArtifactType.trg;
      case 'FUN':
      case 'FUNCION':
        return DeployScriptArtifactType.fun;
      case 'PCK':
      case 'PAQUETE':
        return DeployScriptArtifactType.pck;
      case 'BLK':
      case 'BLOQUE_LOGICO':
        return DeployScriptArtifactType.blk;
      case 'SCRIPT_AUDITORIA':
      case 'AUDIT':
        return DeployScriptArtifactType.audit;
      default:
        return null;
    }
  }

  static DeployScriptArtifactType? fromName(String name) {
    for (final value in DeployScriptArtifactType.values) {
      if (value.name == name || value.code == name) return value;
    }
    return null;
  }
}

/// Posición donde se inserta el comando dentro del script generado.
enum ScriptCommandPlacement {
  start,
  end;

  String get label => this == ScriptCommandPlacement.start ? 'Inicio' : 'Final';

  static ScriptCommandPlacement fromString(String? raw) {
    return raw == 'end'
        ? ScriptCommandPlacement.end
        : ScriptCommandPlacement.start;
  }
}

/// Modo de valor para comandos parametrizables (`SET SQLTERMINATOR`, `SET DEFINE`).
enum DirectiveValueMode {
  off,
  on,
  custom;

  static DirectiveValueMode fromString(String? raw) {
    switch (raw) {
      case 'on':
        return DirectiveValueMode.on;
      case 'custom':
        return DirectiveValueMode.custom;
      default:
        return DirectiveValueMode.off;
    }
  }
}

/// Tipo de control visual en la UI para una directiva.
enum DirectiveControlKind {
  /// Checkbox ON/OFF (ej. SET SQLBLANKLINES ON / OFF).
  checkboxOnOff,

  /// Selector OFF / ON / Carácter personalizado (ej. SET SQLTERMINATOR, SET DEFINE).
  offOnCustomChar,

  /// Switch simple para emitir el comando fijo.
  toggle,
}

/// Definición de catálogo para un comando de comportamiento SQL*Plus / SQLcl.
class SqlScriptDirectiveDefinition {
  final String id;
  final String title;
  final String commandPreview;
  final String description;
  final DirectiveControlKind controlKind;
  final ScriptCommandPlacement defaultPlacement;
  final DirectiveValueMode defaultMode;
  final String defaultCustomChar;

  const SqlScriptDirectiveDefinition({
    required this.id,
    required this.title,
    required this.commandPreview,
    required this.description,
    required this.controlKind,
    this.defaultPlacement = ScriptCommandPlacement.start,
    this.defaultMode = DirectiveValueMode.off,
    this.defaultCustomChar = '~',
  });
}

/// Catálogo oficial de comandos SQL*Plus / SQLcl configurables.
class SqlScriptDirectivesCatalog {
  static const String idDefine = 'define';
  static const String idSqlTerminator = 'sqlterminator';
  static const String idSqlTerminatorEnd = 'sqlterminator_end';
  static const String idSqlBlankLines = 'sqlblanklines';
  static const String idServerOutput = 'serveroutput';
  static const String idVerify = 'verify';
  static const String idFeedback = 'feedback';
  static const String idEcho = 'echo';
  static const String idWheneverSqlError = 'whenever_sqlerror';
  static const String idCommit = 'commit';
  static const String idExit = 'exit';

  static const List<SqlScriptDirectiveDefinition> all = [
    SqlScriptDirectiveDefinition(
      id: idDefine,
      title: 'SET DEFINE',
      commandPreview: 'SET DEFINE OFF',
      description:
          'Controla la sustitución de variables con &. En OFF evita que textos o URLs con & detengan la ejecución pidiendo parámetros.',
      controlKind: DirectiveControlKind.offOnCustomChar,
      defaultPlacement: ScriptCommandPlacement.start,
      defaultMode: DirectiveValueMode.off,
      defaultCustomChar: '&',
    ),
    SqlScriptDirectiveDefinition(
      id: idSqlTerminator,
      title: 'SET SQLTERMINATOR',
      commandPreview: 'SET SQLTERMINATOR OFF',
      description:
          'Controla el terminador de sentencias SQL (;). En OFF elimina el ";" final y agrega "/" en línea nueva (en SQL, RSQL y Auditoría). Con carácter personalizado (ej. ~) reemplaza ";" por ese carácter.',
      controlKind: DirectiveControlKind.offOnCustomChar,
      defaultPlacement: ScriptCommandPlacement.start,
      defaultMode: DirectiveValueMode.off,
      defaultCustomChar: '~',
    ),
    SqlScriptDirectiveDefinition(
      id: idSqlTerminatorEnd,
      title: 'SET SQLTERMINATOR ON',
      commandPreview: 'SET SQLTERMINATOR ON',
      description:
          'Restaura el terminador estándar (;) al finalizar el script para no afectar ejecuciones posteriores.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.end,
      defaultMode: DirectiveValueMode.on,
    ),
    SqlScriptDirectiveDefinition(
      id: idSqlBlankLines,
      title: 'SET SQLBLANKLINES',
      commandPreview: 'SET SQLBLANKLINES ON',
      description:
          'Permite líneas en blanco dentro de una misma sentencia SQL o bloque PL/SQL sin que SQL*Plus corte la ejecución.',
      controlKind: DirectiveControlKind.checkboxOnOff,
      defaultPlacement: ScriptCommandPlacement.start,
      defaultMode: DirectiveValueMode.on,
    ),
    SqlScriptDirectiveDefinition(
      id: idServerOutput,
      title: 'SET SERVEROUTPUT ON SIZE UNLIMITED',
      commandPreview: 'SET SERVEROUTPUT ON SIZE UNLIMITED',
      description:
          'Habilita la salida en consola de mensajes DBMS_OUTPUT.PUT_LINE sin límite de buffer.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.start,
    ),
    SqlScriptDirectiveDefinition(
      id: idVerify,
      title: 'SET VERIFY OFF',
      commandPreview: 'SET VERIFY OFF',
      description:
          'Oculta en el log las líneas "old/new" cuando se sustituyen variables.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.start,
    ),
    SqlScriptDirectiveDefinition(
      id: idFeedback,
      title: 'SET FEEDBACK OFF',
      commandPreview: 'SET FEEDBACK OFF',
      description:
          'Suprime mensajes de conteo de filas al finalizar cada sentencia (ej. "1 row merged.").',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.start,
    ),
    SqlScriptDirectiveDefinition(
      id: idEcho,
      title: 'SET ECHO ON',
      commandPreview: 'SET ECHO ON',
      description:
          'Muestra en el log cada comando SQL/PL·SQL a medida que se ejecuta.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.start,
    ),
    SqlScriptDirectiveDefinition(
      id: idWheneverSqlError,
      title: 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK',
      commandPreview: 'WHENEVER SQLERROR EXIT SQL.SQLCODE ROLLBACK',
      description:
          'Detiene la ejecución inmediatamente ante cualquier error SQL, hace ROLLBACK y devuelve el código de error.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.start,
    ),
    SqlScriptDirectiveDefinition(
      id: idCommit,
      title: 'COMMIT;',
      commandPreview: 'COMMIT;',
      description: 'Confirma explícitamente la transacción.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.end,
    ),
    SqlScriptDirectiveDefinition(
      id: idExit,
      title: 'EXIT;',
      commandPreview: 'EXIT;',
      description:
          'Cierra la sesión de SQL*Plus/SQLcl al finalizar para evitar procesos colgados.',
      controlKind: DirectiveControlKind.toggle,
      defaultPlacement: ScriptCommandPlacement.end,
    ),
  ];

  static SqlScriptDirectiveDefinition? byId(String id) {
    for (final item in all) {
      if (item.id == id) return item;
    }
    return null;
  }
}

/// Configuración de un comando individual para un tipo de script.
class ScriptDirectiveSetting {
  final bool enabled;
  final ScriptCommandPlacement placement;
  final DirectiveValueMode mode;
  final String customChar;

  const ScriptDirectiveSetting({
    this.enabled = false,
    this.placement = ScriptCommandPlacement.start,
    this.mode = DirectiveValueMode.off,
    this.customChar = '~',
  });

  factory ScriptDirectiveSetting.defaultFor(SqlScriptDirectiveDefinition def) {
    return ScriptDirectiveSetting(
      enabled: false,
      placement: def.defaultPlacement,
      mode: def.defaultMode,
      customChar: def.defaultCustomChar,
    );
  }

  ScriptDirectiveSetting copyWith({
    bool? enabled,
    ScriptCommandPlacement? placement,
    DirectiveValueMode? mode,
    String? customChar,
  }) {
    return ScriptDirectiveSetting(
      enabled: enabled ?? this.enabled,
      placement: placement ?? this.placement,
      mode: mode ?? this.mode,
      customChar: customChar ?? this.customChar,
    );
  }

  /// Texto exacto del comando a emitir cuando [enabled] es `true`.
  String? resolveCommandText(String directiveId) {
    if (!enabled) return null;
    switch (directiveId) {
      case SqlScriptDirectivesCatalog.idDefine:
        switch (mode) {
          case DirectiveValueMode.off:
            return 'SET DEFINE OFF';
          case DirectiveValueMode.on:
            return 'SET DEFINE ON';
          case DirectiveValueMode.custom:
            final ch = customChar.trim().isNotEmpty
                ? customChar.trim()[0]
                : '&';
            return 'SET DEFINE $ch';
        }
      case SqlScriptDirectivesCatalog.idSqlTerminator:
        switch (mode) {
          case DirectiveValueMode.off:
            return 'SET SQLTERMINATOR OFF';
          case DirectiveValueMode.on:
            return 'SET SQLTERMINATOR ON';
          case DirectiveValueMode.custom:
            final ch = customChar.trim().isNotEmpty
                ? customChar.trim()[0]
                : '~';
            return 'SET SQLTERMINATOR $ch';
        }
      case SqlScriptDirectivesCatalog.idSqlBlankLines:
        return mode == DirectiveValueMode.off
            ? 'SET SQLBLANKLINES OFF'
            : 'SET SQLBLANKLINES ON';
      default:
        return SqlScriptDirectivesCatalog.byId(directiveId)?.commandPreview;
    }
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'placement': placement.name,
    'mode': mode.name,
    'customChar': customChar,
  };

  factory ScriptDirectiveSetting.fromJson(
    Map<String, dynamic> json,
    SqlScriptDirectiveDefinition def,
  ) {
    return ScriptDirectiveSetting(
      enabled: json['enabled'] == true,
      placement: json['placement'] != null
          ? ScriptCommandPlacement.fromString(json['placement']?.toString())
          : def.defaultPlacement,
      mode: json['mode'] != null
          ? DirectiveValueMode.fromString(json['mode']?.toString())
          : def.defaultMode,
      customChar: (json['customChar']?.toString().isNotEmpty == true)
          ? json['customChar'].toString()
          : def.defaultCustomChar,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ScriptDirectiveSetting &&
        other.enabled == enabled &&
        other.placement == placement &&
        other.mode == mode &&
        other.customChar == customChar;
  }

  @override
  int get hashCode => Object.hash(enabled, placement, mode, customChar);
}

/// Configuración completa para un tipo específico de script generado.
class DeployScriptTypeConfig {
  final Map<String, ScriptDirectiveSetting> directives;
  final String customHeader;
  final String customFooter;

  const DeployScriptTypeConfig({
    this.directives = const {},
    this.customHeader = '',
    this.customFooter = '',
  });

  factory DeployScriptTypeConfig.empty() {
    return DeployScriptTypeConfig(
      directives: {
        for (final def in SqlScriptDirectivesCatalog.all)
          def.id: ScriptDirectiveSetting.defaultFor(def),
      },
      customHeader: '',
      customFooter: '',
    );
  }

  /// Configuración por defecto según el tipo de artefacto.
  /// Para `rn`, `sql` y `rsql` activa al inicio `SET DEFINE OFF`,
  /// `SET SQLTERMINATOR OFF`, `SET SQLBLANKLINES ON` y al final `SET SQLTERMINATOR ON`.
  factory DeployScriptTypeConfig.defaultFor(DeployScriptArtifactType type) {
    final base = DeployScriptTypeConfig.empty();
    switch (type) {
      case DeployScriptArtifactType.rn:
      case DeployScriptArtifactType.sql:
      case DeployScriptArtifactType.rsql:
        return base
            .withDirective(
              SqlScriptDirectivesCatalog.idDefine,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.off,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idSqlTerminator,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.off,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idSqlBlankLines,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.on,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idSqlTerminatorEnd,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.end,
                mode: DirectiveValueMode.on,
              ),
            );
      case DeployScriptArtifactType.proc:
      case DeployScriptArtifactType.obj:
      case DeployScriptArtifactType.trg:
      case DeployScriptArtifactType.fun:
      case DeployScriptArtifactType.pck:
      case DeployScriptArtifactType.blk:
      case DeployScriptArtifactType.audit:
        return base;
    }
  }

  ScriptDirectiveSetting settingFor(String directiveId) {
    final existing = directives[directiveId];
    if (existing != null) return existing;
    final def = SqlScriptDirectivesCatalog.byId(directiveId);
    return def != null
        ? ScriptDirectiveSetting.defaultFor(def)
        : const ScriptDirectiveSetting();
  }

  bool get hasAnyActiveRule {
    if (customHeader.trim().isNotEmpty || customFooter.trim().isNotEmpty) {
      return true;
    }
    return directives.values.any((d) => d.enabled);
  }

  int get activeDirectivesCount =>
      directives.values.where((d) => d.enabled).length;

  DeployScriptTypeConfig copyWith({
    Map<String, ScriptDirectiveSetting>? directives,
    String? customHeader,
    String? customFooter,
  }) {
    return DeployScriptTypeConfig(
      directives:
          directives ??
          Map<String, ScriptDirectiveSetting>.from(this.directives),
      customHeader: customHeader ?? this.customHeader,
      customFooter: customFooter ?? this.customFooter,
    );
  }

  DeployScriptTypeConfig withDirective(
    String directiveId,
    ScriptDirectiveSetting setting,
  ) {
    final next = Map<String, ScriptDirectiveSetting>.from(directives);
    next[directiveId] = setting;
    return copyWith(directives: next);
  }

  /// Aplica la configuración al contenido [body] del script para el [type] dado.
  ///
  /// Orden de ensamblado:
  /// `[Comandos en Inicio] -> [Header libre] -> [Cuerpo (transformado si aplica)] -> [Footer libre] -> [Comandos en Final]`
  ///
  /// Si el script ya contiene alguno de los comandos configurados, no lo duplica
  /// y respeta las directivas `SET SQLTERMINATOR` embebidas en el cuerpo.
  String applyToScript(String body, DeployScriptArtifactType type) {
    final startCommands = <String>[];
    final endCommands = <String>[];

    for (final def in SqlScriptDirectivesCatalog.all) {
      final setting = settingFor(def.id);
      if (!setting.enabled) continue;
      final cmd = setting.resolveCommandText(def.id);
      if (cmd == null || cmd.trim().isEmpty) continue;
      if (containsDirectiveInScript(body, def.id, setting)) continue;
      if (setting.placement == ScriptCommandPlacement.start) {
        startCommands.add(cmd);
      } else {
        endCommands.add(cmd);
      }
    }

    var transformedBody = body;
    final terminatorSetting = settingFor(
      SqlScriptDirectivesCatalog.idSqlTerminator,
    );
    final hasEmbeddedTerminatorDirective = _hasSqlTerminatorDirective(body);
    if (type.supportsSqlTerminatorTransform &&
        (terminatorSetting.enabled || hasEmbeddedTerminatorDirective)) {
      if (terminatorSetting.enabled &&
          terminatorSetting.mode == DirectiveValueMode.off) {
        transformedBody = transformSqlTerminators(
          transformedBody,
          turnOff: true,
        );
      } else if (terminatorSetting.enabled &&
          terminatorSetting.mode == DirectiveValueMode.custom) {
        final ch = terminatorSetting.customChar.trim().isNotEmpty
            ? terminatorSetting.customChar.trim()[0]
            : '~';
        transformedBody = transformSqlTerminators(
          transformedBody,
          turnOff: false,
          customChar: ch,
        );
      } else {
        // Solo hay directivas SET SQLTERMINATOR embebidas en el script:
        // arrancar en modo estándar (;) y obedecer cada SET SQLTERMINATOR en línea.
        transformedBody = transformSqlTerminators(
          transformedBody,
          turnOff: false,
          customChar: ';',
        );
      }
    }

    final trimmedHeader = customHeader.trim();
    final trimmedFooter = customFooter.trim();

    if (startCommands.isEmpty &&
        endCommands.isEmpty &&
        trimmedHeader.isEmpty &&
        trimmedFooter.isEmpty) {
      return transformedBody;
    }

    final parts = <String>[];
    if (startCommands.isNotEmpty) {
      parts.add(startCommands.join('\n'));
    }
    if (trimmedHeader.isNotEmpty) {
      parts.add(trimmedHeader);
    }

    final cleanBody = transformedBody.trimRight();
    if (cleanBody.isNotEmpty) {
      parts.add(cleanBody);
    }

    if (trimmedFooter.isNotEmpty) {
      parts.add(trimmedFooter);
    }
    if (endCommands.isNotEmpty) {
      parts.add(endCommands.join('\n'));
    }

    return '${parts.join('\n')}\n';
  }

  /// Transforma los `;` terminadores de sentencias SQL externas según la configuración
  /// de `SET SQLTERMINATOR`:
  /// - Si [turnOff] es `true`: remueve `;` y agrega `\n/` (salvo que ya siga un `/`).
  /// - Si [turnOff] es `false` y [customChar] se especifica: reemplaza `;` por [customChar].
  ///
  /// Respeta literales `'...'`, `q'[...]'`, comentarios `--` / `/*...*/` y bloques PL/SQL
  /// de nivel superior (`DECLARE ... BEGIN ... END;` o `BEGIN ... END;`) cuyos `;` internos
  /// pertenecen a PL/SQL y no deben alterarse.
  static String transformSqlTerminators(
    String input, {
    required bool turnOff,
    String customChar = '~',
  }) {
    if (input.isEmpty) return input;
    final normalized = input.replaceAll('\r\n', '\n');
    final out = StringBuffer();
    final len = normalized.length;

    var i = 0;
    var inPlsqlBlock = false;
    var plsqlDepth = 0;
    var activeTurnOff = turnOff;
    var activeCustomChar = customChar;

    final sqlTerminatorLineRegex = RegExp(
      r'^[ \t]*SET[ \t]+SQLTERMINATOR[ \t]+([^\s;]+)[ \t]*;?[ \t]*(?:--.*)?$',
      caseSensitive: false,
    );

    bool isWordBoundaryBefore(int idx) {
      if (idx <= 0) return true;
      final c = normalized.codeUnitAt(idx - 1);
      return !_isIdentChar(c);
    }

    bool isWordBoundaryAfter(int idx) {
      if (idx >= len) return true;
      final c = normalized.codeUnitAt(idx);
      return !_isIdentChar(c);
    }

    String? matchKeywordAt(int idx, List<String> keywords) {
      if (!isWordBoundaryBefore(idx)) return null;
      for (final kw in keywords) {
        final endIdx = idx + kw.length;
        if (endIdx <= len &&
            normalized.substring(idx, endIdx).toUpperCase() == kw &&
            isWordBoundaryAfter(endIdx)) {
          return kw;
        }
      }
      return null;
    }

    while (i < len) {
      final ch = normalized[i];

      // 1. Comentario de línea --
      if (ch == '-' && i + 1 < len && normalized[i + 1] == '-') {
        final nl = normalized.indexOf('\n', i);
        if (nl == -1) {
          out.write(normalized.substring(i));
          break;
        }
        out.write(normalized.substring(i, nl + 1));
        i = nl + 1;
        continue;
      }

      // 2. Comentario de bloque /* ... */
      if (ch == '/' && i + 1 < len && normalized[i + 1] == '*') {
        final endComment = normalized.indexOf('*/', i + 2);
        if (endComment == -1) {
          out.write(normalized.substring(i));
          break;
        }
        out.write(normalized.substring(i, endComment + 2));
        i = endComment + 2;
        continue;
      }

      // 3. Literal q'...' (ej. q'[...]', q'{...}', q'~...~')
      if ((ch == 'q' || ch == 'Q') && i + 2 < len && normalized[i + 1] == "'") {
        final openDelim = normalized[i + 2];
        final closeDelim = _closingQDelimiter(openDelim);
        final closeSeq = "$closeDelim'";
        final endQ = normalized.indexOf(closeSeq, i + 3);
        if (endQ != -1) {
          out.write(normalized.substring(i, endQ + 2));
          i = endQ + 2;
          continue;
        }
      }

      // 4. String literal '...'
      if (ch == "'") {
        final start = i;
        i++;
        while (i < len) {
          if (normalized[i] == "'") {
            if (i + 1 < len && normalized[i + 1] == "'") {
              i += 2;
              continue;
            }
            i++;
            break;
          }
          i++;
        }
        out.write(normalized.substring(start, i));
        continue;
      }

      // 5. Detección de SET SQLTERMINATOR embebido al inicio de línea
      if (!inPlsqlBlock && (i == 0 || normalized[i - 1] == '\n')) {
        final nl = normalized.indexOf('\n', i);
        final lineEnd = nl == -1 ? len : nl;
        final lineText = normalized.substring(i, lineEnd);
        final match = sqlTerminatorLineRegex.firstMatch(lineText);
        if (match != null) {
          final arg = match.group(1)!.toUpperCase();
          if (arg == 'OFF') {
            activeTurnOff = true;
          } else if (arg == 'ON') {
            activeTurnOff = false;
            activeCustomChar = ';';
          } else {
            activeTurnOff = false;
            activeCustomChar = match.group(1)![0];
          }
          out.write(lineText);
          if (nl != -1) {
            out.write('\n');
            i = nl + 1;
          } else {
            i = len;
          }
          continue;
        }
      }

      // 6. Detección de bloque PL/SQL de nivel superior (DECLARE / BEGIN ... END)
      final kw = matchKeywordAt(i, const ['DECLARE', 'BEGIN', 'END']);
      if (kw != null) {
        if (kw == 'DECLARE' && !inPlsqlBlock) {
          inPlsqlBlock = true;
          plsqlDepth = 0;
        } else if (kw == 'BEGIN') {
          if (!inPlsqlBlock) {
            inPlsqlBlock = true;
            plsqlDepth = 1;
          } else {
            plsqlDepth++;
          }
        } else if (kw == 'END' && inPlsqlBlock) {
          if (plsqlDepth > 0) {
            plsqlDepth--;
          }
          if (plsqlDepth == 0) {
            // Consumir hasta el ';' de END [label]; y salir del bloque PL/SQL
            out.write(normalized.substring(i, i + kw.length));
            i += kw.length;
            while (i < len && normalized[i] != ';' && normalized[i] != '\n') {
              out.write(normalized[i]);
              i++;
            }
            if (i < len && normalized[i] == ';') {
              out.write(';');
              i++;
            }
            inPlsqlBlock = false;
            continue;
          }
        }
        out.write(normalized.substring(i, i + kw.length));
        i += kw.length;
        continue;
      }

      // 6. Barra '/' sola en línea cierra cualquier bloque PL/SQL activo
      if (ch == '/' && inPlsqlBlock && _isStandaloneSlash(normalized, i)) {
        inPlsqlBlock = false;
        plsqlDepth = 0;
        out.write('/');
        i++;
        continue;
      }

      // 7. Terminador ';' fuera de bloques PL/SQL
      if (ch == ';' && !inPlsqlBlock) {
        if (activeTurnOff) {
          if (_hasFollowingSlash(normalized, i + 1)) {
            // Ya existe un '/' inmediatamente después, solo omitimos el ';'
          } else {
            out.write('\n/');
          }
        } else {
          out.write(activeCustomChar);
        }
        i++;
        continue;
      }

      out.write(ch);
      i++;
    }

    return out.toString();
  }

  static bool _isIdentChar(int codeUnit) {
    return (codeUnit >= 65 && codeUnit <= 90) ||
        (codeUnit >= 97 && codeUnit <= 122) ||
        (codeUnit >= 48 && codeUnit <= 57) ||
        codeUnit == 95 || // _
        codeUnit == 36; // $
  }

  static String _closingQDelimiter(String open) {
    switch (open) {
      case '[':
        return ']';
      case '{':
        return '}';
      case '<':
        return '>';
      case '(':
        return ')';
      default:
        return open;
    }
  }

  static bool _isStandaloneSlash(String text, int slashIndex) {
    var left = slashIndex - 1;
    while (left >= 0 && (text[left] == ' ' || text[left] == '\t')) {
      left--;
    }
    if (left >= 0 && text[left] != '\n') return false;
    var right = slashIndex + 1;
    while (right < text.length && (text[right] == ' ' || text[right] == '\t')) {
      right++;
    }
    return right >= text.length || text[right] == '\n';
  }

  static bool _hasFollowingSlash(String text, int startIndex) {
    var idx = startIndex;
    while (idx < text.length &&
        (text[idx] == ' ' || text[idx] == '\t' || text[idx] == '\n')) {
      idx++;
    }
    return idx < text.length &&
        text[idx] == '/' &&
        _isStandaloneSlash(text, idx);
  }

  static bool _hasSqlTerminatorDirective(String body) {
    final normalized = body.replaceAll('\r\n', '\n');
    final regex = RegExp(
      r'^[ \t]*SET[ \t]+SQLTERMINATOR[ \t]+\S+',
      caseSensitive: false,
      multiLine: true,
    );
    return regex.hasMatch(normalized);
  }

  /// Verifica si [body] ya contiene la directiva indicada por [directiveId]
  /// (insensible a mayúsculas/espacios extra), para no duplicarla.
  static bool containsDirectiveInScript(
    String body,
    String directiveId,
    ScriptDirectiveSetting setting,
  ) {
    final lines = body.replaceAll('\r\n', '\n').split('\n');
    for (final rawLine in lines) {
      final line = rawLine.trim().toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
      if (line.isEmpty || line.startsWith('--')) continue;

      switch (directiveId) {
        case SqlScriptDirectivesCatalog.idDefine:
          if (RegExp(r'^SET\s+DEF(?:INE)?\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idSqlTerminator:
          final m = RegExp(r'^SET\s+SQLTERMINATOR\s+(\S+)').firstMatch(line);
          if (m != null) {
            final arg = m.group(1)!;
            if (setting.mode == DirectiveValueMode.on) {
              if (arg == 'ON') return true;
            } else {
              if (arg != 'ON') return true;
            }
          }
          break;
        case SqlScriptDirectivesCatalog.idSqlTerminatorEnd:
          if (RegExp(r'^SET\s+SQLTERMINATOR\s+ON\b').hasMatch(line)) {
            return true;
          }
          break;
        case SqlScriptDirectivesCatalog.idSqlBlankLines:
          if (RegExp(r'^SET\s+SQLBLANKLINES\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idServerOutput:
          if (RegExp(r'^SET\s+SERVEROUTPUT\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idVerify:
          if (RegExp(r'^SET\s+VER(?:IFY)?\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idFeedback:
          if (RegExp(r'^SET\s+FEED(?:BACK)?\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idEcho:
          if (RegExp(r'^SET\s+ECHO\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idWheneverSqlError:
          if (RegExp(r'^WHENEVER\s+SQLERROR\b').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idCommit:
          if (RegExp(r'^COMMIT\s*;?$').hasMatch(line)) return true;
          break;
        case SqlScriptDirectivesCatalog.idExit:
          if (RegExp(r'^EXIT\s*;?$').hasMatch(line)) return true;
          break;
      }
    }
    return false;
  }

  Map<String, dynamic> toJson() => {
    'directives': {
      for (final entry in directives.entries) entry.key: entry.value.toJson(),
    },
    'customHeader': customHeader,
    'customFooter': customFooter,
  };

  factory DeployScriptTypeConfig.fromJson(Map<String, dynamic> json) {
    final rawDirectives = json['directives'];
    final map = <String, ScriptDirectiveSetting>{};
    for (final def in SqlScriptDirectivesCatalog.all) {
      if (rawDirectives is Map && rawDirectives[def.id] is Map) {
        map[def.id] = ScriptDirectiveSetting.fromJson(
          Map<String, dynamic>.from(rawDirectives[def.id] as Map),
          def,
        );
      } else {
        map[def.id] = ScriptDirectiveSetting.defaultFor(def);
      }
    }
    return DeployScriptTypeConfig(
      directives: map,
      customHeader: json['customHeader']?.toString() ?? '',
      customFooter: json['customFooter']?.toString() ?? '',
    );
  }
}

/// Configuración de visibilidad de una columna individual de exportación
/// (tanto para el archivo `.xlsx` como para el script de auditoría `PASEAMBIENTESCRIPT`).
class DeployExportColumnConfig {
  final String name;
  final bool enabled;

  const DeployExportColumnConfig({required this.name, this.enabled = true});

  DeployExportColumnConfig copyWith({String? name, bool? enabled}) {
    return DeployExportColumnConfig(
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, dynamic> toJson() => {'name': name, 'enabled': enabled};

  factory DeployExportColumnConfig.fromJson(Map<String, dynamic> json) {
    return DeployExportColumnConfig(
      name: json['name']?.toString() ?? '',
      enabled: json['enabled'] != false,
    );
  }
}

/// Configuración global del orden y visibilidad de columnas para:
/// 1. Archivo Excel `.xlsx` (`excelColumns`)
/// 2. Script SQL de auditoría `PASEAMBIENTESCRIPT` (`auditColumns`)
class DeployExportColumnsConfig {
  static const String colNuOrden = 'NU_ORDEN';

  final List<DeployExportColumnConfig> excelColumns;
  final List<DeployExportColumnConfig> auditColumns;

  const DeployExportColumnsConfig({
    required this.excelColumns,
    required this.auditColumns,
  });

  static List<DeployExportColumnConfig> defaultExcelColumns() => const [
    DeployExportColumnConfig(name: 'NM_SCRIPT', enabled: true),
    DeployExportColumnConfig(name: 'FE_ACTU', enabled: true),
    DeployExportColumnConfig(name: 'FE_PASE', enabled: true),
    DeployExportColumnConfig(name: 'CD_USUARIO_AUTORIZADOR', enabled: true),
    DeployExportColumnConfig(name: 'CD_USUARIO_PASE', enabled: true),
    DeployExportColumnConfig(name: 'VERSION', enabled: true),
    DeployExportColumnConfig(name: 'Tipo Solicitud', enabled: true),
    DeployExportColumnConfig(name: 'Solicitud', enabled: true),
    DeployExportColumnConfig(name: 'HR_EJECUCION', enabled: true),
    DeployExportColumnConfig(name: 'NU_APROBACION_AZURE_DEVOP', enabled: true),
    DeployExportColumnConfig(name: colNuOrden, enabled: true),
  ];

  static List<DeployExportColumnConfig> defaultAuditColumns() => const [
    DeployExportColumnConfig(name: 'Version', enabled: true),
    DeployExportColumnConfig(name: 'NM_SCRIPT', enabled: true),
    DeployExportColumnConfig(name: 'FE_ACTU', enabled: true),
    DeployExportColumnConfig(name: 'FE_PASE', enabled: true),
    DeployExportColumnConfig(name: 'CD_USUARIO_AUTORIZADOR', enabled: true),
    DeployExportColumnConfig(name: 'CD_USUARIO_PASE', enabled: true),
    DeployExportColumnConfig(name: 'ST_PASE', enabled: true),
    DeployExportColumnConfig(name: 'TP_SOLICITUD', enabled: true),
    DeployExportColumnConfig(name: 'NU_SOLICITUD', enabled: true),
    DeployExportColumnConfig(name: 'TX_ERROR', enabled: true),
    DeployExportColumnConfig(name: 'ID_PROCESO', enabled: true),
    DeployExportColumnConfig(name: 'HR_EJECUCION', enabled: true),
    DeployExportColumnConfig(name: 'NU_APROBACION_AZURE_DEVOP', enabled: true),
    DeployExportColumnConfig(name: colNuOrden, enabled: false),
  ];

  factory DeployExportColumnsConfig.defaults() {
    return DeployExportColumnsConfig(
      excelColumns: defaultExcelColumns(),
      auditColumns: defaultAuditColumns(),
    );
  }

  List<String> get activeExcelColumnNames =>
      excelColumns.where((c) => c.enabled).map((c) => c.name).toList();

  List<String> get activeAuditColumnNames =>
      auditColumns.where((c) => c.enabled).map((c) => c.name).toList();

  DeployExportColumnsConfig copyWith({
    List<DeployExportColumnConfig>? excelColumns,
    List<DeployExportColumnConfig>? auditColumns,
  }) {
    return DeployExportColumnsConfig(
      excelColumns: excelColumns ?? List.of(this.excelColumns),
      auditColumns: auditColumns ?? List.of(this.auditColumns),
    );
  }

  DeployExportColumnsConfig reorderExcel(int oldIndex, int newIndex) {
    final next = List<DeployExportColumnConfig>.from(excelColumns);
    var target = newIndex;
    if (oldIndex < target) target -= 1;
    final item = next.removeAt(oldIndex);
    next.insert(target, item);
    return copyWith(excelColumns: next);
  }

  DeployExportColumnsConfig reorderAudit(int oldIndex, int newIndex) {
    final next = List<DeployExportColumnConfig>.from(auditColumns);
    var target = newIndex;
    if (oldIndex < target) target -= 1;
    final item = next.removeAt(oldIndex);
    next.insert(target, item);
    return copyWith(auditColumns: next);
  }

  DeployExportColumnsConfig toggleExcel(String name, bool enabled) {
    return copyWith(
      excelColumns: [
        for (final c in excelColumns)
          c.name == name ? c.copyWith(enabled: enabled) : c,
      ],
    );
  }

  DeployExportColumnsConfig toggleAudit(String name, bool enabled) {
    return copyWith(
      auditColumns: [
        for (final c in auditColumns)
          c.name == name ? c.copyWith(enabled: enabled) : c,
      ],
    );
  }

  DeployExportColumnsConfig setAllExcel(bool enabled) {
    return copyWith(
      excelColumns: [
        for (final c in excelColumns) c.copyWith(enabled: enabled),
      ],
    );
  }

  DeployExportColumnsConfig setAllAudit(bool enabled) {
    return copyWith(
      auditColumns: [
        for (final c in auditColumns) c.copyWith(enabled: enabled),
      ],
    );
  }

  DeployExportColumnsConfig resetExcel() =>
      copyWith(excelColumns: defaultExcelColumns());

  DeployExportColumnsConfig resetAudit() =>
      copyWith(auditColumns: defaultAuditColumns());

  Map<String, dynamic> toJson() => {
    'excelColumns': [for (final c in excelColumns) c.toJson()],
    'auditColumns': [for (final c in auditColumns) c.toJson()],
  };

  factory DeployExportColumnsConfig.fromJson(Map<String, dynamic>? json) {
    if (json == null) return DeployExportColumnsConfig.defaults();

    List<DeployExportColumnConfig> mergeWithDefaults(
      dynamic rawList,
      List<DeployExportColumnConfig> defaults,
    ) {
      if (rawList is! List) return List.of(defaults);
      final defaultByName = {for (final d in defaults) d.name: d};
      final result = <DeployExportColumnConfig>[];
      final seen = <String>{};

      for (final item in rawList) {
        if (item is! Map) continue;
        final parsed = DeployExportColumnConfig.fromJson(
          Map<String, dynamic>.from(item),
        );
        if (parsed.name.isEmpty ||
            !defaultByName.containsKey(parsed.name) ||
            !seen.add(parsed.name)) {
          continue;
        }
        result.add(parsed);
      }

      for (final def in defaults) {
        if (seen.add(def.name)) {
          result.add(def);
        }
      }
      return result;
    }

    return DeployExportColumnsConfig(
      excelColumns: mergeWithDefaults(
        json['excelColumns'],
        defaultExcelColumns(),
      ),
      auditColumns: mergeWithDefaults(
        json['auditColumns'],
        defaultAuditColumns(),
      ),
    );
  }
}

/// Configuración global de generación de scripts indexada por tipo de artefacto.
class DeployScriptConfig {
  final Map<DeployScriptArtifactType, DeployScriptTypeConfig> byType;
  final DeployExportColumnsConfig columnsConfig;

  DeployScriptConfig({
    this.byType = const {},
    DeployExportColumnsConfig? columnsConfig,
  }) : columnsConfig = columnsConfig ?? DeployExportColumnsConfig.defaults();

  factory DeployScriptConfig.empty() {
    return DeployScriptConfig(
      byType: {
        for (final type in DeployScriptArtifactType.values)
          type: DeployScriptTypeConfig.empty(),
      },
      columnsConfig: DeployExportColumnsConfig.defaults(),
    );
  }

  /// Configuración inicial por defecto para toda la aplicación.
  /// Activa las directivas recomendadas para `rn`, `sql` y `rsql`.
  factory DeployScriptConfig.defaults() {
    return DeployScriptConfig(
      byType: {
        for (final type in DeployScriptArtifactType.values)
          type: DeployScriptTypeConfig.defaultFor(type),
      },
      columnsConfig: DeployExportColumnsConfig.defaults(),
    );
  }

  DeployScriptTypeConfig configFor(DeployScriptArtifactType type) {
    return byType[type] ?? DeployScriptTypeConfig.empty();
  }

  DeployScriptConfig copyWith({
    Map<DeployScriptArtifactType, DeployScriptTypeConfig>? byType,
    DeployExportColumnsConfig? columnsConfig,
  }) {
    return DeployScriptConfig(
      byType: byType ?? this.byType,
      columnsConfig: columnsConfig ?? this.columnsConfig,
    );
  }

  DeployScriptConfig copyWithType(
    DeployScriptArtifactType type,
    DeployScriptTypeConfig config,
  ) {
    final next = Map<DeployScriptArtifactType, DeployScriptTypeConfig>.from(
      byType,
    );
    next[type] = config;
    return copyWith(byType: next);
  }

  DeployScriptConfig copyWithColumns(DeployExportColumnsConfig columnsConfig) {
    return copyWith(columnsConfig: columnsConfig);
  }

  DeployScriptConfig copyTypeSettingsTo({
    required DeployScriptArtifactType source,
    required Iterable<DeployScriptArtifactType> targets,
  }) {
    final src = configFor(source);
    final next = Map<DeployScriptArtifactType, DeployScriptTypeConfig>.from(
      byType,
    );
    for (final target in targets) {
      if (target == source) continue;
      next[target] = DeployScriptTypeConfig(
        directives: {
          for (final entry in src.directives.entries) entry.key: entry.value,
        },
        customHeader: src.customHeader,
        customFooter: src.customFooter,
      );
    }
    return copyWith(byType: next);
  }

  String applyForCategory(String category, String body) {
    final type = DeployScriptArtifactType.fromCategory(category);
    if (type == null) return body;
    return configFor(type).applyToScript(body, type);
  }

  Map<String, dynamic> toJson() => {
    'byType': {
      for (final entry in byType.entries) entry.key.name: entry.value.toJson(),
    },
    'columnsConfig': columnsConfig.toJson(),
  };

  String toJsonString() => jsonEncode(toJson());

  factory DeployScriptConfig.fromJson(Map<String, dynamic> json) {
    final rawByType = json['byType'];
    final map = <DeployScriptArtifactType, DeployScriptTypeConfig>{};
    for (final type in DeployScriptArtifactType.values) {
      if (rawByType is Map && rawByType[type.name] is Map) {
        map[type] = DeployScriptTypeConfig.fromJson(
          Map<String, dynamic>.from(rawByType[type.name] as Map),
        );
      } else {
        map[type] = DeployScriptTypeConfig.empty();
      }
    }
    final rawCols = json['columnsConfig'];
    return DeployScriptConfig(
      byType: map,
      columnsConfig: rawCols is Map
          ? DeployExportColumnsConfig.fromJson(
              Map<String, dynamic>.from(rawCols),
            )
          : DeployExportColumnsConfig.defaults(),
    );
  }

  factory DeployScriptConfig.fromJsonString(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is Map<String, dynamic>) {
      return DeployScriptConfig.fromJson(decoded);
    }
    if (decoded is Map) {
      return DeployScriptConfig.fromJson(Map<String, dynamic>.from(decoded));
    }
    return DeployScriptConfig.empty();
  }
}

import 'dart:io';

import 'reverse_sql_config.dart';

/// Representa un script SQL o archivo de ingeniería inversa (RSQL) con su
/// identificador, nombre, contenido y fecha de creación en la base de datos del servidor.
class DeployTicketScript {
  final String? id;
  final String nombre;
  final String contenido;
  final DateTime? createdAt;

  const DeployTicketScript({
    this.id,
    required this.nombre,
    this.contenido = '',
    this.createdAt,
  });

  DeployTicketScript copyWith({
    String? id,
    String? nombre,
    String? contenido,
    DateTime? createdAt,
  }) {
    return DeployTicketScript(
      id: id ?? this.id,
      nombre: nombre ?? this.nombre,
      contenido: contenido ?? this.contenido,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  factory DeployTicketScript.fromJson(dynamic json) {
    if (json == null) {
      return const DeployTicketScript(nombre: '');
    }
    if (json is String) {
      return DeployTicketScript(nombre: json.trim());
    }
    if (json is Map<String, dynamic>) {
      DateTime? parseDate(dynamic val) {
        if (val == null || val is! String) return null;
        return DateTime.tryParse(val);
      }

      return DeployTicketScript(
        id: json['id']?.toString(),
        nombre: json['nombre']?.toString() ?? '',
        contenido: json['contenido']?.toString() ?? '',
        createdAt: parseDate(json['createdAt']),
      );
    }
    return DeployTicketScript(nombre: json.toString().trim());
  }

  Map<String, dynamic> toJson() {
    return {
      if (id != null) 'id': id,
      'nombre': nombre,
      'contenido': contenido,
      if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
    };
  }

  Map<String, dynamic> toJsonForPayload() {
    return {
      if (id != null && id!.isNotEmpty) 'id': id,
      'nombre': nombre,
      'contenido': contenido,
    };
  }

  @override
  String toString() => nombre;
}

/// Elemento del orden general de ejecución para los artefactos/scripts de un ticket.
class DeployTicketOrderItem {
  final String categoria;
  final String nombre;
  final int nuOrden;

  /// Parte 1-based cuando un archivo RSQL (`.yaml`) tiene `split_file: true`
  /// y genera múltiples archivos SQL independientes (`P1`, `P2`, `P3`...).
  /// Es `null` para artefactos no divididos.
  final int? splitPart;

  const DeployTicketOrderItem({
    required this.categoria,
    required this.nombre,
    required this.nuOrden,
    this.splitPart,
  });

  /// Normaliza el nombre por categoría para empatar artefactos registrados en `index.txt`
  /// (donde `SQL` y `BLK` omiten `.sql`/`.pls` y `RSQL` puede tener o no `.yaml`/`.yml`).
  static String normalizeNameForIdentity(String categoria, String nombre) {
    final cat = categoria.trim().toUpperCase();
    var clean = nombre.trim().toLowerCase();
    if (cat == 'SQL' || cat == 'BLK') {
      clean = clean.replaceAll(
        RegExp(r'\.(sql|pls)$', caseSensitive: false),
        '',
      );
    } else if (cat == 'RSQL') {
      clean = clean.replaceAll(
        RegExp(r'\.(yaml|yml|sql)$', caseSensitive: false),
        '',
      );
    }
    return clean;
  }

  /// Clave base del artefacto sin distinguir parte split (ej. `RSQL::datos`).
  String get baseIdentityKey =>
      '${categoria.trim().toUpperCase()}::${normalizeNameForIdentity(categoria, nombre)}';

  String get identityKey =>
      splitPart != null ? '$baseIdentityKey#P$splitPart' : baseIdentityKey;

  DeployTicketOrderItem copyWith({
    String? categoria,
    String? nombre,
    int? nuOrden,
    int? splitPart,
    bool clearSplitPart = false,
  }) {
    return DeployTicketOrderItem(
      categoria: categoria ?? this.categoria,
      nombre: nombre ?? this.nombre,
      nuOrden: nuOrden ?? this.nuOrden,
      splitPart: clearSplitPart ? null : (splitPart ?? this.splitPart),
    );
  }

  factory DeployTicketOrderItem.fromJson(dynamic json) {
    if (json is Map<String, dynamic>) {
      final rawSplit = json['splitPart'] ?? json['split_part'];
      int? parsedSplit;
      if (rawSplit is int && rawSplit > 0) {
        parsedSplit = rawSplit;
      } else if (rawSplit != null) {
        final v = int.tryParse(rawSplit.toString().trim());
        if (v != null && v > 0) parsedSplit = v;
      }
      return DeployTicketOrderItem(
        categoria: (json['categoria'] ?? '').toString().trim().toUpperCase(),
        nombre: (json['nombre'] ?? '').toString().trim(),
        nuOrden: json['nuOrden'] is int
            ? json['nuOrden'] as int
            : int.tryParse(
                    (json['nuOrden'] ?? json['nu_orden'] ?? '0').toString(),
                  ) ??
                  0,
        splitPart: parsedSplit,
      );
    }
    if (json is Map) {
      return DeployTicketOrderItem.fromJson(Map<String, dynamic>.from(json));
    }
    return const DeployTicketOrderItem(categoria: '', nombre: '', nuOrden: 0);
  }

  Map<String, dynamic> toJson() => {
    'categoria': categoria,
    'nombre': nombre,
    'nuOrden': nuOrden,
    if (splitPart != null) 'splitPart': splitPart,
  };
}

/// Modelo que representa un Ticket de Despliegue / Ficha de Pase Git
/// para la gestión de pases de base de datos e integración con el archivo index.txt.
class DeployTicket {
  /// Lista de tipos de solicitud sugeridos/recomendados tanto en la consulta
  /// como en la creación/edición de tickets de despliegue.
  static const List<String> tiposSolicitudSugerencias = [
    'FreshServer',
    'Matriz',
    'Mesa de servicio',
    'Sysid',
    'Satelite',
  ];

  final String id;
  final int version;
  final String autoriza;
  final String? url;
  final String tipoSolicitud;
  final String numeroSolicitud;
  final List<String> reglasNegocio;
  final List<String> procedimientos;
  final List<String> paquetes;
  final List<String> funciones;
  final List<DeployTicketScript> sql;
  final List<DeployTicketScript> reverseSql;
  final List<String> objetos;
  final List<String> triggers;
  final List<DeployTicketScript> bloqueLogico;
  final List<DeployTicketOrderItem> ordenEjecucion;
  final List<String> noteIds;
  final String? database;
  final String? databaseDestino;
  final String? hrEjecucion;
  final String? rutaDirectorioLocal;
  final String? rutaRepositorio;
  final String usuarioCrea;
  final String? usuarioActualiza;
  final DateTime? fechaCreacion;
  final DateTime? fechaModificacion;

  const DeployTicket({
    this.id = '',
    this.version = 1,
    this.autoriza = '',
    this.url,
    this.tipoSolicitud = '',
    this.numeroSolicitud = '',
    this.reglasNegocio = const [],
    this.procedimientos = const [],
    this.paquetes = const [],
    this.funciones = const [],
    this.sql = const [],
    this.reverseSql = const [],
    this.objetos = const [],
    this.triggers = const [],
    this.bloqueLogico = const [],
    this.ordenEjecucion = const [],
    this.noteIds = const [],
    this.database,
    this.databaseDestino,
    this.hrEjecucion,
    this.rutaDirectorioLocal,
    this.rutaRepositorio,
    this.usuarioCrea = '',
    this.usuarioActualiza,
    this.fechaCreacion,
    this.fechaModificacion,
  });

  bool get isPersisted => id.isNotEmpty;

  List<String> get sqlNames =>
      sql.map((e) => e.nombre).where((e) => e.isNotEmpty).toList();
  List<String> get reverseSqlNames =>
      reverseSql.map((e) => e.nombre).where((e) => e.isNotEmpty).toList();
  List<String> get bloqueLogicoNames =>
      bloqueLogico.map((e) => e.nombre).where((e) => e.isNotEmpty).toList();

  DeployTicket copyWith({
    String? id,
    int? version,
    String? autoriza,
    String? url,
    String? tipoSolicitud,
    String? numeroSolicitud,
    List<String>? reglasNegocio,
    List<String>? procedimientos,
    List<String>? paquetes,
    List<String>? funciones,
    List<DeployTicketScript>? sql,
    List<DeployTicketScript>? reverseSql,
    List<String>? objetos,
    List<String>? triggers,
    List<DeployTicketOrderItem>? ordenEjecucion,
    List<DeployTicketScript>? bloqueLogico,
    List<String>? noteIds,
    String? database,
    String? databaseDestino,
    String? hrEjecucion,
    String? rutaDirectorioLocal,
    String? rutaRepositorio,
    String? usuarioCrea,
    String? usuarioActualiza,
    DateTime? fechaCreacion,
    DateTime? fechaModificacion,
  }) {
    return DeployTicket(
      id: id ?? this.id,
      version: version ?? this.version,
      autoriza: autoriza ?? this.autoriza,
      url: url ?? this.url,
      tipoSolicitud: tipoSolicitud ?? this.tipoSolicitud,
      numeroSolicitud: numeroSolicitud ?? this.numeroSolicitud,
      reglasNegocio: reglasNegocio ?? this.reglasNegocio,
      procedimientos: procedimientos ?? this.procedimientos,
      paquetes: paquetes ?? this.paquetes,
      funciones: funciones ?? this.funciones,
      sql: sql ?? this.sql,
      reverseSql: reverseSql ?? this.reverseSql,
      objetos: objetos ?? this.objetos,
      triggers: triggers ?? this.triggers,
      ordenEjecucion: ordenEjecucion ?? this.ordenEjecucion,
      bloqueLogico: bloqueLogico ?? this.bloqueLogico,
      noteIds: noteIds ?? this.noteIds,
      database: database ?? this.database,
      databaseDestino: databaseDestino ?? this.databaseDestino,
      hrEjecucion: hrEjecucion ?? this.hrEjecucion,
      rutaDirectorioLocal: rutaDirectorioLocal ?? this.rutaDirectorioLocal,
      rutaRepositorio: rutaRepositorio ?? this.rutaRepositorio,
      usuarioCrea: usuarioCrea ?? this.usuarioCrea,
      usuarioActualiza: usuarioActualiza ?? this.usuarioActualiza,
      fechaCreacion: fechaCreacion ?? this.fechaCreacion,
      fechaModificacion: fechaModificacion ?? this.fechaModificacion,
    );
  }

  factory DeployTicket.fromJson(Map<String, dynamic> json) {
    List<String> parseStringList(dynamic val) {
      if (val == null) return const [];
      if (val is List) {
        return val
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList();
      }
      if (val is String) {
        return val
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
      return const [];
    }

    List<DeployTicketScript> parseScriptList(dynamic val) {
      if (val == null) return const [];
      if (val is List) {
        return val
            .map((e) => DeployTicketScript.fromJson(e))
            .where((e) => e.nombre.isNotEmpty)
            .toList();
      }
      if (val is String) {
        return val
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .map((name) => DeployTicketScript(nombre: name))
            .toList();
      }
      return const [];
    }

    DateTime? parseDate(dynamic val) {
      if (val == null || val is! String) return null;
      return DateTime.tryParse(val);
    }

    List<DeployTicketOrderItem> parseOrdenList(dynamic val) {
      if (val == null || val is! List) return const [];
      final parsed = val
          .map((e) => DeployTicketOrderItem.fromJson(e))
          .where((e) => e.categoria.isNotEmpty && e.nombre.isNotEmpty)
          .toList();
      parsed.sort((a, b) => a.nuOrden.compareTo(b.nuOrden));
      return parsed;
    }

    return DeployTicket(
      id: json['id']?.toString() ?? '',
      version: json['version'] is int
          ? json['version'] as int
          : int.tryParse(json['version']?.toString() ?? '1') ?? 1,
      autoriza: json['autoriza']?.toString() ?? '',
      url: json['url']?.toString(),
      tipoSolicitud: json['tipoSolicitud']?.toString() ?? '',
      numeroSolicitud: json['numeroSolicitud']?.toString() ?? '',
      reglasNegocio: parseStringList(json['reglasNegocio']),
      procedimientos: parseStringList(json['procedimientos']),
      paquetes: parseStringList(json['paquetes']),
      funciones: parseStringList(json['funciones']),
      sql: parseScriptList(json['sql']),
      reverseSql: parseScriptList(json['reverseSql']),
      objetos: parseStringList(json['objetos']),
      triggers: parseStringList(json['triggers']),
      bloqueLogico: parseScriptList(json['bloqueLogico']),
      ordenEjecucion: parseOrdenList(
        json['ordenEjecucion'] ?? json['orden_ejecucion'],
      ),
      noteIds: parseStringList(json['noteIds'] ?? json['note_ids']),
      database: json['database']?.toString(),
      databaseDestino: json['databaseDestino']?.toString(),
      hrEjecucion: (json['hrEjecucion'] ?? json['hr_ejecucion'])?.toString(),
      rutaDirectorioLocal: json['rutaDirectorioLocal']?.toString(),
      rutaRepositorio: json['rutaRepositorio']?.toString(),
      usuarioCrea: json['usuarioCrea']?.toString() ?? '',
      usuarioActualiza: json['usuarioActualiza']?.toString(),
      fechaCreacion: parseDate(json['fechaCreacion']),
      fechaModificacion: parseDate(json['fechaModificacion']),
    );
  }

  Map<String, dynamic> toJsonForCreate() {
    String? joinOrNull(List<String> list) =>
        list.isEmpty ? null : list.join(',');

    List<Map<String, dynamic>>? scriptsOrNull(List<DeployTicketScript> list) {
      final valid = list.where((e) => e.nombre.isNotEmpty).toList();
      if (valid.isEmpty) return null;
      return valid.map((e) => e.toJsonForPayload()).toList();
    }

    return {
      'version': version,
      'autoriza': autoriza,
      'tipoSolicitud': tipoSolicitud,
      'numeroSolicitud': numeroSolicitud,
      'usuarioCrea': usuarioCrea,
      'url': url?.trim().isEmpty ?? true ? null : url!.trim(),
      'reglasNegocio': joinOrNull(reglasNegocio),
      'procedimientos': joinOrNull(procedimientos),
      'paquetes': joinOrNull(paquetes),
      'funciones': joinOrNull(funciones),
      'sql': scriptsOrNull(sql),
      'reverseSql': scriptsOrNull(reverseSql),
      'objetos': joinOrNull(objetos),
      'triggers': joinOrNull(triggers),
      'bloqueLogico': scriptsOrNull(bloqueLogico),
      'ordenEjecucion': ordenEjecucion.isEmpty
          ? null
          : resolvedExecutionOrder().map((e) => e.toJson()).toList(),
      'noteIds': joinOrNull(noteIds),
      'database': database?.trim().isEmpty ?? true ? null : database!.trim(),
      'databaseDestino': databaseDestino?.trim().isEmpty ?? true
          ? null
          : databaseDestino!.trim(),
      'hrEjecucion': hrEjecucion?.trim().isEmpty ?? true
          ? null
          : hrEjecucion!.trim(),
      'rutaDirectorioLocal': rutaDirectorioLocal?.trim().isEmpty ?? true
          ? null
          : rutaDirectorioLocal!.trim(),
      'rutaRepositorio': rutaRepositorio?.trim().isEmpty ?? true
          ? null
          : rutaRepositorio!.trim(),
      'id': null,
    };
  }

  Map<String, dynamic> toJsonForUpdate() {
    String? joinOrNull(List<String> list) =>
        list.isEmpty ? null : list.join(',');

    List<Map<String, dynamic>>? scriptsOrNull(List<DeployTicketScript> list) {
      final valid = list.where((e) => e.nombre.isNotEmpty).toList();
      if (valid.isEmpty) return null;
      return valid.map((e) => e.toJsonForPayload()).toList();
    }

    return {
      'version': version,
      'autoriza': autoriza,
      'tipoSolicitud': tipoSolicitud,
      'hrEjecucion': hrEjecucion?.trim().isEmpty ?? true
          ? null
          : hrEjecucion!.trim(),
      'numeroSolicitud': numeroSolicitud,
      'database': database ?? '',
      'databaseDestino': databaseDestino ?? '',
      'rutaDirectorioLocal': rutaDirectorioLocal?.trim().isEmpty ?? true
          ? null
          : rutaDirectorioLocal!.trim(),
      'rutaRepositorio': rutaRepositorio?.trim().isEmpty ?? true
          ? null
          : rutaRepositorio!.trim(),
      'usuarioActualiza': (usuarioActualiza?.trim().isNotEmpty ?? false)
          ? usuarioActualiza!.trim()
          : (Platform.environment['USERNAME'] ?? '').toUpperCase(),
      'url': url?.trim().isEmpty ?? true ? null : url!.trim(),
      'reglasNegocio': joinOrNull(reglasNegocio),
      'procedimientos': joinOrNull(procedimientos),
      'paquetes': joinOrNull(paquetes),
      'funciones': joinOrNull(funciones),
      'sql': scriptsOrNull(sql),
      'reverseSql': scriptsOrNull(reverseSql),
      'objetos': joinOrNull(objetos),
      'triggers': joinOrNull(triggers),
      'bloqueLogico': scriptsOrNull(bloqueLogico),
      'ordenEjecucion': ordenEjecucion.isEmpty
          ? null
          : resolvedExecutionOrder().map((e) => e.toJson()).toList(),
      'noteIds': joinOrNull(noteIds),
    };
  }

  /// Devuelve todos los artefactos actuales del ticket en el orden unificado de
  /// ejecución (`nuOrden` 1-based). Si [ordenEjecucion] contiene un orden previo,
  /// lo respeta para los elementos existentes y anexa al final cualquier artefacto
  /// nuevo que aún no estuviera en [ordenEjecucion].
  ///
  /// Para archivos RSQL (`.yaml`) divididos con `split_file: true`, cada grupo
  /// generado se representa como un ítem independiente (`splitPart`: 1, 2, 3...)
  /// para que pueda ordenarse por separado. Mantiene retrocompatibilidad con
  /// órdenes guardados previamente sin `splitPart`.
  List<DeployTicketOrderItem> resolvedExecutionOrder() {
    final defaults = defaultExecutionOrder();
    if (ordenEjecucion.isEmpty) return defaults;

    final bucketsByKey = <String, List<DeployTicketOrderItem>>{};
    for (final item in defaults) {
      bucketsByKey.putIfAbsent(item.identityKey, () => []).add(item);
    }

    final resolved = <DeployTicketOrderItem>[];

    final sortedSaved = List<DeployTicketOrderItem>.from(ordenEjecucion)
      ..sort((a, b) => a.nuOrden.compareTo(b.nuOrden));

    for (final saved in sortedSaved) {
      final bucket = bucketsByKey[saved.identityKey];
      if (bucket != null && bucket.isNotEmpty) {
        final match = bucket.removeAt(0);
        resolved.add(match.copyWith(nuOrden: resolved.length + 1));
        continue;
      }

      final savedCat = saved.categoria.trim().toUpperCase();
      if (savedCat == 'RSQL') {
        if (saved.splitPart == null) {
          // Retrocompatibilidad: orden antiguo tenía `RSQL|datos.yaml` sin splitPart,
          // pero ahora el YAML genera múltiples partes -> expandir en esta posición.
          final baseKey = saved.baseIdentityKey;
          for (final item in defaults) {
            if (item.baseIdentityKey != baseKey || item.splitPart == null) {
              continue;
            }
            final partBucket = bucketsByKey[item.identityKey];
            if (partBucket != null && partBucket.isNotEmpty) {
              final match = partBucket.removeAt(0);
              resolved.add(match.copyWith(nuOrden: resolved.length + 1));
            }
          }
        } else {
          // Retrocompatibilidad inversa: orden guardado tenía `RSQL|datos.yaml#P1`,
          // pero el usuario quitó `split_file` y ahora es un único archivo.
          final baseBucket = bucketsByKey[saved.baseIdentityKey];
          if (baseBucket != null && baseBucket.isNotEmpty) {
            final match = baseBucket.removeAt(0);
            resolved.add(match.copyWith(nuOrden: resolved.length + 1));
          }
        }
      }
    }

    for (final item in defaults) {
      final bucket = bucketsByKey[item.identityKey];
      if (bucket != null && bucket.isNotEmpty) {
        final remaining = bucket.removeAt(0);
        resolved.add(remaining.copyWith(nuOrden: resolved.length + 1));
      }
    }

    return resolved;
  }

  /// Orden por defecto basado en la secuencia estándar por categoría:
  /// RN -> SQL -> RSQL -> OBJ -> TRG -> FUN -> PROC -> PCK -> BLK.
  ///
  /// Si un script RSQL (`.yaml`) tiene `split_file: true` y produce múltiples
  /// grupos de archivos (`fileGroups.length > 1`), agrega un ítem separado por
  /// cada parte (`splitPart`: 1, 2, 3...).
  List<DeployTicketOrderItem> defaultExecutionOrder() {
    final items = <DeployTicketOrderItem>[];

    void addSimple(String cat, List<String> list) {
      for (final raw in list) {
        final name = raw.trim();
        if (name.isEmpty) continue;
        items.add(
          DeployTicketOrderItem(
            categoria: cat,
            nombre: name,
            nuOrden: items.length + 1,
          ),
        );
      }
    }

    void addScripts(String cat, List<DeployTicketScript> list) {
      for (final s in list) {
        final name = s.nombre.trim();
        if (name.isEmpty) continue;
        if (cat == 'RSQL') {
          var groupCount = 1;
          if (s.contenido.trim().isNotEmpty) {
            try {
              final config = ReverseSqlConfig.parseYaml(s.contenido);
              final groups = config.fileGroups;
              if (groups.length > 1) {
                groupCount = groups.length;
              }
            } catch (_) {
              groupCount = 1;
            }
          }
          if (groupCount > 1) {
            for (var part = 1; part <= groupCount; part++) {
              items.add(
                DeployTicketOrderItem(
                  categoria: cat,
                  nombre: name,
                  nuOrden: items.length + 1,
                  splitPart: part,
                ),
              );
            }
            continue;
          }
        }
        items.add(
          DeployTicketOrderItem(
            categoria: cat,
            nombre: name,
            nuOrden: items.length + 1,
          ),
        );
      }
    }

    addSimple('RN', reglasNegocio);
    addScripts('SQL', sql);
    addScripts('RSQL', reverseSql);
    addSimple('OBJ', objetos);
    addSimple('TRG', triggers);
    addSimple('FUN', funciones);
    addSimple('PROC', procedimientos);
    addSimple('PCK', paquetes);
    addScripts('BLK', bloqueLogico);
    return items;
  }

  /// Parsea el contenido textual de un archivo `index.txt` estándar.
  factory DeployTicket.parseIndexTxt(
    String content, {
    String currentUser = '',
  }) {
    int parsedVersion = 1;
    String parsedAutoriza = '';
    String? parsedUrl;
    String parsedTipoSolicitud = '';
    String parsedNumeroSolicitud = '';
    String? parsedDb;
    String? parsedDbd;

    final reglasNegocio = <String>[];
    final procedimientos = <String>[];
    final paquetes = <String>[];
    final funciones = <String>[];
    final sql = <DeployTicketScript>[];
    final reverseSql = <DeployTicketScript>[];
    final objetos = <String>[];
    final triggers = <String>[];
    final bloqueLogico = <DeployTicketScript>[];
    final ordenEjecucion = <DeployTicketOrderItem>[];

    final lines = content.split(RegExp(r'\r?\n'));
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }

      final colonIdx = line.indexOf(':');
      if (colonIdx == -1) continue;

      final key = line.substring(0, colonIdx).trim().toUpperCase();
      final val = line.substring(colonIdx + 1).trim();
      if (val.isEmpty) continue;

      switch (key) {
        case 'V':
          parsedVersion = int.tryParse(val) ?? 1;
          break;
        case 'AUT':
          parsedAutoriza = val;
          break;
        case 'URL':
          parsedUrl = val;
          break;
        case 'TPSOL':
          parsedTipoSolicitud = val;
          break;
        case 'NUSOL':
          parsedNumeroSolicitud = val;
          break;
        case 'DB':
          parsedDb = val;
          break;
        case 'DBD':
          parsedDbd = val;
          break;
        case 'RN':
          _addCommaSeparated(reglasNegocio, val);
          break;
        case 'PROC':
          _addCommaSeparated(procedimientos, val);
          break;
        case 'PCK':
          _addCommaSeparated(paquetes, val);
          break;
        case 'FUN':
          _addCommaSeparated(funciones, val);
          break;
        case 'SQL':
          _addScriptsCommaSeparated(sql, val);
          break;
        case 'RSQL':
          _addScriptsCommaSeparated(reverseSql, val);
          break;
        case 'OBJ':
          _addCommaSeparated(objetos, val);
          break;
        case 'TRG':
          _addCommaSeparated(triggers, val);
          break;
        case 'BLK':
          _addScriptsCommaSeparated(bloqueLogico, val);
          break;
        case 'ORDEN':
          for (final entry in val.split(',')) {
            final sep = entry.indexOf('|');
            if (sep <= 0) continue;
            final cat = entry.substring(0, sep).trim().toUpperCase();
            var name = entry.substring(sep + 1).trim();
            int? splitPart;
            if (cat == 'RSQL') {
              final partMatch = RegExp(
                r'#P(\d+)$',
                caseSensitive: false,
              ).firstMatch(name);
              if (partMatch != null) {
                final parsedPart = int.tryParse(partMatch.group(1)!);
                if (parsedPart != null && parsedPart > 0) {
                  splitPart = parsedPart;
                  name = name.substring(0, partMatch.start).trim();
                }
              }
            }
            if (cat.isNotEmpty && name.isNotEmpty) {
              ordenEjecucion.add(
                DeployTicketOrderItem(
                  categoria: cat,
                  nombre: name,
                  nuOrden: ordenEjecucion.length + 1,
                  splitPart: splitPart,
                ),
              );
            }
          }
          break;
      }
    }

    return DeployTicket(
      version: parsedVersion,
      autoriza: parsedAutoriza,
      url: parsedUrl,
      tipoSolicitud: parsedTipoSolicitud,
      numeroSolicitud: parsedNumeroSolicitud,
      reglasNegocio: reglasNegocio,
      procedimientos: procedimientos,
      paquetes: paquetes,
      funciones: funciones,
      sql: sql,
      reverseSql: reverseSql,
      objetos: objetos,
      triggers: triggers,
      bloqueLogico: bloqueLogico,
      ordenEjecucion: ordenEjecucion,
      database: parsedDb,
      databaseDestino: parsedDbd,
      usuarioCrea: currentUser,
    );
  }

  static void _addCommaSeparated(List<String> list, String text) {
    for (final part in text.split(',')) {
      final clean = part.trim();
      if (clean.isNotEmpty && !list.contains(clean)) {
        list.add(clean);
      }
    }
  }

  static void _addScriptsCommaSeparated(
    List<DeployTicketScript> list,
    String text,
  ) {
    for (final part in text.split(',')) {
      final clean = part.trim();
      if (clean.isNotEmpty && !list.any((e) => e.nombre == clean)) {
        list.add(DeployTicketScript(nombre: clean));
      }
    }
  }

  /// Genera la representación en formato `index.txt`
  String toIndexTxt() {
    final sb = StringBuffer();
    sb.writeln('# 			ARCHIVO DE CONFIGURACION PARA PASES POR GIT SIRWEB ');
    sb.writeln(
      '# =======================================================================================================',
    );
    sb.writeln('#			 		EPG Sirweb');
    sb.writeln('#		    __________  ______   _____ _                    __  ');
    sb.writeln('#		   / ____/ __ \\/ ____/  / ___/(_)_____      _____  / /_ ');
    sb.writeln(
      '#		  / __/ / /_/ / / __    \\__ \\/ / ___/ | /| / / _ \\/ __ \\',
    );
    sb.writeln('#		 / /___/ ____/ /_/ /   ___/ / / /   | |/ |/ /  __/ /_/ /');
    sb.writeln('#		/_____/_/    \\____/   /____/_/_/    |__/|__/\\___/_.___/ ');
    sb.writeln('#');
    sb.writeln(
      '# 	Este archivo le permite extraer los cambios realizado en la base de datos especificada.',
    );
    sb.writeln('#');
    sb.writeln('# 	Claves reservadas:');
    sb.writeln('# 	V 	     Versión.');
    sb.writeln('#	AUT 	 Usuario que autoriza.');
    sb.writeln('#	URL	     Enlace o ruta del ticket asociado.');
    sb.writeln('#	TPSOL	 Tipo de solicitud (por ejemplo, Matriz).');
    sb.writeln('#	NUSOL	 Número de solicitud.');
    sb.writeln(
      '#	RN:	     Nombre(s) de la(s) regla(s) de negocio / procedimiento(s).',
    );
    sb.writeln('#	PROC:	 Procedimiento almacenado.');
    sb.writeln('#	PCK:	 Nombre(s) del paquete.');
    sb.writeln('#	FUN:	 Nombre(s) de la(s) función(es).');
    sb.writeln('#	SQL:	 Nombre(s) de script(s) personalizado(s).');
    sb.writeln('#	RSQL:	 Archivo yaml / ingeniería inversa.');
    sb.writeln('#	OBJ:	 Objeto(s) de base de datos.');
    sb.writeln('#	TRG:	 Disparador (Trigger).');
    sb.writeln('#	BLK:	 Bloque(s) lógico(s).');
    sb.writeln('#	DB:	     Base de datos fuente de extracción (default DESA).');
    sb.writeln('#	DBD:	 Base de datos destino de exportación (default PROD).');
    sb.writeln(
      '# =======================================================================================================',
    );
    sb.writeln();

    sb.writeln('V:$version');
    if (autoriza.isNotEmpty) sb.writeln('AUT:$autoriza');
    if (url != null && url!.isNotEmpty) sb.writeln('URL:$url');
    if (tipoSolicitud.isNotEmpty) sb.writeln('TPSOL:$tipoSolicitud');
    if (numeroSolicitud.isNotEmpty) sb.writeln('NUSOL:$numeroSolicitud');
    if (database != null && database!.isNotEmpty) sb.writeln('DB:$database');
    if (databaseDestino != null && databaseDestino!.isNotEmpty) {
      sb.writeln('DBD:$databaseDestino');
    }

    if (reglasNegocio.isNotEmpty) sb.writeln('RN:${reglasNegocio.join(',')}');
    if (procedimientos.isNotEmpty) {
      sb.writeln('PROC:${procedimientos.join(',')}');
    }
    if (paquetes.isNotEmpty) sb.writeln('PCK:${paquetes.join(',')}');
    if (funciones.isNotEmpty) sb.writeln('FUN:${funciones.join(',')}');

    // En el archivo index.txt no se coloca la extensión (.sql o .pls), solo el nombre base
    String cleanIndexScriptName(String name) {
      return name.replaceAll(RegExp(r'\.(sql|pls)$', caseSensitive: false), '');
    }

    if (sql.isNotEmpty) {
      final cleanSqlNames = sql
          .map((s) => cleanIndexScriptName(s.nombre))
          .where((n) => n.trim().isNotEmpty)
          .toList();
      if (cleanSqlNames.isNotEmpty) {
        sb.writeln('SQL:${cleanSqlNames.join(',')}');
      }
    }
    if (reverseSql.isNotEmpty) sb.writeln('RSQL:${reverseSqlNames.join(',')}');
    if (objetos.isNotEmpty) sb.writeln('OBJ:${objetos.join(',')}');
    if (triggers.isNotEmpty) sb.writeln('TRG:${triggers.join(',')}');
    if (bloqueLogico.isNotEmpty) {
      final cleanBlkNames = bloqueLogico
          .map((s) => cleanIndexScriptName(s.nombre))
          .where((n) => n.trim().isNotEmpty)
          .toList();
      if (cleanBlkNames.isNotEmpty) {
        sb.writeln('BLK:${cleanBlkNames.join(',')}');
      }
    }
    if (ordenEjecucion.isNotEmpty) {
      final resolvedOrder = resolvedExecutionOrder();
      if (resolvedOrder.isNotEmpty) {
        String formatOrderItem(DeployTicketOrderItem item) {
          final cat = item.categoria.trim().toUpperCase();
          final cleanName = (cat == 'SQL' || cat == 'BLK')
              ? cleanIndexScriptName(item.nombre.trim())
              : item.nombre.trim();
          final splitSuffix = (cat == 'RSQL' && item.splitPart != null)
              ? '#P${item.splitPart}'
              : '';
          return '$cat|$cleanName$splitSuffix';
        }

        sb.writeln('ORDEN:${resolvedOrder.map(formatOrderItem).join(',')}');
      }
    }

    return sb.toString();
  }

  /// Extrae el identificador numérico de Azure DevOps si la [url] lo contiene.
  /// Ejemplos soportados:
  /// - `https://dev.azure.com/org/proj/_workitems/edit/123456` -> `123456`
  /// - `https://org.visualstudio.com/proj/_workitems/edit/98765/` -> `98765`
  /// - `https://dev.azure.com/org/proj/_workitems?id=54321` -> `54321`
  /// - Enlaces directos que terminen con dígitos numéricos.
  static String? extractAzureTicketIdFromUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) return null;
    final clean = rawUrl.trim();

    // 1. Parámetro query id=... o workitem=...
    final idParamMatch = RegExp(
      r'[?&](?:id|workitem|work_item)=(\d+)',
      caseSensitive: false,
    ).firstMatch(clean);
    if (idParamMatch != null) {
      return idParamMatch.group(1);
    }

    // 2. Ruta típica de Azure DevOps: _workitems/edit/12345 o /workItems/12345
    final editPathMatch = RegExp(
      r'workitems(?:/edit)?/(\d+)',
      caseSensitive: false,
    ).firstMatch(clean);
    if (editPathMatch != null) {
      return editPathMatch.group(1);
    }

    // 3. Últimos dígitos antes de fin de cadena o antes de query/hash/slash
    final trailingDigitsMatch = RegExp(
      r'/(\d+)(?:[/?#&]|\s*$)',
    ).firstMatch(clean);
    if (trailingDigitsMatch != null) {
      return trailingDigitsMatch.group(1);
    }

    // 4. Última secuencia de dígitos en cualquier parte final
    final anyTrailingMatch = RegExp(r'(\d+)\s*$').firstMatch(clean);
    if (anyTrailingMatch != null) {
      return anyTrailingMatch.group(1);
    }

    return null;
  }

  /// Nomenclatura recomendada de la carpeta para exportar o crear directorio:
  /// `{numero de ticket azure(ultimos digitos de la url) o tipo de solicitud}_{numero de solicitud}`
  ///
  /// Se sanitizan caracteres inválidos para nombres de carpetas en sistemas de archivos.
  String get suggestedFolderName {
    final azureId = extractAzureTicketIdFromUrl(url);
    final prefix = (azureId != null && azureId.isNotEmpty)
        ? azureId
        : (tipoSolicitud.trim().isNotEmpty ? tipoSolicitud.trim() : 'ticket');

    final cleanPrefix = prefix.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '').trim();
    final cleanSol = numeroSolicitud
        .replaceAll(RegExp(r'[\\/:*?"<>|]+'), '')
        .trim();

    final safePrefix = cleanPrefix.isNotEmpty ? cleanPrefix : 'ticket';
    if (cleanSol.isNotEmpty) {
      return '${safePrefix}_$cleanSol';
    }
    return safePrefix;
  }
}

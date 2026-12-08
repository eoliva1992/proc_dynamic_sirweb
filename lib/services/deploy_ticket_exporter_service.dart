import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/deploy_ticket.dart';
import '../models/reverse_sql_config.dart';
import '../models/sql_execution.dart';
import '../utils/ambiente_diff_resolver.dart';
import 'backup_service.dart';
import 'deploy_script_config_service.dart';
import 'excel_exporter_service.dart';
import 'schema_service.dart';
import 'sirweb_service.dart';
import 'sql_executor_service.dart';

/// Item de resultado para cada archivo generado en el paquete de exportación.
class ExportedDeployFile {
  final String nombreArchivo;
  final String rutaCompleta;
  final String
  categoria; // RN, PROC, FUN, TRG, OBJ, PCK, SQL, RSQL, BLK, EXCEL, SCRIPT_AUDITORIA
  final int byteSize;
  final String? objectName;
  final String? objectType;
  final String? sourceAmbiente;
  final String? targetAmbiente;
  final String? diffSourceText;

  const ExportedDeployFile({
    required this.nombreArchivo,
    required this.rutaCompleta,
    required this.categoria,
    required this.byteSize,
    this.objectName,
    this.objectType,
    this.sourceAmbiente,
    this.targetAmbiente,
    this.diffSourceText,
  });

  /// Indica si este archivo representa un objeto de base de datos comparable
  /// contra el ambiente destino del ticket (`RN`, `OBJ`, `TRG`, `FUN`, `PROC`, `PCK`).
  bool get supportsTargetDiff {
    const supported = {'RN', 'OBJ', 'TRG', 'FUN', 'PROC', 'PCK'};
    return supported.contains(categoria.toUpperCase()) &&
        (objectName?.trim().isNotEmpty ?? false) &&
        (targetAmbiente?.trim().isNotEmpty ?? false);
  }
}

/// Versión base obtenida desde el ambiente destino para comparar cambios estilo Git.
class DeployFileDiffBaseline {
  final String origText;
  final String modText;
  final String origLabel;
  final String modLabel;
  final bool isNewInTarget;
  final String? effectiveTargetAmbiente;
  final bool usedReplicaFallback;
  final String? infoNote;

  const DeployFileDiffBaseline({
    required this.origText,
    required this.modText,
    required this.origLabel,
    required this.modLabel,
    this.isNewInTarget = false,
    this.effectiveTargetAmbiente,
    this.usedReplicaFallback = false,
    this.infoNote,
  });
}

/// Resultado de una exportación generada en un directorio temporal del sistema.
///
/// Incluye un método [cleanup] idempotente para eliminar la carpeta temporal y
/// todos sus archivos una vez que han sido subidos o si el usuario cancela.
class TempDeployExportResult {
  final Directory tempDirectory;
  final List<ExportedDeployFile> files;
  bool _cleanedUp = false;

  TempDeployExportResult({required this.tempDirectory, required this.files});

  bool get isCleanedUp => _cleanedUp;

  /// Elimina recursivamente el directorio temporal y su contenido.
  /// Es seguro invocarlo múltiples veces.
  Future<void> cleanup() async {
    if (_cleanedUp) return;
    _cleanedUp = true;
    try {
      if (await tempDirectory.exists()) {
        await tempDirectory.delete(recursive: true);
      }
    } catch (e) {
      debugPrint(
        'DeployTicketExporterService: no se pudo eliminar temporal '
        '${tempDirectory.path}: $e',
      );
    }
  }
}

/// Progreso reportado durante la exportación de artefactos.
class DeployExportProgress {
  final int total;
  final int actual;
  final String mensaje;

  const DeployExportProgress({
    required this.total,
    required this.actual,
    required this.mensaje,
  });

  double get porcentaje => total == 0 ? 1.0 : (actual / total).clamp(0.0, 1.0);
}

/// Servicio que orquesta la extracción y exportación completa de un ticket de pase a producción:
/// 1. Extrae desde la BD origen del ticket (ej. 'DESA'):
///    - Reglas de negocio (RN): Consulta SIR.PROCEDIMIENTODINAMICO, genera MERGE en bloque PL/SQL y nombra:
///      `block-{usuario}-{nombreReglaLimpio}-{yyyymmdd}-V{version}.sql`
///    - Procedimientos, funciones, triggers, types: `{DUENO}.{NOMBRE}.sql`
///    - Paquetes: `{PAQUETE}.sql` (especificación y cuerpo juntos separados por /)
///    - Bloques lógicos (BLK): `block-{usuario}-{nombre}{ddmmyyyy}-{yyyymmdd}-V{version}.sql` (envueltos en BEGIN..END; /)
///    - SQL: `{posicion:00}-{usuario}-{nombre}-{ddmmyyyy}-V{version}.sql`
///    - RSQL: Lee el YAML, consulta la BD origen con SqlExecutorService, genera DML y nombra:
///      `{posicion:00}-{usuario}-{nombre}Reverse{ddmmyyyy}-{yyyymmdd}-V{version}.sql`
/// 2. Genera el Excel `pase_archivo_{yyyymmddhhmmss}.xlsx` con la hoja 'Pase Git' y las 10 columnas oficiales.
/// 3. Genera el script SQL de auditoría `pase_script_{yyyymmddhhmmss}.sql` para la tabla `PASEAMBIENTESCRIPT`.
class DeployTicketExporterService {
  final SirwebService sirwebService;
  final SchemaService schemaService;
  final SqlExecutorService sqlExecutorService;
  final ExcelExporterService excelExporter;
  final DeployScriptConfigService configService;

  DeployTicketExporterService({
    SirwebService? sirwebService,
    SchemaService? schemaService,
    SqlExecutorService? sqlExecutorService,
    ExcelExporterService? excelExporter,
    DeployScriptConfigService? configService,
  }) : sirwebService = sirwebService ?? SirwebService(),
       schemaService = schemaService ?? SchemaService.instance,
       sqlExecutorService = sqlExecutorService ?? SqlExecutorService(),
       excelExporter = excelExporter ?? ExcelExporterService.instance,
       configService = configService ?? DeployScriptConfigService.instance;

  static final DeployTicketExporterService instance =
      DeployTicketExporterService();

  static const String lastExportRootDirPrefKey =
      'deploy_ticket_last_export_root_dir';

  static String ticketExportRootDirPrefKey(String ticketId) =>
      'deploy_ticket_export_root_dir_$ticketId';

  /// Guarda la ruta del directorio raíz destino en [SharedPreferences]
  /// tanto a nivel global como asociada al [ticketId] si se proporciona.
  static Future<void> saveExportRootDir(
    String rootDir, {
    String? ticketId,
  }) async {
    final trimmed = rootDir.trim();
    if (trimmed.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(lastExportRootDirPrefKey, trimmed);
      if (ticketId != null && ticketId.trim().isNotEmpty) {
        await prefs.setString(
          ticketExportRootDirPrefKey(ticketId.trim()),
          trimmed,
        );
      }
    } catch (_) {}
  }

  /// Obtiene la ruta del directorio raíz destino guardada para [ticket]
  /// (priorizando la preferencia del ticket, luego `ticket.rutaDirectorioLocal`,
  /// y opcionalmente la última ruta global en [SharedPreferences]).
  static Future<String?> getExportRootDir({
    DeployTicket? ticket,
    bool includeGlobalFallback = true,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final id = ticket?.id.trim();
      if (id != null && id.isNotEmpty) {
        final byTicket = prefs.getString(ticketExportRootDirPrefKey(id));
        if (byTicket != null && byTicket.trim().isNotEmpty) {
          return byTicket.trim();
        }
      }
      final localDir = ticket?.rutaDirectorioLocal?.trim();
      if (localDir != null && localDir.isNotEmpty) {
        return localDir;
      }
      if (includeGlobalFallback) {
        final globalDir = prefs.getString(lastExportRootDirPrefKey);
        if (globalDir != null && globalDir.trim().isNotEmpty) {
          return globalDir.trim();
        }
      }
    } catch (_) {
      final localDir = ticket?.rutaDirectorioLocal?.trim();
      if (localDir != null && localDir.isNotEmpty) {
        return localDir;
      }
    }
    return null;
  }

  /// Limpia un nombre de regla de negocio para que contenga únicamente letras,
  /// eliminando guiones, guiones bajos, espacios y números.
  static String sanitizeRuleName(String name) {
    return name.replaceAll(RegExp(r'[^a-zA-Z]'), '');
  }

  /// Limpia el nombre base de un archivo Reverse SQL (YAML) eliminando
  /// extensiones `.yaml`, `.yml` o `.sql` (sin importar mayúsculas/minúsculas)
  /// y reemplazando espacios por guión bajo.
  static String cleanReverseSqlBaseName(String rawName) {
    return rawName
        .trim()
        .replaceAll(RegExp(r'\.(yaml|yml|sql)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), '_');
  }

  /// Limpia el nombre base de un script SQL o bloque lógico eliminando
  /// extensiones `.sql` o `.pls` (sin importar mayúsculas/minúsculas)
  /// y reemplazando espacios por guión bajo.
  static String cleanSqlScriptBaseName(String rawName) {
    return rawName
        .trim()
        .replaceAll(RegExp(r'\.(sql|pls)$', caseSensitive: false), '')
        .replaceAll(RegExp(r'\s+'), '_');
  }

  /// Formatea la fecha en formato yyyymmdd (ej. 20261026).
  static String formatDateYmd(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y$m$d';
  }

  /// Formatea la fecha en formato ddmmyyyy (ej. 26102026).
  static String formatDateDdmmyyyy(DateTime date) {
    final d = date.day.toString().padLeft(2, '0');
    final m = date.month.toString().padLeft(2, '0');
    final y = date.year.toString().padLeft(4, '0');
    return '$d$m$y';
  }

  /// Formatea la fecha y hora sin caracteres especiales (ej. 20261026085835).
  static String formatTimestamp(DateTime date) {
    final ymd = formatDateYmd(date);
    final h = date.hour.toString().padLeft(2, '0');
    final min = date.minute.toString().padLeft(2, '0');
    final s = date.second.toString().padLeft(2, '0');
    return '$ymd$h$min$s';
  }

  /// Formatea fecha legible dd/MM/yyyy.
  static String formatDateDdMmYyyy(DateTime date) {
    final d = date.day.toString().padLeft(2, '0');
    final m = date.month.toString().padLeft(2, '0');
    final y = date.year.toString().padLeft(4, '0');
    return '$d/$m/$y';
  }

  /// Capitaliza un texto (ej. "matriz" -> "Matriz").
  static String capitalize(String text) {
    if (text.isEmpty) return text;
    return text[0].toUpperCase() + text.substring(1).toLowerCase();
  }

  /// Genera todos los artefactos del [ticket] dentro de un directorio temporal
  /// único del sistema (`sirweb_pase_azdo_*`).
  ///
  /// El consumidor debe llamar a [TempDeployExportResult.cleanup] una vez que
  /// los archivos ya no sean necesarios (por ejemplo, tras subirlos a Azure
  /// DevOps o al cancelar la ventana). Si ocurre un error durante la
  /// generación, el directorio temporal se elimina automáticamente antes de
  /// relanzar la excepción.
  Future<TempDeployExportResult> exportarTicketATemporal({
    required DeployTicket ticket,
    void Function(DeployExportProgress progress)? onProgress,
  }) async {
    final tempDir = await Directory.systemTemp.createTemp('sirweb_pase_azdo_');
    try {
      final files = await exportarTicket(
        ticket: ticket,
        targetDirectoryPath: tempDir.path,
        onProgress: onProgress,
      );
      return TempDeployExportResult(tempDirectory: tempDir, files: files);
    } catch (_) {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
      rethrow;
    }
  }

  /// Consulta bajo demanda la versión actual del objeto de BD en el ambiente
  /// destino del pase (`file.targetAmbiente`) para mostrar un diff estilo Git
  /// contra el código generado del pase.
  ///
  /// Cuando el ambiente destino apunta a Producción (`Prod`/`PROD`), consulta
  /// automáticamente `Replica` (actualizada desde Producción dos veces al día)
  /// para evitar restricciones de permisos de lectura sobre paquetes y objetos.
  Future<DeployFileDiffBaseline> obtenerBaselineDestinoParaDiff(
    ExportedDeployFile file,
  ) async {
    final targetAmbiente = (file.targetAmbiente ?? '').trim();
    final sourceAmbiente = (file.sourceAmbiente ?? 'Origen').trim();
    final objectName = (file.objectName ?? '').trim();
    final cat = file.categoria.trim().toUpperCase();

    if (targetAmbiente.isEmpty || objectName.isEmpty) {
      throw Exception(
        'Este archivo no tiene metadatos de objeto o ambiente destino para comparar.',
      );
    }

    final usedReplica = AmbienteDiffResolver.isProdAmbiente(targetAmbiente);
    final queryAmbiente = AmbienteDiffResolver.resolveReadAmbienteForDiff(
      targetAmbiente,
    );

    String modText = file.diffSourceText ?? '';
    if (modText.isEmpty) {
      final diskFile = File(file.rutaCompleta);
      if (await diskFile.exists()) {
        modText = await diskFile.readAsString(encoding: utf8);
      }
    }

    String origText = '';
    bool isNewInTarget = false;

    if (cat == 'RN') {
      try {
        final procDest = await sirwebService.obtenerProcedimiento(
          objectName,
          ambiente: queryAmbiente,
        );
        origText = procDest.deTexto;
      } catch (e) {
        if (_looksLikeObjectNotFound(e)) {
          origText = '';
          isNewInTarget = true;
        } else {
          rethrow;
        }
      }
    } else if (cat == 'PCK') {
      try {
        final result = await schemaService.getObjectSource(
          objectName,
          'PACKAGE',
          ambiente: queryAmbiente,
        );
        final spec = _sanitizarDdl(result.spec);
        final rawBody = result.body?.trim();
        final body = rawBody != null && rawBody.isNotEmpty
            ? _sanitizarDdl(rawBody)
            : '';
        if (spec.isEmpty && body.isEmpty) {
          isNewInTarget = true;
        } else {
          final buffer = StringBuffer();
          if (spec.isNotEmpty) {
            buffer.writeln(spec);
            if (!spec.endsWith('/')) buffer.writeln('/');
          }
          if (body.isNotEmpty) {
            buffer.writeln();
            buffer.writeln(body);
            if (!body.endsWith('/')) buffer.writeln('/');
          }
          origText = _sanitizarDdl(buffer.toString());
        }
      } catch (e) {
        if (_looksLikeObjectNotFound(e)) {
          origText = '';
          isNewInTarget = true;
        } else {
          rethrow;
        }
      }
    } else {
      final objectType =
          (file.objectType ??
                  switch (cat) {
                    'OBJ' => 'TYPE',
                    'TRG' => 'TRIGGER',
                    'FUN' => 'FUNCTION',
                    'PROC' => 'PROCEDURE',
                    _ => cat,
                  })
              .toUpperCase();
      try {
        final result = await schemaService.getObjectSource(
          objectName,
          objectType,
          ambiente: queryAmbiente,
        );
        final spec = _sanitizarDdl(result.spec);
        final rawBody = result.body?.trim();
        final body = rawBody != null && rawBody.isNotEmpty
            ? _sanitizarDdl(rawBody)
            : '';
        if (spec.isEmpty && body.isEmpty) {
          isNewInTarget = true;
        } else if (body.isNotEmpty) {
          origText = _sanitizarDdl('$spec\n/\n\n$body\n/\n');
        } else {
          origText = _sanitizarDdl(spec.endsWith('/') ? spec : '$spec\n/\n');
        }
      } catch (e) {
        if (_looksLikeObjectNotFound(e)) {
          origText = '';
          isNewInTarget = true;
        } else {
          rethrow;
        }
      }
    }

    return DeployFileDiffBaseline(
      origText: origText,
      modText: modText,
      origLabel: AmbienteDiffResolver.formatDiffColumnLabel(targetAmbiente),
      modLabel: '$sourceAmbiente (pase)',
      isNewInTarget: isNewInTarget,
      effectiveTargetAmbiente: queryAmbiente,
      usedReplicaFallback: usedReplica,
      infoNote: AmbienteDiffResolver.replicaFallbackInfoNote(targetAmbiente),
    );
  }

  bool _looksLikeObjectNotFound(Object error) {
    final msg = error
        .toString()
        .toLowerCase()
        .replaceAll('ó', 'o')
        .replaceAll('í', 'i')
        .replaceAll('á', 'a')
        .replaceAll('é', 'e')
        .replaceAll('ú', 'u');
    return msg.contains('no se encontro codigo fuente') ||
        msg.contains('no se encontro el objeto') ||
        msg.contains('no se encontro procedimiento') ||
        msg.contains('no existe') ||
        msg.contains('not found') ||
        msg.contains('404');
  }

  /// Ejecuta la exportación integral de artefactos de un ticket en la carpeta destino seleccionada.
  Future<List<ExportedDeployFile>> exportarTicket({
    required DeployTicket ticket,
    required String targetDirectoryPath,
    void Function(DeployExportProgress progress)? onProgress,
  }) async {
    await configService.ensureLoaded();
    final baseDir = Directory(targetDirectoryPath);
    if (!await baseDir.exists()) {
      await baseDir.create(recursive: true);
    }

    final now = DateTime.now();
    final fechaYmd = formatDateYmd(now);
    final fechaDdmmyyyy = formatDateDdmmyyyy(now);
    final timestamp = formatTimestamp(now);
    final hrEjecucionRaw = ticket.hrEjecucion?.trim();
    final hrEjecucionValue =
        (hrEjecucionRaw != null && hrEjecucionRaw.isNotEmpty)
        ? hrEjecucionRaw
        : null;

    // Nomenclatura de carpeta: PaseScriptAmbiente{yyyymmdd}_{numeroSolicitud} (ej. PaseScriptAmbiente20261026_1305).
    // Si no tiene número de solicitud, se mantiene PaseScriptAmbiente{yyyymmdd}.
    final rawNumSol = ticket.numeroSolicitud.trim();
    final cleanNumSol = rawNumSol.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '');
    final folderName = cleanNumSol.isNotEmpty
        ? 'PaseScriptAmbiente${fechaYmd}_$cleanNumSol'
        : 'PaseScriptAmbiente$fechaYmd';

    // Carpeta contenedora. Si ya existe, se limpia y reemplaza su contenido; si no existe, se crea.
    final targetDir = Directory(
      '${baseDir.path}${Platform.pathSeparator}$folderName',
    );
    if (await targetDir.exists()) {
      // Limpiar recursivamente el contenido existente para reemplazarlo
      await for (final entity in targetDir.list()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } else {
      await targetDir.create(recursive: true);
    }

    final dbOrigen =
        (ticket.database != null && ticket.database!.trim().isNotEmpty)
        ? ticket.database!.trim()
        : 'Desa';
    final dbDestino =
        (ticket.databaseDestino != null &&
            ticket.databaseDestino!.trim().isNotEmpty)
        ? ticket.databaseDestino!.trim()
        : 'Prod';
    final usuario = ticket.usuarioActualiza?.trim().isNotEmpty == true
        ? ticket.usuarioActualiza!.trim().toLowerCase()
        : (ticket.usuarioCrea.trim().isNotEmpty
              ? ticket.usuarioCrea.trim().toLowerCase()
              : 'usuario');
    final usuarioMayus = usuario.toUpperCase();
    final autorizaMayus = ticket.autoriza.trim().toUpperCase();

    final exportedFiles = <ExportedDeployFile>[];
    final excelRows = <List<dynamic>>[];
    final scriptAuditEntries = <({String nombreArchivo, int nuOrden})>[];
    final columnsConfig = configService.config.columnsConfig;
    final excelHeaders = columnsConfig.activeExcelColumnNames;
    final auditColumnNames = columnsConfig.activeAuditColumnNames;

    final executionOrder = ticket.resolvedExecutionOrder();

    // Calcular total aproximado de tareas para la barra de progreso
    final totalItems = executionOrder.length + 2; // Excel + script de auditoría

    var currentProgress = 0;
    void report(String msg) {
      currentProgress++;
      onProgress?.call(
        DeployExportProgress(
          total: totalItems,
          actual: currentProgress,
          mensaje: msg,
        ),
      );
    }

    var posicion = 1;
    var nuOrden = 1;

    // Helper para guardar archivo de script directamente en PaseScriptAmbiente{yyyymmdd} y registrar en el Excel
    Future<void> registrarScript({
      required String fileName,
      required String content,
      required String categoria,
      String? objectName,
      String? objectType,
      String? diffSourceText,
    }) async {
      final filePath = '${targetDir.path}${Platform.pathSeparator}$fileName';
      final file = File(filePath);
      final sanitized = _sanitizarDdl(content);
      final finalContent = configService.applyConfigForCategory(
        categoria,
        sanitized,
      );
      await file.writeAsString(finalContent, encoding: utf8);
      final bytes = await file.length();

      exportedFiles.add(
        ExportedDeployFile(
          nombreArchivo: fileName,
          rutaCompleta: filePath,
          categoria: categoria,
          byteSize: bytes.toInt(),
          objectName: objectName,
          objectType: objectType,
          sourceAmbiente: dbOrigen,
          targetAmbiente: dbDestino,
          diffSourceText: diffSourceText,
        ),
      );

      final currentOrder = nuOrden++;
      scriptAuditEntries.add((nombreArchivo: fileName, nuOrden: currentOrder));

      excelRows.add(
        _buildExcelRow(
          activeColumnNames: excelHeaders,
          fileName: fileName,
          now: now,
          autorizaMayus: autorizaMayus,
          usuarioMayus: usuarioMayus,
          ticket: ticket,
          hrEjecucionValue: hrEjecucionValue,
          nuOrden: currentOrder,
        ),
      );
    }

    final sqlPool = List<DeployTicketScript>.from(ticket.sql);
    final rsqlPool = List<DeployTicketScript>.from(ticket.reverseSql);
    final blkPool = List<DeployTicketScript>.from(ticket.bloqueLogico);
    final rsqlConfigCache = <String, ReverseSqlConfig>{};

    DeployTicketScript? takeScript(
      List<DeployTicketScript> pool,
      String categoria,
      String nombre,
    ) {
      final targetNorm = DeployTicketOrderItem.normalizeNameForIdentity(
        categoria,
        nombre,
      );
      final idx = pool.indexWhere(
        (s) =>
            DeployTicketOrderItem.normalizeNameForIdentity(
              categoria,
              s.nombre,
            ) ==
            targetNorm,
      );
      if (idx == -1) return null;
      return pool.removeAt(idx);
    }

    DeployTicketScript? findRsqlScript(String nombre) {
      final targetNorm = DeployTicketOrderItem.normalizeNameForIdentity(
        'RSQL',
        nombre,
      );
      for (final s in ticket.reverseSql) {
        if (DeployTicketOrderItem.normalizeNameForIdentity('RSQL', s.nombre) ==
            targetNorm) {
          return s;
        }
      }
      return null;
    }

    ReverseSqlConfig getRsqlConfig(DeployTicketScript r) {
      final norm = DeployTicketOrderItem.normalizeNameForIdentity(
        'RSQL',
        r.nombre,
      );
      return rsqlConfigCache.putIfAbsent(norm, () {
        try {
          return ReverseSqlConfig.parseYaml(r.contenido);
        } catch (_) {
          return const ReverseSqlConfig();
        }
      });
    }

    // ─────────────────────────────────────────────────────────────────────────
    // Exportación en orden general unificado (RN, SQL, RSQL, OBJ, TRG, FUN, PROC, PCK, BLK)
    // ─────────────────────────────────────────────────────────────────────────
    for (final orderItem in executionOrder) {
      final cat = orderItem.categoria.trim().toUpperCase();
      final itemName = orderItem.nombre.trim();
      if (itemName.isEmpty) continue;

      switch (cat) {
        case 'RN':
          report('Consultando regla de negocio $itemName...');
          String scriptMerge;
          String? rnSourceText;
          try {
            final proc = await sirwebService.obtenerProcedimiento(
              itemName,
              ambiente: dbOrigen,
            );
            rnSourceText = proc.deTexto;
            scriptMerge = BackupService.buildDynamicScript(
              proc,
              dbOrigen,
              usuarioMayus,
            );
          } catch (e) {
            debugPrint('Error al consultar procedimiento $itemName: $e');
            scriptMerge = _buildFallbackDynamicMerge(
              cdProcedimiento: itemName,
              version: ticket.version,
              usuario: usuarioMayus,
            );
          }
          final cleanName = sanitizeRuleName(itemName);
          final fileName =
              'block-$usuario-$cleanName-$fechaYmd-V${ticket.version}.sql';
          await registrarScript(
            fileName: fileName,
            content: scriptMerge,
            categoria: 'RN',
            objectName: itemName,
            objectType: 'RN',
            diffSourceText: rnSourceText,
          );
          break;

        case 'SQL':
          final s =
              takeScript(sqlPool, 'SQL', itemName) ??
              DeployTicketScript(nombre: itemName);
          report('Exportando script SQL ${s.nombre}...');
          final posStr = posicion.toString().padLeft(2, '0');
          final cleanBaseName = cleanSqlScriptBaseName(s.nombre);
          final fileName =
              '$posStr-$usuario-$cleanBaseName-$fechaDdmmyyyy-V${ticket.version}.sql';
          posicion++;
          await registrarScript(
            fileName: fileName,
            content: s.contenido,
            categoria: 'SQL',
          );
          break;

        case 'RSQL':
          final r = orderItem.splitPart != null
              ? (findRsqlScript(itemName) ??
                    DeployTicketScript(nombre: itemName))
              : (takeScript(rsqlPool, 'RSQL', itemName) ??
                    DeployTicketScript(nombre: itemName));
          final cleanBaseName = cleanReverseSqlBaseName(r.nombre);
          final rsqlConfig = getRsqlConfig(r);
          final tableGroups = rsqlConfig.fileGroups;

          if (orderItem.splitPart != null) {
            final partIdx = orderItem.splitPart! - 1;
            final group = (partIdx >= 0 && partIdx < tableGroups.length)
                ? tableGroups[partIdx]
                : const <ReverseSqlTableConfig>[];
            final suffix = orderItem.splitPart == 1
                ? ''
                : 'P${orderItem.splitPart}';
            report(
              'Extrayendo RSQL ${r.nombre} (P${orderItem.splitPart}) desde BD $dbOrigen...',
            );
            final posStr = posicion.toString().padLeft(2, '0');
            final fileName =
                '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V${ticket.version}.sql';
            posicion++;

            String rsqlContent;
            try {
              rsqlContent = await _generarRsqlDesdeYaml(
                yamlContent: r.contenido,
                ambiente: dbOrigen,
                owner: 'SIR',
                usuario: usuarioMayus,
                tables: group.isEmpty ? null : group,
              );
            } catch (e) {
              final groupDesc = group.map((t) => t.name).join(', ');
              debugPrint('Error extrayendo RSQL para ($groupDesc): $e');
              rsqlContent =
                  '-- Error al extraer datos de ($groupDesc) desde $dbOrigen: $e\n';
            }

            await registrarScript(
              fileName: fileName,
              content: rsqlContent,
              categoria: 'RSQL',
            );
          } else if (tableGroups.isEmpty) {
            report('Extrayendo RSQL ${r.nombre} desde BD $dbOrigen...');
            final posStr = posicion.toString().padLeft(2, '0');
            final fileName =
                '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy-$fechaYmd-V${ticket.version}.sql';
            posicion++;

            String rsqlContent;
            try {
              rsqlContent = await _generarRsqlDesdeYaml(
                yamlContent: r.contenido,
                ambiente: dbOrigen,
                owner: 'SIR',
                usuario: usuarioMayus,
              );
            } catch (e) {
              debugPrint('Error extrayendo RSQL desde BD: $e');
              rsqlContent =
                  '-- Error al extraer datos desde $dbOrigen: $e\n'
                  '-- Contenido YAML original:\n'
                  '${r.contenido.split('\n').map((l) => '-- $l').join('\n')}\n';
            }

            await registrarScript(
              fileName: fileName,
              content: rsqlContent,
              categoria: 'RSQL',
            );
          } else {
            report('Extrayendo RSQL ${r.nombre} desde BD $dbOrigen...');
            var groupIndex = 1;
            for (final group in tableGroups) {
              final posStr = posicion.toString().padLeft(2, '0');
              final suffix = groupIndex == 1 ? '' : 'P$groupIndex';
              final fileName =
                  '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V${ticket.version}.sql';
              posicion++;
              groupIndex++;

              String rsqlContent;
              try {
                rsqlContent = await _generarRsqlDesdeYaml(
                  yamlContent: r.contenido,
                  ambiente: dbOrigen,
                  owner: 'SIR',
                  usuario: usuarioMayus,
                  tables: group,
                );
              } catch (e) {
                final groupDesc = group.map((t) => t.name).join(', ');
                debugPrint('Error extrayendo RSQL para ($groupDesc): $e');
                rsqlContent =
                    '-- Error al extraer datos de ($groupDesc) desde $dbOrigen: $e\n';
              }

              await registrarScript(
                fileName: fileName,
                content: rsqlContent,
                categoria: 'RSQL',
              );
            }
          }
          break;

        case 'OBJ':
          final objName = itemName.toUpperCase();
          report('Extrayendo Type / Objeto $objName...');
          final source = await _extraerFuenteObjeto(objName, 'TYPE', dbOrigen);
          final owner = await _resolverDueno(
            objName,
            'TYPE',
            dbOrigen,
            ddl: source,
          );
          await registrarScript(
            fileName: '$owner.$objName.sql',
            content: source,
            categoria: 'OBJ',
            objectName: objName,
            objectType: 'TYPE',
            diffSourceText: _sanitizarDdl(source),
          );
          break;

        case 'TRG':
          final trgName = itemName.toUpperCase();
          report('Extrayendo Trigger $trgName...');
          final source = await _extraerFuenteObjeto(
            trgName,
            'TRIGGER',
            dbOrigen,
          );
          final owner = await _resolverDueno(
            trgName,
            'TRIGGER',
            dbOrigen,
            ddl: source,
          );
          await registrarScript(
            fileName: '$owner.$trgName.sql',
            content: source,
            categoria: 'TRG',
            objectName: trgName,
            objectType: 'TRIGGER',
            diffSourceText: _sanitizarDdl(source),
          );
          break;

        case 'FUN':
          final funName = itemName.toUpperCase();
          report('Extrayendo Función $funName...');
          final source = await _extraerFuenteObjeto(
            funName,
            'FUNCTION',
            dbOrigen,
          );
          final owner = await _resolverDueno(
            funName,
            'FUNCTION',
            dbOrigen,
            ddl: source,
          );
          await registrarScript(
            fileName: '$owner.$funName.sql',
            content: source,
            categoria: 'FUN',
            objectName: funName,
            objectType: 'FUNCTION',
            diffSourceText: _sanitizarDdl(source),
          );
          break;

        case 'PROC':
          final procName = itemName.toUpperCase();
          report('Extrayendo Procedimiento $procName...');
          final source = await _extraerFuenteObjeto(
            procName,
            'PROCEDURE',
            dbOrigen,
          );
          final owner = await _resolverDueno(
            procName,
            'PROCEDURE',
            dbOrigen,
            ddl: source,
          );
          final grantSynonym = await _generarGrantYSinonimoSiNoExiste(
            objectName: procName,
            objectType: 'PROCEDURE',
            owner: owner,
            dbDestino: dbDestino,
          );
          await registrarScript(
            fileName: '$owner.$procName.sql',
            content: '$source$grantSynonym',
            categoria: 'PROC',
            objectName: procName,
            objectType: 'PROCEDURE',
            diffSourceText: _sanitizarDdl(source),
          );
          break;

        case 'PCK':
          final pckName = itemName.toUpperCase();
          report('Extrayendo Paquete $pckName...');
          final packageSource = await _extraerFuentePaquete(pckName, dbOrigen);
          await registrarScript(
            fileName: '$pckName.sql',
            content: packageSource,
            categoria: 'PCK',
            objectName: pckName,
            objectType: 'PACKAGE',
            diffSourceText: _sanitizarDdl(packageSource),
          );
          break;

        case 'BLK':
          final blk =
              takeScript(blkPool, 'BLK', itemName) ??
              DeployTicketScript(nombre: itemName);
          report('Exportando bloque lógico ${blk.nombre}...');
          final cleanBaseName = cleanSqlScriptBaseName(blk.nombre);
          final fileName =
              'block-$usuario-$cleanBaseName$fechaDdmmyyyy-$fechaYmd-V${ticket.version}.sql';
          await registrarScript(
            fileName: fileName,
            content: _wrapBlockLogic(blk.contenido),
            categoria: 'BLK',
          );
          break;
      }
    }

    // ─────────────────────────────────────────────────────────────────────────
    // 10. Archivo Excel .xlsx
    // Nombre: pase_archivo_{timestamp}.xlsx
    // ─────────────────────────────────────────────────────────────────────────
    report('Generando archivo Excel...');
    final excelFileName = 'pase_archivo_$timestamp.xlsx';
    final excelFilePath =
        '${targetDir.path}${Platform.pathSeparator}$excelFileName';

    final excelBytes = excelExporter.generateXlsx(
      sheetName: 'Pase Git',
      headers: excelHeaders,
      rows: excelRows,
    );
    final excelFile = File(excelFilePath);
    await excelFile.writeAsBytes(excelBytes);

    exportedFiles.add(
      ExportedDeployFile(
        nombreArchivo: excelFileName,
        rutaCompleta: excelFilePath,
        categoria: 'EXCEL',
        byteSize: excelBytes.length,
      ),
    );

    // ─────────────────────────────────────────────────────────────────────────
    // 11. Script SQL para tabla PASEAMBIENTESCRIPT
    // Nombre: pase_script_{timestamp}.sql
    // ─────────────────────────────────────────────────────────────────────────
    report('Generando script SQL de auditoría PASEAMBIENTESCRIPT...');
    final auditFileName = 'pase_script_$timestamp.sql';
    final auditFilePath =
        '${targetDir.path}${Platform.pathSeparator}$auditFileName';

    final rawAuditSql = _buildPaseAmbienteScriptSql(
      ticket: ticket,
      scriptsGenerados: scriptAuditEntries,
      activeColumnNames: auditColumnNames,
      now: now,
      usuarioPase: usuarioMayus,
      usuarioAutoriza: autorizaMayus,
    );
    final auditSql = configService.applyConfigForCategory(
      'SCRIPT_AUDITORIA',
      rawAuditSql,
    );

    final auditFile = File(auditFilePath);
    await auditFile.writeAsString(auditSql, encoding: utf8);

    exportedFiles.add(
      ExportedDeployFile(
        nombreArchivo: auditFileName,
        rutaCompleta: auditFilePath,
        categoria: 'SCRIPT_AUDITORIA',
        byteSize: auditSql.length,
      ),
    );

    report('Exportación finalizada con éxito.');
    return exportedFiles;
  }

  /// Exporta únicamente los scripts de artefactos del ticket directamente a [targetDirectoryPath],
  /// sin crear subcarpetas `PaseScriptAmbiente...`, sin generar el archivo Excel `.xlsx`
  /// y sin generar el script `pase_script_*.sql` para `PASEAMBIENTESCRIPT`.
  ///
  /// Especialmente diseñado para la integración directa con la rama de Hotfix en el repositorio Git.
  Future<List<ExportedDeployFile>> exportarScriptsHotfix({
    required DeployTicket ticket,
    required String targetDirectoryPath,
    void Function(DeployExportProgress progress)? onProgress,
  }) async {
    await configService.ensureLoaded();
    final targetDir = Directory(targetDirectoryPath);
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final dbOrigen =
        (ticket.database != null && ticket.database!.trim().isNotEmpty)
        ? ticket.database!.trim()
        : 'Desa';
    final dbDestino =
        (ticket.databaseDestino != null &&
            ticket.databaseDestino!.trim().isNotEmpty)
        ? ticket.databaseDestino!.trim()
        : 'Prod';
    final usuario = ticket.usuarioActualiza?.trim().isNotEmpty == true
        ? ticket.usuarioActualiza!.trim().toLowerCase()
        : (ticket.usuarioCrea.trim().isNotEmpty
              ? ticket.usuarioCrea.trim().toLowerCase()
              : 'usuario');
    final usuarioMayus = usuario.toUpperCase();

    final exportedFiles = <ExportedDeployFile>[];

    final now = DateTime.now();
    final fechaYmd = formatDateYmd(now);
    final fechaDdmmyyyy = formatDateDdmmyyyy(now);

    final executionOrder = ticket.resolvedExecutionOrder();
    final totalItems = executionOrder.length;

    var currentProgress = 0;
    void report(String msg) {
      currentProgress++;
      onProgress?.call(
        DeployExportProgress(
          total: totalItems,
          actual: currentProgress,
          mensaje: msg,
        ),
      );
    }

    var posicion = 1;

    Future<void> registrarScript({
      required String fileName,
      required String content,
      required String categoria,
    }) async {
      final filePath = '${targetDir.path}${Platform.pathSeparator}$fileName';
      final file = File(filePath);
      final sanitized = _sanitizarDdl(content);
      final finalContent = configService.applyConfigForCategory(
        categoria,
        sanitized,
      );
      await file.writeAsString(finalContent, encoding: utf8);
      final bytes = await file.length();

      exportedFiles.add(
        ExportedDeployFile(
          nombreArchivo: fileName,
          rutaCompleta: filePath,
          categoria: categoria,
          byteSize: bytes.toInt(),
        ),
      );
    }

    final sqlPool = List<DeployTicketScript>.from(ticket.sql);
    final rsqlPool = List<DeployTicketScript>.from(ticket.reverseSql);
    final blkPool = List<DeployTicketScript>.from(ticket.bloqueLogico);
    final rsqlConfigCache = <String, ReverseSqlConfig>{};

    DeployTicketScript? takeScript(
      List<DeployTicketScript> pool,
      String categoria,
      String nombre,
    ) {
      final targetNorm = DeployTicketOrderItem.normalizeNameForIdentity(
        categoria,
        nombre,
      );
      final idx = pool.indexWhere(
        (s) =>
            DeployTicketOrderItem.normalizeNameForIdentity(
              categoria,
              s.nombre,
            ) ==
            targetNorm,
      );
      if (idx == -1) return null;
      return pool.removeAt(idx);
    }

    DeployTicketScript? findRsqlScript(String nombre) {
      final targetNorm = DeployTicketOrderItem.normalizeNameForIdentity(
        'RSQL',
        nombre,
      );
      for (final s in ticket.reverseSql) {
        if (DeployTicketOrderItem.normalizeNameForIdentity('RSQL', s.nombre) ==
            targetNorm) {
          return s;
        }
      }
      return null;
    }

    ReverseSqlConfig getRsqlConfig(DeployTicketScript r) {
      final norm = DeployTicketOrderItem.normalizeNameForIdentity(
        'RSQL',
        r.nombre,
      );
      return rsqlConfigCache.putIfAbsent(norm, () {
        try {
          return ReverseSqlConfig.parseYaml(r.contenido);
        } catch (_) {
          return const ReverseSqlConfig();
        }
      });
    }

    for (final orderItem in executionOrder) {
      final cat = orderItem.categoria.trim().toUpperCase();
      final itemName = orderItem.nombre.trim();
      if (itemName.isEmpty) continue;

      switch (cat) {
        case 'RN':
          report('Consultando regla de negocio $itemName...');
          String scriptMerge;
          try {
            final proc = await sirwebService.obtenerProcedimiento(
              itemName,
              ambiente: dbOrigen,
            );
            scriptMerge = BackupService.buildDynamicScript(
              proc,
              dbOrigen,
              usuarioMayus,
            );
          } catch (e) {
            scriptMerge = _buildFallbackDynamicMerge(
              cdProcedimiento: itemName,
              version: ticket.version,
              usuario: usuarioMayus,
            );
          }
          final cleanName = sanitizeRuleName(itemName);
          final fileName =
              'block-$usuario-$cleanName-$fechaYmd-V${ticket.version}.sql';
          await registrarScript(
            fileName: fileName,
            content: scriptMerge,
            categoria: 'RN',
          );
          break;

        case 'PCK':
          final pckName = itemName.toUpperCase();
          report('Consultando paquete $pckName...');
          final ddl = await _extraerFuentePaquete(pckName, dbOrigen);
          await registrarScript(
            fileName: '$pckName.sql',
            content: ddl,
            categoria: 'PAQUETE',
          );
          break;

        case 'FUN':
          final funName = itemName.toUpperCase();
          report('Consultando función $funName...');
          final dueno = await _resolverDueno(funName, 'FUNCTION', dbOrigen);
          final ddl = await _extraerFuenteObjeto(funName, 'FUNCTION', dbOrigen);
          await registrarScript(
            fileName: '$dueno.$funName.sql',
            content: ddl,
            categoria: 'FUNCION',
          );
          break;

        case 'PROC':
          final procName = itemName.toUpperCase();
          report('Consultando procedimiento $procName...');
          final dueno = await _resolverDueno(procName, 'PROCEDURE', dbOrigen);
          final ddl = await _extraerFuenteObjeto(
            procName,
            'PROCEDURE',
            dbOrigen,
          );
          final grantSynonym = await _generarGrantYSinonimoSiNoExiste(
            objectName: procName,
            objectType: 'PROCEDURE',
            owner: dueno,
            dbDestino: dbDestino,
          );
          await registrarScript(
            fileName: '$dueno.$procName.sql',
            content: '$ddl$grantSynonym',
            categoria: 'PROC',
          );
          break;

        case 'SQL':
          final s =
              takeScript(sqlPool, 'SQL', itemName) ??
              DeployTicketScript(nombre: itemName);
          final scriptName = s.nombre.trim();
          final cleanBaseName = cleanSqlScriptBaseName(scriptName);
          report('Escribiendo script SQL $scriptName...');
          final posStr = posicion.toString().padLeft(2, '0');
          final fileName =
              '$posStr-$usuario-$cleanBaseName-$fechaDdmmyyyy-V${ticket.version}.sql';
          var content = s.contenido.trim();
          if (!content.endsWith('/') && !content.endsWith(';')) {
            content = '$content\n/';
          }
          await registrarScript(
            fileName: fileName,
            content: '$content\n',
            categoria: 'SQL',
          );
          posicion++;
          break;

        case 'RSQL':
          final r = orderItem.splitPart != null
              ? (findRsqlScript(itemName) ??
                    DeployTicketScript(nombre: itemName))
              : (takeScript(rsqlPool, 'RSQL', itemName) ??
                    DeployTicketScript(nombre: itemName));
          final rName = r.nombre.trim();
          final cleanBaseName = cleanReverseSqlBaseName(rName);
          final rsqlConfig = getRsqlConfig(r);
          final tableGroups = rsqlConfig.fileGroups;

          if (orderItem.splitPart != null) {
            final partIdx = orderItem.splitPart! - 1;
            final group = (partIdx >= 0 && partIdx < tableGroups.length)
                ? tableGroups[partIdx]
                : const <ReverseSqlTableConfig>[];
            final suffix = orderItem.splitPart == 1
                ? ''
                : 'P${orderItem.splitPart}';
            report(
              'Generando Reverse SQL para $rName (P${orderItem.splitPart})...',
            );

            String dmlGenerado;
            try {
              dmlGenerado = await _generarRsqlDesdeYaml(
                yamlContent: r.contenido,
                ambiente: dbOrigen,
                owner: 'SIR',
                usuario: usuarioMayus,
                tables: group.isEmpty ? null : group,
              );
            } catch (e) {
              final groupDesc = group.map((t) => t.name).join(', ');
              dmlGenerado =
                  '-- Error al generar DML de RSQL $rName ($groupDesc): $e\n';
            }

            final posStr = posicion.toString().padLeft(2, '0');
            final fileName =
                '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V${ticket.version}.sql';
            await registrarScript(
              fileName: fileName,
              content: dmlGenerado,
              categoria: 'RSQL',
            );
            posicion++;
          } else if (tableGroups.isEmpty) {
            report('Generando Reverse SQL para $rName...');
            String dmlGenerado;
            try {
              dmlGenerado = await _generarRsqlDesdeYaml(
                yamlContent: r.contenido,
                ambiente: dbOrigen,
                owner: 'SIR',
                usuario: usuarioMayus,
              );
            } catch (e) {
              dmlGenerado = '-- Error al generar DML de RSQL $rName: $e\n';
            }

            final posStr = posicion.toString().padLeft(2, '0');
            final fileName =
                '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy-$fechaYmd-V${ticket.version}.sql';
            await registrarScript(
              fileName: fileName,
              content: dmlGenerado,
              categoria: 'RSQL',
            );
            posicion++;
          } else {
            report('Generando Reverse SQL para $rName...');
            var groupIndex = 1;
            for (final group in tableGroups) {
              String dmlGenerado;
              try {
                dmlGenerado = await _generarRsqlDesdeYaml(
                  yamlContent: r.contenido,
                  ambiente: dbOrigen,
                  owner: 'SIR',
                  usuario: usuarioMayus,
                  tables: group,
                );
              } catch (e) {
                final groupDesc = group.map((t) => t.name).join(', ');
                dmlGenerado =
                    '-- Error al generar DML de RSQL $rName ($groupDesc): $e\n';
              }

              final posStr = posicion.toString().padLeft(2, '0');
              final suffix = groupIndex == 1 ? '' : 'P$groupIndex';
              final fileName =
                  '$posStr-$usuario-${cleanBaseName}Reverse$fechaDdmmyyyy$suffix-$fechaYmd-V${ticket.version}.sql';
              await registrarScript(
                fileName: fileName,
                content: dmlGenerado,
                categoria: 'RSQL',
              );
              posicion++;
              groupIndex++;
            }
          }
          break;

        case 'OBJ':
          final objName = itemName.toUpperCase();
          report('Consultando objeto/type $objName...');
          final dueno = await _resolverDueno(objName, 'TYPE', dbOrigen);
          final ddl = await _extraerFuenteObjeto(objName, 'TYPE', dbOrigen);
          await registrarScript(
            fileName: '$dueno.$objName.sql',
            content: ddl,
            categoria: 'OBJETO',
          );
          break;

        case 'TRG':
          final trgName = itemName.toUpperCase();
          report('Consultando trigger $trgName...');
          final dueno = await _resolverDueno(trgName, 'TRIGGER', dbOrigen);
          final ddl = await _extraerFuenteObjeto(trgName, 'TRIGGER', dbOrigen);
          await registrarScript(
            fileName: '$dueno.$trgName.sql',
            content: ddl,
            categoria: 'TRIGGER',
          );
          break;

        case 'BLK':
          final b =
              takeScript(blkPool, 'BLK', itemName) ??
              DeployTicketScript(nombre: itemName);
          final bName = b.nombre.trim();
          final cleanBaseName = cleanSqlScriptBaseName(bName);
          report('Escribiendo bloque lógico $bName...');
          final fileName =
              'block-$usuario-$cleanBaseName$fechaDdmmyyyy-$fechaYmd-V${ticket.version}.sql';
          await registrarScript(
            fileName: fileName,
            content: _wrapBlockLogic(b.contenido),
            categoria: 'BLOQUE_LOGICO',
          );
          break;
      }
    }

    report('Generación de scripts hotfix completada.');
    return exportedFiles;
  }

  /// Genera los archivos de publicación (`pase_archivo_{timestamp}.xlsx` y
  /// `pase_script_{timestamp}.sql`) dentro de [publishDirectoryPath] a partir
  /// de los scripts ya generados en [exportedScripts].
  ///
  /// Si [publishDirectoryPath] no existe, se crea. Los archivos generados se
  /// acumulan con marca de tiempo sin eliminar los de ejecuciones anteriores.
  Future<List<ExportedDeployFile>> generarPublishHotfix({
    required DeployTicket ticket,
    required List<ExportedDeployFile> exportedScripts,
    required String publishDirectoryPath,
  }) async {
    await configService.ensureLoaded();
    final publishDir = Directory(publishDirectoryPath);
    if (!await publishDir.exists()) {
      await publishDir.create(recursive: true);
    }

    final now = DateTime.now();
    final timestamp = formatTimestamp(now);
    final hrEjecucionRaw = ticket.hrEjecucion?.trim();
    final hrEjecucionValue =
        (hrEjecucionRaw != null && hrEjecucionRaw.isNotEmpty)
        ? hrEjecucionRaw
        : null;

    final usuario = ticket.usuarioActualiza?.trim().isNotEmpty == true
        ? ticket.usuarioActualiza!.trim().toLowerCase()
        : (ticket.usuarioCrea.trim().isNotEmpty
              ? ticket.usuarioCrea.trim().toLowerCase()
              : 'usuario');
    final usuarioMayus = usuario.toUpperCase();
    final autorizaMayus = ticket.autoriza.trim().toUpperCase();

    final scriptFiles = exportedScripts
        .where(
          (f) => f.categoria != 'EXCEL' && f.categoria != 'SCRIPT_AUDITORIA',
        )
        .toList();

    final columnsConfig = configService.config.columnsConfig;
    final excelHeaders = columnsConfig.activeExcelColumnNames;
    final auditColumnNames = columnsConfig.activeAuditColumnNames;

    final excelRows = <List<dynamic>>[
      for (var i = 0; i < scriptFiles.length; i++)
        _buildExcelRow(
          activeColumnNames: excelHeaders,
          fileName: scriptFiles[i].nombreArchivo,
          now: now,
          autorizaMayus: autorizaMayus,
          usuarioMayus: usuarioMayus,
          ticket: ticket,
          hrEjecucionValue: hrEjecucionValue,
          nuOrden: i + 1,
        ),
    ];

    final result = <ExportedDeployFile>[];

    // 1. Archivo Excel .xlsx
    final excelFileName = 'pase_archivo_$timestamp.xlsx';
    final excelFilePath =
        '${publishDir.path}${Platform.pathSeparator}$excelFileName';
    final excelBytes = excelExporter.generateXlsx(
      sheetName: 'Pase Git',
      headers: excelHeaders,
      rows: excelRows,
    );
    await File(excelFilePath).writeAsBytes(excelBytes);
    result.add(
      ExportedDeployFile(
        nombreArchivo: excelFileName,
        rutaCompleta: excelFilePath,
        categoria: 'EXCEL',
        byteSize: excelBytes.length,
      ),
    );

    // 2. Script SQL de auditoría PASEAMBIENTESCRIPT
    final auditFileName = 'pase_script_$timestamp.sql';
    final auditFilePath =
        '${publishDir.path}${Platform.pathSeparator}$auditFileName';
    final auditEntries = <({String nombreArchivo, int nuOrden})>[
      for (var i = 0; i < scriptFiles.length; i++)
        (nombreArchivo: scriptFiles[i].nombreArchivo, nuOrden: i + 1),
    ];
    final rawAuditSql = _buildPaseAmbienteScriptSql(
      ticket: ticket,
      scriptsGenerados: auditEntries,
      activeColumnNames: auditColumnNames,
      now: now,
      usuarioPase: usuarioMayus,
      usuarioAutoriza: autorizaMayus,
    );
    final auditSql = configService.applyConfigForCategory(
      'SCRIPT_AUDITORIA',
      rawAuditSql,
    );
    await File(auditFilePath).writeAsString(auditSql, encoding: utf8);
    result.add(
      ExportedDeployFile(
        nombreArchivo: auditFileName,
        rutaCompleta: auditFilePath,
        categoria: 'SCRIPT_AUDITORIA',
        byteSize: auditSql.length,
      ),
    );

    return result;
  }

  /// Crea la estructura de directorio local y genera los archivos base del ticket:
  /// - `index.txt` con la configuración completa generada por [DeployTicket.toIndexTxt]
  /// - Archivos SQL con el contenido guardado en los scripts del ticket (`sql`, `reverseSql`, `bloqueLogico`)
  /// - Para artefactos de base de datos (`procedimientos`, `funciones`, `paquetes`, `triggers`, `objetos`),
  ///   se intenta extraer su DDL completo desde la BD de origen (`ticket.database`), generando
  ///   los bloques de GRANT y SYNONYM correspondientes y nombrándolos `{DUENO}.{NOMBRE}.sql`.
  ///   Si la BD no responde o no se encuentra el DDL, se crea un comentario plantilla como fallback.
  ///
  /// La carpeta resultante se crea en `${rootDirectoryPath}${Platform.pathSeparator}${folderName}`.
  /// Si la carpeta ya existe, no se borra completamente para preservar posibles archivos existentes,
  /// pero se sobrescriben o crean los archivos correspondientes al ticket.
  Future<List<ExportedDeployFile>> crearDirectorioYArchivos({
    required DeployTicket ticket,
    required String rootDirectoryPath,
    required String folderName,
    void Function(String message)? onProgress,
  }) async {
    await configService.ensureLoaded();
    final cleanFolder = folderName.trim().replaceAll(
      RegExp(r'[\\/:*?"<>|]+'),
      '',
    );
    final effectiveFolder = cleanFolder.isNotEmpty
        ? cleanFolder
        : ticket.suggestedFolderName;

    final targetDir = Directory(
      '${rootDirectoryPath.trim()}${Platform.pathSeparator}$effectiveFolder',
    );
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }

    final exportedFiles = <ExportedDeployFile>[];

    Future<void> escribirArchivo({
      required String nombreArchivo,
      required String contenido,
      required String categoria,
    }) async {
      final safeName = nombreArchivo.trim().replaceAll(
        RegExp(r'[\\/:*?"<>|]+'),
        '',
      );
      if (safeName.isEmpty) return;
      final filePath = '${targetDir.path}${Platform.pathSeparator}$safeName';
      final file = File(filePath);
      final sanitized = _sanitizarDdl(contenido);
      final isSqlFile =
          categoria != 'INDEX' && safeName.toLowerCase().endsWith('.sql');
      final finalContenido = isSqlFile
          ? configService.applyConfigForCategory(categoria, sanitized)
          : sanitized;
      await file.writeAsString(finalContenido, encoding: utf8);
      final byteSize = await file.length();
      exportedFiles.add(
        ExportedDeployFile(
          nombreArchivo: safeName,
          rutaCompleta: filePath,
          categoria: categoria,
          byteSize: byteSize.toInt(),
        ),
      );
    }

    // 1. Archivo index.txt
    await escribirArchivo(
      nombreArchivo: 'index.txt',
      contenido: ticket.toIndexTxt(),
      categoria: 'INDEX',
    );

    // Helper para resolver el nombre de archivo respetando su extensión original
    String resolverNombre(String raw, {String defaultExtension = '.sql'}) {
      final trimmed = raw.trim();
      final lower = trimmed.toLowerCase();
      // Si ya tiene una extensión reconocida o formato con punto (.xxx)
      if (RegExp(r'\.[a-zA-Z0-9_]+$').hasMatch(lower)) {
        return trimmed;
      }
      final ext = defaultExtension.startsWith('.')
          ? defaultExtension
          : '.$defaultExtension';
      return '$trimmed$ext';
    }

    // 2. Scripts SQL personalizados
    for (final s in ticket.sql) {
      if (s.nombre.trim().isEmpty) continue;
      final fileName = resolverNombre(s.nombre, defaultExtension: '.sql');
      await escribirArchivo(
        nombreArchivo: fileName,
        contenido: s.contenido,
        categoria: 'SQL',
      );
    }

    // 3. Scripts de ingeniería inversa (RSQL)
    for (final r in ticket.reverseSql) {
      if (r.nombre.trim().isEmpty) continue;
      final fileName = resolverNombre(r.nombre, defaultExtension: '.yaml');
      await escribirArchivo(
        nombreArchivo: fileName,
        contenido: r.contenido,
        categoria: 'RSQL',
      );
    }

    // 4. Bloques Lógicos
    for (final b in ticket.bloqueLogico) {
      if (b.nombre.trim().isEmpty) continue;
      final fileName = resolverNombre(b.nombre, defaultExtension: '.sql');
      final content = b.contenido.trim().isNotEmpty
          ? _wrapBlockLogic(b.contenido)
          : '';
      await escribirArchivo(
        nombreArchivo: fileName,
        contenido: content,
        categoria: 'BLOQUE_LOGICO',
      );
    }

    final dbOrigen =
        (ticket.database != null && ticket.database!.trim().isNotEmpty)
        ? ticket.database!.trim()
        : 'DESA';
    final dbDestino =
        (ticket.databaseDestino != null &&
            ticket.databaseDestino!.trim().isNotEmpty)
        ? ticket.databaseDestino!.trim()
        : 'PROD';

    // 5. Artefactos de lista (Reglas, Paquetes, Funciones, Triggers, Objetos)
    for (final rn in ticket.reglasNegocio) {
      if (rn.trim().isEmpty) continue;
      final fileName = resolverNombre(rn, defaultExtension: '.sql');
      // Solo crear si no fue generado previamente
      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: '-- Regla de Negocio: ${rn.trim()}\n',
          categoria: 'RN',
        );
      }
    }

    for (final pck in ticket.paquetes) {
      if (pck.trim().isEmpty) continue;
      final pckName = pck.trim().toUpperCase();
      onProgress?.call('Consultando paquete $pckName...');
      String packageSource;
      try {
        packageSource = await _extraerFuentePaquete(pckName, dbOrigen);
        if (packageSource.startsWith('-- Error') ||
            packageSource.trim().isEmpty) {
          packageSource = '-- Paquete: $pckName\n';
        }
      } catch (_) {
        packageSource = '-- Paquete: $pckName\n';
      }
      final fileName = resolverNombre(pckName, defaultExtension: '.sql');
      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: packageSource,
          categoria: 'PAQUETE',
        );
      }
    }

    for (final fun in ticket.funciones) {
      if (fun.trim().isEmpty) continue;
      final funName = fun.trim().toUpperCase();
      onProgress?.call('Consultando función $funName...');
      String finalContent;
      String fileName;
      try {
        final source = await _extraerFuenteObjeto(
          funName,
          'FUNCTION',
          dbOrigen,
        );
        final owner = await _resolverDueno(
          funName,
          'FUNCTION',
          dbOrigen,
          ddl: source,
        );
        if (source.startsWith('-- Error') || source.trim().isEmpty) {
          finalContent = '-- Función: $funName\n';
          fileName = resolverNombre(fun, defaultExtension: '.sql');
        } else {
          final grantSynonym = await _generarGrantYSinonimoSiNoExiste(
            objectName: funName,
            objectType: 'FUNCTION',
            owner: owner,
            dbDestino: dbDestino,
          );
          finalContent = '$source$grantSynonym';
          fileName = '$owner.$funName.sql';
        }
      } catch (_) {
        finalContent = '-- Función: $funName\n';
        fileName = resolverNombre(fun, defaultExtension: '.sql');
      }

      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: finalContent,
          categoria: 'FUNCION',
        );
      }
    }

    for (final proc in ticket.procedimientos) {
      if (proc.trim().isEmpty) continue;
      final procName = proc.trim().toUpperCase();
      onProgress?.call('Consultando procedimiento $procName...');
      String finalContent;
      String fileName;
      try {
        final source = await _extraerFuenteObjeto(
          procName,
          'PROCEDURE',
          dbOrigen,
        );
        final owner = await _resolverDueno(
          procName,
          'PROCEDURE',
          dbOrigen,
          ddl: source,
        );
        if (source.startsWith('-- Error') || source.trim().isEmpty) {
          finalContent = '-- Procedimiento: $procName\n';
          fileName = resolverNombre(proc, defaultExtension: '.sql');
        } else {
          final grantSynonym = await _generarGrantYSinonimoSiNoExiste(
            objectName: procName,
            objectType: 'PROCEDURE',
            owner: owner,
            dbDestino: dbDestino,
          );
          finalContent = '$source$grantSynonym';
          fileName = '$owner.$procName.sql';
        }
      } catch (_) {
        finalContent = '-- Procedimiento: $procName\n';
        fileName = resolverNombre(proc, defaultExtension: '.sql');
      }

      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: finalContent,
          categoria: 'PROC',
        );
      }
    }

    for (final trg in ticket.triggers) {
      if (trg.trim().isEmpty) continue;
      final trgName = trg.trim().toUpperCase();
      onProgress?.call('Consultando trigger $trgName...');
      String finalContent;
      String fileName;
      try {
        final source = await _extraerFuenteObjeto(trgName, 'TRIGGER', dbOrigen);
        final owner = await _resolverDueno(
          trgName,
          'TRIGGER',
          dbOrigen,
          ddl: source,
        );
        if (source.startsWith('-- Error') || source.trim().isEmpty) {
          finalContent = '-- Trigger: $trgName\n';
          fileName = resolverNombre(trg, defaultExtension: '.sql');
        } else {
          finalContent = source;
          fileName = '$owner.$trgName.sql';
        }
      } catch (_) {
        finalContent = '-- Trigger: $trgName\n';
        fileName = resolverNombre(trg, defaultExtension: '.sql');
      }

      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: finalContent,
          categoria: 'TRIGGER',
        );
      }
    }

    for (final obj in ticket.objetos) {
      if (obj.trim().isEmpty) continue;
      final objName = obj.trim().toUpperCase();
      onProgress?.call('Consultando objeto $objName...');
      String finalContent;
      String fileName;
      try {
        final source = await _extraerFuenteObjeto(objName, 'TYPE', dbOrigen);
        final owner = await _resolverDueno(
          objName,
          'TYPE',
          dbOrigen,
          ddl: source,
        );
        if (source.startsWith('-- Error') || source.trim().isEmpty) {
          finalContent = '-- Objeto: $objName\n';
          fileName = resolverNombre(obj, defaultExtension: '.sql');
        } else {
          final grantSynonym = await _generarGrantYSinonimoSiNoExiste(
            objectName: objName,
            objectType: 'TYPE',
            owner: owner,
            dbDestino: dbDestino,
          );
          finalContent = '$source$grantSynonym';
          fileName = '$owner.$objName.sql';
        }
      } catch (_) {
        finalContent = '-- Objeto: $objName\n';
        fileName = resolverNombre(obj, defaultExtension: '.sql');
      }

      if (!exportedFiles.any(
        (f) => f.nombreArchivo.toLowerCase() == fileName.toLowerCase(),
      )) {
        await escribirArchivo(
          nombreArchivo: fileName,
          contenido: finalContent,
          categoria: 'OBJETO',
        );
      }
    }

    return exportedFiles;
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Métodos auxiliares de extracción y generación
  // ─────────────────────────────────────────────────────────────────────────

  /// Resuelve el dueño del objeto en Oracle consultando SchemaService.getObjectInfo,
  /// extrayéndolo directamente del DDL del objeto o desde el caché de metadatos.
  Future<String> _resolverDueno(
    String objectName,
    String objectType,
    String ambiente, {
    String? ddl,
  }) async {
    // 1. Si se proporciona o extrae el DDL, inspeccionar la cláusula CREATE ... OWNER.OBJECT
    if (ddl != null && ddl.trim().isNotEmpty) {
      final ownerFromDdl = BackupService.extractOwnerFromDdl(ddl);
      if (ownerFromDdl.isNotEmpty) {
        return ownerFromDdl.toUpperCase();
      }
    }

    // 2. Consultar getObjectInfo en el backend
    try {
      final info = await schemaService.getObjectInfo(
        objectName,
        objectType,
        ambiente: ambiente,
      );
      for (final e in info) {
        if (e.name.toUpperCase() == 'OWNER' && e.value.trim().isNotEmpty) {
          return e.value.trim().toUpperCase();
        }
      }
    } catch (_) {}

    // 3. Intentar extraer el DDL directamente para leer el dueño si no vino en el parámetro
    if (ddl == null) {
      try {
        final source = await schemaService.getObjectSource(
          objectName,
          objectType,
          ambiente: ambiente,
        );
        final ddlOwner = BackupService.extractOwnerFromDdl(source.spec);
        if (ddlOwner.isNotEmpty) return ddlOwner.toUpperCase();
      } catch (_) {}
    }

    // 4. Intentar desde caché de SchemaMetadata
    final cached = schemaService.getCached(ambiente: ambiente);
    if (cached != null) {
      final found = cached.objects.firstWhere(
        (o) =>
            o.name.toUpperCase() == objectName.toUpperCase() &&
            o.type.toUpperCase() == objectType.toUpperCase(),
        orElse: () => (name: '', type: '', owner: ''),
      );
      if (found.owner.isNotEmpty) return found.owner.toUpperCase();
    }

    return 'SIR'; // Fallback por defecto en Sirweb
  }

  /// Sanitiza el DDL removiendo barras inclinadas ('/') iniciales y espacios sueltos.
  /// En Oracle, una barra '/' sola al inicio es un terminador de bloque y causa error de sintaxis.
  String _sanitizarDdl(String ddl) {
    var cleaned = ddl.trim();
    while (cleaned.startsWith('/')) {
      cleaned = cleaned.replaceFirst(RegExp(r'^\s*\/+\s*'), '').trim();
    }
    return cleaned;
  }

  /// Extrae el DDL / código fuente de un objeto Oracle (PROCEDURE, FUNCTION, TRIGGER, TYPE).
  Future<String> _extraerFuenteObjeto(
    String objectName,
    String objectType,
    String ambiente,
  ) async {
    try {
      final result = await schemaService.getObjectSource(
        objectName,
        objectType,
        ambiente: ambiente,
      );
      final spec = _sanitizarDdl(result.spec);
      final rawBody = result.body?.trim();
      final body = rawBody != null && rawBody.isNotEmpty
          ? _sanitizarDdl(rawBody)
          : null;

      if (body != null && body.isNotEmpty) {
        return '$spec\n/\n\n$body\n/\n';
      }
      return spec.endsWith('/') ? spec : '$spec\n/\n';
    } catch (e) {
      return '-- Error al obtener DDL de $objectType $objectName desde $ambiente: $e\n';
    }
  }

  /// Verifica si un objeto Oracle existe en el ambiente destino especificado.
  /// Retorna `false` si el backend responde indicando que no existe o no tiene código fuente.
  Future<bool> _existeObjetoEnDestino(
    String objectName,
    String objectType,
    String dbDestino,
  ) async {
    try {
      final source = await schemaService.getObjectSource(
        objectName,
        objectType,
        ambiente: dbDestino,
      );
      if (source.spec.trim().isNotEmpty) {
        return true;
      }
    } catch (e) {
      final msg = e
          .toString()
          .toLowerCase()
          .replaceAll('ó', 'o')
          .replaceAll('í', 'i')
          .replaceAll('á', 'a')
          .replaceAll('é', 'e')
          .replaceAll('ú', 'u');
      if (msg.contains('no se encontro codigo fuente') ||
          msg.contains('no se encontro el objeto') ||
          msg.contains('no existe') ||
          msg.contains('not found')) {
        return false;
      }
    }

    try {
      final info = await schemaService.getObjectInfo(
        objectName,
        objectType,
        ambiente: dbDestino,
      );
      if (info.isNotEmpty) {
        final hasOwnerOrStatus = info.any(
          (item) =>
              (item.name.toUpperCase() == 'OWNER' &&
                  item.value.trim().isNotEmpty) ||
              (item.name.toUpperCase() == 'STATUS' &&
                  item.value.trim().isNotEmpty),
        );
        if (hasOwnerOrStatus) return true;
      }
    } catch (_) {}

    return false;
  }

  /// Genera las cláusulas GRANT y PUBLIC SYNONYM únicamente si el objeto
  /// no existe en el ambiente destino especificado.
  Future<String> _generarGrantYSinonimoSiNoExiste({
    required String objectName,
    required String objectType,
    required String owner,
    required String dbDestino,
  }) async {
    final existe = await _existeObjetoEnDestino(
      objectName,
      objectType,
      dbDestino,
    );

    if (existe) {
      return '';
    }

    final ref = owner.isNotEmpty ? '$owner.$objectName' : objectName;
    return '\nGRANT EXECUTE ON $ref TO PUBLIC;\n/\n\n'
        'CREATE OR REPLACE PUBLIC SYNONYM $objectName FOR $ref;\n/\n';
  }

  /// Extrae el paquete completo con especificación y cuerpo separados por `/`.
  Future<String> _extraerFuentePaquete(
    String packageName,
    String ambiente,
  ) async {
    try {
      final result = await schemaService.getObjectSource(
        packageName,
        'PACKAGE',
        ambiente: ambiente,
      );
      final spec = _sanitizarDdl(result.spec);
      final rawBody = result.body?.trim();
      final body = rawBody != null && rawBody.isNotEmpty
          ? _sanitizarDdl(rawBody)
          : '';

      final buffer = StringBuffer();
      if (spec.isNotEmpty) {
        buffer.writeln(spec);
        if (!spec.endsWith('/')) buffer.writeln('/');
      }
      if (body.isNotEmpty) {
        buffer.writeln();
        buffer.writeln(body);
        if (!body.endsWith('/')) buffer.writeln('/');
      }
      return buffer.toString();
    } catch (e) {
      return '-- Error al obtener DDL de PACKAGE $packageName desde $ambiente: $e\n';
    }
  }

  /// Envoltorio de bloques lógicos en BEGIN ... END; /
  String _wrapBlockLogic(String content) {
    var trimmed = content.trim();
    if (trimmed.isEmpty) return 'BEGIN\n  NULL;\nEND;\n/\n';

    final upper = trimmed.toUpperCase();
    if (upper.startsWith('BEGIN') ||
        upper.startsWith('DECLARE') ||
        upper.startsWith('MERGE') ||
        upper.startsWith('INSERT') ||
        upper.startsWith('UPDATE')) {
      if (!trimmed.endsWith('/')) {
        return '$trimmed\n/\n';
      }
      return '$trimmed\n';
    }

    return 'BEGIN\n$trimmed\nEND;\n/\n';
  }

  /// Genera el script DML real a partir de una lista de tablas configuradas en Reverse SQL,
  /// consultando la base de datos del [ambiente] indicado (idéntico al proceso de exportación).
  Future<String> generarDmlDesdeTablas({
    required List<ReverseSqlTableConfig> tables,
    required String ambiente,
    String owner = 'SIRWEB',
    String? usuario,
  }) async {
    final validTables = tables
        .where(
          (t) =>
              t.name.trim().isNotEmpty ||
              (t.sql != null && t.sql!.trim().isNotEmpty),
        )
        .toList();
    if (validTables.isEmpty) {
      throw ArgumentError(
        'No hay tablas válidas con nombre o consulta SQL configurada para generar DML.',
      );
    }

    final effectiveAmbiente = ambiente.trim().isNotEmpty
        ? ambiente.trim()
        : 'Desa';
    final effectiveOwner = owner.trim().isNotEmpty ? owner.trim() : 'SIRWEB';
    final effectiveUser = (usuario != null && usuario.trim().isNotEmpty)
        ? usuario.trim()
        : 'USER';

    final yamlContent = ReverseSqlConfig(tables: validTables).toYaml();
    return _generarRsqlDesdeYaml(
      yamlContent: yamlContent,
      ambiente: effectiveAmbiente,
      owner: effectiveOwner,
      usuario: effectiveUser,
      tables: validTables,
    );
  }

  /// Construye las cláusulas WHERE a partir de la configuración de filtros de una tabla RSQL.
  static List<String> buildWhereClausesForTable(ReverseSqlTableConfig table) {
    final whereClauses = <String>[];
    table.filters.forEach((col, expr) {
      final colTrim = col.trim();
      final exprTrim = expr.trim();
      if (colTrim.isNotEmpty && exprTrim.isNotEmpty) {
        if (exprTrim.startsWith('=') ||
            exprTrim.startsWith('>') ||
            exprTrim.startsWith('<') ||
            exprTrim.startsWith('!=') ||
            exprTrim.startsWith('<>') ||
            exprTrim.toUpperCase().startsWith('LIKE') ||
            exprTrim.toUpperCase().startsWith('NOT LIKE') ||
            exprTrim.toUpperCase().startsWith('IS') ||
            exprTrim.toUpperCase().startsWith('BETWEEN')) {
          whereClauses.add('$colTrim $exprTrim');
        } else {
          whereClauses.add("$colTrim = '$exprTrim'");
        }
      }
    });

    table.ins.forEach((col, inList) {
      final colTrim = col.trim();
      final inTrim = inList.trim();
      if (colTrim.isNotEmpty && inTrim.isNotEmpty) {
        whereClauses.add('$colTrim IN ($inTrim)');
      }
    });

    table.notIns.forEach((col, notInList) {
      final colTrim = col.trim();
      final notInTrim = notInList.trim();
      if (colTrim.isNotEmpty && notInTrim.isNotEmpty) {
        whereClauses.add('$colTrim NOT IN ($notInTrim)');
      }
    });

    table.betweens.forEach((col, betweenExpr) {
      final colTrim = col.trim();
      final bTrim = betweenExpr.trim();
      if (colTrim.isNotEmpty && bTrim.isNotEmpty) {
        if (bTrim.toUpperCase().startsWith('BETWEEN ')) {
          whereClauses.add('$colTrim $bTrim');
        } else {
          whereClauses.add('$colTrim BETWEEN $bTrim');
        }
      }
    });

    for (final ex in table.exists) {
      final exTrim = ex.trim();
      if (exTrim.isNotEmpty) {
        if (exTrim.toUpperCase().startsWith('EXISTS') ||
            exTrim.toUpperCase().startsWith('NOT EXISTS')) {
          whereClauses.add(exTrim);
        } else {
          whereClauses.add('EXISTS ($exTrim)');
        }
      }
    }

    return whereClauses;
  }

  /// Genera la sentencia SELECT de verificación correspondiente a una tabla RSQL
  /// (sin consultar la BD), reflejando columnas, filtros, ORDER BY y límite configurados.
  static String generarSelectVerificacionTabla(ReverseSqlTableConfig table) {
    final tableName = table.name.trim().toUpperCase();
    final customSql = table.sql?.trim() ?? '';
    if (tableName.isEmpty && customSql.isEmpty) {
      throw ArgumentError(
        'La tabla debe tener nombre o consulta SQL para generar el SELECT de verificación.',
      );
    }

    final dmlLabel = table.dml.name.toUpperCase();
    final headerLabel = tableName.isNotEmpty ? tableName : 'SQL_PERSONALIZADO';
    final buffer = StringBuffer();
    buffer.writeln('-- Verificación $dmlLabel: $headerLabel');

    if (table.dml == ReverseSqlDml.delete) {
      buffer.writeln(
        '-- Esperado tras DELETE: 0 registros devueltos por esta consulta.',
      );
    }

    if (customSql.isNotEmpty) {
      final cleanSql = customSql.endsWith(';') ? customSql : '$customSql;';
      buffer.write(cleanSql);
      return buffer.toString();
    }

    final colsTrim = table.columns?.trim() ?? '';
    final selectCols = colsTrim.isNotEmpty ? colsTrim : '*';
    final whereClauses = buildWhereClausesForTable(table);
    final wherePart = whereClauses.isNotEmpty
        ? '\n WHERE ${whereClauses.join('\n   AND ')}'
        : '';
    final orderTrim = table.orderBy?.trim() ?? '';
    final orderPart = orderTrim.isNotEmpty ? '\n ORDER BY $orderTrim' : '';
    final limitPart = (table.limit != null && table.limit! > 0)
        ? '\n FETCH FIRST ${table.limit} ROWS ONLY'
        : '';

    buffer.write(
      'SELECT $selectCols\n  FROM $tableName$wherePart$orderPart$limitPart;',
    );
    return buffer.toString();
  }

  /// Genera el script de verificación (uno o más SELECT) a partir de una lista de tablas RSQL.
  static String generarSelectsVerificacion({
    required List<ReverseSqlTableConfig> tables,
  }) {
    final validTables = tables
        .where(
          (t) =>
              t.name.trim().isNotEmpty ||
              (t.sql != null && t.sql!.trim().isNotEmpty),
        )
        .toList();
    if (validTables.isEmpty) {
      throw ArgumentError(
        'No hay tablas válidas con nombre o consulta SQL configurada para generar verificación.',
      );
    }

    final buffer = StringBuffer();
    if (validTables.length > 1) {
      buffer.writeln(
        '-- =============================================================================',
      );
      buffer.writeln(
        '-- Script de verificación SELECT generado desde configuración RSQL',
      );
      buffer.writeln(
        '-- =============================================================================\n',
      );
    }

    for (var i = 0; i < validTables.length; i++) {
      if (i > 0) buffer.writeln('\n');
      buffer.write(generarSelectVerificacionTabla(validTables[i]));
    }
    return buffer.toString();
  }

  /// Genera DML a partir de una configuración YAML de Reverse SQL consultando la BD origen.
  /// Puede recibir un conjunto específico de [tables] a procesar.
  Future<String> _generarRsqlDesdeYaml({
    required String yamlContent,
    required String ambiente,
    required String owner,
    required String usuario,
    List<ReverseSqlTableConfig>? tables,
  }) async {
    final config = ReverseSqlConfig.parseYaml(yamlContent);
    final targetTables = tables ?? config.tables;
    final buffer = StringBuffer();
    buffer.writeln(
      '-- =============================================================================',
    );
    buffer.writeln(
      '-- Script generado a partir de configuración RSQL (Ingeniería Inversa)',
    );
    buffer.writeln(
      '-- Base de datos origen: $ambiente | Esquema: $owner | Usuario: $usuario',
    );
    buffer.writeln(
      '-- =============================================================================\n',
    );

    for (final table in targetTables) {
      if (table.name.trim().isEmpty) continue;
      final tableName = table.name.trim().toUpperCase();
      buffer.writeln(
        '-- Tabla: $tableName (DML: ${table.dml.name.toUpperCase()})',
      );

      // 1. Construir WHERE desde filters, ins, not_ins, betweens y exists
      final whereClauses = buildWhereClausesForTable(table);

      String query;
      if (table.sql != null && table.sql!.trim().isNotEmpty) {
        query = table.sql!.trim();
      } else {
        final wherePart = whereClauses.isNotEmpty
            ? ' WHERE ${whereClauses.join(' AND ')}'
            : '';
        final orderPart =
            (table.orderBy != null && table.orderBy!.trim().isNotEmpty)
            ? ' ORDER BY ${table.orderBy!.trim()}'
            : '';
        query = 'SELECT * FROM $tableName$wherePart$orderPart';
      }

      // 2. Ejecutar consulta sobre BD origen
      final executionLimit = (table.limit != null && table.limit! > 0)
          ? table.limit!
          : 1000;
      SqlQueryResult result;
      try {
        result = await sqlExecutorService.executeSelect(
          query,
          owner: owner,
          ambiente: ambiente,
          maxRows: executionLimit,
        );
      } catch (e) {
        buffer.writeln('-- Error consultando $tableName: $e');
        buffer.writeln('-- Query intentada: $query\n');
        continue;
      }

      if (result.rows.isEmpty) {
        buffer.writeln(
          '-- (No se encontraron filas coincidentes para $tableName)\n',
        );
        continue;
      }

      // 3. Identificar columnas a incluir
      final filterCols =
          (table.columns != null && table.columns!.trim().isNotEmpty)
          ? table.columns!
                .split(',')
                .map((c) => c.trim().toUpperCase())
                .where((c) => c.isNotEmpty)
                .toSet()
          : <String>{};
      final columnsToInclude = <int>[];
      for (var i = 0; i < result.columns.length; i++) {
        final colName = result.columns[i].name.toUpperCase();
        if (filterCols.isEmpty || filterCols.contains(colName)) {
          columnsToInclude.add(i);
        }
      }

      // Columnas filtradas en la configuración YAML
      final filterNames = <String>{
        ...table.filters.keys.map((k) => k.trim().toUpperCase()),
        ...table.ins.keys.map((k) => k.trim().toUpperCase()),
      };

      // Obtener o inferir Primary Keys de la tabla
      final isPkAdd = table.pkAdd ?? false;
      final ignoredPks =
          (table.ignorePk != null && table.ignorePk!.trim().isNotEmpty)
          ? table.ignorePk!
                .split(',')
                .map((c) => c.trim().toUpperCase())
                .where((c) => c.isNotEmpty)
                .toSet()
          : <String>{};

      List<String> rawPks = [];
      if (isPkAdd) {
        try {
          rawPks = await schemaService.getPrimaryKeyColumns(
            tableName,
            ambiente: ambiente,
          );
        } catch (_) {
          rawPks = [];
        }
      }

      final activePks = rawPks
          .map((k) => k.toUpperCase())
          .where((k) => !ignoredPks.contains(k))
          .toSet();

      // Columnas clave efectivas para el ON / WHERE:
      // Si pkAdd == false: solo los filtros especificados en el YAML (si los hay).
      // Si pkAdd == true: los filtros especificados + las Primary Keys faltantes de la tabla.
      final effectiveKeys = <String>{...filterNames};
      if (isPkAdd) {
        effectiveKeys.addAll(activePks);
      }

      // Si no hay ninguna columna clave ni filtro definido, usamos la primera columna disponible como fallback
      if (effectiveKeys.isEmpty && columnsToInclude.isNotEmpty) {
        effectiveKeys.add(
          result.columns[columnsToInclude.first].name.toUpperCase(),
        );
      }

      // Mapa normalizado de columnas a modificar con valores personalizados (set_columns)
      final normalizedSetColumns = <String, String>{};
      table.setColumns.forEach((k, v) {
        final cleanKey = k.trim().toUpperCase();
        if (cleanKey.isNotEmpty) {
          normalizedSetColumns[cleanKey] = v.trim();
        }
      });

      // 4. Generar sentencias según operación DML
      switch (table.dml) {
        case ReverseSqlDml.insert:
          for (final row in result.rows) {
            final colsStr = columnsToInclude
                .map((i) => result.columns[i].name.toUpperCase())
                .join(', ');
            final valsStr = columnsToInclude
                .map((i) {
                  final colName = result.columns[i].name.toUpperCase();
                  if (normalizedSetColumns.containsKey(colName)) {
                    return normalizedSetColumns[colName]!;
                  }
                  return _formatSqlValue(row[i], result.columns[i].dataType);
                })
                .join(', ');
            buffer.writeln(
              'INSERT INTO $tableName ($colsStr) VALUES ($valsStr);',
            );
          }
          break;

        case ReverseSqlDml.delete:
          final wherePart = whereClauses.isNotEmpty
              ? ' WHERE ${whereClauses.join(' AND ')}'
              : '';
          buffer.writeln('DELETE FROM $tableName$wherePart;');
          break;

        case ReverseSqlDml.update:
          // Separado de MERGE: genera sentencias UPDATE bajo las condiciones especificadas
          // Las Primary Keys y columnas de filtro NUNCA deben actualizarse en SET
          final setColIndices = columnsToInclude.where((i) {
            final colName = result.columns[i].name.toUpperCase();
            return !effectiveKeys.contains(colName) &&
                !activePks.contains(colName);
          }).toList();

          for (final row in result.rows) {
            final rowSetParts = setColIndices
                .map((i) {
                  final col = result.columns[i];
                  final colName = col.name.toUpperCase();
                  final valStr = normalizedSetColumns.containsKey(colName)
                      ? normalizedSetColumns[colName]!
                      : _formatSqlValue(row[i], col.dataType);
                  return '$colName = $valStr';
                })
                .join(', ');

            // Condición WHERE:
            // Si pkAdd == false: usar únicamente los filtros configurados (whereClauses)
            // Si pkAdd == true: agregar en el WHERE las PKs faltantes de la fila
            final rowWhereClauses = <String>[...whereClauses];
            if (isPkAdd) {
              for (final pk in activePks) {
                if (!filterNames.contains(pk)) {
                  final pkColIdx = result.columns.indexWhere(
                    (c) => c.name.toUpperCase() == pk,
                  );
                  if (pkColIdx >= 0) {
                    final pkVal = _formatSqlValue(
                      row[pkColIdx],
                      result.columns[pkColIdx].dataType,
                    );
                    rowWhereClauses.add('$pk = $pkVal');
                  }
                }
              }
            }

            String whereStr;
            if (rowWhereClauses.isNotEmpty) {
              whereStr = rowWhereClauses.join(' AND ');
            } else {
              final pkColIndex = columnsToInclude.first;
              final pkCol = result.columns[pkColIndex];
              whereStr =
                  '${pkCol.name.toUpperCase()} = ${_formatSqlValue(row[pkColIndex], pkCol.dataType)}';
            }

            buffer.writeln(
              'UPDATE $tableName SET $rowSetParts WHERE $whereStr;',
            );
          }
          break;

        case ReverseSqlDml.merge:
          // Cláusula ON: sólo los filtros si pkAdd == false; filtros + PKs si pkAdd == true
          final onKeys = result.columns
              .map((c) => c.name.toUpperCase())
              .where((name) => effectiveKeys.contains(name))
              .toList();

          final onClause = onKeys.isNotEmpty
              ? onKeys.map((k) => 'T.$k = S.$k').join(' AND ')
              : 'T.${result.columns[columnsToInclude.first].name.toUpperCase()} = S.${result.columns[columnsToInclude.first].name.toUpperCase()}';

          // Las Primary Keys y columnas usadas en el ON NUNCA se actualizan en SET
          final updateCols = columnsToInclude
              .where((i) {
                final colName = result.columns[i].name.toUpperCase();
                return !effectiveKeys.contains(colName) &&
                    !activePks.contains(colName);
              })
              .map(
                (i) =>
                    'T.${result.columns[i].name.toUpperCase()} = S.${result.columns[i].name.toUpperCase()}',
              )
              .join(', ');

          for (final row in result.rows) {
            final selectCols = columnsToInclude
                .map((i) {
                  final colName = result.columns[i].name.toUpperCase();
                  final valExpr = normalizedSetColumns.containsKey(colName)
                      ? normalizedSetColumns[colName]!
                      : _formatSqlValue(row[i], result.columns[i].dataType);
                  return '$valExpr AS $colName';
                })
                .join(', ');
            final insertCols = columnsToInclude
                .map((i) => result.columns[i].name.toUpperCase())
                .join(', ');
            final insertVals = columnsToInclude
                .map((i) => 'S.${result.columns[i].name.toUpperCase()}')
                .join(', ');

            buffer.writeln('MERGE INTO $tableName T');
            buffer.writeln('USING (SELECT $selectCols FROM DUAL) S');
            buffer.writeln('ON ($onClause)');
            if (updateCols.isNotEmpty) {
              buffer.writeln('WHEN MATCHED THEN');
              buffer.writeln('  UPDATE SET $updateCols');
            }
            buffer.writeln('WHEN NOT MATCHED THEN');
            buffer.writeln('  INSERT ($insertCols)');
            buffer.writeln('  VALUES ($insertVals);');
          }
          break;
      }

      buffer.writeln();
    }

    return buffer.toString();
  }

  /// Formatea un valor para SQL según su tipo de dato, fragmentando en CLOB
  /// para evitar el error ORA-01704 cuando el texto excede los 3000 caracteres.
  static String _formatSqlValue(dynamic val, String? dataType) {
    if (val == null) return 'NULL';
    final dt = (dataType ?? '').toUpperCase();

    if (dt.contains('NUMBER') || dt.contains('INT') || dt.contains('FLOAT')) {
      return val.toString();
    }

    if (dt.contains('DATE') || dt.contains('TIMESTAMP')) {
      return formatSqlDateOrTimestamp(val, dataType: dt);
    }

    final isClob = dt.contains('CLOB');
    return formatSqlStringOrClob(val.toString(), isClob: isClob);
  }

  /// Formatea una cadena para SQL. Si es tipo CLOB o mide más de 3000 caracteres,
  /// la divide en trozos de hasta 3000 caracteres unidos por ` || ` con `TO_CLOB('...')`
  /// para evitar el error `ORA-01704: literal de cadena demasiado largo`.
  static String formatSqlStringOrClob(
    String str, {
    bool isClob = false,
    int chunkSize = 3000,
  }) {
    // Si la cadena excede el tamaño de fragmento, fragmentar con TO_CLOB('...')
    if (str.length > chunkSize) {
      final parts = <String>[];
      for (var i = 0; i < str.length; i += chunkSize) {
        final end = (i + chunkSize < str.length) ? i + chunkSize : str.length;
        final chunk = str.substring(i, end).replaceAll("'", "''");
        parts.add("TO_CLOB('$chunk')");
      }
      return parts.join(' || ');
    }

    final safe = str.replaceAll("'", "''");
    // Si es CLOB de <= 3000 caracteres, envolver con TO_CLOB('...')
    if (isClob) {
      return "TO_CLOB('$safe')";
    }

    // Literal estándar entre comillas simples
    return "'$safe'";
  }

  /// Normaliza valores de fecha/hora (incluyendo ISO 8601 con 'T', zonas horarias o milisegundos)
  /// y genera `TO_DATE` o `TO_TIMESTAMP` con formato explícito para evitar ORA-01861.
  static String formatSqlDateOrTimestamp(dynamic value, {String? dataType}) {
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
        return 'NULL';
      }
      dOnly = parts[0];
      tOnly = '00:00:00';
    } else {
      if (parts[0].contains(':') && !parts[1].contains(':')) {
        tOnly = parts[0];
        dOnly = parts[1];
      } else {
        dOnly = parts[0];
        tOnly = parts[1];
      }
    }

    if (!dOnly.contains('-') && !dOnly.contains('/')) {
      return 'NULL';
    }

    final isSlash = dOnly.contains('/');
    final formatMask = isSlash ? 'DD/MM/YYYY' : 'YYYY-MM-DD';
    final dtUpper = (dataType ?? '').toUpperCase();

    if (dtUpper.contains('TIMESTAMP')) {
      final frac = (dotIdx != -1 ? s.substring(dotIdx + 1) : '')
          .padRight(6, '0')
          .substring(0, 6);
      return "TO_TIMESTAMP('$dOnly $tOnly.$frac', '$formatMask HH24:MI:SS.FF6')";
    }
    return "TO_DATE('$dOnly $tOnly', '$formatMask HH24:MI:SS')";
  }

  /// Construye un script de MERGE para cuando no se puede consultar la BD de Procedimientos.
  static String _buildFallbackDynamicMerge({
    required String cdProcedimiento,
    required int version,
    required String usuario,
  }) {
    return '''DECLARE
  v_texto CLOB;
BEGIN
  v_texto := q'[BEGIN NULL; END;]';

  MERGE INTO SIR.PROCEDIMIENTODINAMICO T
  USING DUAL ON (T.CD_PROCEDIMIENTO = '$cdProcedimiento')
  WHEN MATCHED THEN UPDATE SET
    T.DE_TEXTO         = v_texto,
    T.ST_PROCEDIMIENTO = '1',
    T.IN_CONFIGURACION = 'P',
    T.CD_USUARIO       = '$usuario',
    T.FE_MODIFICACION  = SYSDATE
  WHEN NOT MATCHED THEN INSERT (
    VERSION, CD_PROCEDIMIENTO, ST_PROCEDIMIENTO,
    DE_TEXTO, IN_CONFIGURACION, CD_USUARIO, FE_MODIFICACION
  ) VALUES (
    $version, '$cdProcedimiento', '1',
    v_texto, 'P', '$usuario', SYSDATE
  );
END;
/
''';
  }

  /// Construye una fila del archivo Excel `.xlsx` respetando el orden y
  /// visibilidad de [activeColumnNames].
  static List<dynamic> _buildExcelRow({
    required List<String> activeColumnNames,
    required String fileName,
    required DateTime now,
    required String autorizaMayus,
    required String usuarioMayus,
    required DeployTicket ticket,
    required String? hrEjecucionValue,
    required int nuOrden,
  }) {
    final fechaPase = formatDateDdMmYyyy(now);
    final tipoSol = capitalize(ticket.tipoSolicitud);
    final urlVal = ticket.url?.trim().isNotEmpty == true
        ? ticket.url!.trim()
        : null;

    return activeColumnNames.map<dynamic>((colName) {
      switch (colName.toUpperCase()) {
        case 'NM_SCRIPT':
          return fileName;
        case 'FE_ACTU':
          return null;
        case 'FE_PASE':
          return fechaPase;
        case 'CD_USUARIO_AUTORIZADOR':
          return autorizaMayus;
        case 'CD_USUARIO_PASE':
          return usuarioMayus;
        case 'VERSION':
          return ticket.version;
        case 'TIPO SOLICITUD':
          return tipoSol;
        case 'SOLICITUD':
          return ticket.numeroSolicitud;
        case 'HR_EJECUCION':
          return hrEjecucionValue;
        case 'NU_APROBACION_AZURE_DEVOP':
          return urlVal;
        case 'NU_ORDEN':
          return nuOrden;
        default:
          return null;
      }
    }).toList();
  }

  /// Construye el script SQL de auditoría con los INSERT INTO PASEAMBIENTESCRIPT
  /// correspondientes a los scripts generados en el pase, respetando el orden
  /// y visibilidad de [activeColumnNames].
  static String _buildPaseAmbienteScriptSql({
    required DeployTicket ticket,
    required List<({String nombreArchivo, int nuOrden})> scriptsGenerados,
    required List<String> activeColumnNames,
    required DateTime now,
    required String usuarioPase,
    required String usuarioAutoriza,
  }) {
    final buffer = StringBuffer();
    final fechaPaseStr =
        '${formatDateYmd(now).substring(0, 4)}-${formatDateYmd(now).substring(4, 6)}-${formatDateYmd(now).substring(6, 8)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    final url = ticket.url?.trim().isNotEmpty == true ? ticket.url!.trim() : '';
    final hrRaw = ticket.hrEjecucion?.trim();
    final hrEjecucionSql = (hrRaw != null && hrRaw.isNotEmpty)
        ? "'${hrRaw.replaceAll("'", "''")}'"
        : 'NULL';

    buffer.writeln(
      '-- =============================================================================',
    );
    buffer.writeln('-- Script de Auditoría de Pases de Ambientes');
    buffer.writeln(
      '-- Solicitud: ${ticket.numeroSolicitud} (${ticket.tipoSolicitud}) | Versión: ${ticket.version}',
    );
    buffer.writeln(
      '-- =============================================================================\n',
    );

    if (activeColumnNames.isEmpty) {
      buffer.writeln(
        '-- No hay columnas activas configuradas para PASEAMBIENTESCRIPT.',
      );
      return buffer.toString();
    }

    final columnsClause = activeColumnNames.join(',');
    final safeUrl = url.replaceAll("'", "''");
    final tpSol = capitalize(ticket.tipoSolicitud).replaceAll("'", "''");
    final nuSol = ticket.numeroSolicitud.replaceAll("'", "''");

    for (final entry in scriptsGenerados) {
      final scriptName = entry.nombreArchivo.replaceAll("'", "''");
      final valuesList = activeColumnNames
          .map((colName) {
            switch (colName.toUpperCase()) {
              case 'VERSION':
                return '${ticket.version}';
              case 'NM_SCRIPT':
                return "'$scriptName'";
              case 'FE_ACTU':
                return 'NULL';
              case 'FE_PASE':
                return "TO_DATE('$fechaPaseStr','YYYY-MM-DD HH24:MI:SS')";
              case 'CD_USUARIO_AUTORIZADOR':
                return "'$usuarioAutoriza'";
              case 'CD_USUARIO_PASE':
                return "'$usuarioPase'";
              case 'ST_PASE':
                return "'1'";
              case 'TP_SOLICITUD':
                return "'$tpSol'";
              case 'NU_SOLICITUD':
                return "'$nuSol'";
              case 'TX_ERROR':
                return 'NULL';
              case 'ID_PROCESO':
                return 'NULL';
              case 'HR_EJECUCION':
                return hrEjecucionSql;
              case 'NU_APROBACION_AZURE_DEVOP':
                return "'$safeUrl'";
              case 'NU_ORDEN':
                return '${entry.nuOrden}';
              default:
                return 'NULL';
            }
          })
          .join(',');

      buffer.writeln(
        'INSERT INTO PASEAMBIENTESCRIPT ($columnsClause) VALUES ($valuesList);',
      );
    }

    return buffer.toString();
  }
}

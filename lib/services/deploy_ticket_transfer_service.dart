import '../models/bulk_backup_item.dart';
import '../models/deploy_ticket_transfer_models.dart';
import '../models/procedimiento.dart';
import '../models/reverse_sql_config.dart';
import '../models/sql_execution.dart';
import '../providers/procedimientos_provider.dart';
import 'batch_transfer_service.dart';
import 'deploy_ticket_exporter_service.dart';
import 'sirweb_service.dart';
import 'sql_executor_service.dart';
import 'sql_statement_analyzer.dart';

/// Adaptador para obtener el código de una regla de negocio (`RN`) desde un
/// ambiente origen.
abstract class DynamicProcedureLoaderAdapter {
  Future<Procedimiento> load({
    required String cdProcedimiento,
    required String ambiente,
  });
}

class SirwebDynamicProcedureLoaderAdapter
    implements DynamicProcedureLoaderAdapter {
  final SirwebService _service;

  SirwebDynamicProcedureLoaderAdapter({SirwebService? service})
    : _service = service ?? SirwebService();

  @override
  Future<Procedimiento> load({
    required String cdProcedimiento,
    required String ambiente,
  }) => _service.obtenerProcedimiento(cdProcedimiento, ambiente: ambiente);
}

/// Adaptador para obtener la fuente DDL (`spec` / `body`) de un objeto de
/// esquema Oracle (`PROC`, `FUN`, `PCK`, `OBJ`, `TRG`) para vista previa.
abstract class SchemaObjectSourcePreviewAdapter {
  Future<({String name, String objectType, String spec, String? body})> load({
    required String rawName,
    required String objectType,
    required String sourceAmbiente,
  });
}

class SchemaServiceSourcePreviewAdapter
    implements SchemaObjectSourcePreviewAdapter {
  const SchemaServiceSourcePreviewAdapter();

  @override
  Future<({String name, String objectType, String spec, String? body})> load({
    required String rawName,
    required String objectType,
    required String sourceAmbiente,
  }) => fetchNormalizedOracleObjectSource(
    rawName: rawName,
    objectType: objectType,
    sourceAmbiente: sourceAmbiente,
  );
}

/// Sección nombrada dentro de la vista previa de un artefacto (por ejemplo
/// `SQL generado` / `YAML origen`, `SPEC` / `BODY`, o `PL/SQL ejecutable` /
/// `Bloque original`).
class DeployTicketArtifactPreviewSection {
  final String title;
  final String content;

  const DeployTicketArtifactPreviewSection({
    required this.title,
    required this.content,
  });
}

/// Resultado de previsualizar lo que se va a extraer/ejecutar para un
/// [DeployTicketTransferArtifact] desde un ambiente origen.
class DeployTicketArtifactPreview {
  final DeployTicketTransferArtifact artifact;
  final String sourceAmbiente;
  final List<DeployTicketArtifactPreviewSection> sections;
  final String? subtitle;
  final String? error;

  const DeployTicketArtifactPreview({
    required this.artifact,
    required this.sourceAmbiente,
    this.sections = const [],
    this.subtitle,
    this.error,
  });

  bool get hasError => error != null && error!.trim().isNotEmpty;

  /// Texto principal (primera sección) para copiar o mostrar por defecto.
  String get primaryContent => sections.isEmpty ? '' : sections.first.content;
}

/// Adaptador para generar SQL DML desde una configuración `.yaml` de
/// Reverse SQL (`RSQL`).
abstract class RsqlGeneratorAdapter {
  Future<String> generateDml({
    required String yamlContent,
    required String sourceAmbiente,
    String owner = 'SIR',
    String? usuario,
  });
}

class DeployTicketRsqlGeneratorAdapter implements RsqlGeneratorAdapter {
  final DeployTicketExporterService _exporter;

  DeployTicketRsqlGeneratorAdapter({DeployTicketExporterService? exporter})
    : _exporter = exporter ?? DeployTicketExporterService();

  @override
  Future<String> generateDml({
    required String yamlContent,
    required String sourceAmbiente,
    String owner = 'SIR',
    String? usuario,
  }) async {
    final config = ReverseSqlConfig.parseYaml(yamlContent);
    if (config.tables.isEmpty) {
      throw Exception('El archivo .yaml no contiene tablas configuradas.');
    }

    // Respetar exactamente el mismo orden y agrupación (`fileGroups`) que usa
    // `DeployTicketExporterService.exportarTicket` / `exportarScriptsHotfix`.
    final groups = config.fileGroups;
    final parts = <String>[];
    for (final group in groups) {
      final chunk = await _exporter.generarRsqlDesdeYamlPublico(
        yamlContent: yamlContent,
        ambiente: sourceAmbiente,
        owner: owner,
        usuario: usuario,
        tables: group,
      );
      if (chunk.trim().isNotEmpty) {
        parts.add(chunk.trim());
      }
    }

    final generated = parts.join('\n\n');
    if (generated.trim().isEmpty) {
      throw Exception(
        'Reverse SQL no generó sentencias DML desde $sourceAmbiente.',
      );
    }
    return generated;
  }
}

/// Resultado de ejecutar un script completo (`SQL`, `BLK` o `RSQL` generado)
/// contra un ambiente destino bajo política **auto-COMMIT por script / ROLLBACK
/// si falla**.
class SqlScriptExecutionOutcome {
  final bool success;
  final int statementsExecuted;
  final String? message;

  const SqlScriptExecutionOutcome({
    required this.success,
    required this.statementsExecuted,
    this.message,
  });
}

/// Adaptador para ejecutar un script SQL/PL-SQL contra un ambiente destino.
abstract class SqlScriptRunnerAdapter {
  Future<SqlScriptExecutionOutcome> runScript({
    required String sqlScript,
    required String targetAmbiente,
    String owner = 'SIR',
    bool Function()? isCancelled,
  });
}

/// Implementación real que usa [SqlExecutorService] y [splitStatements] para
/// ejecutar cada sentencia secuencialmente en una misma sesión Oracle:
/// - Si todas las sentencias terminan sin error, hace `commitSession` si hay
///   transacción abierta (`sessionId != null`).
/// - Si alguna sentencia falla o se cancela, intenta `rollbackSession` sobre
///   la sesión abierta y devuelve error con detalle de la sentencia fallida.
/// - Las sentencias `COMMIT`/`ROLLBACK` explícitas dentro del script se aplican
///   vía `commitSession`/`rollbackSession` para respetar el contrato del backend.
class SqlExecutorScriptRunnerAdapter implements SqlScriptRunnerAdapter {
  final SqlExecutorService _executor;

  SqlExecutorScriptRunnerAdapter({SqlExecutorService? executor})
    : _executor = executor ?? SqlExecutorService();

  @override
  Future<SqlScriptExecutionOutcome> runScript({
    required String sqlScript,
    required String targetAmbiente,
    String owner = 'SIR',
    bool Function()? isCancelled,
  }) async {
    final statements = splitStatements(sqlScript);
    if (statements.isEmpty) {
      return const SqlScriptExecutionOutcome(
        success: true,
        statementsExecuted: 0,
        message: 'Sin sentencias ejecutables',
      );
    }

    String? sessionId;
    var hasUncommittedWork = false;
    var executed = 0;
    var currentStmtIndex = 0;
    var currentStmtText = '';

    try {
      for (final stmt in statements) {
        if (isCancelled?.call() == true) {
          throw Exception('Operación cancelada por el usuario');
        }

        final raw = stmt.text.trim();
        if (raw.isEmpty) continue;

        currentStmtIndex++;
        currentStmtText = raw;

        final upperNoSemi = stripTrailingSemicolon(raw).trim().toUpperCase();

        // Comandos SQL*Plus / control de transacción frecuentes en scripts de pase.
        if (upperNoSemi == 'COMMIT' || upperNoSemi == 'COMMIT WORK') {
          if (sessionId != null) {
            await _executor.commitSession(
              sessionId,
              owner: owner,
              cancelado: isCancelled,
            );
            sessionId = null;
            hasUncommittedWork = false;
          }
          executed++;
          continue;
        }
        if (upperNoSemi == 'ROLLBACK' || upperNoSemi == 'ROLLBACK WORK') {
          if (sessionId != null) {
            await _executor.rollbackSession(
              sessionId,
              owner: owner,
              cancelado: isCancelled,
            );
            sessionId = null;
            hasUncommittedWork = false;
          }
          executed++;
          continue;
        }
        if (stmt.kind == SqlStatementKind.command) {
          // SET DEFINE OFF, PROMPT, SPOOL, WHENEVER, etc. se omiten de forma segura.
          continue;
        }

        switch (stmt.kind) {
          case SqlStatementKind.select:
            await _executor.executeSelect(
              raw,
              ambiente: targetAmbiente,
              owner: owner,
              sessionId: sessionId,
              cancelado: isCancelled,
            );
            executed++;
            break;

          case SqlStatementKind.dml:
            final res = await _executor.executeDml(
              raw,
              ambiente: targetAmbiente,
              owner: owner,
              sessionId: sessionId,
              cancelado: isCancelled,
            );
            sessionId = res.sessionId ?? sessionId;
            if (res.pendingCommit || sessionId != null) {
              hasUncommittedWork = true;
            }
            executed++;
            break;

          case SqlStatementKind.ddl:
            final res = await _executor.executeDdl(
              raw,
              ambiente: targetAmbiente,
              owner: owner,
              sessionId: sessionId,
              cancelado: isCancelled,
            );
            if (res.errors.isNotEmpty) {
              final errDetail = res.errors.map((e) => e.toString()).join(' | ');
              throw Exception(
                errDetail.isNotEmpty ? errDetail : 'Error al ejecutar DDL',
              );
            }
            // DDL realiza commit implícito en Oracle.
            hasUncommittedWork = false;
            executed++;
            break;

          case SqlStatementKind.plsql:
            final res = await _executor.executePlSql(
              raw,
              ambiente: targetAmbiente,
              owner: owner,
              sessionId: sessionId,
              cancelado: isCancelled,
            );
            sessionId = res.sessionId ?? sessionId;
            if (res.pendingCommit || sessionId != null) {
              hasUncommittedWork = true;
            }
            executed++;
            break;

          case SqlStatementKind.explainPlan:
          case SqlStatementKind.unknown:
            final res = await _executor.executeDml(
              raw,
              ambiente: targetAmbiente,
              owner: owner,
              sessionId: sessionId,
              cancelado: isCancelled,
            );
            sessionId = res.sessionId ?? sessionId;
            if (res.pendingCommit || sessionId != null) {
              hasUncommittedWork = true;
            }
            executed++;
            break;

          case SqlStatementKind.command:
            break;
        }
      }

      if (sessionId != null && hasUncommittedWork) {
        await _executor.commitSession(
          sessionId,
          owner: owner,
          cancelado: isCancelled,
        );
      }

      return SqlScriptExecutionOutcome(
        success: true,
        statementsExecuted: executed,
        message: executed == 1
            ? '1 sentencia ejecutada y confirmada (COMMIT)'
            : '$executed sentencias ejecutadas y confirmadas (COMMIT)',
      );
    } catch (e) {
      var rollbackNote = '';
      if (sessionId != null) {
        try {
          await _executor.rollbackSession(sessionId, owner: owner);
          rollbackNote = ' (ROLLBACK aplicado)';
        } catch (rbErr) {
          rollbackNote =
              ' (advertencia: error al hacer ROLLBACK: ${_cleanErr(rbErr)})';
        }
      }
      final stmtDetail = currentStmtIndex > 0 && currentStmtText.isNotEmpty
          ? ' [Sentencia #$currentStmtIndex: ${_summarizeSqlSnippet(currentStmtText)}]'
          : '';
      return SqlScriptExecutionOutcome(
        success: false,
        statementsExecuted: executed,
        message: '${_cleanErr(e)}$stmtDetail$rollbackNote',
      );
    }
  }
}

String _summarizeSqlSnippet(String sql, {int maxChars = 160}) {
  final singleLine = sql.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= maxChars) return singleLine;
  return '${singleLine.substring(0, maxChars - 1)}…';
}

/// Par `(artefacto, ambienteDestino)` usado para ejecutar o reintentar
/// transferencias puntuales.
class DeployTicketTransferPair {
  final DeployTicketTransferArtifact artifact;
  final String targetAmbiente;

  const DeployTicketTransferPair({
    required this.artifact,
    required this.targetAmbiente,
  });
}

/// Orquestador de transferencia de una Ficha de Pase hacia múltiples bases de
/// datos no productivas (`Desa`, `Demo`, `QA`, `Replica`).
///
/// - Rechaza defensivamente `Prod` como destino aunque se invoque directamente.
/// - Respeta el orden de ejecución de los artefactos dentro de cada ambiente
///   destino (primero todos los artefactos en destino 1, luego destino 2, etc.).
/// - Cachea la generación DML de archivos `.yaml` (`RSQL`) por artefacto para
///   no consultar la BD origen repetidamente cuando hay múltiples destinos.
class DeployTicketTransferService {
  final DynamicProcedureLoaderAdapter _rnLoader;
  final DynamicProcedureTransferAdapter _rnTransfer;
  final SchemaObjectTransferAdapter _schemaTransfer;
  final SchemaObjectSourcePreviewAdapter _schemaPreview;
  final RsqlGeneratorAdapter _rsqlGenerator;
  final SqlScriptRunnerAdapter _sqlRunner;
  final Future<String> Function() _resolveUser;

  bool _cancelled = false;

  DeployTicketTransferService({
    DynamicProcedureLoaderAdapter? rnLoader,
    DynamicProcedureTransferAdapter? rnTransfer,
    SchemaObjectTransferAdapter? schemaTransfer,
    SchemaObjectSourcePreviewAdapter? schemaPreview,
    RsqlGeneratorAdapter? rsqlGenerator,
    SqlScriptRunnerAdapter? sqlRunner,
    Future<String> Function()? resolveUser,
  }) : _rnLoader = rnLoader ?? SirwebDynamicProcedureLoaderAdapter(),
       _rnTransfer = rnTransfer ?? SirwebDynamicProcedureTransferAdapter(),
       _schemaTransfer = schemaTransfer ?? const SchemaServiceTransferAdapter(),
       _schemaPreview =
           schemaPreview ?? const SchemaServiceSourcePreviewAdapter(),
       _rsqlGenerator = rsqlGenerator ?? DeployTicketRsqlGeneratorAdapter(),
       _sqlRunner = sqlRunner ?? SqlExecutorScriptRunnerAdapter(),
       _resolveUser =
           resolveUser ??
           (() async {
             final u = procedimientosProvider.cdUsuario.trim();
             return u.isNotEmpty ? u : 'USER';
           });

  /// Solicita cancelar la transferencia en curso.
  void cancel() {
    _cancelled = true;
  }

  /// Obtiene la vista previa exacta de lo que se va a extraer y aplicar para
  /// cualquier [artifact] (`RN`, `PROC`, `FUN`, `PCK`, `OBJ`, `TRG`, `SQL`,
  /// `RSQL`, `BLK`) desde [sourceAmbiente].
  Future<DeployTicketArtifactPreview> previewArtifact({
    required DeployTicketTransferArtifact artifact,
    required String sourceAmbiente,
    String owner = 'SIR',
  }) async {
    try {
      switch (artifact.categoria) {
        case 'RN':
          final proc = await _rnLoader.load(
            cdProcedimiento: artifact.nombre,
            ambiente: sourceAmbiente,
          );
          final code = proc.deTexto.trim();
          if (code.isEmpty) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              error:
                  'La regla de negocio ${artifact.nombre} no tiene código en $sourceAmbiente.',
            );
          }
          return DeployTicketArtifactPreview(
            artifact: artifact,
            sourceAmbiente: sourceAmbiente,
            subtitle:
                'RN desde $sourceAmbiente · Config: ${proc.inConfiguracion}',
            sections: [
              DeployTicketArtifactPreviewSection(
                title: 'Código RN ($sourceAmbiente)',
                content: proc.deTexto,
              ),
            ],
          );

        case 'PROC':
        case 'FUN':
        case 'PCK':
        case 'OBJ':
        case 'TRG':
          final oracleType = artifact.oracleObjectType!;
          final fetched = await _schemaPreview.load(
            rawName: artifact.nombre,
            objectType: oracleType,
            sourceAmbiente: sourceAmbiente,
          );
          final spec = fetched.spec.trim();
          final body = (fetched.body ?? '').trim();
          if (spec.isEmpty && body.isEmpty) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              error:
                  'No hay fuente para transferir ($oracleType ${fetched.name} en $sourceAmbiente).',
            );
          }
          final sections = <DeployTicketArtifactPreviewSection>[];
          if (oracleType == 'PACKAGE') {
            if (spec.isNotEmpty) {
              sections.add(
                DeployTicketArtifactPreviewSection(
                  title: 'PACKAGE SPEC',
                  content: spec,
                ),
              );
            }
            if (body.isNotEmpty) {
              sections.add(
                DeployTicketArtifactPreviewSection(
                  title: 'PACKAGE BODY',
                  content: body,
                ),
              );
            }
          } else {
            sections.add(
              DeployTicketArtifactPreviewSection(
                title: '$oracleType ($sourceAmbiente)',
                content: spec.isNotEmpty ? spec : body,
              ),
            );
          }
          return DeployTicketArtifactPreview(
            artifact: artifact,
            sourceAmbiente: sourceAmbiente,
            subtitle: '$oracleType ${fetched.name} · desde $sourceAmbiente',
            sections: sections,
          );

        case 'RSQL':
          final yaml = (artifact.scriptContent ?? '').trim();
          if (yaml.isEmpty) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              error: 'El archivo .yaml está vacío.',
            );
          }
          final cdUsuario = await _resolveUser();
          try {
            final generated = await _rsqlGenerator.generateDml(
              yamlContent: yaml,
              sourceAmbiente: sourceAmbiente,
              owner: owner,
              usuario: cdUsuario,
            );
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              subtitle:
                  'DML generado desde $sourceAmbiente (owner $owner) · mismo motor que Pase/Git',
              sections: [
                DeployTicketArtifactPreviewSection(
                  title: 'SQL generado ($sourceAmbiente)',
                  content: generated,
                ),
                DeployTicketArtifactPreviewSection(
                  title: 'YAML origen',
                  content: yaml,
                ),
              ],
            );
          } catch (e) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              subtitle: 'Error generando SQL desde $sourceAmbiente',
              error: _cleanErr(e),
              sections: [
                DeployTicketArtifactPreviewSection(
                  title: 'YAML origen',
                  content: yaml,
                ),
              ],
            );
          }

        case 'SQL':
          final script = (artifact.scriptContent ?? '').trim();
          if (script.isEmpty) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              error: 'Script SQL vacío.',
            );
          }
          return DeployTicketArtifactPreview(
            artifact: artifact,
            sourceAmbiente: sourceAmbiente,
            subtitle: 'Script SQL inline de la ficha',
            sections: [
              DeployTicketArtifactPreviewSection(
                title: 'Script SQL',
                content: script,
              ),
            ],
          );

        case 'BLK':
          final rawBlk = (artifact.scriptContent ?? '').trim();
          if (rawBlk.isEmpty) {
            return DeployTicketArtifactPreview(
              artifact: artifact,
              sourceAmbiente: sourceAmbiente,
              error: 'Bloque lógico vacío.',
            );
          }
          final wrapped = wrapLogicalBlockForExecution(rawBlk);
          final sections = <DeployTicketArtifactPreviewSection>[
            DeployTicketArtifactPreviewSection(
              title: 'PL/SQL ejecutable',
              content: wrapped,
            ),
          ];
          if (wrapped != rawBlk) {
            sections.add(
              DeployTicketArtifactPreviewSection(
                title: 'Bloque original',
                content: rawBlk,
              ),
            );
          }
          return DeployTicketArtifactPreview(
            artifact: artifact,
            sourceAmbiente: sourceAmbiente,
            subtitle: 'Bloque lógico PL/SQL de la ficha',
            sections: sections,
          );

        default:
          return DeployTicketArtifactPreview(
            artifact: artifact,
            sourceAmbiente: sourceAmbiente,
            error: 'Categoría no soportada: ${artifact.categoria}',
          );
      }
    } catch (e) {
      return DeployTicketArtifactPreview(
        artifact: artifact,
        sourceAmbiente: sourceAmbiente,
        error: _cleanErr(e),
      );
    }
  }

  /// Ejecuta la transferencia de todos los [artifacts] seleccionados hacia
  /// todos los [targetAmbientes] seleccionados.
  Future<List<DeployTicketTransferResult>> run({
    required List<DeployTicketTransferArtifact> artifacts,
    required String sourceAmbiente,
    required List<String> targetAmbientes,
    String owner = 'SIR',
    bool transferGrants = true,
    bool transferSynonyms = true,
    void Function(DeployTicketTransferResult update)? onProgress,
  }) async {
    final pairs = <DeployTicketTransferPair>[];
    for (final target in targetAmbientes) {
      for (final artifact in artifacts) {
        pairs.add(
          DeployTicketTransferPair(artifact: artifact, targetAmbiente: target),
        );
      }
    }
    return runPairs(
      pairs: pairs,
      sourceAmbiente: sourceAmbiente,
      owner: owner,
      transferGrants: transferGrants,
      transferSynonyms: transferSynonyms,
      onProgress: onProgress,
    );
  }

  /// Ejecuta una lista explícita de pares `(artefacto, ambienteDestino)`.
  /// Útil tanto para la corrida inicial como para "Reintentar fallidos".
  Future<List<DeployTicketTransferResult>> runPairs({
    required List<DeployTicketTransferPair> pairs,
    required String sourceAmbiente,
    String owner = 'SIR',
    bool transferGrants = true,
    bool transferSynonyms = true,
    void Function(DeployTicketTransferResult update)? onProgress,
  }) async {
    _cancelled = false;
    final results = <DeployTicketTransferResult>[];
    final cdUsuario = await _resolveUser();

    // Cache en memoria para no regenerar DML de .yaml o recargar RN por cada destino.
    final rsqlCache = <String, String>{};
    final rnCache = <String, Procedimiento>{};

    for (final pair in pairs) {
      final artifact = pair.artifact;
      final target = pair.targetAmbiente;

      if (_cancelled) {
        final skipped = DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: target,
          status: DeployTicketTransferStatus.skipped,
          message: 'Cancelado por el usuario',
        );
        results.add(skipped);
        onProgress?.call(skipped);
        continue;
      }

      if (isProdAmbiente(target)) {
        final blocked = DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: target,
          status: DeployTicketTransferStatus.error,
          message: 'Producción está excluida como base de datos destino.',
        );
        results.add(blocked);
        onProgress?.call(blocked);
        continue;
      }

      if (target.trim().toLowerCase() == sourceAmbiente.trim().toLowerCase() &&
          !artifact.isScript) {
        final skipped = DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: target,
          status: DeployTicketTransferStatus.skipped,
          message:
              'El ambiente destino coincide con el origen ($sourceAmbiente).',
        );
        results.add(skipped);
        onProgress?.call(skipped);
        continue;
      }

      final running = DeployTicketTransferResult(
        artifact: artifact,
        targetAmbiente: target,
        status: DeployTicketTransferStatus.running,
      );
      onProgress?.call(running);

      final sw = Stopwatch()..start();
      DeployTicketTransferResult finished;
      try {
        finished = await _executeOne(
          artifact: artifact,
          sourceAmbiente: sourceAmbiente,
          targetAmbiente: target,
          owner: owner,
          cdUsuario: cdUsuario,
          transferGrants: transferGrants,
          transferSynonyms: transferSynonyms,
          rsqlCache: rsqlCache,
          rnCache: rnCache,
        );
      } catch (e) {
        finished = DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: target,
          status: DeployTicketTransferStatus.error,
          message: _cleanErr(e),
        );
      }
      sw.stop();
      finished = finished.copyWith(duration: sw.elapsed);

      results.add(finished);
      onProgress?.call(finished);
    }

    return results;
  }

  Future<DeployTicketTransferResult> _executeOne({
    required DeployTicketTransferArtifact artifact,
    required String sourceAmbiente,
    required String targetAmbiente,
    required String owner,
    required String cdUsuario,
    required bool transferGrants,
    required bool transferSynonyms,
    required Map<String, String> rsqlCache,
    required Map<String, Procedimiento> rnCache,
  }) async {
    switch (artifact.categoria) {
      case 'RN':
        final cacheKey = '${sourceAmbiente.toLowerCase()}|${artifact.nombre}';
        final proc =
            rnCache[cacheKey] ??
            await _rnLoader.load(
              cdProcedimiento: artifact.nombre,
              ambiente: sourceAmbiente,
            );
        rnCache[cacheKey] = proc;

        final res = await _rnTransfer.transfer(
          cdProcedimiento: proc.cdProcedimiento,
          sourceCode: proc.deTexto,
          inConfiguracion: proc.inConfiguracion,
          cdUsuario: cdUsuario,
          targetAmbiente: targetAmbiente,
        );
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: res.success
              ? DeployTicketTransferStatus.success
              : DeployTicketTransferStatus.error,
          message: res.message,
        );

      case 'PROC':
      case 'FUN':
      case 'PCK':
      case 'OBJ':
      case 'TRG':
        final oracleType = artifact.oracleObjectType!;
        final item = BulkBackupItem(
          name: artifact.nombre,
          type: oracleType,
          owner: owner,
          source: BulkBackupSource.schema,
        );
        final res = await _schemaTransfer.transfer(
          item: item,
          sourceAmbiente: sourceAmbiente,
          targetAmbiente: targetAmbiente,
          transferGrants: transferGrants,
          transferSynonyms: transferSynonyms,
        );
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: res.success
              ? DeployTicketTransferStatus.success
              : DeployTicketTransferStatus.error,
          message: res.message,
        );

      case 'SQL':
        final script = (artifact.scriptContent ?? '').trim();
        if (script.isEmpty) {
          return DeployTicketTransferResult(
            artifact: artifact,
            targetAmbiente: targetAmbiente,
            status: DeployTicketTransferStatus.skipped,
            message: 'Script SQL vacío',
          );
        }
        final outcome = await _sqlRunner.runScript(
          sqlScript: script,
          targetAmbiente: targetAmbiente,
          owner: owner,
          isCancelled: () => _cancelled,
        );
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: outcome.success
              ? DeployTicketTransferStatus.success
              : DeployTicketTransferStatus.error,
          message: outcome.message,
          statementsExecuted: outcome.statementsExecuted,
        );

      case 'BLK':
        final rawBlk = (artifact.scriptContent ?? '').trim();
        if (rawBlk.isEmpty) {
          return DeployTicketTransferResult(
            artifact: artifact,
            targetAmbiente: targetAmbiente,
            status: DeployTicketTransferStatus.skipped,
            message: 'Bloque lógico vacío',
          );
        }
        final wrapped = wrapLogicalBlockForExecution(rawBlk);
        final outcome = await _sqlRunner.runScript(
          sqlScript: wrapped,
          targetAmbiente: targetAmbiente,
          owner: owner,
          isCancelled: () => _cancelled,
        );
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: outcome.success
              ? DeployTicketTransferStatus.success
              : DeployTicketTransferStatus.error,
          message: outcome.message,
          statementsExecuted: outcome.statementsExecuted,
        );

      case 'RSQL':
        final yaml = (artifact.scriptContent ?? '').trim();
        if (yaml.isEmpty) {
          return DeployTicketTransferResult(
            artifact: artifact,
            targetAmbiente: targetAmbiente,
            status: DeployTicketTransferStatus.skipped,
            message: 'Archivo .yaml vacío',
          );
        }
        final cacheKey = '${sourceAmbiente.toLowerCase()}|${artifact.id}';
        final generatedSql =
            rsqlCache[cacheKey] ??
            await _rsqlGenerator.generateDml(
              yamlContent: yaml,
              sourceAmbiente: sourceAmbiente,
              owner: owner,
              usuario: cdUsuario,
            );
        rsqlCache[cacheKey] = generatedSql;

        final outcome = await _sqlRunner.runScript(
          sqlScript: generatedSql,
          targetAmbiente: targetAmbiente,
          owner: owner,
          isCancelled: () => _cancelled,
        );
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: outcome.success
              ? DeployTicketTransferStatus.success
              : DeployTicketTransferStatus.error,
          message: outcome.message,
          statementsExecuted: outcome.statementsExecuted,
        );

      default:
        return DeployTicketTransferResult(
          artifact: artifact,
          targetAmbiente: targetAmbiente,
          status: DeployTicketTransferStatus.skipped,
          message: 'Categoría no soportada: ${artifact.categoria}',
        );
    }
  }
}

/// Envuelve un bloque lógico (`BLK`) en `BEGIN ... END;\n/` si el autor no
/// incluyó `DECLARE`/`BEGIN` explícitamente, igual que el exportador de pases.
String wrapLogicalBlockForExecution(String content) {
  final trimmed = content.trim();
  if (trimmed.isEmpty) return '';
  final upper = trimmed.toUpperCase();
  if (upper.startsWith('BEGIN') || upper.startsWith('DECLARE')) {
    return trimmed;
  }
  return 'BEGIN\n$trimmed\nEND;\n/';
}

String _cleanErr(Object e) => e.toString().replaceFirst('Exception: ', '');

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/bulk_backup_item.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket_transfer_models.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/services/batch_transfer_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_transfer_service.dart';
import 'package:proc_dynamic_sirweb/services/transfer_service.dart';

class _FakeRnLoader implements DynamicProcedureLoaderAdapter {
  int loadCalls = 0;
  final Map<String, Procedimiento> byName;

  _FakeRnLoader(this.byName);

  @override
  Future<Procedimiento> load({
    required String cdProcedimiento,
    required String ambiente,
  }) async {
    loadCalls++;
    final proc = byName[cdProcedimiento];
    if (proc == null) throw Exception('RN no encontrada: $cdProcedimiento');
    return proc;
  }
}

class _FakeRnTransfer implements DynamicProcedureTransferAdapter {
  final List<String> calls = [];
  final Set<String> failTargets;

  _FakeRnTransfer({this.failTargets = const {}});

  @override
  Future<TransferResult> transfer({
    required String cdProcedimiento,
    required String sourceCode,
    required String inConfiguracion,
    required String cdUsuario,
    required String targetAmbiente,
  }) async {
    calls.add('$cdProcedimiento->$targetAmbiente');
    if (failTargets.contains(targetAmbiente)) {
      return (success: false, message: 'Error simulado en $targetAmbiente');
    }
    return (success: true, message: 'RN compilada en $targetAmbiente');
  }
}

class _FakeSchemaTransfer implements SchemaObjectTransferAdapter {
  final List<String> calls = [];

  @override
  Future<SchemaTransferOutcome> transfer({
    required BulkBackupItem item,
    required String sourceAmbiente,
    required String targetAmbiente,
    required bool transferGrants,
    required bool transferSynonyms,
  }) async {
    calls.add(
      '${item.type}:${item.name}($sourceAmbiente->$targetAmbiente,g=$transferGrants,s=$transferSynonyms)',
    );
    return (success: true, message: 'Compilado OK');
  }
}

class _FakeSchemaPreview implements SchemaObjectSourcePreviewAdapter {
  final Map<String, ({String spec, String? body})> byKey;

  _FakeSchemaPreview([this.byKey = const {}]);

  @override
  Future<({String name, String objectType, String spec, String? body})> load({
    required String rawName,
    required String objectType,
    required String sourceAmbiente,
  }) async {
    final normalizedName = normalizeOracleObjectName(rawName);
    final key = '${objectType.toUpperCase()}|$normalizedName';
    final entry = byKey[key];
    return (
      name: normalizedName,
      objectType: objectType.toUpperCase(),
      spec: entry?.spec ?? '',
      body: entry?.body,
    );
  }
}

class _FakeRsqlGenerator implements RsqlGeneratorAdapter {
  int calls = 0;
  final List<String> ownersUsed = [];
  final String generatedSql;

  _FakeRsqlGenerator({this.generatedSql = 'INSERT INTO T VALUES (1);\n'});

  @override
  Future<String> generateDml({
    required String yamlContent,
    required String sourceAmbiente,
    String owner = 'SIR',
    String? usuario,
  }) async {
    calls++;
    ownersUsed.add(owner);
    return generatedSql;
  }
}

class _FakeSqlRunner implements SqlScriptRunnerAdapter {
  final List<(String sql, String env, String owner)> calls = [];

  @override
  Future<SqlScriptExecutionOutcome> runScript({
    required String sqlScript,
    required String targetAmbiente,
    String owner = 'SIR',
    bool Function()? isCancelled,
  }) async {
    calls.add((sqlScript, targetAmbiente, owner));
    return const SqlScriptExecutionOutcome(
      success: true,
      statementsExecuted: 2,
      message: '2 sentencias ejecutadas y confirmadas (COMMIT)',
    );
  }
}

void main() {
  group('buildTransferArtifactsFromTicket', () {
    test('extrae todos los tipos y deduplica RSQL con split_file', () {
      final ticket = DeployTicket(
        numeroSolicitud: '12345',
        database: 'DESA',
        reglasNegocio: const ['RN_TEST'],
        procedimientos: const ['SP_CALC'],
        funciones: const ['FN_IVA'],
        paquetes: const ['PKG_POLIZA'],
        objetos: const ['T_REC'],
        triggers: const ['TRG_AUD'],
        sql: const [
          DeployTicketScript(
            nombre: '01_script.sql',
            contenido: 'INSERT INTO A VALUES (1);',
          ),
        ],
        reverseSql: const [
          DeployTicketScript(
            nombre: '02_datos.yaml',
            contenido: 'tables:\n  - name: T_CONF\n',
          ),
        ],
        bloqueLogico: const [
          DeployTicketScript(nombre: '03_bloque.sql', contenido: 'NULL;'),
        ],
        ordenEjecucion: const [
          DeployTicketOrderItem(
            nuOrden: 1,
            categoria: 'RSQL',
            nombre: '02_datos.yaml',
            splitPart: 1,
          ),
          DeployTicketOrderItem(
            nuOrden: 2,
            categoria: 'RSQL',
            nombre: '02_datos.yaml',
            splitPart: 2,
          ),
          DeployTicketOrderItem(nuOrden: 3, categoria: 'RN', nombre: 'RN_TEST'),
          DeployTicketOrderItem(
            nuOrden: 4,
            categoria: 'SQL',
            nombre: '01_script.sql',
          ),
          DeployTicketOrderItem(
            nuOrden: 5,
            categoria: 'BLK',
            nombre: '03_bloque.sql',
          ),
        ],
      );

      final artifacts = buildTransferArtifactsFromTicket(ticket);

      // RSQL debe aparecer una sola vez aunque tenga splitPart 1 y 2.
      final rsqlItems = artifacts.where((a) => a.categoria == 'RSQL').toList();
      expect(rsqlItems, hasLength(1));
      expect(rsqlItems.first.nombre, '02_datos.yaml');
      expect(rsqlItems.first.scriptContent, contains('T_CONF'));

      // Debe incluir también las categorías restantes en la ficha.
      final cats = artifacts.map((a) => a.categoria).toSet();
      expect(
        cats,
        containsAll([
          'RSQL',
          'RN',
          'SQL',
          'BLK',
          'PROC',
          'FUN',
          'PCK',
          'OBJ',
          'TRG',
        ]),
      );
    });

    test('kNonProdTransferAmbientes excluye Prod', () {
      expect(kNonProdTransferAmbientes, isNot(contains('Prod')));
      expect(isProdAmbiente('Prod'), isTrue);
      expect(isProdAmbiente('PROD'), isTrue);
      expect(isProdAmbiente('Producción'), isTrue);
      expect(isProdAmbiente('QA'), isFalse);
    });
  });

  group('DeployTicketTransferService', () {
    test('bloquea defensivamente cualquier transferencia hacia Prod', () async {
      final rnTransfer = _FakeRnTransfer();
      final service = DeployTicketTransferService(
        rnLoader: _FakeRnLoader({
          'RN_1': Procedimiento(
            cdProcedimiento: 'RN_1',
            inConfiguracion: 'B',
            stProcedimiento: '1',
            version: 1,
            deTexto: 'BEGIN NULL; END;',
          ),
        }),
        rnTransfer: rnTransfer,
        schemaTransfer: _FakeSchemaTransfer(),
        rsqlGenerator: _FakeRsqlGenerator(),
        sqlRunner: _FakeSqlRunner(),
        resolveUser: () async => 'EOLIVA',
      );

      const artifact = DeployTicketTransferArtifact(
        id: 'RN|RN_1',
        categoria: 'RN',
        nombre: 'RN_1',
        nuOrden: 1,
      );

      final results = await service.run(
        artifacts: const [artifact],
        sourceAmbiente: 'Desa',
        targetAmbientes: const ['Prod'],
      );

      expect(results, hasLength(1));
      expect(results.first.status, DeployTicketTransferStatus.error);
      expect(results.first.message, contains('Producción'));
      expect(rnTransfer.calls, isEmpty);
    });

    test(
      'transfiere RN, objetos de esquema, SQL, BLK y RSQL cacheando origen',
      () async {
        final rnLoader = _FakeRnLoader({
          'RN_1': Procedimiento(
            cdProcedimiento: 'RN_1',
            inConfiguracion: 'B',
            stProcedimiento: '1',
            version: 1,
            deTexto: 'BEGIN NULL; END;',
          ),
        });
        final rnTransfer = _FakeRnTransfer();
        final schemaTransfer = _FakeSchemaTransfer();
        final rsqlGen = _FakeRsqlGenerator(
          generatedSql: 'MERGE INTO T_CONF USING DUAL ON (1=1);',
        );
        final sqlRunner = _FakeSqlRunner();

        final service = DeployTicketTransferService(
          rnLoader: rnLoader,
          rnTransfer: rnTransfer,
          schemaTransfer: schemaTransfer,
          rsqlGenerator: rsqlGen,
          sqlRunner: sqlRunner,
          resolveUser: () async => 'EOLIVA',
        );

        const artifacts = [
          DeployTicketTransferArtifact(
            id: 'RN|RN_1',
            categoria: 'RN',
            nombre: 'RN_1',
            nuOrden: 1,
          ),
          DeployTicketTransferArtifact(
            id: 'PCK|PKG_POLIZA',
            categoria: 'PCK',
            nombre: 'PKG_POLIZA',
            nuOrden: 2,
          ),
          DeployTicketTransferArtifact(
            id: 'SQL|01.sql',
            categoria: 'SQL',
            nombre: '01.sql',
            nuOrden: 3,
            scriptContent: 'INSERT INTO A VALUES (1);',
          ),
          DeployTicketTransferArtifact(
            id: 'BLK|02_blk.sql',
            categoria: 'BLK',
            nombre: '02_blk.sql',
            nuOrden: 4,
            scriptContent: 'NULL;',
          ),
          DeployTicketTransferArtifact(
            id: 'RSQL|03.yaml',
            categoria: 'RSQL',
            nombre: '03.yaml',
            nuOrden: 5,
            scriptContent: 'tables:\n  - name: T_CONF\n',
          ),
        ];

        final results = await service.run(
          artifacts: artifacts,
          sourceAmbiente: 'Desa',
          targetAmbientes: const ['Demo', 'QA'],
          transferGrants: true,
          transferSynonyms: false,
        );

        expect(results, hasLength(10));
        expect(
          results.every((r) => r.status == DeployTicketTransferStatus.success),
          isTrue,
        );

        // Caché: RN y RSQL se consultaron una sola vez en origen pese a 2 destinos.
        expect(rnLoader.loadCalls, 1);
        expect(rsqlGen.calls, 1);

        expect(rnTransfer.calls, ['RN_1->Demo', 'RN_1->QA']);
        expect(schemaTransfer.calls, [
          'PACKAGE:PKG_POLIZA(Desa->Demo,g=true,s=false)',
          'PACKAGE:PKG_POLIZA(Desa->QA,g=true,s=false)',
        ]);

        // BLK debe haberse envuelto en BEGIN ... END; /
        final blkCalls = sqlRunner.calls.where(
          (c) => c.$1.contains('BEGIN\nNULL;\nEND;'),
        );
        expect(blkCalls, hasLength(2));
      },
    );

    test('runPairs permite reintentar únicamente los pares fallidos', () async {
      final rnTransfer = _FakeRnTransfer(failTargets: {'QA'});
      final service = DeployTicketTransferService(
        rnLoader: _FakeRnLoader({
          'RN_1': Procedimiento(
            cdProcedimiento: 'RN_1',
            inConfiguracion: 'B',
            stProcedimiento: '1',
            version: 1,
            deTexto: 'BEGIN NULL; END;',
          ),
        }),
        rnTransfer: rnTransfer,
        schemaTransfer: _FakeSchemaTransfer(),
        rsqlGenerator: _FakeRsqlGenerator(),
        sqlRunner: _FakeSqlRunner(),
        resolveUser: () async => 'EOLIVA',
      );

      const artifact = DeployTicketTransferArtifact(
        id: 'RN|RN_1',
        categoria: 'RN',
        nombre: 'RN_1',
        nuOrden: 1,
      );

      final firstRun = await service.run(
        artifacts: const [artifact],
        sourceAmbiente: 'Desa',
        targetAmbientes: const ['Demo', 'QA'],
      );
      expect(
        firstRun.where((r) => r.status == DeployTicketTransferStatus.error),
        hasLength(1),
      );

      // Reintento solo del fallido con servicio sin fallo
      final retryService = DeployTicketTransferService(
        rnLoader: _FakeRnLoader({
          'RN_1': Procedimiento(
            cdProcedimiento: 'RN_1',
            inConfiguracion: 'B',
            stProcedimiento: '1',
            version: 1,
            deTexto: 'BEGIN NULL; END;',
          ),
        }),
        rnTransfer: _FakeRnTransfer(),
        schemaTransfer: _FakeSchemaTransfer(),
        rsqlGenerator: _FakeRsqlGenerator(),
        sqlRunner: _FakeSqlRunner(),
        resolveUser: () async => 'EOLIVA',
      );

      final retryResults = await retryService.runPairs(
        pairs: const [
          DeployTicketTransferPair(artifact: artifact, targetAmbiente: 'QA'),
        ],
        sourceAmbiente: 'Desa',
      );

      expect(retryResults, hasLength(1));
      expect(retryResults.first.status, DeployTicketTransferStatus.success);
    });

    test('usa owner SIR por defecto en RSQL y SQL runner', () async {
      final rsqlGen = _FakeRsqlGenerator(
        generatedSql: 'MERGE INTO T_CONF USING DUAL ON (1=1);',
      );
      final sqlRunner = _FakeSqlRunner();
      final service = DeployTicketTransferService(
        rnLoader: _FakeRnLoader(const {}),
        rnTransfer: _FakeRnTransfer(),
        schemaTransfer: _FakeSchemaTransfer(),
        rsqlGenerator: rsqlGen,
        sqlRunner: sqlRunner,
        resolveUser: () async => 'EOLIVA',
      );

      const artifact = DeployTicketTransferArtifact(
        id: 'RSQL|config.yaml',
        categoria: 'RSQL',
        nombre: 'config.yaml',
        nuOrden: 1,
        scriptContent: 'tables:\n  - name: T_CONF\n',
      );

      final results = await service.run(
        artifacts: const [artifact],
        sourceAmbiente: 'Desa',
        targetAmbientes: const ['QA'],
      );

      expect(results.single.status, DeployTicketTransferStatus.success);
      expect(rsqlGen.ownersUsed, ['SIR']);
      expect(sqlRunner.calls.single.$3, 'SIR');
    });

    test('normaliza nombres OWNER.OBJ y .sql y sanitiza DDL con /', () {
      expect(
        normalizeOracleObjectName('SIR.PROC_ENVIO_EMAIL_HTML_INSTALA.sql'),
        'PROC_ENVIO_EMAIL_HTML_INSTALA',
      );
      expect(
        normalizeOracleObjectName('  trig_ins_operaciondiaria  '),
        'TRIG_INS_OPERACIONDIARIA',
      );
      expect(
        sanitizeOracleDdlForCompile(
          '\n/\nCREATE OR REPLACE PROCEDURE P AS BEGIN NULL; END;\n/\n',
        ),
        'CREATE OR REPLACE PROCEDURE P AS BEGIN NULL; END;',
      );
    });

    test('previewArtifact resuelve RN, PROC, PCK, RSQL, SQL y BLK', () async {
      final service = DeployTicketTransferService(
        rnLoader: _FakeRnLoader({
          'RN_TEST': Procedimiento(
            cdProcedimiento: 'RN_TEST',
            inConfiguracion: 'B',
            stProcedimiento: '1',
            version: 1,
            deTexto: 'BEGIN NULL; END;',
          ),
        }),
        rnTransfer: _FakeRnTransfer(),
        schemaTransfer: _FakeSchemaTransfer(),
        schemaPreview: _FakeSchemaPreview({
          'PROCEDURE|PROC_TEST': (
            spec: 'CREATE OR REPLACE PROCEDURE PROC_TEST AS BEGIN NULL; END;',
            body: null,
          ),
          'PACKAGE|PKG_TEST': (
            spec: 'CREATE OR REPLACE PACKAGE PKG_TEST AS END;',
            body: 'CREATE OR REPLACE PACKAGE BODY PKG_TEST AS END;',
          ),
        }),
        rsqlGenerator: _FakeRsqlGenerator(
          generatedSql: 'MERGE INTO SIR.T USING DUAL ON (1=1);',
        ),
        sqlRunner: _FakeSqlRunner(),
        resolveUser: () async => 'EOLIVA',
      );

      final rnPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'RN|RN_TEST',
          categoria: 'RN',
          nombre: 'RN_TEST',
          nuOrden: 1,
        ),
        sourceAmbiente: 'Desa',
      );
      expect(rnPrev.hasError, isFalse);
      expect(rnPrev.primaryContent, 'BEGIN NULL; END;');

      final procPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'PROC|SIR.PROC_TEST.sql',
          categoria: 'PROC',
          nombre: 'SIR.PROC_TEST.sql',
          nuOrden: 2,
        ),
        sourceAmbiente: 'Desa',
      );
      expect(procPrev.hasError, isFalse);
      expect(procPrev.primaryContent, contains('PROC_TEST'));

      final pckPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'PCK|PKG_TEST',
          categoria: 'PCK',
          nombre: 'PKG_TEST',
          nuOrden: 3,
        ),
        sourceAmbiente: 'Desa',
      );
      expect(pckPrev.hasError, isFalse);
      expect(pckPrev.sections, hasLength(2));
      expect(pckPrev.sections[0].title, 'PACKAGE SPEC');
      expect(pckPrev.sections[1].title, 'PACKAGE BODY');

      final rsqlPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'RSQL|config.yaml',
          categoria: 'RSQL',
          nombre: 'config.yaml',
          nuOrden: 4,
          scriptContent: 'tables:\n  - name: T\n',
        ),
        sourceAmbiente: 'Desa',
      );
      expect(rsqlPrev.hasError, isFalse);
      expect(rsqlPrev.sections, hasLength(2));
      expect(rsqlPrev.sections[0].title, contains('SQL generado'));
      expect(rsqlPrev.sections[0].content, contains('MERGE INTO SIR.T'));
      expect(rsqlPrev.sections[1].title, 'YAML origen');

      final blkPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'BLK|b.sql',
          categoria: 'BLK',
          nombre: 'b.sql',
          nuOrden: 5,
          scriptContent: 'NULL;',
        ),
        sourceAmbiente: 'Desa',
      );
      expect(blkPrev.hasError, isFalse);
      expect(blkPrev.sections, hasLength(2));
      expect(blkPrev.sections[0].content, contains('BEGIN\nNULL;\nEND;'));

      final emptyProcPrev = await service.previewArtifact(
        artifact: const DeployTicketTransferArtifact(
          id: 'PROC|NO_EXISTE',
          categoria: 'PROC',
          nombre: 'NO_EXISTE',
          nuOrden: 6,
        ),
        sourceAmbiente: 'Desa',
      );
      expect(emptyProcPrev.hasError, isTrue);
      expect(emptyProcPrev.error, contains('PROCEDURE NO_EXISTE en Desa'));
    });
  });
}

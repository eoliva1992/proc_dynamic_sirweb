import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/bulk_backup_item.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/services/batch_transfer_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_transfer_service.dart';
import 'package:proc_dynamic_sirweb/services/transfer_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_transfer_dialog.dart';

class _StubRnLoader implements DynamicProcedureLoaderAdapter {
  @override
  Future<Procedimiento> load({
    required String cdProcedimiento,
    required String ambiente,
  }) async => Procedimiento(
    cdProcedimiento: cdProcedimiento,
    inConfiguracion: 'B',
    stProcedimiento: '1',
    version: 1,
    deTexto: 'BEGIN NULL; END;',
  );
}

class _StubRnTransfer implements DynamicProcedureTransferAdapter {
  final List<String> executed = [];

  @override
  Future<TransferResult> transfer({
    required String cdProcedimiento,
    required String sourceCode,
    required String inConfiguracion,
    required String cdUsuario,
    required String targetAmbiente,
  }) async {
    executed.add('$cdProcedimiento->$targetAmbiente');
    return (success: true, message: 'OK');
  }
}

class _StubSchemaTransfer implements SchemaObjectTransferAdapter {
  @override
  Future<SchemaTransferOutcome> transfer({
    required BulkBackupItem item,
    required String sourceAmbiente,
    required String targetAmbiente,
    required bool transferGrants,
    required bool transferSynonyms,
  }) async => (success: true, message: 'OK');
}

class _StubSchemaPreview implements SchemaObjectSourcePreviewAdapter {
  @override
  Future<({String name, String objectType, String spec, String? body})> load({
    required String rawName,
    required String objectType,
    required String sourceAmbiente,
  }) async => (
    name: normalizeOracleObjectName(rawName),
    objectType: objectType.toUpperCase(),
    spec: 'CREATE OR REPLACE $objectType $rawName AS BEGIN NULL; END;',
    body: null,
  );
}

class _StubRsqlGenerator implements RsqlGeneratorAdapter {
  @override
  Future<String> generateDml({
    required String yamlContent,
    required String sourceAmbiente,
    String owner = 'SIR',
    String? usuario,
  }) async => 'MERGE INTO SIR.T_CONF USING DUAL ON (1=1);';
}

class _StubSqlRunner implements SqlScriptRunnerAdapter {
  final List<String> executed = [];

  @override
  Future<SqlScriptExecutionOutcome> runScript({
    required String sqlScript,
    required String targetAmbiente,
    String owner = 'SIR',
    bool Function()? isCancelled,
  }) async {
    executed.add(targetAmbiente);
    return const SqlScriptExecutionOutcome(
      success: true,
      statementsExecuted: 1,
      message: '1 sentencia ejecutada y confirmada (COMMIT)',
    );
  }
}

void main() {
  testWidgets(
    'muestra ambientes no productivos sin Prod y permite seleccionar BD y artefactos',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final rnTransfer = _StubRnTransfer();
      final sqlRunner = _StubSqlRunner();
      final service = DeployTicketTransferService(
        rnLoader: _StubRnLoader(),
        rnTransfer: rnTransfer,
        schemaTransfer: _StubSchemaTransfer(),
        rsqlGenerator: _StubRsqlGenerator(),
        sqlRunner: sqlRunner,
        resolveUser: () async => 'EOLIVA',
      );

      final ticket = DeployTicket(
        numeroSolicitud: '9001',
        database: 'DESA',
        reglasNegocio: const ['RN_ALPHA'],
        sql: const [
          DeployTicketScript(
            nombre: '01_init.sql',
            contenido: 'INSERT INTO A VALUES (1);',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeployTicketTransferDialog(ticket: ticket, service: service),
          ),
        ),
      );

      // Prod NO debe mostrarse como opción seleccionable
      expect(find.text('Prod'), findsNothing);
      expect(find.text('QA'), findsOneWidget);
      expect(find.text('Demo'), findsOneWidget);
      expect(find.text('Replica'), findsOneWidget);

      // Artefactos visibles
      expect(find.text('RN_ALPHA'), findsOneWidget);
      expect(find.text('01_init.sql'), findsOneWidget);

      // Seleccionamos QA como destino
      await tester.tap(find.text('QA'));
      await tester.pumpAndSettle();

      // Desmarcamos el script SQL para transferir solo RN_ALPHA
      await tester.tap(find.text('01_init.sql'));
      await tester.pumpAndSettle();

      // Ejecutamos la transferencia
      await tester.tap(find.text('Transferir (1 × 1)'));
      await tester.pumpAndSettle();

      expect(rnTransfer.executed, ['RN_ALPHA->QA']);
      expect(sqlRunner.executed, isEmpty);
      expect(find.textContaining('Completado: 1 éxito(s)'), findsOneWidget);
    },
  );

  testWidgets(
    'muestra botón de vista previa en todos los artefactos y previsualiza seleccionados',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final service = DeployTicketTransferService(
        rnLoader: _StubRnLoader(),
        rnTransfer: _StubRnTransfer(),
        schemaTransfer: _StubSchemaTransfer(),
        schemaPreview: _StubSchemaPreview(),
        rsqlGenerator: _StubRsqlGenerator(),
        sqlRunner: _StubSqlRunner(),
        resolveUser: () async => 'EOLIVA',
      );

      final ticket = DeployTicket(
        numeroSolicitud: '9002',
        database: 'DESA',
        reglasNegocio: const ['RN_ALPHA'],
        procedimientos: const ['PROC_TEST'],
        reverseSql: const [
          DeployTicketScript(
            nombre: 'config.yaml',
            contenido: 'tables:\n  - name: T_CONF\n',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeployTicketTransferDialog(ticket: ticket, service: service),
          ),
        ),
      );

      // Cada fila (RN, PROC, RSQL) tiene su botón de vista previa + botón consolidado
      expect(find.byTooltip('Previsualizar extracción'), findsNWidgets(3));
      expect(find.text('Previsualizar (3)'), findsOneWidget);

      // Abrir vista previa consolidada
      await tester.tap(find.text('Previsualizar (3)'));
      await tester.pumpAndSettle();

      expect(
        find.text('Vista previa de extracción (3 artefactos)'),
        findsOneWidget,
      );
      // Debe haber cargado el contenido del primer artefacto
      expect(find.textContaining('BEGIN NULL; END;'), findsOneWidget);
    },
  );
}

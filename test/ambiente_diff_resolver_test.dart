import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/schema_service.dart';
import 'package:proc_dynamic_sirweb/services/sirweb_service.dart';
import 'package:proc_dynamic_sirweb/utils/ambiente_diff_resolver.dart';

class _RecordingSchemaService implements SchemaService {
  final List<({String objectName, String objectType, String? ambiente})> calls =
      [];
  final Map<String, ({String spec, String? body})> sources;

  _RecordingSchemaService(this.sources);

  @override
  Future<({String spec, String? body})> getObjectSource(
    String objectName,
    String objectType, {
    String? ambiente,
  }) async {
    calls.add((
      objectName: objectName,
      objectType: objectType,
      ambiente: ambiente,
    ));
    final key = '${ambiente ?? ''}|$objectType|$objectName'.toUpperCase();
    final hit = sources[key];
    if (hit != null) return hit;
    throw Exception('No se encontro codigo fuente para $objectName');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingSirwebService implements SirwebService {
  final List<({String cdProcedimiento, String? ambiente})> calls = [];
  final Map<String, String> procedures;

  _RecordingSirwebService(this.procedures);

  @override
  Future<Procedimiento> obtenerProcedimiento(
    String cdProcedimiento, {
    String? ambiente,
  }) async {
    calls.add((cdProcedimiento: cdProcedimiento, ambiente: ambiente));
    final key = '${ambiente ?? ''}|$cdProcedimiento'.toUpperCase();
    final text = procedures[key];
    if (text != null) {
      return Procedimiento(
        cdProcedimiento: cdProcedimiento,
        deTexto: text,
        version: 1,
        stProcedimiento: '1',
        inConfiguracion: 'D',
      );
    }
    throw Exception('No se encontro el objeto $cdProcedimiento');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('AmbienteDiffResolver', () {
    test('detecta variantes de Producción y las redirige a Replica', () {
      for (final prod in ['Prod', 'PROD', 'prod', 'Produccion', 'Producción']) {
        expect(AmbienteDiffResolver.isProdAmbiente(prod), isTrue);
        expect(
          AmbienteDiffResolver.resolveReadAmbienteForDiff(prod),
          equals('Replica'),
        );
        expect(
          AmbienteDiffResolver.formatDiffTargetShortLabel(prod),
          equals('vs Replica (Prod)'),
        );
        expect(
          AmbienteDiffResolver.replicaFallbackInfoNote(prod),
          contains('Replica'),
        );
      }

      for (final other in ['Desa', 'Demo', 'QA', 'Replica']) {
        expect(AmbienteDiffResolver.isProdAmbiente(other), isFalse);
        expect(
          AmbienteDiffResolver.resolveReadAmbienteForDiff(other),
          equals(other),
        );
        expect(
          AmbienteDiffResolver.formatDiffTargetShortLabel(other),
          equals('vs $other'),
        );
        expect(AmbienteDiffResolver.replicaFallbackInfoNote(other), isNull);
      }
    });
  });

  group('DeployTicketExporterService.obtenerBaselineDestinoParaDiff', () {
    test(
      'redirige lectura de PCK a Replica cuando targetAmbiente es PROD',
      () async {
        final fakeSchema = _RecordingSchemaService({
          'REPLICA|PACKAGE|PK_COBRANZAS': (
            spec: 'CREATE OR REPLACE PACKAGE PK_COBRANZAS AS END;',
            body: 'CREATE OR REPLACE PACKAGE BODY PK_COBRANZAS AS END;',
          ),
        });
        final fakeSirweb = _RecordingSirwebService({});

        final service = DeployTicketExporterService(
          schemaService: fakeSchema,
          sirwebService: fakeSirweb,
        );

        final baseline = await service.obtenerBaselineDestinoParaDiff(
          const ExportedDeployFile(
            nombreArchivo: 'PK_COBRANZAS.sql',
            rutaCompleta: 'C:/tmp/PK_COBRANZAS.sql',
            categoria: 'PCK',
            byteSize: 120,
            objectName: 'PK_COBRANZAS',
            objectType: 'PACKAGE',
            sourceAmbiente: 'DESA',
            targetAmbiente: 'PROD',
            diffSourceText:
                'CREATE OR REPLACE PACKAGE PK_COBRANZAS AS\n  x NUMBER;\nEND;',
          ),
        );

        expect(fakeSchema.calls, hasLength(1));
        expect(fakeSchema.calls.first.ambiente, equals('Replica'));
        expect(baseline.usedReplicaFallback, isTrue);
        expect(baseline.effectiveTargetAmbiente, equals('Replica'));
        expect(baseline.origLabel, equals('Replica (ref. PROD)'));
        expect(baseline.infoNote, contains('Replica'));
        expect(baseline.isNewInTarget, isFalse);
        expect(baseline.origText, contains('PACKAGE BODY PK_COBRANZAS'));
      },
    );

    test(
      'redirige lectura de RN a Replica cuando targetAmbiente es Prod',
      () async {
        final fakeSchema = _RecordingSchemaService({});
        final fakeSirweb = _RecordingSirwebService({
          'REPLICA|RN_CALC_PRIMA': 'BEGIN\n  v := 1;\nEND;',
        });

        final service = DeployTicketExporterService(
          schemaService: fakeSchema,
          sirwebService: fakeSirweb,
        );

        final baseline = await service.obtenerBaselineDestinoParaDiff(
          const ExportedDeployFile(
            nombreArchivo: 'block-user-RN_CALC_PRIMA.sql',
            rutaCompleta: 'C:/tmp/block-user-RN_CALC_PRIMA.sql',
            categoria: 'RN',
            byteSize: 80,
            objectName: 'RN_CALC_PRIMA',
            objectType: 'RN',
            sourceAmbiente: 'Desa',
            targetAmbiente: 'Prod',
            diffSourceText: 'BEGIN\n  v := 2;\nEND;',
          ),
        );

        expect(fakeSirweb.calls, hasLength(1));
        expect(fakeSirweb.calls.first.ambiente, equals('Replica'));
        expect(baseline.usedReplicaFallback, isTrue);
        expect(baseline.origLabel, equals('Replica (ref. Prod)'));
        expect(baseline.origText, equals('BEGIN\n  v := 1;\nEND;'));
      },
    );

    test(
      'mantiene QA intacto cuando targetAmbiente no es Producción',
      () async {
        final fakeSchema = _RecordingSchemaService({
          'QA|PROCEDURE|PR_CALCULO': (
            spec: 'CREATE OR REPLACE PROCEDURE PR_CALCULO AS BEGIN NULL; END;',
            body: null,
          ),
        });
        final fakeSirweb = _RecordingSirwebService({});

        final service = DeployTicketExporterService(
          schemaService: fakeSchema,
          sirwebService: fakeSirweb,
        );

        final baseline = await service.obtenerBaselineDestinoParaDiff(
          const ExportedDeployFile(
            nombreArchivo: 'SIR.PR_CALCULO.sql',
            rutaCompleta: 'C:/tmp/SIR.PR_CALCULO.sql',
            categoria: 'PROC',
            byteSize: 80,
            objectName: 'PR_CALCULO',
            objectType: 'PROCEDURE',
            sourceAmbiente: 'Desa',
            targetAmbiente: 'QA',
            diffSourceText:
                'CREATE OR REPLACE PROCEDURE PR_CALCULO AS BEGIN RETURN; END;',
          ),
        );

        expect(fakeSchema.calls, hasLength(1));
        expect(fakeSchema.calls.first.ambiente, equals('QA'));
        expect(baseline.usedReplicaFallback, isFalse);
        expect(baseline.origLabel, equals('QA (actual)'));
        expect(baseline.infoNote, isNull);
      },
    );
  });
}

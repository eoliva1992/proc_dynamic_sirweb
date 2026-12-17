import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/models/variable_dinamica.dart';
import 'package:proc_dynamic_sirweb/utils/procedure_technical_analyzer.dart';

void main() {
  group('computeCodeFingerprint', () {
    test('returns deterministic 16-char uppercase hex hash', () {
      const src = 'BEGIN NULL; END;';
      final h1 = computeCodeFingerprint(src);
      final h2 = computeCodeFingerprint(src);
      final h3 = computeCodeFingerprint('BEGIN NULL; END; ');

      expect(h1, equals(h2));
      expect(h1.length, equals(16));
      expect(RegExp(r'^[0-9A-F]{16}$').hasMatch(h1), isTrue);
      expect(h1, isNot(equals(h3)));
    });
  });

  group('analyzeProcedureTechnicalDetails', () {
    const samplePlSql = '''
-- Regla de cálculo de prima
DECLARE
  v_prima NUMBER := 0;
  /* comentario
     multilínea */
BEGIN
  SELECT p.cd_producto
    INTO v_prima
    FROM sir.producto p
    JOIN sir.garantia g ON g.cd_producto = p.cd_producto
   WHERE p.cd_producto = g_cd_producto;

  v_prima := pkg_tarifa.calcular_prima(g_cd_producto, g_nu_poliza);
  pkg_log.registrar('OK', v_prima);
END;
''';

    final knownVars = [
      const VariableDinamica(
        cdVariable: 'G_CD_PRODUCTO',
        deVariable: 'Código de producto',
        inConfiguracion: 'B',
      ),
      const VariableDinamica(
        cdVariable: 'G_NU_POLIZA',
        deVariable: 'Número de póliza',
        inConfiguracion: 'B',
      ),
      const VariableDinamica(
        cdVariable: 'G_NO_USADA',
        deVariable: 'No utilizada',
        inConfiguracion: 'B',
      ),
    ];

    test('computes line metrics, tables, variables, calls, and symbols', () {
      final proc = Procedimiento(
        cdProcedimiento: 'PR_CALC_PRIMA',
        deTexto: samplePlSql,
        inConfiguracion: 'B',
        version: 4,
        stProcedimiento: '1',
        feModificacion: '2026-04-10',
        cdUsuario: 'EOLIVA',
      );

      final summary = analyzeProcedureTechnicalDetails(
        proc,
        knownVariables: knownVars,
      );

      expect(summary.languageLabel, equals('PL/SQL'));
      expect(summary.totalLines, greaterThan(10));
      expect(summary.commentLines, equals(3));
      expect(summary.blankLines, equals(2));
      expect(summary.effectiveLines, greaterThan(8));
      expect(summary.charCount, equals(samplePlSql.length));
      expect(summary.utf8Bytes, greaterThanOrEqualTo(samplePlSql.length));

      expect(
        summary.referencedTables,
        containsAll(<String>['GARANTIA', 'PRODUCTO']),
      );

      expect(
        summary.dynamicVariables.map((v) => v.name).toList(),
        equals(['G_CD_PRODUCTO', 'G_NU_POLIZA']),
      );
      expect(
        summary.dynamicVariables
            .firstWhere((v) => v.name == 'G_CD_PRODUCTO')
            .occurrences,
        equals(2),
      );

      expect(
        summary.qualifiedCalls,
        containsAll(<String>['PKG_LOG.REGISTRAR', 'PKG_TARIFA.CALCULAR_PRIMA']),
      );
      expect(
        summary.localSymbols.any((s) => s.name.toUpperCase() == 'V_PRIMA'),
        isTrue,
      );
    });

    test('handles JavaScript rule without PL/SQL table extraction', () {
      final proc = Procedimiento(
        cdProcedimiento: 'JS_VALIDAR',
        deTexto: '// comentario\nfunction validar(x) {\n  return x > 0;\n}',
        inConfiguracion: 'J',
        version: 1,
        stProcedimiento: '1',
      );

      final summary = analyzeProcedureTechnicalDetails(proc);

      expect(summary.languageLabel, equals('JavaScript'));
      expect(summary.totalLines, equals(4));
      expect(summary.commentLines, equals(1));
      expect(summary.effectiveLines, equals(3));
      expect(summary.referencedTables, isEmpty);
      expect(summary.localSymbols, isEmpty);
    });

    test('handles empty code gracefully', () {
      final proc = Procedimiento(
        cdProcedimiento: 'PR_VACIO',
        deTexto: '',
        inConfiguracion: 'D',
        version: 1,
        stProcedimiento: '0',
      );

      final summary = analyzeProcedureTechnicalDetails(proc);

      expect(summary.totalLines, equals(0));
      expect(summary.effectiveLines, equals(0));
      expect(summary.charCount, equals(0));
      expect(summary.utf8Bytes, equals(0));
      expect(summary.formattedSize, equals('0 B'));
    });

    test('formats clipboard summary with metadata and draft indicator', () {
      final proc = Procedimiento(
        cdProcedimiento: 'PR_TEST',
        deTexto: 'BEGIN NULL; END;',
        inConfiguracion: 'P',
        version: 7,
        stProcedimiento: '1',
        feModificacion: '2026-04-12',
        cdUsuario: 'ADMIN',
      );

      final summary = analyzeProcedureTechnicalDetails(proc);
      final text = summary.toClipboardSummary(
        procedimiento: proc,
        ambiente: 'QA',
        configDescription: 'Procesos',
        hasUnsavedChanges: true,
      );

      expect(text, contains('PR_TEST'));
      expect(text, contains('QA'));
      expect(text, contains('ADMIN'));
      expect(text, contains('2026-04-12'));
      expect(text, contains('Borrador en editor'));
      expect(text, contains(summary.fingerprint));
    });
  });
}

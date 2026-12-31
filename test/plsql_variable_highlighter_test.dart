import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/_editor_themes.dart';
import 'package:proc_dynamic_sirweb/widgets/plsql_variable_highlighter.dart';

String _slice(String code, PlSqlVariableRange r) {
  final lines = code.split('\n');
  final line = lines[r.line - 1];
  return line.substring(r.startCol - 1, r.endCol - 1);
}

Color _bgOf(EditorThemeMeta meta) {
  final raw = meta.definition?.colors['editor.background'];
  if (raw != null && raw.isNotEmpty) {
    final clean = raw.startsWith('#') ? raw.substring(1) : raw;
    if (clean.length >= 6) {
      final v = int.tryParse('FF${clean.substring(0, 6)}', radix: 16);
      if (v != null) return Color(v);
    }
  }
  return meta.swatch;
}

void main() {
  group('computePlSqlVariableHighlights', () {
    test(
      'detecta variables locales, constantes y parámetros con rangos exactos',
      () {
        const code = '''
CREATE OR REPLACE PROCEDURE PR_DEMO(p_cod IN VARCHAR2) IS
  v_total NUMBER(10, 2) := 0;
  c_iva   CONSTANT NUMBER := 0.16;
BEGIN
  v_total := v_total + c_iva;
  DBMS_OUTPUT.PUT_LINE(p_cod || v_total);
END;
''';
        final ranges = computePlSqlVariableHighlights(code);
        final locals = ranges.where((r) => !r.isDynamic).toList();
        final dynamics = ranges.where((r) => r.isDynamic).toList();

        expect(dynamics, isEmpty);
        final tokens = locals.map((r) => (r.line, _slice(code, r))).toList();
        expect(tokens, [
          (1, 'p_cod'),
          (2, 'v_total'),
          (3, 'c_iva'),
          (5, 'v_total'),
          (5, 'v_total'),
          (5, 'c_iva'),
          (6, 'p_cod'),
          (6, 'v_total'),
        ]);
      },
    );

    test(
      'detecta variables dinámicas (:var y :pkg.var) e ignora :=, :: y pseudo-registros',
      () {
        const code = '''
DECLARE
  v_x NUMBER;
BEGIN
  v_x := :MI_VAR + :gen.monto;
  IF :NEW.id = :OLD.id OR :PARENT.id = 1 THEN
    NULL;
  END IF;
END;
''';
        final ranges = computePlSqlVariableHighlights(code);
        final dynamics = ranges
            .where((r) => r.isDynamic)
            .map((r) => (r.line, _slice(code, r)))
            .toList();
        final locals = ranges
            .where((r) => !r.isDynamic)
            .map((r) => (r.line, _slice(code, r)))
            .toList();

        expect(dynamics, [(4, ':MI_VAR'), (4, ':gen.monto')]);
        expect(locals, [(2, 'v_x'), (4, 'v_x')]);
      },
    );

    test(
      'ignora comentarios, literales de texto y columnas calificadas tras punto',
      () {
        const code = '''
DECLARE
  v_total NUMBER := 0;
BEGIN
  -- v_total := :IGNORAR_COMENTARIO;
  /* v_total := :IGNORAR_BLOQUE; */
  v_total := 'v_total :IGNORAR_LITERAL';
  SELECT poliza.v_total INTO v_total FROM poliza WHERE cd = :CD_POLIZA;
END;
''';
        final ranges = computePlSqlVariableHighlights(code);
        final extracted = ranges
            .map((r) => (r.line, r.isDynamic, _slice(code, r)))
            .toList();

        expect(extracted, [
          (2, false, 'v_total'),
          (6, false, 'v_total'),
          (7, true, ':CD_POLIZA'),
          (7, false, 'v_total'),
        ]);
      },
    );

    test('devuelve vacío para texto vacío o en blanco', () {
      expect(computePlSqlVariableHighlights(''), isEmpty);
      expect(computePlSqlVariableHighlights('   \n  '), isEmpty);
    });

    test(
      'genera hoverMarkdown con tipo de dato, ámbito y descripción de variables',
      () {
        const code = '''
CREATE OR REPLACE PROCEDURE PR_HOVER(p_cod IN VARCHAR2) IS
  v_monto NUMBER(12, 2) NOT NULL := 0;
  c_tasa  CONSTANT NUMBER := 0.16;
BEGIN
  v_monto := :MI_MONTO + :DESCONOCIDA + c_tasa;
  DBMS_OUTPUT.PUT_LINE(p_cod || v_monto);
END;
''';
        final ranges = computePlSqlVariableHighlights(
          code,
          dynamicDescriptions: const {'MI_MONTO': 'Monto base de la póliza'},
        );

        PlSqlVariableRange firstFor(String token, {int? line}) =>
            ranges.firstWhere(
              (r) =>
                  _slice(code, r) == token && (line == null || r.line == line),
            );

        final paramHover = firstFor('p_cod', line: 6).hoverMarkdown!;
        expect(paramHover, contains('**Parámetro** `p_cod` : `IN VARCHAR2`'));
        expect(paramHover, contains('PR_HOVER'));

        final varHover = firstFor('v_monto', line: 5).hoverMarkdown!;
        expect(varHover, contains('**Variable** `v_monto` : `NUMBER(12, 2)`'));
        expect(varHover, contains('línea 2'));

        final constHover = firstFor('c_tasa', line: 5).hoverMarkdown!;
        expect(constHover, contains('**Constante** `c_tasa` : `NUMBER`'));

        final dynKnownHover = firstFor(':MI_MONTO').hoverMarkdown!;
        expect(dynKnownHover, contains('**Variable dinámica** `:MI_MONTO`'));
        expect(dynKnownHover, contains('Monto base de la póliza'));

        final dynUnknownHover = firstFor(':DESCONOCIDA').hoverMarkdown!;
        expect(dynUnknownHover, '**Variable dinámica / bind** `:DESCONOCIDA`');
      },
    );

    test(
      'no confunde sentencias tras IS/AS en BEGIN ni cursores con variables',
      () {
        const code = '''
DECLARE
  CURSOR c_pol IS
    SELECT cd_poliza,
           st_poliza
      FROM poliza;
  W_STAT VARCHAR2(1);
  W_OTRA NUMBER;
BEGIN
  IF W_STAT IS
     NULL THEN
    W_STAT := 'S';
  END IF;
  SELECT col_a AS
         alias_a
    INTO W_OTRA
    FROM tabla_x
   WHERE col_b IS
         NOT NULL;
END;
''';
        final ranges = computePlSqlVariableHighlights(code);
        final tokens = ranges.map((r) => r.token).toSet();
        expect(tokens, {'W_STAT', 'W_OTRA'});

        for (final r in ranges) {
          expect(_slice(code, r).toUpperCase(), r.token);
          if (r.token == 'W_STAT') {
            expect(
              r.hoverMarkdown,
              contains('**Variable** `W_STAT` : `VARCHAR2(1)`'),
            );
            expect(r.hoverMarkdown, isNot(contains('W_OTRA')));
          } else {
            expect(
              r.hoverMarkdown,
              contains('**Variable** `W_OTRA` : `NUMBER`'),
            );
            expect(r.hoverMarkdown, isNot(contains('W_STAT')));
          }
        }
      },
    );

    test('normaliza saltos de línea CRLF y CR manteniendo rangos exactos', () {
      const codeCrLf =
          'DECLARE\r\n  W_STAT VARCHAR2(2);\r\nBEGIN\r\n  W_STAT := \'OK\';\r\nEND;\r\n';
      const codeCr =
          'DECLARE\r  W_STAT VARCHAR2(2);\rBEGIN\r  W_STAT := \'OK\';\rEND;\r';

      final r1 = computePlSqlVariableHighlights(codeCrLf);
      final r2 = computePlSqlVariableHighlights(codeCr);

      expect(r1.map((r) => (r.line, r.startCol, r.endCol, r.token)), [
        (2, 3, 9, 'W_STAT'),
        (4, 3, 9, 'W_STAT'),
      ]);
      expect(r2, r1);
    });
  });

  group('resolvePlSqlVariableColors', () {
    test(
      'garantiza contraste WCAG >= 4.5 y colores distintos en todos los temas',
      () {
        expect(kEditorThemes, isNotEmpty);
        for (final meta in kEditorThemes) {
          final bg = _bgOf(meta);
          final colors = resolvePlSqlVariableColors(meta);

          expect(
            colors.localVar.toARGB32(),
            isNot(colors.dynamicVar.toARGB32()),
            reason: 'localVar y dynamicVar coinciden en el tema ${meta.id}',
          );
          expect(
            AppPalette.contrastRatio(colors.localVar, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'contraste insuficiente para localVar en ${meta.id}',
          );
          expect(
            AppPalette.contrastRatio(colors.dynamicVar, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'contraste insuficiente para dynamicVar en ${meta.id}',
          );
        }
      },
    );
  });
}

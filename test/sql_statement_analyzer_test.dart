import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/sql_execution.dart';
import 'package:proc_dynamic_sirweb/services/sql_statement_analyzer.dart';
import 'package:proc_dynamic_sirweb/widgets/plsql_symbols.dart';

void main() {
  group('detectStatementKind', () {
    test('SELECT y WITH', () {
      expect(
        detectStatementKind('SELECT * FROM dual'),
        SqlStatementKind.select,
      );
      expect(
        detectStatementKind('WITH q AS (SELECT 1 FROM dual) SELECT * FROM q'),
        SqlStatementKind.select,
      );
    });

    test('DML', () {
      expect(
        detectStatementKind("INSERT INTO t VALUES (1)"),
        SqlStatementKind.dml,
      );
      expect(detectStatementKind("UPDATE t SET a = 1"), SqlStatementKind.dml);
      expect(detectStatementKind("DELETE FROM t"), SqlStatementKind.dml);
      expect(
        detectStatementKind("MERGE INTO t USING d ON (1=1)"),
        SqlStatementKind.dml,
      );
    });

    test('DDL', () {
      expect(
        detectStatementKind('CREATE TABLE t (a NUMBER)'),
        SqlStatementKind.ddl,
      );
      expect(
        detectStatementKind('ALTER TABLE t ADD (b NUMBER)'),
        SqlStatementKind.ddl,
      );
      expect(detectStatementKind('DROP TABLE t'), SqlStatementKind.ddl);
      expect(
        detectStatementKind('GRANT SELECT ON t TO u'),
        SqlStatementKind.ddl,
      );
      expect(
        detectStatementKind(
          'CREATE OR REPLACE PROCEDURE PRODUCTO.CALCULA_VALOR AS BEGIN NULL; END;',
        ),
        SqlStatementKind.ddl,
      );
      expect(
        detectStatementKind(
          'CREATE OR REPLACE EDITIONABLE PROCEDURE PRODUCTO.CALCULA_VALOR AS BEGIN NULL; END;',
        ),
        SqlStatementKind.ddl,
      );
    });

    test('PL/SQL anónimo y DECLARE; CREATE de objeto es DDL', () {
      expect(detectStatementKind('BEGIN NULL; END;'), SqlStatementKind.plsql);
      expect(
        detectStatementKind('DECLARE v NUMBER; BEGIN v := 1; END;'),
        SqlStatementKind.plsql,
      );
      expect(
        detectStatementKind(
          'CREATE OR REPLACE PROCEDURE p IS BEGIN NULL; END;',
        ),
        SqlStatementKind.ddl,
      );
      expect(
        detectStatementKind(
          'CREATE OR REPLACE FUNCTION f RETURN NUMBER IS BEGIN RETURN 1; END;',
        ),
        SqlStatementKind.ddl,
      );
    });

    test('EXPLAIN PLAN', () {
      expect(
        detectStatementKind('EXPLAIN PLAN FOR SELECT * FROM dual'),
        SqlStatementKind.explainPlan,
      );
    });

    test('ignora comentarios y strings al clasificar', () {
      expect(
        detectStatementKind(
          "-- SELECT esto es un comentario\nINSERT INTO t VALUES (1)",
        ),
        SqlStatementKind.dml,
      );
      expect(detectStatementKind(''), SqlStatementKind.unknown);
    });
  });

  group('splitStatements', () {
    test('separa por ; de nivel superior', () {
      const script = "SELECT 1 FROM dual; SELECT 2 FROM dual;";
      final stmts = splitStatements(script);
      expect(stmts, hasLength(2));
      expect(stmts[0].text, 'SELECT 1 FROM dual;');
      expect(stmts[1].text, 'SELECT 2 FROM dual;');
      expect(stmts[0].kind, SqlStatementKind.select);
    });

    test('no corta por ; interno de un bloque BEGIN...END', () {
      const script = '''
BEGIN
  INSERT INTO t VALUES (1);
  UPDATE t SET a = 2;
END;
SELECT * FROM dual;
''';
      final stmts = splitStatements(script);
      expect(stmts, hasLength(2));
      expect(stmts[0].kind, SqlStatementKind.plsql);
      expect(stmts[0].text, contains('INSERT INTO t'));
      expect(stmts[0].text, contains('UPDATE t'));
      expect(stmts[1].kind, SqlStatementKind.select);
    });

    test('respeta LOOP...END LOOP anidado dentro de BEGIN...END', () {
      const script = '''
BEGIN
  FOR i IN 1..3 LOOP
    INSERT INTO t VALUES (i);
  END LOOP;
END;
''';
      final stmts = splitStatements(script);
      expect(stmts, hasLength(1));
      expect(stmts[0].kind, SqlStatementKind.plsql);
    });

    test('ignora ; dentro de comentarios y strings', () {
      const script =
          "SELECT 'a;b' AS x FROM dual; -- comentario con ;\nSELECT 2 FROM dual;";
      final stmts = splitStatements(script);
      expect(stmts, hasLength(2));
    });

    test('terminador "/" en línea propia cierra un bloque PL/SQL', () {
      const script = '''
CREATE OR REPLACE PROCEDURE p IS
BEGIN
  NULL;
END;
/
SELECT * FROM dual;
''';
      final stmts = splitStatements(script);
      expect(stmts, hasLength(2));
      expect(stmts[0].kind, SqlStatementKind.ddl);
      expect(stmts[1].kind, SqlStatementKind.select);
    });

    test(
      'CREATE OR REPLACE PROCEDURE con variables antes de BEGIN no se fragmenta',
      () {
        const script = '''
CREATE OR REPLACE PROCEDURE pr_test (p_id IN NUMBER) IS
  v_num NUMBER := 10;
  v_texto VARCHAR2(50);
BEGIN
  v_texto := 'Hola mundo';
  NULL;
END pr_test;
SELECT 1 FROM dual;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(2));
        expect(stmts[0].kind, SqlStatementKind.ddl);
        expect(stmts[0].text, contains('v_num NUMBER := 10;'));
        expect(stmts[0].text, contains('v_texto := \'Hola mundo\';'));
        expect(stmts[1].kind, SqlStatementKind.select);
      },
    );

    test(
      'CREATE OR REPLACE FUNCTION con variables y múltiples BEGIN anidados',
      () {
        const script = '''
CREATE OR REPLACE FUNCTION fn_calculo(p_x IN NUMBER) RETURN NUMBER IS
  v_res NUMBER := 0;
BEGIN
  BEGIN
    v_res := p_x * 2;
  EXCEPTION
    WHEN OTHERS THEN
      v_res := -1;
  END;
  RETURN v_res;
END;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(1));
        expect(stmts[0].kind, SqlStatementKind.ddl);
      },
    );

    test('CREATE OR REPLACE PACKAGE y PACKAGE BODY se clasifican como DDL', () {
      const spec = '''
CREATE OR REPLACE PACKAGE pck_test AS
  PROCEDURE do_something;
  FUNCTION get_value RETURN VARCHAR2;
END pck_test;
''';
      final specStmts = splitStatements(spec);
      expect(specStmts, hasLength(1));
      expect(specStmts[0].kind, SqlStatementKind.ddl);

      const body = '''
CREATE OR REPLACE PACKAGE BODY pck_test AS
  PROCEDURE do_something IS
    v_dummy VARCHAR2(10);
  BEGIN
    NULL;
  END do_something;

  FUNCTION get_value RETURN VARCHAR2 IS
  BEGIN
    RETURN 'VAL';
  END get_value;
END pck_test;
''';
      final bodyStmts = splitStatements(body);
      expect(bodyStmts, hasLength(1));
      expect(bodyStmts[0].kind, SqlStatementKind.ddl);
    });

    test(
      'bloque anónimo DECLARE ... BEGIN ... END; con variables no se fragmenta en ";"',
      () {
        const script = '''
DECLARE
  W_START_TIME TIMESTAMP := SYSTIMESTAMP;
  W_COUNT      NUMBER := 0;
BEGIN
  W_START_TIME := SYSTIMESTAMP;
  W_COUNT := W_COUNT + 1;
END;
SELECT 1 FROM dual;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(2));
        expect(stmts[0].kind, SqlStatementKind.plsql);
        expect(stmts[0].text, startsWith('DECLARE'));
        expect(stmts[0].text, contains('W_START_TIME TIMESTAMP'));
        expect(stmts[0].text, endsWith('END;'));
        expect(stmts[0].startLine, 0);
        expect(stmts[1].kind, SqlStatementKind.select);
        expect(stmts[1].text, 'SELECT 1 FROM dual;');
      },
    );

    test(
      'respeta END LOOP / END IF / END CASE sin desbalancear el cierre del bloque PL/SQL',
      () {
        const script = '''
DECLARE
  v_val NUMBER := CASE WHEN 1 = 1 THEN 10 ELSE 20 END;
BEGIN
  FOR i IN 1..3 LOOP
    IF i > 1 THEN
      v_val := CASE i WHEN 2 THEN 20 ELSE 30 END;
    END IF;
  END LOOP;
END;
SELECT * FROM dual;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(2));
        expect(stmts[0].kind, SqlStatementKind.plsql);
        expect(stmts[0].text, startsWith('DECLARE'));
        expect(stmts[0].text, endsWith('END;'));
        expect(stmts[1].kind, SqlStatementKind.select);
      },
    );

    test(
      'soporta DECLARE anidado y subprogramas locales dentro de DECLARE',
      () {
        const script = '''
DECLARE
  v_total NUMBER := 0;
  PROCEDURE pr_sumar(p_n NUMBER);
  PROCEDURE pr_sumar(p_n NUMBER) IS
    v_local NUMBER := p_n;
  BEGIN
    v_total := v_total + v_local;
  END pr_sumar;
BEGIN
  DECLARE
    v_inner NUMBER := 5;
  BEGIN
    pr_sumar(v_inner);
  END;
END;
SELECT v_ok FROM dual;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(2));
        expect(stmts[0].kind, SqlStatementKind.plsql);
        expect(stmts[0].text, startsWith('DECLARE'));
        expect(stmts[0].text, contains('PROCEDURE pr_sumar(p_n NUMBER) IS'));
        expect(stmts[0].text, endsWith('END;'));
        expect(stmts[1].kind, SqlStatementKind.select);
      },
    );
  });

  group('statementAtCursor', () {
    test('devuelve la sentencia que contiene el offset', () {
      const script = "SELECT 1 FROM dual; SELECT 2 FROM dual;";
      final stmt = statementAtCursor(script, 25);
      expect(stmt, isNotNull);
      expect(stmt!.text, 'SELECT 2 FROM dual;');
    });

    test(
      'con cursor dentro de BEGIN en bloque DECLARE devuelve el bloque completo desde DECLARE',
      () {
        const script = '''
DECLARE
  W_START_TIME NUMBER;
BEGIN
  W_START_TIME := 1;
END;
''';
        final offsetInDeclare = script.indexOf('W_START_TIME NUMBER');
        final offsetInBody = script.indexOf('W_START_TIME := 1');

        final fromDeclare = statementAtCursor(script, offsetInDeclare);
        final fromBody = statementAtCursor(script, offsetInBody);

        expect(fromDeclare, isNotNull);
        expect(fromBody, isNotNull);
        expect(fromBody!.text, fromDeclare!.text);
        expect(fromBody.text, startsWith('DECLARE'));
        expect(fromBody.text, endsWith('END;'));
      },
    );
  });

  group('extractDdlTarget', () {
    test('extrae nombre y tipo de procedimiento o función', () {
      final proc = extractDdlTarget(
        'CREATE OR REPLACE PROCEDURE schema1.pr_demo (p_id NUMBER) IS BEGIN NULL; END;',
      );
      expect(proc.objectType, 'PROCEDURE');
      expect(proc.objectName, 'pr_demo');

      final fn = extractDdlTarget(
        'CREATE OR REPLACE EDITIONABLE FUNCTION "FN_TOTAL" RETURN NUMBER IS BEGIN RETURN 1; END;',
      );
      expect(fn.objectType, 'FUNCTION');
      expect(fn.objectName, 'FN_TOTAL');
    });

    test('extrae nombre y tipo de package body', () {
      final pkg = extractDdlTarget(
        'CREATE OR REPLACE PACKAGE BODY PCK_TEST AS END PCK_TEST;',
      );
      expect(pkg.objectType, 'PACKAGE BODY');
      expect(pkg.objectName, 'PCK_TEST');
    });

    test('soporta múltiples modificadores y esquemas entrecomillados', () {
      final proc = extractDdlTarget(
        'CREATE OR REPLACE NONEDITIONABLE PROCEDURE "MY_SCHEMA" . "DO_ACTION" (p_val NUMBER) IS BEGIN NULL; END;',
      );
      expect(proc.objectType, 'PROCEDURE');
      expect(proc.objectName, 'DO_ACTION');
    });

    test('extrae nombre y tipo de triggers (CREATE y CREATE OR REPLACE)', () {
      final trg1 = extractDdlTarget(
        'CREATE TRIGGER trg_audit BEFORE INSERT ON poliza FOR EACH ROW BEGIN :NEW.fe_alta := SYSDATE; END;',
      );
      expect(trg1.objectType, 'TRIGGER');
      expect(trg1.objectName, 'trg_audit');

      final trg2 = extractDdlTarget(
        'CREATE OR REPLACE EDITIONABLE TRIGGER PRODUCTO.TRG_BI_POLIZA\n'
        'BEFORE INSERT OR UPDATE ON PRODUCTO.POLIZA\n'
        'FOR EACH ROW\n'
        'BEGIN\n'
        '  :new.cd_usuario := USER;\n'
        'END;',
      );
      expect(trg2.objectType, 'TRIGGER');
      expect(trg2.objectName, 'TRG_BI_POLIZA');
    });
  });

  group('Comandos cliente (DESC / DESCRIBE)', () {
    test('detectStatementKind clasifica DESC y DESCRIBE como command', () {
      expect(detectStatementKind('DESC emp;'), SqlStatementKind.command);
      expect(
        detectStatementKind('describe SCOTT.EMP'),
        SqlStatementKind.command,
      );
      expect(
        detectStatementKind('DESC "SCHEMA"."TABLA";'),
        SqlStatementKind.command,
      );
    });

    test('SqlCommandResult deserializa JSON y mapea a SqlQueryResult', () {
      final json = {
        'command': 'DESC',
        'output': 'SCOTT.EMP (TABLE): 2 columna(s).',
        'data': [
          {
            'columnName': 'EMPNO',
            'dataType': 'NUMBER',
            'dataLength': 22,
            'dataPrecision': 4,
            'dataScale': 0,
            'nullable': false,
          },
          {
            'columnName': 'ENAME',
            'dataType': 'VARCHAR2',
            'dataLength': 10,
            'dataPrecision': null,
            'dataScale': null,
            'nullable': true,
          },
        ],
      };

      final cmdResult = SqlCommandResult.fromJson(json, durationMs: 15);
      expect(cmdResult.command, 'DESC');
      expect(cmdResult.output, 'SCOTT.EMP (TABLE): 2 columna(s).');
      expect(cmdResult.columns, hasLength(2));
      expect(cmdResult.columns[0].columnName, 'EMPNO');
      expect(cmdResult.columns[0].nullable, false);

      final queryResult = cmdResult.toSqlQueryResult();
      expect(queryResult.columns, hasLength(6));
      expect(queryResult.rows, hasLength(2));
      expect(queryResult.rows[0][0], 'EMPNO');
      expect(queryResult.rows[0][1], 'NUMBER');
      expect(queryResult.rows[0][5], 'N');
      expect(queryResult.rows[1][5], 'Y');
    });
  });

  group('stripTrailingSemicolon y cleanSqlForExecution', () {
    test('remueve ; final de sentencias simples', () {
      expect(
        stripTrailingSemicolon('SELECT * FROM evento;'),
        'SELECT * FROM evento',
      );
      expect(
        stripTrailingSemicolon('SELECT * FROM evento;;;'),
        'SELECT * FROM evento',
      );
      expect(
        stripTrailingSemicolon('UPDATE t SET a = 1;  '),
        'UPDATE t SET a = 1',
      );
    });

    test(
      'no altera bloques PL/SQL sin llamada innecesaria pero limpia si se le pasa',
      () {
        expect(
          stripTrailingSemicolon('SELECT 1 FROM dual'),
          'SELECT 1 FROM dual',
        );
      },
    );

    test('maneja comentarios multilínea o comentarios previos con SELECT', () {
      const sqlWithComments = '''
-- 830005 - Actividad o Indole del Riesgo
   --386 BARES, LIQUOR STORE
Select * 
 from evento;
''';
      final stmts = splitStatements(sqlWithComments);
      expect(stmts, hasLength(1));
      expect(stmts.first.kind, SqlStatementKind.select);
      final cleaned = stripTrailingSemicolon(stmts.first.text);
      expect(cleaned.endsWith(';'), isFalse);
      expect(cleaned, contains('Select * \n from evento'));
    });

    test(
      'extractBindVariables extrae :variable y :gen.variable ignorando :=, strings y comentarios',
      () {
        const sql = '''
          -- Comentario con :falso_var
          /* Bloque con :otro_falso */
          SELECT * FROM poliza 
          WHERE cd_ramo = :cd_ramo 
            AND nu_poliza = :gen.nu_poliza 
            AND texto = 'no es :var ni :nada'
            AND estado = :cd_ramo; -- repetida
        ''';
        final vars = extractBindVariables(sql);
        expect(vars, ['cd_ramo', 'gen.nu_poliza']);

        const plsql = '''
          DECLARE
            v_num NUMBER := 10;
          BEGIN
            IF :gen.limite > v_num THEN
              :p_resultado := 'MAYOR';
            END IF;
          END;
        ''';
        final varsPlSql = extractBindVariables(plsql);
        expect(varsPlSql, ['gen.limite', 'p_resultado']);
      },
    );

    test(
      'extractBindVariables retorna vacío en triggers (:NEW, :OLD, REFERENCING) y otros DDL',
      () {
        const triggerNewOld = '''
          CREATE OR REPLACE TRIGGER trg_poliza_biu
          BEFORE INSERT OR UPDATE ON poliza
          FOR EACH ROW
          DECLARE
            v_hoy DATE := SYSDATE;
          BEGIN
            IF INSERTING THEN
              :new.fe_registro := v_hoy;
            ELSIF UPDATING AND :NEW.mt_prima <> :OLD.mt_prima THEN
              :NEW.fe_modificacion := v_hoy;
            END IF;
          END trg_poliza_biu;
        ''';
        expect(extractBindVariables(triggerNewOld), isEmpty);

        const createTriggerReferencing = '''
          CREATE TRIGGER esquema.trg_ref
          AFTER UPDATE ON detalle
          REFERENCING NEW AS nuevo OLD AS anterior
          FOR EACH ROW
          BEGIN
            INSERT INTO log_cambios VALUES (:anterior.id, :nuevo.valor);
          END;
        ''';
        expect(extractBindVariables(createTriggerReferencing), isEmpty);
      },
    );

    test(
      'splitStatements mantiene íntegros triggers con DECLARE, compound triggers y CALL',
      () {
        const script = '''
CREATE OR REPLACE TRIGGER trg_simple
BEFORE INSERT ON poliza
FOR EACH ROW
DECLARE
  v_user VARCHAR2(30) := USER;
BEGIN
  :NEW.usuario_alta := v_user;
END trg_simple;
/
CREATE OR REPLACE TRIGGER trg_compound
FOR INSERT OR UPDATE ON poliza
COMPOUND TRIGGER
  v_contador NUMBER := 0;
  BEFORE STATEMENT IS
  BEGIN
    v_contador := 0;
  END BEFORE STATEMENT;
  BEFORE EACH ROW IS
  BEGIN
    v_contador := v_contador + 1;
    :NEW.secuencia := v_contador;
  END BEFORE EACH ROW;
END trg_compound;
/
CREATE OR REPLACE TRIGGER trg_call
AFTER DELETE ON sesion_temp
CALL pr_limpiar_cache;
SELECT 1 FROM dual;
''';
        final stmts = splitStatements(script);
        expect(stmts, hasLength(4));
        expect(stmts[0].kind, SqlStatementKind.ddl);
        expect(stmts[0].text, contains(':NEW.usuario_alta := v_user;'));
        expect(stmts[1].kind, SqlStatementKind.ddl);
        expect(stmts[1].text, contains('COMPOUND TRIGGER'));
        expect(stmts[1].text, contains('END BEFORE EACH ROW;'));
        expect(stmts[1].text, endsWith('END trg_compound;'));
        expect(stmts[2].kind, SqlStatementKind.ddl);
        expect(stmts[2].text, contains('CALL pr_limpiar_cache;'));
        expect(stmts[3].kind, SqlStatementKind.select);
      },
    );

    test(
      'rendimiento en scripts masivos (10.000+ lineas) se completa rapidamente',
      () {
        final buffer = StringBuffer();
        for (var i = 1; i <= 3000; i++) {
          buffer.writeln(
            'SELECT $i AS id, \'texto de prueba $i\' AS descripcion FROM dual;',
          );
          buffer.writeln('UPDATE mi_tabla SET valor = $i WHERE id = $i;');
          buffer.writeln('/* comentario $i */');
          buffer.writeln('DELETE FROM temp_table WHERE id = $i;');
        }
        final script = buffer.toString();
        final sw = Stopwatch()..start();
        final stmts = splitStatements(script);
        sw.stop();

        expect(stmts.length, equals(9000));
        // Debe completarse en menos de 1 segundo (usualmente < 150ms tras optimizar a O(N))
        expect(sw.elapsedMilliseconds, lessThan(1500));

        // Verificar que el cálculo de líneas sea coherente
        expect(stmts.first.startLine, equals(0));
        expect(stmts.last.startLine, greaterThan(10000));

        // Búsqueda binaria en statementAtCursor
        final midStmt = statementAtCursor(script, stmts[4500].startOffset + 5);
        expect(midStmt, isNotNull);
        expect(midStmt!.startOffset, equals(stmts[4500].startOffset));
      },
    );

    test(
      'splitStatements no trunca INSERTs multilínea con saltos CRLF (\\r\\n)',
      () {
        const scriptLf = '''
-- Eliezer Oliva 31-12-2026, #361402 - SR-62677: Incluir NU_CERTIFICADO
INSERT INTO SIR.CARGAMASIVAFORMATTPREGISTRODET (
    VERSION,
    CD_FORMATO,
    TP_REGISTRO_CARGA,
    CD_TABLA_CARGA,
    CD_COLUMNA_CARGA,
    NU_POSICION,
    TP_DATO_CARGA,
    NU_LONGITUD_CARGA,
    VA_FORMATO_FECHA,
    NU_BIEN_ASEGURADO,
    CD_DATO,
    VA_DEFECTO_DATO,
    TP_VALOR_DATO,
    CD_PROCEDIMIENTO,
    NU_LONGITUD_FIJO,
    DE_TITULO,
    IN_DATO_DIFERENCIADOR
) VALUES (
    0,
    'CarMasAccPerCol',
    1,
    'TEMPCOTIZACIONITEM',
    'NU_CERTIFICADO',
    114,
    'V',
    10,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    'No. Certificado',
    NULL
);

INSERT INTO SIR.CARGAMASIVAFORMATTPREGISTRODET (
    VERSION,
    CD_FORMATO,
    TP_REGISTRO_CARGA,
    CD_TABLA_CARGA,
    CD_COLUMNA_CARGA,
    NU_POSICION,
    TP_DATO_CARGA,
    NU_LONGITUD_CARGA,
    VA_FORMATO_FECHA,
    NU_BIEN_ASEGURADO,
    CD_DATO,
    VA_DEFECTO_DATO,
    TP_VALOR_DATO,
    CD_PROCEDIMIENTO,
    NU_LONGITUD_FIJO,
    DE_TITULO,
    IN_DATO_DIFERENCIADOR
) VALUES (
    0,
    'CarMasAccPerCol',
    2,
    'TEMPCOTIZACIONITEM',
    'NU_CERTIFICADO',
    114,
    'V',
    10,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    NULL,
    'No. Certificado',
    NULL
);

COMMIT;
''';
        final scriptCrlf = scriptLf.replaceAll('\n', '\r\n');
        final stmts = splitStatements(scriptCrlf);

        expect(stmts, hasLength(3));

        expect(stmts[0].kind, SqlStatementKind.dml);
        expect(stmts[0].startLine, 1);
        expect(
          stmts[0].text,
          startsWith('INSERT INTO SIR.CARGAMASIVAFORMATTPREGISTRODET ('),
        );
        expect(stmts[0].text, contains("'No. Certificado'"));
        expect(stmts[0].text, endsWith('NULL\r\n);'));
        expect(stripTrailingSemicolon(stmts[0].text), endsWith('NULL\r\n)'));
        expect(
          scriptCrlf.substring(stmts[0].startOffset, stmts[0].endOffset),
          equals(stmts[0].text),
        );

        expect(stmts[1].kind, SqlStatementKind.dml);
        expect(
          stmts[1].text,
          startsWith('INSERT INTO SIR.CARGAMASIVAFORMATTPREGISTRODET ('),
        );
        expect(stmts[1].text, contains("'No. Certificado'"));
        expect(stmts[1].text, endsWith('NULL\r\n);'));
        expect(
          scriptCrlf.substring(stmts[1].startOffset, stmts[1].endOffset),
          equals(stmts[1].text),
        );

        expect(stmts[2].text, equals('COMMIT;'));

        // statementAtCursor debe resolver la sentencia correcta con offsets CRLF
        final atFirst = statementAtCursor(
          scriptCrlf,
          stmts[0].startOffset + 20,
        );
        expect(atFirst?.startOffset, equals(stmts[0].startOffset));
        final atSecond = statementAtCursor(
          scriptCrlf,
          stmts[1].startOffset + 20,
        );
        expect(atSecond?.startOffset, equals(stmts[1].startOffset));
      },
    );

    test(
      'stripPlSqlNoise preserva longitud 1:1 con CRLF y CR en comentarios y literales',
      () {
        const input =
            '-- linea comentario\r\n'
            '/* bloque\r\n'
            '   multilinea */\r\n'
            "SELECT 'texto\r\ncon ''salto''' FROM dual;\r"
            'SELECT 2 FROM dual;\r\n';
        final stripped = stripPlSqlNoise(input);

        expect(stripped.length, equals(input.length));
        expect(stripped, contains('SELECT'));
        expect(stripped, isNot(contains('comentario')));
        expect(stripped, isNot(contains('multilinea')));
        expect(stripped, isNot(contains('texto')));
        expect(stripped.split('\n').length, equals(input.split('\r').length));
      },
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/sql_execution.dart';
import 'package:proc_dynamic_sirweb/services/sql_error_locator.dart';
import 'package:proc_dynamic_sirweb/services/sql_statement_analyzer.dart';

void main() {
  group('SqlErrorLocator', () {
    test(
      'mapea ORA-06550 line/column en bloque PL/SQL dentro de script multi-sentencia',
      () {
        const script = '''
SELECT 1 FROM dual;

-- Comentario previo
BEGIN
  NULL;
  variable_inexistente := 10;
END;
/
''';
        final statements = splitStatements(script);
        expect(statements.length, 2);
        final plsqlStmt = statements[1];
        // BEGIN está en línea 4 (1-based), startLine = 3 (0-based)
        expect(plsqlStmt.startLine, 3);
        expect(plsqlStmt.startColumn, 1);

        const oracleError =
            'ORA-06550: line 3, column 3:\n'
            'PLS-00201: identifier \'VARIABLE_INEXISTENTE\' must be declared\n'
            'ORA-06550: line 3, column 3:\n'
            'PL/SQL: Statement ignored';

        final resolved = resolveStatementExecutionErrors(
          plsqlStmt,
          Exception(oracleError),
        );

        expect(resolved, isNotEmpty);
        expect(resolved.first.line, 6); // línea 4 + (3 - 1) = 6
        expect(resolved.first.column, 3);
        expect(resolved.first.message, contains('PLS-00201'));
      },
    );

    test(
      'mapea ORA-06512 de ejecución en bloque anónimo ignorando paquetes internos',
      () {
        const script = '''
SELECT * FROM dual;
DECLARE
  v_num NUMBER;
BEGIN
  MI_PAQUETE.FALLAR();
END;
/
''';
        final statements = splitStatements(script);
        final plsqlStmt = statements[1];
        // DECLARE está en línea 2 (1-based) -> startLine = 1

        const runtimeError =
            'ORA-01476: divisor is equal to zero\n'
            'ORA-06512: at "SIRWEB.MI_PAQUETE", line 84\n'
            'ORA-06512: at line 4';

        final resolved = resolveStatementExecutionErrors(
          plsqlStmt,
          Exception(runtimeError),
        );

        expect(resolved, hasLength(1));
        // DECLARE = línea 2; línea relativa 4 => 2 + 3 = línea 5 (MI_PAQUETE.FALLAR)
        expect(resolved.first.line, 5);
        expect(resolved.first.column, 1);
      },
    );

    test(
      'mapea ORA-06550 relativo a DECLARE cuando el bloque no tiene "/" final',
      () {
        const script = '''
SELECT * FROM dual;
DECLARE
  W_START_TIME TIMESTAMP;
BEGIN
  NO_DECLARADA := 1;
END;
''';
        final statements = splitStatements(script);
        expect(statements, hasLength(2));
        final plsqlStmt = statements[1];
        expect(plsqlStmt.text, startsWith('DECLARE'));
        // DECLARE está en línea 2 (1-based) -> startLine = 1
        expect(plsqlStmt.startLine, 1);

        const oracleError =
            'ORA-06550: línea 4, columna 3:\n'
            'PLS-00201: el identificador \'NO_DECLARADA\' se debe declarar';

        final resolved = resolveStatementExecutionErrors(
          plsqlStmt,
          Exception(oracleError),
        );

        expect(resolved, hasLength(1));
        // DECLARE = línea 2; línea relativa 4 => 2 + 3 = línea 5 (NO_DECLARADA := 1;)
        expect(resolved.first.line, 5);
        expect(resolved.first.column, 3);
      },
    );

    test('mapea errores de compilación DDL relativos al inicio del CREATE', () {
      const script = '''
-- Cabecera
CREATE OR REPLACE PROCEDURE TEST_PROC IS
BEGIN
  mal_codigo
END;
/
''';
      final statements = splitStatements(script);
      expect(statements, hasLength(1));
      final ddlStmt = statements.first;
      // CREATE está en línea 2 (1-based) -> startLine = 1

      final ddlErrors = [
        const SqlDdlError(
          line: 4,
          position: 1,
          text: 'PLS-00103: Encountered the symbol "END" when expecting ":="',
        ),
      ];

      final resolved = resolveDdlCompilationErrors(ddlStmt, ddlErrors);
      expect(resolved, hasLength(1));
      expect(resolved.first.line, 5); // línea 2 + (4 - 1) = 5 ("END;")
      expect(resolved.first.column, 1);
      expect(resolved.first.message, contains('PLS-00103'));
    });

    test(
      'convierte errorOffset de servidor en DML a línea y columna del documento',
      () {
        const script = '''
INSERT INTO LOGS VALUES (1);
UPDATE EMPLEADOS
   SET COLUMNA_INVALIDA = 99
 WHERE ID = 10;
''';
        final statements = splitStatements(script);
        final updateStmt = statements[1];
        // UPDATE empieza en línea 2 (1-based) -> startLine = 1
        final offsetOfInvalidCol = updateStmt.text.indexOf('COLUMNA_INVALIDA');

        final ex = SqlStatementExecutionException(
          'ORA-00904: "COLUMNA_INVALIDA": invalid identifier',
          errorOffset: offsetOfInvalidCol,
        );

        final resolved = resolveStatementExecutionErrors(updateStmt, ex);
        expect(resolved, hasLength(1));
        expect(
          resolved.first.line,
          3,
        ); // línea de "   SET COLUMNA_INVALIDA = 99"
        expect(
          resolved.first.column,
          8,
        ); // columna donde empieza COLUMNA_INVALIDA
      },
    );

    test(
      'usa inicio de la sentencia como fallback cuando DML/DDL no incluye línea ni offset',
      () {
        const script = '''
SELECT 1 FROM dual;
   DELETE FROM TABLA_QUE_NO_EXISTE WHERE ID = 1;
''';
        final statements = splitStatements(script);
        final deleteStmt = statements[1];
        expect(deleteStmt.startLine, 1); // línea 2 (1-based)
        expect(deleteStmt.startColumn, 4); // después de 3 espacios

        final resolved = resolveStatementExecutionErrors(
          deleteStmt,
          Exception('ORA-00942: table or view does not exist'),
        );

        expect(resolved, hasLength(1));
        expect(resolved.first.line, 2);
        expect(resolved.first.column, 4);
      },
    );

    test(
      'offsetStatementsForSelection desplaza líneas y columna de primera línea',
      () {
        const selected = '   UPDATE CLIENTES\n      SET ACTIVO = 1;';
        // Supongamos que el usuario seleccionó desde la línea 10, columna 5 del editor
        final raw = splitStatements(selected);
        final shifted = offsetStatementsForSelection(
          raw,
          selectionStartLine: 10,
          selectionStartColumn: 5,
        );

        expect(shifted, hasLength(1));
        expect(shifted.first.startLine, 9); // 0-based para línea 10
        expect(shifted.first.startColumn, 8); // col 5 + 3 espacios = col 8

        final offsetOfActivo = shifted.first.text.indexOf('ACTIVO');
        final ex = SqlStatementExecutionException(
          'ORA-00904: "ACTIVO": invalid identifier',
          errorOffset: offsetOfActivo,
        );
        final resolved = resolveStatementExecutionErrors(shifted.first, ex);
        expect(resolved.first.line, 11);
        expect(resolved.first.column, 11); // "      SET ACTIVO" -> col 11
      },
    );
  });
}

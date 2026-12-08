import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/native_diff_viewer.dart';

void main() {
  group('NativeDiffViewer computeHunks', () {
    test('no reporta diferencias cuando solo cambia CRLF vs LF', () {
      const origCrlf =
          'CREATE OR REPLACE PROCEDURE PR_TEST AS\r\n'
          'BEGIN\r\n'
          '  v_total := 100;\r\n'
          'END;\r\n/';
      const modLf =
          'CREATE OR REPLACE PROCEDURE PR_TEST AS\n'
          'BEGIN\n'
          '  v_total := 100;\n'
          'END;\n/';

      expect(computeHunks(origCrlf, modLf), isEmpty);
    });

    test(
      'no reporta diferencias cuando solo cambian espacios/tabs al final de línea',
      () {
        const orig =
            'BEGIN   \n'
            '  v_total := 100;\t  \n'
            'END; ';
        const mod =
            'BEGIN\n'
            '  v_total := 100;\n'
            'END;';

        expect(computeHunks(orig, mod), isEmpty);
        expect(
          computeHunks(orig, mod, ignoreTrailingWhitespace: false),
          isNotEmpty,
        );
      },
    );

    test(
      'detecta únicamente el cambio real mezclando CRLF y trailing spaces',
      () {
        const orig =
            'BEGIN   \r\n'
            '  v_a := 1;  \r\n'
            '  v_b := 2;\r\n'
            'END;\r\n';
        const mod =
            'BEGIN\n'
            '  v_a := 1;\n'
            '  v_b := 99;\n'
            'END;\n';

        final hunks = computeHunks(orig, mod);
        expect(hunks, hasLength(1));
        expect(hunks.first.origStart, 2);
        expect(hunks.first.origEnd, 3);
        expect(hunks.first.modStart, 2);
        expect(hunks.first.modEnd, 3);
      },
    );
  });
}

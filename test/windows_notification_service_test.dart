import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/services/windows_notification_service.dart';

void main() {
  group('WindowsNotificationService', () {
    tearDown(() {
      WindowsNotificationService.instance.runnerOverride = null;
    });

    test('escapeXml escapa caracteres especiales XML', () {
      expect(
        WindowsNotificationService.escapeXml('<Tag a="1" b=\'2\'>x & y</Tag>'),
        '&lt;Tag a=&quot;1&quot; b=&apos;2&apos;&gt;x &amp; y&lt;/Tag&gt;',
      );
    });

    test('buildSummaryBody limpia Markdown/código y trunca al límite', () {
      const md = '''
# Resultado
Se actualizó `PKG_PRIMA` según [WI #123](https://example.com).
```sql
SELECT * FROM DUAL;
```
**Listo** para pruebas.
''';
      final summary = WindowsNotificationService.buildSummaryBody(md);
      expect(summary, contains('Resultado'));
      expect(summary, contains('PKG_PRIMA'));
      expect(summary, contains('WI #123'));
      expect(summary, isNot(contains('```')));
      expect(summary, isNot(contains('https://example.com')));

      final truncated = WindowsNotificationService.buildSummaryBody(
        'A' * 250,
        maxChars: 50,
      );
      expect(truncated.length, lessThanOrEqualTo(50));
      expect(truncated.endsWith('…'), isTrue);
    });

    test(
      'show invoca PowerShell con -EncodedCommand UTF-16LE válido',
      () async {
        String? capturedExe;
        List<String>? capturedArgs;

        WindowsNotificationService.instance.runnerOverride =
            (executable, arguments) async {
              capturedExe = executable;
              capturedArgs = arguments;
              return ProcessResult(0, 0, '', '');
            };

        final ok = await WindowsNotificationService.instance.show(
          title: 'Copilot finalizó · WI #42',
          body: 'Análisis <completo> & validado',
        );

        expect(ok, isTrue);
        expect(capturedExe, 'powershell');
        expect(capturedArgs, isNotNull);
        expect(capturedArgs, contains('-EncodedCommand'));

        final encodedIdx = capturedArgs!.indexOf('-EncodedCommand') + 1;
        final rawBytes = base64Decode(capturedArgs![encodedIdx]);
        final codeUnits = <int>[];
        for (var i = 0; i < rawBytes.length; i += 2) {
          codeUnits.add(rawBytes[i] | (rawBytes[i + 1] << 8));
        }
        final decodedScript = String.fromCharCodes(codeUnits);
        expect(decodedScript, contains('ToastNotificationManager'));
        expect(decodedScript, contains('Copilot finalizó · WI #42'));
        expect(decodedScript, contains('&lt;completo&gt; &amp; validado'));
      },
    );

    test('show retorna false sin lanzar si PowerShell falla', () async {
      WindowsNotificationService.instance.runnerOverride =
          (executable, arguments) async =>
              ProcessResult(0, 1, '', 'WinRT unavailable');

      final ok = await WindowsNotificationService.instance.show(
        title: 'Prueba',
        body: 'Mensaje',
      );
      expect(ok, isFalse);
    });
  });
}

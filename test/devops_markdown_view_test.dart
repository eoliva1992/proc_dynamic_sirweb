import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/devops_user_mention_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('normalizeDevOpsRichTextToMarkdown', () {
    test('returns empty string for blank input', () {
      expect(normalizeDevOpsRichTextToMarkdown(''), isEmpty);
      expect(normalizeDevOpsRichTextToMarkdown('   \n  '), isEmpty);
    });

    test('preserves pure Markdown intact', () {
      const md = '''
## Resumen del pase

- **Tabla**: `POLIZA_CERT`
- *Estado*: listo para QA

```sql
SELECT COUNT(*) FROM POLIZA_CERT;
```
''';
      final normalized = normalizeDevOpsRichTextToMarkdown(md);
      expect(normalized, contains('## Resumen del pase'));
      expect(normalized, contains('**Tabla**'));
      expect(normalized, contains('`POLIZA_CERT`'));
      expect(normalized, contains('```sql'));
    });

    test('converts Azure DevOps HTML comment to Markdown', () {
      const html = '''
<div><p>Hola <a href="#" data-vss-mention="version:2.0,123">@Eduardo Oliva</a>,</p>
<p>Se aplicó <strong>PKG_COTIZACION</strong> con <em>éxito</em> en <code>QA</code>.</p>
<ul><li>Script 1</li><li>Script 2</li></ul>
<pre><code>EXEC PKG_COTIZACION.SP_TEST(1);</code></pre>
<p>Ver <a href="https://dev.azure.com/humanoseguros/SirWeb">Azure DevOps</a> &amp; validar &lt;ok&gt;.</p>
</div>''';

      final md = normalizeDevOpsRichTextToMarkdown(html);
      expect(md, isNot(contains('<div>')));
      expect(md, isNot(contains('<strong>')));
      expect(md, contains('**@Eduardo Oliva**'));
      expect(md, contains('**PKG_COTIZACION**'));
      expect(md, contains('*éxito*'));
      expect(md, contains('`QA`'));
      expect(md, contains('- Script 1'));
      expect(md, contains('- Script 2'));
      expect(md, contains('```'));
      expect(md, contains('EXEC PKG_COTIZACION.SP_TEST(1);'));
      expect(
        md,
        contains('[Azure DevOps](https://dev.azure.com/humanoseguros/SirWeb)'),
      );
      expect(md, contains('& validar <ok>.'));
    });

    test('converts ordered lists, blockquotes and strikethrough HTML', () {
      const html =
          '<blockquote>Nota importante</blockquote>'
          '<ol><li>Primero</li><li>Segundo</li></ol>'
          '<p><s>Descartado</s></p>';

      final md = normalizeDevOpsRichTextToMarkdown(html);
      expect(md, contains('> Nota importante'));
      expect(md, contains('1. Primero'));
      expect(md, contains('2. Segundo'));
      expect(md, contains('~~Descartado~~'));
    });

    test('converts HTML <img> tags to Markdown image syntax ![alt](src)', () {
      const html =
          '<div><p>Evidencia:</p><img src="https://dev.azure.com/org/_apis/wit/attachments/123" alt="captura.png"/></div>';

      final md = normalizeDevOpsRichTextToMarkdown(html);
      expect(
        md,
        contains(
          '![captura.png](https://dev.azure.com/org/_apis/wit/attachments/123)',
        ),
      );
    });
  });

  group('DevOpsMarkdownView widget', () {
    Future<void> pumpMarkdown(
      WidgetTester tester,
      String data, {
      Brightness brightness = Brightness.light,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF0078D4),
              brightness: brightness,
            ),
            useMaterial3: true,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: DevOpsMarkdownView(data: data),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('renders Markdown blocks cleanly in light theme', (
      tester,
    ) async {
      const sample = '''
# Título principal

Texto con **negrita**, *cursiva*, ~~tachado~~ y `CODIGO_SQL`.

> Cita de revisión en QA

- [x] Compilado en DESA
- [ ] Pendiente en QA

```sql
SELECT 1 FROM DUAL;
```

| Objeto | Estado |
| --- | --- |
| PKG_TEST | OK |
''';

      await pumpMarkdown(tester, sample, brightness: Brightness.light);

      expect(
        find.textContaining('Título principal', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('negrita', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Cita de revisión en QA', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Compilado en DESA', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('SELECT 1 FROM DUAL;', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('SQL'), findsOneWidget);
      expect(find.byIcon(Icons.copy_rounded), findsOneWidget);
      expect(
        find.textContaining('PKG_TEST', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('renders Azure DevOps HTML comments cleanly in dark theme', (
      tester,
    ) async {
      const htmlComment =
          '<div><p>Revisado <b>OK</b> por QA.<br/>Sin novedades.</p>'
          '<ul><li>Validación <code>200</code></li></ul></div>';

      await pumpMarkdown(tester, htmlComment, brightness: Brightness.dark);

      expect(
        find.textContaining('Revisado', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Sin novedades.', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Validación', findRichText: true),
        findsOneWidget,
      );
      // No raw HTML tags should leak into the rendered text
      expect(find.textContaining('<div>', findRichText: true), findsNothing);
      expect(find.textContaining('<b>', findRichText: true), findsNothing);
    });

    testWidgets('renders embedded base64 images visually instead of as a link', (
      tester,
    ) async {
      // 1x1 transparent PNG
      const tinyPngBase64 =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=';
      const htmlWithImg =
          '<p>Adjunto evidencia:</p><p><img src="data:image/png;base64,$tinyPngBase64" alt="evidencia.png" /></p>';

      await pumpMarkdown(tester, htmlWithImg, brightness: Brightness.dark);

      expect(
        find.textContaining('Adjunto evidencia:', findRichText: true),
        findsOneWidget,
      );
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Ampliar'), findsOneWidget);
      expect(
        find.textContaining('[evidencia.png]', findRichText: true),
        findsNothing,
      );
    });

    testWidgets('updates rendered output cleanly when data changes', (
      tester,
    ) async {
      final dataNotifier = ValueNotifier<String>('**Primera versión**');
      addTearDown(dataNotifier.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<String>(
              valueListenable: dataNotifier,
              builder: (_, value, _) => DevOpsMarkdownView(data: value),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Primera versión', findRichText: true),
        findsOneWidget,
      );

      dataNotifier.value = '<p>Segunda <b>versión</b> HTML</p>';
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Primera versión', findRichText: true),
        findsNothing,
      );
      expect(
        find.textContaining('Segunda', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('HTML', findRichText: true), findsOneWidget);
    });

    testWidgets(
      'normalizeHtml: false preserva Markdown GFM incluso cuando menciona etiquetas HTML como <br> o <div>',
      (tester) async {
        const aiMarkdown = '''
## Resumen del análisis

- Campo afectado: `<div>` y `<br>` en el reporte.
- **Causa raíz**: falta validación.

| Campo | Estado |
| --- | --- |
| `CD_DATO` | OK |
''';

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: DevOpsMarkdownView(
                  data: aiMarkdown,
                  normalizeHtml: false,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Resumen del análisis', findRichText: true),
          findsOneWidget,
        );
        // No debe colapsar los encabezados ni las tablas en texto plano
        expect(
          find.textContaining('## Resumen', findRichText: true),
          findsNothing,
        );
        expect(find.byType(Table), findsOneWidget);
      },
    );
  });

  group('markdownToDevOpsHtml y formatDevOpsCommentToHtml', () {
    setUp(() {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      DevOpsUserMentionService.instance.resetForTesting();
      AzureDevOpsService.instance.clearMetadataCacheForTesting();
    });

    tearDown(() {
      AzureDevOpsService.setHttpClientForTesting(null);
      DevOpsUserMentionService.instance.resetForTesting();
    });

    test(
      'convierte Markdown a HTML e inyecta data-vss-mention nativo con identityId',
      () {
        const users = [
          DevOpsUserMention(
            displayName: 'Juan Pérez',
            email: 'jperez@humano.com.do',
            identityId: '11111111-2222-3333-4444-555555555555',
          ),
        ];

        final html = markdownToDevOpsHtml(
          'Hola @Juan Pérez, favor validar **QA**.\n\n- Correo: soporte@humano.com.do\n- Código: `@Juan Pérez`',
          mentionUsers: users,
        );

        expect(
          html,
          contains(
            '<a href="#" data-vss-mention="version:2.0,11111111-2222-3333-4444-555555555555">@Juan Pérez</a>',
          ),
        );
        expect(html, contains('<strong>QA</strong>'));
        expect(html, contains('<ul>'));
        // No debe convertir emails ni menciones dentro de <code>
        expect(html, contains('soporte@humano.com.do'));
        expect(html, contains('<code>@Juan Pérez</code>'));
      },
    );

    test(
      'formatDevOpsCommentToHtml resuelve identityId faltante vía /identidades y genera data-vss-mention',
      () async {
        final mockClient = MockClient((req) async {
          if (req.url.path.endsWith('/tools/azure-devops/identidades')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'identidades': [
                    {
                      'id': 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
                      'displayName': 'María López',
                      'uniqueName': 'mlopez@humano.com.do',
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('Not found', 404);
        });
        AzureDevOpsService.setHttpClientForTesting(mockClient);

        final html = await formatDevOpsCommentToHtml(
          'Favor revisar @María López **urgente**',
          project: 'SirWeb',
          mentionUsers: const [
            DevOpsUserMention(
              displayName: 'María López',
              email: 'mlopez@humano.com.do',
            ),
          ],
        );

        expect(
          html,
          contains(
            '<a href="#" data-vss-mention="version:2.0,aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee">@María López</a>',
          ),
        );
        expect(html, contains('<strong>urgente</strong>'));
      },
    );
  });
}

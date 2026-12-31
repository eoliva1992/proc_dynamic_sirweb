import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_editor.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_view.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_mention_utils.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
    await AzureDevOpsAuthService.instance.clearCredentials();
  });

  tearDown(() {
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
  });

  group('detectDevOpsMentionTrigger', () {
    test('detecta @ al inicio de texto y tras espacio o salto de línea', () {
      final t1 = detectDevOpsMentionTrigger('@edu', 4);
      expect(t1, isNotNull);
      expect(t1!.startOffset, 0);
      expect(t1.endOffset, 4);
      expect(t1.query, 'edu');

      final t2 = detectDevOpsMentionTrigger('Hola @ana mar', 13);
      expect(t2, isNotNull);
      expect(t2!.startOffset, 5);
      expect(t2.query, 'ana mar');

      final t3 = detectDevOpsMentionTrigger('Linea 1\n@', 9);
      expect(t3, isNotNull);
      expect(t3!.startOffset, 8);
      expect(t3.query, '');
    });

    test('ignora correos electrónicos y bloques de código', () {
      expect(detectDevOpsMentionTrigger('correo@empresa.com', 10), isNull);
      expect(detectDevOpsMentionTrigger('Ver `@usuario', 13), isNull);
      expect(detectDevOpsMentionTrigger('```sql\n@var', 11), isNull);
    });
  });

  group('DevOpsMentionTracker', () {
    test('serializa menciones con GUID a data-vss-mention y preserva el resto', () {
      final tracker = DevOpsMentionTracker();
      tracker.register(
        const AzureDevOpsIdentity(
          id: '11111111-2222-3333-4444-555555555555',
          displayName: 'Eduardo Oliva',
          uniqueName: 'eoliva@empresa.com',
        ),
      );
      tracker.register(
        const AzureDevOpsIdentity(id: '', displayName: 'Usuario Local'),
      );

      final out = tracker.applyToOutgoingText(
        'Hola @Eduardo Oliva y @Usuario Local, revisar correo@empresa.com.',
      );

      expect(
        out,
        'Hola <a href="#" data-vss-mention="version:2.0,11111111-2222-3333-4444-555555555555">@Eduardo Oliva</a> y @Usuario Local, revisar correo@empresa.com.',
      );

      // Verificar que normalizeDevOpsRichTextToMarkdown lo renderiza en negrita
      expect(
        normalizeDevOpsRichTextToMarkdown(out),
        contains('**@Eduardo Oliva**'),
      );
    });
  });

  group('AzureDevOpsService.searchMentionIdentities', () {
    test(
      'consulta /identities, deduplica resultados y cachea por query/proyecto',
      () async {
        await AzureDevOpsAuthService.instance.saveCredentials(
          mode: AzureDevOpsAuthMode.pat,
          token: 'pat-test-123',
        );
        var calls = 0;
        String? capturedProject;
        String? capturedQuery;

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            calls++;
            capturedProject = req.url.queryParameters['project'];
            capturedQuery = req.url.queryParameters['query'];
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 'guid-1',
                    'displayName': 'Eduardo Oliva',
                    'uniqueName': 'eoliva@empresa.com',
                  },
                  {
                    'id': 'guid-1',
                    'displayName': 'Eduardo Oliva',
                    'uniqueName': 'eoliva@empresa.com',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        final first = await AzureDevOpsService.instance.searchMentionIdentities(
          query: 'edu',
          project: 'SirWeb',
        );
        final second = await AzureDevOpsService.instance
            .searchMentionIdentities(query: 'edu', project: 'SirWeb');

        expect(calls, 1);
        expect(capturedProject, 'SirWeb');
        expect(capturedQuery, 'edu');
        expect(first.length, 1);
        expect(first.first.id, 'guid-1');
        expect(second.length, 1);
      },
    );

    test(
      'degrada silenciosamente a lista vacía cuando el backend responde 404',
      () async {
        await AzureDevOpsAuthService.instance.saveCredentials(
          mode: AzureDevOpsAuthMode.pat,
          token: 'pat-test-123',
        );
        var calls = 0;

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            calls++;
            return http.Response('{"success":false,"error":"Not Found"}', 404);
          }),
        );

        final r1 = await AzureDevOpsService.instance.searchMentionIdentities(
          query: 'ana',
          project: 'SirWeb',
        );
        final r2 = await AzureDevOpsService.instance.searchMentionIdentities(
          query: 'luis',
          project: 'SirWeb',
        );

        expect(r1, isEmpty);
        expect(r2, isEmpty);
        // Tras el primer 404 no vuelve a golpear el backend en la misma sesión
        expect(calls, 1);
      },
    );
  });

  group('DevOpsMarkdownEditor menciones @', () {
    testWidgets(
      'muestra popup al escribir @, permite seleccionar con teclado/clic y registra mención',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = TextEditingController();
        final tracker = DevOpsMentionTracker();
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(24),
                child: DevOpsMarkdownEditor(
                  title: 'Nuevo comentario',
                  controller: ctrl,
                  hintText: 'Escribe...',
                  startInPreviewWhenNotEmpty: false,
                  textFieldKey: const ValueKey('mention_test_field'),
                  mentionTracker: tracker,
                  suggestedMentions: const [
                    AzureDevOpsIdentity(
                      displayName: 'Carlos Perez',
                      uniqueName: 'cperez@empresa.com',
                    ),
                  ],
                  onSearchMentions: (q) async => const [
                    AzureDevOpsIdentity(
                      id: 'aaaa-bbbb-cccc-dddd',
                      displayName: 'Eduardo Oliva',
                      uniqueName: 'eoliva@empresa.com',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final fieldFinder = find.byKey(const ValueKey('mention_test_field'));
        await tester.tap(fieldFinder);
        await tester.pump();

        await tester.enterText(fieldFinder, 'Revisar con @ed');
        // Esperar debounce (200ms) + frame
        await tester.pump(const Duration(milliseconds: 260));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('devops_mention_popup')),
          findsOneWidget,
        );
        expect(find.text('Eduardo Oliva'), findsOneWidget);
        expect(find.text('eoliva@empresa.com'), findsOneWidget);

        // Seleccionar con Enter
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('devops_mention_popup')),
          findsNothing,
        );
        expect(ctrl.text, 'Revisar con @Eduardo Oliva ');
        expect(
          tracker.applyToOutgoingText(ctrl.text.trim()),
          'Revisar con <a href="#" data-vss-mention="version:2.0,aaaa-bbbb-cccc-dddd">@Eduardo Oliva</a>',
        );
      },
    );

    testWidgets(
      'Escape cierra el popup de menciones sin borrar el texto escrito',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(24),
                child: DevOpsMarkdownEditor(
                  title: 'Nuevo comentario',
                  controller: ctrl,
                  hintText: 'Escribe...',
                  startInPreviewWhenNotEmpty: false,
                  textFieldKey: const ValueKey('mention_esc_field'),
                  suggestedMentions: const [
                    AzureDevOpsIdentity(
                      displayName: 'Ana Gomez',
                      uniqueName: 'agomez@empresa.com',
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        final fieldFinder = find.byKey(const ValueKey('mention_esc_field'));
        await tester.tap(fieldFinder);
        await tester.pump();

        await tester.enterText(fieldFinder, 'Hola @an');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('devops_mention_popup')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('devops_mention_popup')),
          findsNothing,
        );
        expect(ctrl.text, 'Hola @an');
      },
    );

    testWidgets(
      'al seleccionar sugerencia local sin GUID resuelve el GUID en segundo plano',
      (tester) async {
        final ctrl = TextEditingController();
        final tracker = DevOpsMentionTracker();
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: DevOpsMarkdownEditor(
                title: 'Comentario',
                hintText: 'Escribe...',
                controller: ctrl,
                mentionTracker: tracker,
                suggestedMentions: const [
                  AzureDevOpsIdentity(
                    displayName: 'Eduardo Oliva',
                    uniqueName: 'eoliva@humano.com.do',
                  ),
                ],
                onSearchMentions: (query) async {
                  return const [
                    AzureDevOpsIdentity(
                      id: '11111111-2222-3333-4444-555555555555',
                      displayName: 'Eduardo Oliva',
                      uniqueName: 'eoliva@humano.com.do',
                    ),
                  ];
                },
              ),
            ),
          ),
        );

        await tester.tap(find.byType(TextField));
        await tester.pump();

        // Escribir `@ed` y seleccionar inmediatamente (antes del debounce de 200ms)
        ctrl.value = const TextEditingValue(
          text: 'Revisar @ed',
          selection: TextSelection.collapsed(offset: 11),
        );
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(ctrl.text, 'Revisar @Eduardo Oliva ');
        final outgoing = tracker.applyToOutgoingText(ctrl.text);
        expect(
          outgoing,
          contains(
            '<a href="#" data-vss-mention="version:2.0,11111111-2222-3333-4444-555555555555">@Eduardo Oliva</a>',
          ),
        );
        expect(
          markdownToDevOpsHtml(outgoing),
          contains(
            '<a href="#" data-vss-mention="version:2.0,11111111-2222-3333-4444-555555555555">@Eduardo Oliva</a>',
          ),
        );
      },
    );
  });
}

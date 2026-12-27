import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/services/work_item_copilot_context_builder.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_tool_enable_card.dart';

void main() {
  group('CopilotToolEnableParser.parse', () {
    test('extrae bloque copilot-enable-tools y limpia el markdown', () {
      const raw = '''
Para revisar las dependencias del objeto necesito ejecutar `listar_dependencias`.

```copilot-enable-tools
{
  "server": "Sirweb-MCP-Server",
  "tools": ["listar_dependencias", "obtener_ddl_objeto"],
  "reason": "Se requieren para inspeccionar dependencias Oracle del paquete."
}
```
''';

      final parsed = CopilotToolEnableParser.parse(raw);

      expect(parsed.hasRequest, isTrue);
      expect(parsed.request!.serverKey, 'Sirweb-MCP-Server');
      expect(
        parsed.request!.tools,
        equals(['listar_dependencias', 'obtener_ddl_objeto']),
      );
      expect(
        parsed.request!.reason,
        'Se requieren para inspeccionar dependencias Oracle del paquete.',
      );
      expect(parsed.cleanMarkdown, isNot(contains('copilot-enable-tools')));
      expect(parsed.cleanMarkdown, contains('revisar las dependencias'));
    });

    test('acepta campo singular "tool" y deduplica herramientas', () {
      const raw = '''
```copilot-enable-tools
{"server": "Sirweb-MCP-Server", "tool": "ejecutar_consulta_sql", "reason": "Validar datos en QA"}
```
''';

      final parsed = CopilotToolEnableParser.parse(raw);

      expect(parsed.hasRequest, isTrue);
      expect(parsed.request!.tools, equals(['ejecutar_consulta_sql']));
      expect(parsed.cleanMarkdown, isEmpty);
    });

    test('ignora bloques inválidos sin romper el markdown', () {
      const raw = '''
Respuesta normal.

```copilot-enable-tools
{ json roto
```
''';

      final parsed = CopilotToolEnableParser.parse(raw);
      expect(parsed.hasRequest, isFalse);
      expect(parsed.cleanMarkdown, contains('Respuesta normal.'));
    });
  });

  group('CopilotToolEnableParser.detectFromDeniedSteps', () {
    test(
      'detecta tool denegado cuando un paso falla para un tool deshabilitado',
      () {
        final detected = CopilotToolEnableParser.detectFromDeniedSteps(
          steps: const [
            (
              serverName: 'Sirweb-MCP-Server',
              toolName: 'ejecutar_consulta_sql',
              detail: 'Tool execution denied by --deny-tool',
              failed: true,
            ),
          ],
          disabledToolsByServer: const {
            'Sirweb-MCP-Server': {'ejecutar_consulta_sql', 'guardar_nota'},
          },
        );

        expect(detected, isNotNull);
        expect(detected!.serverKey, 'Sirweb-MCP-Server');
        expect(detected.tools, equals(['ejecutar_consulta_sql']));
      },
    );

    test(
      'no dispara detección si el paso fallido no es un tool deshabilitado',
      () {
        final detected = CopilotToolEnableParser.detectFromDeniedSteps(
          steps: const [
            (
              serverName: 'Sirweb-MCP-Server',
              toolName: 'obtener_procedimiento',
              detail: 'ORA-00942',
              failed: true,
            ),
          ],
          disabledToolsByServer: const {
            'Sirweb-MCP-Server': {'ejecutar_consulta_sql'},
          },
        );

        expect(detected, isNull);
      },
    );
  });

  group('WorkItemCopilotContextBuilder disabled tools hint', () {
    test(
      'buildSlashCommandPrompt incluye aviso compacto cuando hay tools deshabilitados',
      () {
        final prompt = WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
          '/find -az:wi 1234',
          disabledMcpTools: const {
            'Sirweb-MCP-Server': [
              'ejecutar_consulta_sql',
              'listar_dependencias',
            ],
          },
        );

        expect(
          prompt,
          contains(
            'Sirweb-MCP-Server: ejecutar_consulta_sql, listar_dependencias',
          ),
        );
        expect(prompt, contains('```copilot-enable-tools'));
      },
    );

    test(
      'buildDisabledToolsRecommendationHint retorna null si no hay tools deshabilitados',
      () {
        expect(
          WorkItemCopilotContextBuilder.buildDisabledToolsRecommendationHint(
            const {},
          ),
          isNull,
        );
      },
    );
  });

  group('CopilotChatMessage JSON round-trip con toolEnableRequest', () {
    test('serializa y deserializa toolEnableRequest correctamente', () {
      final original = CopilotChatMessage(
        id: 'm1',
        role: CopilotChatRole.assistant,
        content: 'Necesito habilitar un tool.',
        timestamp: DateTime.utc(2026, 4, 17, 12, 0),
        toolEnableRequest: const CopilotToolEnableRequest(
          serverKey: 'Sirweb-MCP-Server',
          tools: ['listar_dependencias'],
          reason: 'Ver dependencias del objeto.',
        ),
      );

      final restored = CopilotChatMessage.fromJson(original.toJson());
      expect(restored.toolEnableRequest, isNotNull);
      expect(restored.toolEnableRequest!.serverKey, 'Sirweb-MCP-Server');
      expect(
        restored.toolEnableRequest!.tools,
        equals(['listar_dependencias']),
      );
      expect(restored.toolEnableRequest!.resolved, isFalse);
    });
  });

  group('CopilotToolEnableCard widget', () {
    testWidgets(
      'dispara callbacks de activar temporal, permanente y mantener deshabilitado',
      (tester) async {
        var tempCount = 0;
        var permCount = 0;
        var dismissCount = 0;

        const req = CopilotToolEnableRequest(
          serverKey: 'Sirweb-MCP-Server',
          tools: ['listar_dependencias'],
          reason: 'Necesario para analizar referencias cruzadas.',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CopilotToolEnableCard(
                request: req,
                onEnableTemporarily: () => tempCount++,
                onEnablePermanently: () => permCount++,
                onDismiss: () => dismissCount++,
              ),
            ),
          ),
        );

        expect(find.text('listar_dependencias'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('copilot_enable_tools_temp_btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey('copilot_enable_tools_perm_btn')),
        );
        await tester.tap(
          find.byKey(const ValueKey('copilot_enable_tools_dismiss_btn')),
        );
        await tester.pump();

        expect(tempCount, 1);
        expect(permCount, 1);
        expect(dismissCount, 1);
      },
    );

    testWidgets('muestra estado compacto cuando la solicitud ya fue resuelta', (
      tester,
    ) async {
      const req = CopilotToolEnableRequest(
        serverKey: 'Sirweb-MCP-Server',
        tools: ['listar_dependencias'],
        reason: 'Motivo',
        resolved: true,
        resolutionLabel:
            'Habilitadas temporalmente en este chat (Sirweb-MCP-Server): listar_dependencias',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CopilotToolEnableCard(
              request: req,
              onEnableTemporarily: () {},
              onEnablePermanently: () {},
              onDismiss: () {},
            ),
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('copilot_enable_tools_temp_btn')),
        findsNothing,
      );
      expect(
        find.textContaining('Habilitadas temporalmente en este chat'),
        findsOneWidget,
      );
    });
  });
}

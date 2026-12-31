import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/code_highlight.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/operations_project_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_conversation_store.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_activity_panel.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_ask_question_card.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_config_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/work_item_copilot_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_view.dart';

void main() {
  group('Copilot Chat UX enhancements', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConversationStore.instance.resetInMemoryState();
      CopilotCliService.setInstanceForTesting(
        CopilotCliService.forTesting(
          (
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,

            cancelToken,
          }) async => const CopilotProcessOutput(
            exitCode: 0,
            stdout: '0.0.1',
            stderr: '',
          ),
        ),
      );
      CopilotConfigService.instance.setStatus(
        CopilotCliStatus(
          cliPath: 'copilot',
          installed: true,
          authenticated: true,
          checkedAt: DateTime(2026, 1, 1),
        ),
      );
    });

    tearDown(() {
      CopilotCliService.setInstanceForTesting(null);
      CopilotConfigService.instance.setOperationsProject(null);
    });

    testWidgets(
      'DevOpsMarkdownView colorea bloques SQL con highlightCode y colapsa bloques >22 líneas',
      (tester) async {
        final longSql = List<String>.generate(
          26,
          (i) => "SELECT $i FROM PRODUCTO WHERE CD_PRODUCTO = 'P$i';",
        ).join('\n');

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Scaffold(
              body: SingleChildScrollView(
                child: DevOpsMarkdownView(
                  data: '```sql\n$longSql\n```',
                  normalizeHtml: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('SQL'), findsOneWidget);
        expect(find.text('26 líneas'), findsOneWidget);
        expect(find.text('Mostrar todo (26 líneas)'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('devops_code_block_line_numbers')),
          findsOneWidget,
        );

        // Verificar que los tokens SQL están coloreados con SyntaxPalette.dark.
        final richTexts = tester.widgetList<Text>(find.byType(Text));
        final hasHighlightedKeyword = richTexts.any((t) {
          final span = t.textSpan;
          if (span is! TextSpan || span.children == null) return false;
          return span.children!.any(
            (c) =>
                c is TextSpan &&
                c.text == 'SELECT' &&
                c.style?.color == SyntaxPalette.dark.keyword,
          );
        });
        expect(hasHighlightedKeyword, isTrue);

        // Expandir el bloque y confirmar que el botón cambia a "Contraer".
        await tester.tap(find.text('Mostrar todo (26 líneas)'));
        await tester.pump();
        expect(find.text('Contraer'), findsOneWidget);
      },
    );

    testWidgets(
      'WorkItemCopilotDialog abre paleta de comandos "/" con skills del proyecto e inserta al hacer clic',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        CopilotConfigService.instance.setOperationsProject(
          OperationsProjectSnapshot(
            rootPath: r'C:\ops',
            exists: true,
            loadedAt: DateTime(2026, 1, 1),
            skills: const <OperationsAsset>[
              OperationsAsset(
                id: 'skill_sql',
                name: 'revisar-sql',
                kind: OperationsAssetKind.skill,
                fullPath: r'C:\ops\.github\skills\revisar-sql\SKILL.md',
                relativePath: '.github/skills/revisar-sql/SKILL.md',
                content: '# Revisar SQL',
                description: 'Audita scripts SQL de pase Oracle.',
              ),
            ],
          ),
        );

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 7777,
            title: 'Prueba slash',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        CopilotConfigService.instance.setOperationsProject(
          OperationsProjectSnapshot(
            rootPath: r'C:\ops',
            exists: true,
            loadedAt: DateTime(2026, 1, 1),
            skills: const <OperationsAsset>[
              OperationsAsset(
                id: 'skill_sql',
                name: 'revisar-sql',
                kind: OperationsAssetKind.skill,
                fullPath: r'C:\ops\.github\skills\revisar-sql\SKILL.md',
                relativePath: '.github/skills/revisar-sql/SKILL.md',
                content: '# Revisar SQL',
                description: 'Audita scripts SQL de pase Oracle.',
              ),
            ],
          ),
        );
        await tester.pump();

        await tester.enterText(find.byType(TextField), '/rev');
        await tester.pump();

        expect(
          find.byKey(const ValueKey('work_item_copilot_slash_palette')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey('work_item_copilot_slash_opt_/revisar-sql'),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(
            const ValueKey('work_item_copilot_slash_opt_/revisar-sql'),
          ),
        );
        await tester.pump();

        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller?.text, '/revisar-sql ');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    testWidgets(
      'WorkItemCopilotDialog abre barra de búsqueda inline y cuenta coincidencias',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime(2026, 1, 1, 10, 0);
        await CopilotConversationStore.instance.saveMessages(7778, [
          CopilotChatMessage(
            id: 'm1',
            role: CopilotChatRole.user,
            content: 'Revisa el campo NU_CERTIFICADO',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'm2',
            role: CopilotChatRole.assistant,
            content: 'El campo NU_CERTIFICADO falta en CARGAMASIVA.',
            timestamp: now.add(const Duration(seconds: 5)),
          ),
        ]);

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 7778,
            title: 'Prueba búsqueda',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_search_btn')),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('work_item_copilot_search_bar')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('work_item_copilot_search_input')),
          'NU_CERTIFICADO',
        );
        await tester.pump();

        expect(find.text('1 de 2'), findsOneWidget);

        // Verificar botón Copiar en mensaje de usuario, Regenerar en última
        // respuesta del asistente y menú Exportar Markdown en barra de contexto.
        expect(
          find.byKey(const ValueKey('work_item_copilot_copy_m1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('work_item_copilot_regenerate_m2')),
          findsOneWidget,
        );
        final exportBtn = find.byKey(
          const ValueKey('work_item_copilot_export_conv_btn'),
        );
        expect(exportBtn, findsOneWidget);
        await tester.tap(exportBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const ValueKey('work_item_copilot_export_copy_md_item')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('work_item_copilot_export_save_md_item')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    testWidgets(
      'DevOpsMarkdownView renderiza tablas con cabecera y botones Copiar Excel y Markdown',
      (tester) async {
        const mdTable = '''
| Columna | Estado |
| --- | --- |
| NU_CERTIFICADO | Pendiente |
| CD_PRODUCTO | OK |
''';

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: DevOpsMarkdownView(data: mdTable, normalizeHtml: false),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('devops_markdown_table_card')),
          findsOneWidget,
        );
        expect(find.text('TABLA · 2 filas'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('devops_table_copy_tsv_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('devops_table_copy_md_btn')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'WorkItemCopilotDialog restaura borrador, navega historial con flecha arriba y muestra separadores de fecha',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final today = DateTime.now();
        final yesterday = today.subtract(const Duration(days: 1));
        await CopilotConversationStore.instance.saveMessages(7779, [
          CopilotChatMessage(
            id: 'd1',
            role: CopilotChatRole.user,
            content: 'Consulta de ayer',
            timestamp: yesterday,
          ),
          CopilotChatMessage(
            id: 'd2',
            role: CopilotChatRole.assistant,
            content: 'Respuesta de ayer',
            timestamp: yesterday.add(const Duration(seconds: 5)),
          ),
          CopilotChatMessage(
            id: 'd3',
            role: CopilotChatRole.user,
            content: 'Consulta de hoy',
            timestamp: today,
          ),
        ]);
        await CopilotConversationStore.instance.saveDraft(
          7779,
          'Borrador pendiente de prueba',
        );

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 7779,
            title: 'Prueba borrador y fechas',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Separadores de fecha visibles para historial multi-día.
        expect(
          find.byKey(const ValueKey('work_item_copilot_date_sep_Ayer')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('work_item_copilot_date_sep_Hoy')),
          findsOneWidget,
        );

        // Borrador restaurado en el compositor.
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller?.text, 'Borrador pendiente de prueba');

        // Al vaciar el campo y pulsar Flecha Arriba recupera la última consulta.
        await tester.enterText(find.byType(TextField), '');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(field.controller?.text, 'Consulta de hoy');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    testWidgets(
      'CopilotAskQuestionCard envía al presionar Enter (textInputAction.send) en campo libre',
      (tester) async {
        Map<String, CopilotAskQuestionAnswer>? submitted;
        const bundle = CopilotAskQuestionBundle(
          questions: <CopilotAskQuestion>[
            CopilotAskQuestion(
              id: 'q_free',
              header: 'Ambiente',
              question: '¿Qué ambiente deseas consultar?',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CopilotAskQuestionCard(
                bundle: bundle,
                onSubmit: (answers) => submitted = answers,
              ),
            ),
          ),
        );
        await tester.pump();

        final freeField = find.byKey(
          const ValueKey('copilot_ask_q_q_free_freetext'),
        );
        await tester.enterText(freeField, 'QA');
        await tester.testTextInput.receiveAction(TextInputAction.send);
        await tester.pump();

        expect(submitted, isNotNull);
        expect(submitted!['q_free']?.freeText, 'QA');
      },
    );

    testWidgets(
      'WorkItemCopilotDialog abre popover de lectura/atajos y persiste zoom de texto',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 7780,
            title: 'Prueba zoom y atajos',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_shortcuts_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(find.text('Tamaño de lectura'), findsOneWidget);
        expect(find.text('Atajos de teclado'), findsOneWidget);
        expect(find.text('100%'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_font_inc_btn')),
        );
        await tester.pump();

        expect(find.text('108%'), findsOneWidget);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getDouble('copilot_chat_font_delta'), 1.0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    testWidgets(
      'CopilotActivityPanel muestra botón para copiar el detalle de un paso MCP',
      (tester) async {
        final step = CopilotActivityStep(
          id: 'step_mcp_1',
          kind: CopilotActivityKind.mcpCall,
          title: 'Ejecutar consulta SirWeb',
          detail: 'SELECT * FROM PRODUCTO WHERE CD_PRODUCTO = 10',
          status: CopilotActivityStatus.completed,
          startedAt: DateTime(2026, 1, 1, 10, 0),
          durationMs: 420,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CopilotActivityPanel(
                steps: <CopilotActivityStep>[step],
                isLive: false,
                initiallyExpanded: true,
              ),
            ),
          ),
        );
        await tester.pump();

        final copyStepBtn = find.byKey(
          const ValueKey('copilot_activity_copy_step_step_mcp_1'),
        );
        expect(copyStepBtn, findsOneWidget);
        await tester.tap(copyStepBtn);
        await tester.pump();

        expect(
          find.descendant(
            of: copyStepBtn,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );

        await tester.pump(const Duration(seconds: 3));
      },
    );

    testWidgets(
      'CopilotConfigDialog valida timeout inline (15-600) y deshabilita Guardar si es inválido',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: CopilotConfigDialog())),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        final timeoutField = find.byKey(
          const ValueKey('copilot_config_timeout_field'),
        );
        expect(timeoutField, findsOneWidget);

        await tester.enterText(timeoutField, '5');
        await tester.pump();

        expect(find.text('Entre 15 y 600 seg'), findsOneWidget);
        final saveBtn = tester.widget<FilledButton>(
          find.byKey(const ValueKey('copilot_config_save_btn')),
        );
        expect(saveBtn.onPressed, isNull);

        await tester.enterText(timeoutField, '180');
        await tester.pump();

        expect(find.text('Entre 15 y 600 seg'), findsNothing);
        final saveBtnValid = tester.widget<FilledButton>(
          find.byKey(const ValueKey('copilot_config_save_btn')),
        );
        expect(saveBtnValid.onPressed, isNotNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    test(
      'CopilotChatMessage serializa y deserializa isPinned con retrocompatibilidad',
      () {
        final normal = CopilotChatMessage(
          id: 'p1',
          role: CopilotChatRole.assistant,
          content: 'Normal',
          timestamp: DateTime(2026, 1, 1),
        );
        expect(normal.toJson().containsKey('isPinned'), isFalse);
        expect(CopilotChatMessage.fromJson(normal.toJson()).isPinned, isFalse);

        final pinned = normal.copyWith(isPinned: true);
        expect(pinned.toJson()['isPinned'], isTrue);
        expect(CopilotChatMessage.fromJson(pinned.toJson()).isPinned, isTrue);
      },
    );

    testWidgets(
      'WorkItemCopilotDialog permite destacar una respuesta y filtrarla en el índice de conversación',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime(2026, 1, 1, 11, 0);
        await CopilotConversationStore.instance.saveMessages(7781, [
          CopilotChatMessage(
            id: 'u_turn_1',
            role: CopilotChatRole.user,
            content: '¿Cuál es el script de reverso?',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'a_turn_1',
            role: CopilotChatRole.assistant,
            content: 'Aquí tienes el script DELETE FROM CARGAMASIVA.',
            timestamp: now.add(const Duration(seconds: 4)),
          ),
        ]);

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 7781,
            title: 'Prueba índice y destacados',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Destacar la respuesta del asistente.
        final pinBtn = find.byKey(
          const ValueKey('work_item_copilot_pin_a_turn_1'),
        );
        expect(pinBtn, findsOneWidget);
        await tester.tap(pinBtn);
        await tester.pump();

        // Abrir el índice de conversación y filtrar por Destacados.
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_outline_btn')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('Índice del chat'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_outline_tab_pinned')),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('work_item_copilot_outline_item_a_turn_1')),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    testWidgets(
      'WorkItemCopilotDialog adapta sugerencias dinámicas para un Work Item tipo Bug con comentarios',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final detail = AzureDevOpsWorkItemDetail(
          summary: const AzureDevOpsWorkItemSummary(
            id: 7782,
            title: 'Error en cálculo de prima',
            workItemType: 'Bug',
            state: 'Activo',
            rev: 2,
          ),
          comments: const <AzureDevOpsComment>[
            AzureDevOpsComment(
              id: 1,
              text: 'Se reproduce en QA con póliza colectiva.',
              createdBy: 'QA',
              createdDate: '2026-01-01T10:00:00Z',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 120)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        expect(
          find.text(
            '¿Cuál es la causa raíz probable y qué escenarios de regresión debo probar?',
          ),
          findsOneWidget,
        );
        expect(
          find.text(
            'Resume los acuerdos y decisiones clave de los 1 comentarios.',
          ),
          findsOneWidget,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );
  });
}

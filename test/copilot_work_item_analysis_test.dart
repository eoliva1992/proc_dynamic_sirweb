import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_conversation_store.dart';
import 'package:proc_dynamic_sirweb/services/work_item_copilot_context_builder.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_activity_panel.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/work_item_copilot_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_card_menu.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CopilotConfigService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConfigService.instance.resetInMemoryState();
    });

    test(
      'persiste, recarga y restablece la configuración por usuario',
      () async {
        const custom = CopilotConfig(
          cliPath: r'C:\Tools\copilot.exe',
          model: 'claude-sonnet-4.5',
          timeoutSeconds: 180,
          includeComments: true,
          includeRelations: false,
          includePipelines: true,
          extraInstructions: 'Validar ticket local obligatorio.',
        );

        await CopilotConfigService.instance.saveConfig(custom, user: 'EOLIVA');
        CopilotConfigService.instance.resetInMemoryState();

        final loaded = await CopilotConfigService.instance.loadConfig(
          user: 'eoliva@humano.com.do',
          forceReload: true,
        );

        expect(loaded.cliPath, r'C:\Tools\copilot.exe');
        expect(loaded.model, 'claude-sonnet-4.5');
        expect(loaded.timeoutSeconds, 180);
        expect(loaded.includeComments, isTrue);
        expect(loaded.includeRelations, isFalse);
        expect(loaded.includePipelines, isTrue);
        expect(loaded.extraInstructions, 'Validar ticket local obligatorio.');

        final reset = await CopilotConfigService.instance.resetConfig(
          user: 'eoliva',
        );
        expect(reset.cliPath, 'copilot');
        expect(reset.model, 'default');
        expect(reset.effectiveModelArg, isNull);
      },
    );
  });

  group('WorkItemCopilotContextBuilder', () {
    final sampleDetail = AzureDevOpsWorkItemDetail(
      summary: const AzureDevOpsWorkItemSummary(
        id: 339737,
        rev: 7,
        workItemType: 'Task',
        title: 'Pase SirWeb cálculo de prima',
        state: 'En Curso',
        assignedTo: 'Elvis Oliva',
        priority: 2,
        iterationPath: r'SirWeb\Sprint 12',
        tags: <String>['Pase', 'QA'],
        tieneTicketDespliegueLocal: true,
        ticketsDespliegueIds: <String>['tk-339737'],
      ),
      description: '<p>Actualizar regla <strong>PRIMA_AUTO</strong> en QA.</p>',
      extraFields: const <String, dynamic>{
        'Microsoft.VSTS.Common.AcceptanceCriteria':
            '<ul><li>Compilar sin errores</li><li>Adjuntar evidencia</li></ul>',
      },
      relations: const <AzureDevOpsWorkItemRelation>[
        AzureDevOpsWorkItemRelation(
          rel: 'System.LinkTypes.Hierarchy-reverse',
          url: 'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/100',
          title: 'Historia padre',
        ),
      ],
      attachments: const <AzureDevOpsAttachmentSummary>[
        AzureDevOpsAttachmentSummary(
          id: 'att-1',
          fileName: 'evidencia_qa.png',
          url: 'https://dev.azure.com/att/1',
          size: 2048,
        ),
      ],
      comments: const <AzureDevOpsComment>[
        AzureDevOpsComment(
          id: 1,
          text: '<p>Validado en <b>DESA</b>, pendiente pase a QA.</p>',
          createdBy: 'Elvis Oliva',
          createdDate: '2026-12-20T10:00:00Z',
        ),
      ],
    );

    const samplePipelines = AzureDevOpsPipelinesPaseResult(
      workItemId: 339737,
      builds: <AzureDevOpsBuildSummary>[
        AzureDevOpsBuildSummary(
          id: 501,
          buildNumber: '20261220.1',
          definitionName: 'SirWeb-CI',
          status: 'completed',
          result: 'succeeded',
          sourceBranch: 'refs/heads/feature/339737',
        ),
      ],
    );

    test('normaliza HTML a Markdown e incluye contexto configurado', () {
      const cfg = CopilotConfig(
        includeComments: true,
        includeRelations: true,
        includePipelines: true,
        extraInstructions: 'Verificar aprobación de líder técnico.',
      );

      final prompt = WorkItemCopilotContextBuilder.buildPrompt(
        preset: WorkItemAnalysisPreset.qaProdChecklist,
        detail: sampleDetail,
        pipelines: samplePipelines,
        ticketDespliegueId: 'tk-339737',
        config: cfg,
      );

      expect(prompt, contains('#339737'));
      expect(prompt, contains('**PRIMA_AUTO**'));
      expect(prompt, contains('Criterios de aceptación'));
      expect(prompt, contains('evidencia_qa.png'));
      expect(prompt, contains('SirWeb-CI'));
      expect(prompt, contains('Validado en **DESA**'));
      expect(prompt, contains('Verificar aprobación de líder técnico.'));
      expect(prompt, contains('Veredicto final'));
    });

    test('respeta toggles de exclusión e historial en chat libre', () {
      const cfg = CopilotConfig(
        includeComments: false,
        includeRelations: false,
        includePipelines: false,
      );

      final history = <CopilotChatMessage>[
        CopilotChatMessage(
          id: '1',
          role: CopilotChatRole.user,
          content: '¿Cuál es el estado?',
          timestamp: DateTime(2026, 12, 23),
        ),
        CopilotChatMessage(
          id: '2',
          role: CopilotChatRole.assistant,
          content: 'Está En Curso.',
          timestamp: DateTime(2026, 12, 23),
        ),
      ];

      final prompt = WorkItemCopilotContextBuilder.buildPrompt(
        preset: WorkItemAnalysisPreset.customQuestion,
        detail: sampleDetail,
        pipelines: samplePipelines,
        config: cfg,
        userQuestion: '¿Qué falta para pasarlo a QA?',
        history: history,
      );

      expect(prompt, isNot(contains('## Comentarios')));
      expect(prompt, isNot(contains('## Relaciones')));
      expect(prompt, isNot(contains('## Pipelines')));
      expect(prompt, contains('Conversación previa sobre este Work Item'));
      expect(prompt, contains('¿Qué falta para pasarlo a QA?'));
    });
  });

  group('CopilotCliService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConfigService.instance.resetInMemoryState();
    });

    test(
      'detectAndVerifyStatus reporta listo cuando --version y ping OK',
      () async {
        final calls = <List<String>>[];
        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          calls.add(<String>[executable, ...arguments]);
          if (executable.toLowerCase().contains('copilot') &&
              arguments.contains('--version')) {
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'GitHub Copilot CLI 1.2.3\n',
              stderr: '',
            );
          }
          if (executable == 'gh') {
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'Logged in to github.com account eoliva-corp (keyring)',
              stderr: '',
            );
          }
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'OK\n',
            stderr: '',
          );
        });

        final status = await service.detectAndVerifyStatus(testPrompt: true);
        expect(status.installed, isTrue);
        expect(status.authenticated, isTrue);
        expect(status.isReady, isTrue);
        expect(status.cliVersion, 'GitHub Copilot CLI 1.2.3');
        expect(status.accountLogin, 'eoliva-corp');
        expect(calls.length, 3);
      },
    );

    test(
      'runPrompt persiste prompts multilínea en archivo temporal, pasa -p y limpia ANSI',
      () async {
        String? capturedFileContent;
        List<String>? capturedArgs;

        final tempDir = await Directory.systemTemp.createTemp(
          'copilot_multiline_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs = arguments;
          final files = tempDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.contains('.copilot_prompt_'))
              .toList();
          if (files.isNotEmpty) {
            capturedFileContent = files.first.readAsStringSync();
          }
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: '\x1B[32m## Resumen\x1B[0m\nTodo en orden.\n',
            stderr: '',
          );
        });

        final res = await service.runPrompt(
          prompt: 'Linea 1\nLinea 2',
          workingDirectory: tempDir.path,
          config: const CopilotConfig(model: 'gpt-5'),
        );

        expect(capturedFileContent, 'Linea 1\nLinea 2');
        expect(capturedArgs, contains('-p'));
        expect(capturedArgs, contains('--silent'));
        expect(capturedArgs, containsAllInOrder(<String>['--model', 'gpt-5']));
        expect(res.text, '## Resumen\nTodo en orden.');
      },
    );

    test('runPrompt clasifica error de autenticación', () async {
      final service = CopilotCliService.forTesting((
        executable,
        arguments, {
        stdinText,
        workingDirectory,
        required timeout,
        cancelToken,
      }) async {
        return const CopilotProcessOutput(
          exitCode: 1,
          stdout: '',
          stderr: 'Error: Not authenticated. Run `copilot login`.',
        );
      });

      expect(
        () => service.runPrompt(prompt: 'Hola'),
        throwsA(
          isA<CopilotCliException>().having(
            (e) => e.isAuthError,
            'isAuthError',
            isTrue,
          ),
        ),
      );
    });
  });

  group('CopilotConversationStore', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConversationStore.instance.resetInMemoryState();
    });

    test('persiste, separa por Work Item y elimina conversación', () async {
      final msgs1 = <CopilotChatMessage>[
        CopilotChatMessage(
          id: 'm1',
          role: CopilotChatRole.user,
          content: '/find -az:wi 12345',
          timestamp: DateTime(2026, 12, 24, 10, 0),
          preset: WorkItemAnalysisPreset.initialFind,
        ),
        CopilotChatMessage(
          id: 'm2',
          role: CopilotChatRole.assistant,
          content: 'Resultado del análisis del WI #12345',
          timestamp: DateTime(2026, 12, 24, 10, 1),
          preset: WorkItemAnalysisPreset.initialFind,
          durationMs: 1450,
        ),
      ];
      final msgs2 = <CopilotChatMessage>[
        CopilotChatMessage(
          id: 'm3',
          role: CopilotChatRole.user,
          content: '/find -az:wi 99999',
          timestamp: DateTime(2026, 12, 24, 10, 5),
          preset: WorkItemAnalysisPreset.initialFind,
        ),
      ];

      await CopilotConversationStore.instance.saveMessages(
        12345,
        msgs1,
        user: 'eoliva',
      );
      await CopilotConversationStore.instance.saveMessages(
        99999,
        msgs2,
        user: 'eoliva',
      );
      CopilotConversationStore.instance.resetInMemoryState();

      final loaded1 = await CopilotConversationStore.instance.loadMessages(
        12345,
        user: 'EOLIVA@humano.com.do',
        forceReload: true,
      );
      final loaded2 = await CopilotConversationStore.instance.loadMessages(
        99999,
        user: 'eoliva',
        forceReload: true,
      );

      expect(loaded1.length, 2);
      expect(loaded1.first.content, '/find -az:wi 12345');
      expect(loaded1.first.preset, WorkItemAnalysisPreset.initialFind);
      expect(loaded1.last.durationMs, 1450);
      expect(loaded2.length, 1);
      expect(loaded2.first.content, '/find -az:wi 99999');

      await CopilotConversationStore.instance.deleteConversation(
        12345,
        user: 'eoliva',
      );
      expect(
        await CopilotConversationStore.instance.hasConversation(
          12345,
          user: 'eoliva',
        ),
        isFalse,
      );
      expect(
        await CopilotConversationStore.instance.hasConversation(
          99999,
          user: 'eoliva',
        ),
        isTrue,
      );
    });
  });

  group('WorkItemCopilotDialog auto-start & persistence', () {
    final sampleDetail = AzureDevOpsWorkItemDetail(
      summary: const AzureDevOpsWorkItemSummary(
        id: 12345,
        rev: 3,
        workItemType: 'Task',
        title: 'Ajuste regla prima',
        state: 'En Curso',
      ),
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConfigService.instance.resetInMemoryState();
      await CopilotConfigService.instance.saveConfig(
        const CopilotConfig(ttsAutoRead: false),
      );
      CopilotConversationStore.instance.resetInMemoryState();
      CopilotCliService.setModelsFetcherForTesting(
        ({overrideCliPath, timeout = const Duration(seconds: 20)}) async =>
            const <CopilotModelInfo>[],
      );
      CopilotConfigService.instance.setStatus(
        CopilotCliStatus(
          installed: true,
          authenticated: true,
          cliPath: 'copilot',
          cliVersion: '1.2.3',
          checkedAt: DateTime(2026, 12, 24),
        ),
      );
    });

    tearDown(() {
      CopilotCliService.setInstanceForTesting(null);
      CopilotCliService.setModelsFetcherForTesting(null);
    });

    testWidgets(
      'inicia automáticamente /find -az:wi <id> si no hay conversación y persiste; al reabrir no re-ejecuta; eliminar borra del store',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final sentPrompts = <String>[];
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting((
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) async {
            final pIdx = arguments.indexOf('-p');
            final prompt = (pIdx >= 0 && pIdx + 1 < arguments.length)
                ? arguments[pIdx + 1]
                : (stdinText ?? '');
            sentPrompts.add(prompt);
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'Hallazgos iniciales del Work Item #12345',
              stderr: '',
            );
          }),
        );

        Future<void> waitForAutoStart() async {
          for (var i = 0; i < 40 && sentPrompts.isEmpty; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)),
            );
            await tester.pump();
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
        }

        Future<void> pumpDialog() async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(detail: sampleDetail, onClose: () {}),
            ),
          ),
        );
        await waitForAutoStart();

        expect(sentPrompts, hasLength(1));
        expect(sentPrompts.first, startsWith('/find -az:wi 12345'));
        expect(sentPrompts.first, contains('copilot-ask-question'));
        expect(
          find.text('Hallazgos iniciales del Work Item #12345'),
          findsOneWidget,
        );
        expect(
          await CopilotConversationStore.instance.hasConversation(12345),
          isTrue,
        );

        // Desmontar y reabrir: debe restaurar sin re-ejecutar `/find`.
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        await tester.pump();

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(detail: sampleDetail, onClose: () {}),
            ),
          ),
        );
        await pumpDialog();

        expect(sentPrompts.length, 1);
        expect(
          find.text('Hallazgos iniciales del Work Item #12345'),
          findsOneWidget,
        );

        // Eliminar conversación con confirmación
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_delete_conv_btn')),
        );
        await pumpDialog();
        expect(find.text('Eliminar conversación'), findsWidgets);

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_confirm_delete_btn')),
        );
        await pumpDialog();

        expect(
          await CopilotConversationStore.instance.hasConversation(12345),
          isFalse,
        );
        expect(
          find.text('Hallazgos iniciales del Work Item #12345'),
          findsNothing,
        );
      },
    );

    testWidgets(
      'DeployTicketCardMenu muestra y ejecuta Analizar Work Item con Copilot',
      (tester) async {
        var analyzed = false;
        final ticket = DeployTicket(
          id: 'tk-1',
          numeroSolicitud: 'SOL-1',
          tipoSolicitud: 'FreshServer',
          url: 'https://dev.azure.com/org/proj/_workitems/edit/12345',
          fechaCreacion: DateTime(2026, 12, 24),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: DeployTicketCardMenu(
                  ticket: ticket,
                  onPushHotfix: () {},
                  onExport: () {},
                  onCreateFolder: () {},
                  onCopyIndex: () {},
                  onAnalyzeWorkItem: () => analyzed = true,
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byIcon(Icons.more_vert_rounded));
        await tester.pumpAndSettle();

        expect(find.text('Analizar Work Item con Copilot'), findsOneWidget);
        await tester.tap(find.text('Analizar Work Item con Copilot'));
        await tester.pumpAndSettle();

        expect(analyzed, isTrue);
      },
    );

    test(
      'parseAcpSessionModels deduplica modelos y filtra los deshabilitados',
      () {
        final models = CopilotCliService.parseAcpSessionModels(
          <String, dynamic>{
            'jsonrpc': '2.0',
            'id': 2,
            'result': <String, dynamic>{
              'models': <String, dynamic>{
                'currentModelId': 'claude-sonnet-5.5',
                'availableModels': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'modelId': 'auto',
                    'name': 'Auto',
                    'description': 'Let Copilot pick the best model',
                  },
                  <String, dynamic>{
                    'modelId': 'auto',
                    'name': 'Auto',
                    'description': 'Auto',
                    '_meta': <String, dynamic>{
                      'copilotUsage': '1x',
                      'copilotEnablement': 'enabled',
                    },
                  },
                  <String, dynamic>{
                    'modelId': 'claude-sonnet-5.5',
                    'name': 'Claude Sonnet 5.5',
                    'description': 'Versatile · Medium cost',
                    '_meta': <String, dynamic>{
                      'copilotUsage': '1x',
                      'copilotEnablement': 'enabled',
                      'copilotPriceCategory': 'medium',
                    },
                  },
                  <String, dynamic>{
                    'modelId': 'disabled-model',
                    'name': 'Disabled Model',
                    'description': 'Blocked by org',
                    '_meta': <String, dynamic>{
                      'copilotUsage': '1x',
                      'copilotEnablement': 'disabled',
                    },
                  },
                ],
              },
            },
          },
        );

        expect(models.length, 2);
        expect(models.first.id, 'auto');
        expect(models.first.usageMultiplier, '1x');
        expect(models.last.id, 'claude-sonnet-5.5');
        expect(models.last.isCurrentDefault, isTrue);
        expect(models.last.displayLabel, 'Claude Sonnet 5.5 (1x)');
      },
    );

    testWidgets(
      'WorkItemCopilotDialog permite cambiar de modelo usando los modelos disponibles de la cuenta',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        CopilotCliService.setModelsFetcherForTesting(
          ({overrideCliPath, timeout = const Duration(seconds: 20)}) async =>
              const <CopilotModelInfo>[
                CopilotModelInfo(
                  id: 'claude-sonnet-5.5',
                  name: 'Claude Sonnet 5.5',
                  description: 'Versatile · Medium cost',
                  usageMultiplier: '1x',
                ),
                CopilotModelInfo(
                  id: 'gpt-6.2-sol',
                  name: 'GPT-6.2 Sol',
                  description: 'Powerful · Medium cost',
                  usageMultiplier: '1x',
                ),
              ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_model_picker')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('Claude Sonnet 5.5 (1x)'), findsOneWidget);
        expect(find.text('GPT-6.2 Sol (1x)'), findsOneWidget);

        await tester.tap(find.text('GPT-6.2 Sol (1x)'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(CopilotConfigService.instance.config.value.model, 'gpt-6.2-sol');
        expect(find.text('Modelo: GPT-6.2 Sol (1x)'), findsOneWidget);
      },
    );

    test(
      'CopilotChatMessage y CopilotActivityStep conservan activitySteps en JSON (retrocompatible)',
      () async {
        final step = CopilotActivityStep(
          id: 'call_1',
          kind: CopilotActivityKind.mcpCall,
          title: 'azure · wit_work_item',
          detail: '12345',
          status: CopilotActivityStatus.completed,
          startedAt: DateTime(2026, 12, 24, 10, 0, 1),
          durationMs: 620,
          toolName: 'wit_work_item',
          serverName: 'azure',
        );
        final msgWithSteps = CopilotChatMessage(
          id: 'm_steps',
          role: CopilotChatRole.assistant,
          content: 'Resumen listo',
          timestamp: DateTime(2026, 12, 24, 10, 0, 5),
          durationMs: 2100,
          activitySteps: <CopilotActivityStep>[step],
        );

        await CopilotConversationStore.instance.saveMessages(
          77777,
          <CopilotChatMessage>[msgWithSteps],
          user: 'eoliva',
        );
        CopilotConversationStore.instance.resetInMemoryState();

        final loaded = await CopilotConversationStore.instance.loadMessages(
          77777,
          user: 'eoliva',
          forceReload: true,
        );
        expect(loaded.length, 1);
        expect(loaded.first.activitySteps.length, 1);
        expect(
          loaded.first.activitySteps.first.kind,
          CopilotActivityKind.mcpCall,
        );
        expect(loaded.first.activitySteps.first.serverName, 'azure');
        expect(loaded.first.activitySteps.first.durationMs, 620);

        // Retrocompatibilidad: JSON antiguo sin activitySteps.
        final legacy = CopilotChatMessage.fromJson(<String, dynamic>{
          'id': 'legacy_1',
          'role': 'assistant',
          'content': 'Mensaje antiguo',
          'timestamp': '2026-12-24T10:00:00.000',
        });
        expect(legacy.activitySteps, isEmpty);
      },
    );

    test(
      'CopilotCliEventParser interpreta JSONL de Copilot CLI (fases, MCP, deltas y texto final)',
      () {
        final emitted = <CopilotStreamEvent>[];
        final parser = CopilotCliEventParser(onEvent: emitted.add);

        parser.processStdoutLine(
          '{"type":"session.start","data":{"copilotVersion":"1.0.130-6"},"timestamp":"2026-12-24T02:12:15.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"session.mcp_servers_loaded","data":{"servers":[{"name":"azure","status":"connected"},{"name":"sqlcl","status":"pending"},{"name":"ms365","status":"disabled"}]},"timestamp":"2026-12-24T02:12:16.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"model.call_start","data":{"turnId":"0","model":"claude-sonnet-5.5"},"timestamp":"2026-12-24T02:12:17.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_start","data":{"toolCallId":"tc_1","toolName":"azure-wit_work_item","toolTitle":"Consultando WI","arguments":{"workItemId":"12345"}},"timestamp":"2026-12-24T02:12:18.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_complete","data":{"toolCallId":"tc_1","success":true},"timestamp":"2026-12-24T02:12:19.500Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_start","data":{"messageId":"msg_1"},"timestamp":"2026-12-24T02:12:20.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_delta","data":{"messageId":"msg_1","deltaContent":"Hola "},"timestamp":"2026-12-24T02:12:20.100Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_delta","data":{"messageId":"msg_1","deltaContent":"mundo"},"timestamp":"2026-12-24T02:12:20.200Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message","data":{"messageId":"msg_1","model":"claude-sonnet-5.5","content":"Hola mundo"},"timestamp":"2026-12-24T02:12:20.300Z"}',
        );
        parser.processStdoutLine(
          '{"type":"result","exitCode":0,"timestamp":"2026-12-24T02:12:21.000Z"}',
        );

        expect(parser.sawJsonEvent, isTrue);
        expect(parser.modelUsed, 'claude-sonnet-5.5');
        expect(parser.resolvedText, 'Hola mundo');

        final mcpStep = parser.steps.firstWhere((s) => s.id == 'tc_1');
        expect(mcpStep.kind, CopilotActivityKind.mcpCall);
        expect(mcpStep.serverName, 'azure');
        expect(mcpStep.toolName, 'wit_work_item');
        expect(mcpStep.detail, '12345');
        expect(mcpStep.status, CopilotActivityStatus.completed);
        expect(mcpStep.durationMs, 1500);

        final deltas = emitted
            .where((e) => e.type == CopilotStreamEventType.textDelta)
            .map((e) => e.text)
            .join();
        expect(deltas, 'Hola mundo');
      },
    );

    test(
      'CopilotCliEventParser separa narración intermedia previa a herramientas y la archiva en steps',
      () {
        final emitted = <CopilotStreamEvent>[];
        final parser = CopilotCliEventParser(onEvent: emitted.add);

        // Turno 1: narración intermedia antes de llamar herramienta 1.
        parser.processStdoutLine(
          '{"type":"assistant.message_start","data":{"messageId":"msg_1"},"timestamp":"2026-12-24T05:00:01.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_delta","data":{"messageId":"msg_1","deltaContent":"Voy a leer las instrucciones de la tarea."},"timestamp":"2026-12-24T05:00:01.100Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message","data":{"messageId":"msg_1","content":"Voy a leer las instrucciones de la tarea."},"timestamp":"2026-12-24T05:00:01.200Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_start","data":{"toolCallId":"tc_1","toolName":"sqlcl-sql_run","arguments":{"sql":"SELECT 1 FROM DUAL"}},"timestamp":"2026-12-24T05:00:02.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_complete","data":{"toolCallId":"tc_1","success":true},"timestamp":"2026-12-24T05:00:02.500Z"}',
        );

        // Turno 2: otra narración intermedia antes de llamar herramienta 2.
        parser.processStdoutLine(
          '{"type":"assistant.message_start","data":{"messageId":"msg_2"},"timestamp":"2026-12-24T05:00:03.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_delta","data":{"messageId":"msg_2","deltaContent":"Consultando la definición de BUSCA_VALORES_PP."},"timestamp":"2026-12-24T05:00:03.100Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_start","data":{"toolCallId":"tc_2","toolName":"sqlcl-sql_run","arguments":{"sql":"SELECT * FROM POLIZA"}},"timestamp":"2026-12-24T05:00:04.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_complete","data":{"toolCallId":"tc_2","success":true},"timestamp":"2026-12-24T05:00:04.500Z"}',
        );

        // Turno 3: respuesta final limpia para el cliente.
        parser.processStdoutLine(
          '{"type":"assistant.message_start","data":{"messageId":"msg_3"},"timestamp":"2026-12-24T05:00:05.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message_delta","data":{"messageId":"msg_3","deltaContent":"### Análisis de Causa Raíz\\n1. Falta el bien 40."},"timestamp":"2026-12-24T05:00:05.100Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message","data":{"messageId":"msg_3","content":"### Análisis de Causa Raíz\\n1. Falta el bien 40."},"timestamp":"2026-12-24T05:00:05.200Z"}',
        );
        parser.processStdoutLine(
          '{"type":"result","exitCode":0,"timestamp":"2026-12-24T05:00:05.300Z"}',
        );

        // La respuesta final NO incluye la narración intermedia.
        expect(
          parser.resolvedText,
          '### Análisis de Causa Raíz\n1. Falta el bien 40.',
        );
        expect(parser.resolvedText, isNot(contains('Voy a leer')));
        expect(parser.resolvedText, isNot(contains('Consultando')));

        // Las narraciones quedaron archivadas en orden cronológico antes de cada tool.
        final ids = parser.steps.map((s) => s.id).toList();
        expect(ids, <String>['narration_1', 'tc_1', 'narration_2', 'tc_2']);

        final narrationSteps = parser.steps
            .where((s) => s.kind == CopilotActivityKind.info)
            .toList();
        expect(narrationSteps, hasLength(2));
        expect(
          narrationSteps[0].detail,
          'Voy a leer las instrucciones de la tarea.',
        );
        expect(
          narrationSteps[1].detail,
          'Consultando la definición de BUSCA_VALORES_PP.',
        );

        // Se emitió textReplaced('') al iniciar cada herramienta para limpiar el preview en vivo.
        final clears = emitted
            .where(
              (e) =>
                  e.type == CopilotStreamEventType.textReplaced && e.text == '',
            )
            .toList();
        expect(clears, hasLength(2));
      },
    );

    test(
      'CopilotCliEventParser usa fallback de última narración si no hay mensaje posterior a la última herramienta',
      () {
        final parser = CopilotCliEventParser();
        parser.processStdoutLine(
          '{"type":"assistant.message_start","data":{"messageId":"msg_1"},"timestamp":"2026-12-24T05:00:01.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"assistant.message","data":{"messageId":"msg_1","content":"Ejecutando cierre final."},"timestamp":"2026-12-24T05:00:01.200Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_start","data":{"toolCallId":"tc_1","toolName":"view"},"timestamp":"2026-12-24T05:00:02.000Z"}',
        );
        parser.processStdoutLine(
          '{"type":"tool.execution_complete","data":{"toolCallId":"tc_1","success":true},"timestamp":"2026-12-24T05:00:02.500Z"}',
        );
        parser.processStdoutLine(
          '{"type":"result","exitCode":0,"timestamp":"2026-12-24T05:00:03.000Z"}',
        );

        expect(parser.resolvedText, 'Ejecutando cierre final.');
      },
    );

    testWidgets(
      'CopilotActivityPanel mantiene colapsadas las notas del agente y las muestra al expandir',
      (tester) async {
        final steps = <CopilotActivityStep>[
          CopilotActivityStep(
            id: 'narration_1',
            kind: CopilotActivityKind.info,
            title: 'Nota del agente',
            detail: 'Me conecto a la base de datos Replica en modo lectura.',
            status: CopilotActivityStatus.completed,
            startedAt: DateTime(2026, 12, 24, 5, 0),
          ),
          CopilotActivityStep(
            id: 'tc_1',
            kind: CopilotActivityKind.mcpCall,
            title: 'sqlcl · sql_run',
            detail: 'SELECT 1 FROM DUAL',
            status: CopilotActivityStatus.completed,
            startedAt: DateTime(2026, 12, 24, 5, 0, 1),
            durationMs: 420,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CopilotActivityPanel(steps: steps, isLive: false),
            ),
          ),
        );

        // Por defecto está colapsado: la narración intermedia no se muestra.
        expect(
          find.text('Me conecto a la base de datos Replica en modo lectura.'),
          findsNothing,
        );

        // Al expandir el panel de actividad, la nota del agente se hace visible.
        await tester.tap(
          find.byKey(const ValueKey('copilot_activity_panel_toggle')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Nota del agente'), findsOneWidget);
        expect(
          find.text('Me conecto a la base de datos Replica en modo lectura.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'WorkItemCopilotDialog muestra pasos en vivo + streaming y conserva resumen colapsado expandible',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final streamStarted = Completer<void>();
        final releaseCompletion = Completer<void>();

        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting(
            (
              executable,
              arguments, {
              stdinText,
              workingDirectory,
              required timeout,
              cancelToken,
            }) async {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'ok',
                stderr: '',
              );
            },
            streamingRunner:
                (
                  executable,
                  arguments, {
                  stdinText,
                  workingDirectory,
                  required timeout,
                  cancelToken,
                  onStdoutLine,
                  onStderrLine,
                }) async {
                  onStdoutLine?.call(
                    '{"type":"tool.execution_start","data":{"toolCallId":"t1","toolName":"azure-wit_work_item","arguments":{"workItemId":"12345"}},"timestamp":"2026-12-24T02:12:18.000Z"}',
                  );
                  onStdoutLine?.call(
                    '{"type":"assistant.message_start","data":{"messageId":"m1"},"timestamp":"2026-12-24T02:12:19.000Z"}',
                  );
                  onStdoutLine?.call(
                    '{"type":"assistant.message_delta","data":{"messageId":"m1","deltaContent":"Respuesta parcial en vivo"},"timestamp":"2026-12-24T02:12:19.100Z"}',
                  );
                  if (!streamStarted.isCompleted) {
                    streamStarted.complete();
                  }

                  await releaseCompletion.future;

                  onStdoutLine?.call(
                    '{"type":"tool.execution_complete","data":{"toolCallId":"t1","success":true},"timestamp":"2026-12-24T02:12:19.800Z"}',
                  );
                  onStdoutLine?.call(
                    '{"type":"assistant.message_delta","data":{"messageId":"m1","deltaContent":" y completada."},"timestamp":"2026-12-24T02:12:20.000Z"}',
                  );
                  onStdoutLine?.call(
                    '{"type":"assistant.message","data":{"messageId":"m1","model":"claude-sonnet-5.5","content":"Respuesta parcial en vivo y completada."},"timestamp":"2026-12-24T02:12:20.100Z"}',
                  );
                  onStdoutLine?.call(
                    '{"type":"result","exitCode":0,"timestamp":"2026-12-24T02:12:20.200Z"}',
                  );
                  return const CopilotProcessOutput(
                    exitCode: 0,
                    stdout: '',
                    stderr: '',
                  );
                },
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
                autoStartIfEmpty: true,
                onClose: () {},
              ),
            ),
          ),
        );

        for (var i = 0; i < 40 && !streamStarted.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump();
        }
        expect(streamStarted.isCompleted, isTrue);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Durante la ejecución se ven el paso MCP en vivo y el texto en streaming.
        expect(find.text('azure · wit_work_item'), findsWidgets);
        expect(find.textContaining('Respuesta parcial en vivo'), findsWidgets);

        // Finalizar el streaming.
        releaseCompletion.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Al terminar, la respuesta completa queda guardada con resumen colapsado.
        expect(
          find.textContaining('Respuesta parcial en vivo y completada.'),
          findsWidgets,
        );
        expect(
          find.textContaining('Actividad · 1 paso · 1 MCP'),
          findsOneWidget,
        );
        // El detalle del paso está colapsado inicialmente.
        expect(find.text('azure · wit_work_item'), findsNothing);

        // Al tocar el resumen, se expande el paso guardado.
        await tester.tap(find.textContaining('Actividad · 1 paso · 1 MCP'));
        await tester.pump();
        expect(find.text('azure · wit_work_item'), findsOneWidget);
      },
    );

    test(
      'CopilotConfigService persiste y restablece modo, razonamiento y permisos',
      () async {
        final cfg = const CopilotConfig(
          chatMode: CopilotChatMode.plan,
          reasoningEffort: CopilotReasoningEffort.high,
          permissionLevel: CopilotPermissionLevel.allowAll,
        );
        await CopilotConfigService.instance.saveConfig(cfg);

        final loaded = await CopilotConfigService.instance.loadConfig();
        expect(loaded.chatMode, CopilotChatMode.plan);
        expect(loaded.reasoningEffort, CopilotReasoningEffort.high);
        expect(loaded.permissionLevel, CopilotPermissionLevel.allowAll);

        final reset = await CopilotConfigService.instance.resetConfig();
        expect(reset.chatMode, CopilotChatMode.agent);
        expect(reset.reasoningEffort, CopilotReasoningEffort.auto);
        expect(reset.permissionLevel, CopilotPermissionLevel.allowTools);
      },
    );

    test(
      'buildExecutionOptionFlags y runPrompt generan flags de modo, razonamiento y permisos respetando --deny-tool',
      () async {
        final capturedArgs = <List<String>>[];
        final cli = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs.add(List<String>.from(arguments));
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'OK',
            stderr: '',
          );
        });

        // 1. Por defecto: Agente + Auto + Permitir herramientas (--allow-all-tools) + deny-tool MCP
        await cli.runPrompt(
          prompt: 'hola',
          useOperationsContext: true,
          config: const CopilotConfig(
            chatMode: CopilotChatMode.agent,
            reasoningEffort: CopilotReasoningEffort.auto,
            permissionLevel: CopilotPermissionLevel.allowTools,
            enableMcpServers: true,
            mcpServerEnabled: {'sirweb': false},
            disabledMcpTools: {
              'azure': ['delete_workitem'],
            },
          ),
          workingDirectory: '.',
        );
        expect(capturedArgs.last, contains('--allow-all-tools'));
        expect(capturedArgs.last, isNot(contains('--yolo')));
        expect(capturedArgs.last, isNot(contains('--plan')));
        expect(capturedArgs.last, isNot(contains('--mode')));
        expect(capturedArgs.last, isNot(contains('--reasoning-effort')));
        expect(
          capturedArgs.last,
          containsAllInOrder(['--deny-tool', 'sirweb']),
        );
        expect(
          capturedArgs.last,
          containsAllInOrder(['--deny-tool', 'azure(delete_workitem)']),
        );

        // 2. Plan + Alto + Permitir todo (--yolo)
        await cli.runPrompt(
          prompt: 'planifica',
          config: const CopilotConfig(
            chatMode: CopilotChatMode.plan,
            reasoningEffort: CopilotReasoningEffort.high,
            permissionLevel: CopilotPermissionLevel.allowAll,
          ),
        );
        expect(capturedArgs.last, contains('--yolo'));
        expect(capturedArgs.last, contains('--plan'));
        expect(
          capturedArgs.last,
          containsAllInOrder(['--reasoning-effort', 'high']),
        );

        // 3. Piloto automático + Máximo + Restringido (sin --allow-all-tools ni --yolo)
        await cli.runPrompt(
          prompt: 'auto',
          config: const CopilotConfig(
            chatMode: CopilotChatMode.autopilot,
            reasoningEffort: CopilotReasoningEffort.xhigh,
            permissionLevel: CopilotPermissionLevel.restricted,
          ),
        );
        expect(capturedArgs.last, isNot(contains('--allow-all-tools')));
        expect(capturedArgs.last, isNot(contains('--yolo')));
        expect(capturedArgs.last, containsAllInOrder(['--mode', 'autopilot']));
        expect(
          capturedArgs.last,
          containsAllInOrder(['--reasoning-effort', 'xhigh']),
        );
      },
    );

    test(
      'runPrompt aborta inmediatamente al cancelar incluso si el proceso sigue bloqueado',
      () async {
        final neverCompletes = Completer<CopilotProcessOutput>();
        final cli = CopilotCliService.forTesting(
          (
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) => neverCompletes.future,
          streamingRunner:
              (
                executable,
                arguments, {
                stdinText,
                workingDirectory,
                required timeout,
                cancelToken,
                onStdoutLine,
                onStderrLine,
              }) {
                return neverCompletes.future;
              },
        );

        final token = CopilotCancelToken();
        final future = cli.runPrompt(
          prompt: 'consulta larga',
          config: const CopilotConfig(),
          cancelToken: token,
        );

        // Cancelar después de un instante sin que neverCompletes termine jamás.
        Future<void>.delayed(const Duration(milliseconds: 30), token.cancel);

        await expectLater(
          future.timeout(const Duration(seconds: 2)),
          throwsA(
            isA<CopilotCliException>().having(
              (e) => e.isCancelled,
              'isCancelled',
              isTrue,
            ),
          ),
        );
      },
    );

    testWidgets(
      'WorkItemCopilotDialog permite cambiar Modo, Razonamiento y Permisos en la barra inferior y cancelar en vivo',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final streamStarted = Completer<void>();
        final neverFinishes = Completer<CopilotProcessOutput>();
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting(
            (
              executable,
              arguments, {
              stdinText,
              workingDirectory,
              required timeout,
              cancelToken,
            }) async {
              if (arguments.contains('--version')) {
                return const CopilotProcessOutput(
                  exitCode: 0,
                  stdout: '1.0.130-6',
                  stderr: '',
                );
              }
              if (arguments.contains('whoami')) {
                return const CopilotProcessOutput(
                  exitCode: 0,
                  stdout: 'eoliva',
                  stderr: '',
                );
              }
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'OK',
                stderr: '',
              );
            },
            streamingRunner:
                (
                  executable,
                  arguments, {
                  stdinText,
                  workingDirectory,
                  required timeout,
                  cancelToken,
                  onStdoutLine,
                  onStderrLine,
                }) {
                  if (!streamStarted.isCompleted) {
                    streamStarted.complete();
                  }
                  return neverFinishes.future;
                },
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
                autoStartIfEmpty: true,
                onClose: () {},
              ),
            ),
          ),
        );

        // Esperar a que inicie la ejecución bloqueada.
        for (var i = 0; i < 40 && !streamStarted.isCompleted; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
        expect(streamStarted.isCompleted, isTrue);
        await tester.pump();

        // Presionar el botón Cancelar en la barra inferior.
        final stopBtn = find.byKey(
          const ValueKey('work_item_copilot_stop_btn'),
        );
        expect(stopBtn, findsOneWidget);
        await tester.tap(stopBtn);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 150)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Debe detenerse de inmediato y mostrar el aviso de cancelación (sin quedar cargando).
        expect(
          find.text('Ejecución cancelada por el usuario.'),
          findsOneWidget,
        );
        expect(stopBtn, findsNothing);

        // Ahora los selectores de Modo, Razonamiento y Permisos están activos y persisten cambios.
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_mode_picker')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Plan').last);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_reasoning_picker')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alto').last);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_permission_picker')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Permitir todo (YOLO)').last);
        await tester.pumpAndSettle();

        final saved = await CopilotConfigService.instance.loadConfig();
        expect(saved.chatMode, CopilotChatMode.plan);
        expect(saved.reasoningEffort, CopilotReasoningEffort.high);
        expect(saved.permissionLevel, CopilotPermissionLevel.allowAll);
      },
    );

    test(
      'detectAndVerifyStatus cachea dentro del TTL, deduplica en vuelo y respeta forceRefresh',
      () async {
        var versionCalls = 0;
        final gate = Completer<void>();
        final cli = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          if (arguments.contains('--version')) {
            versionCalls++;
            if (!gate.isCompleted) {
              await gate.future;
            }
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: '1.0.130-6',
              stderr: '',
            );
          }
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'Logged in to github.com account eoliva',
            stderr: '',
          );
        });
        CopilotCliService.setInstanceForTesting(cli);

        // Dos llamadas concurrentes deben compartir el mismo proceso.
        final f1 = cli.detectAndVerifyStatus(testPrompt: false);
        final f2 = cli.detectAndVerifyStatus(testPrompt: false);
        gate.complete();
        final results = await Future.wait([f1, f2]);
        expect(versionCalls, 1);
        expect(results[0].installed, isTrue);
        expect(results[1].accountLogin, 'eoliva');

        // Llamada posterior dentro del TTL devuelve caché sin lanzar proceso.
        final cached = await cli.detectAndVerifyStatus(testPrompt: false);
        expect(versionCalls, 1);
        expect(cached.cliVersion, '1.0.130-6');

        // Con forceRefresh: true vuelve a consultar el CLI.
        await cli.detectAndVerifyStatus(testPrompt: false, forceRefresh: true);
        expect(versionCalls, 2);
      },
    );

    test(
      'fetchAvailableModels reutiliza caché, aplica cooldown en vacío y respeta forceRefresh',
      () async {
        var fetchCalls = 0;
        var returnEmpty = true;
        CopilotCliService.setModelsFetcherForTesting(({
          String? overrideCliPath,
          Duration? timeout,
        }) async {
          fetchCalls++;
          if (returnEmpty) return const <CopilotModelInfo>[];
          return const <CopilotModelInfo>[
            CopilotModelInfo(
              id: 'gpt-6.2-sol',
              name: 'GPT-6.2 Sol',
              description: 'Modelo precargado',
              usageMultiplier: '1x',
            ),
          ];
        });

        // Primer intento retorna vacío -> entra en cooldown.
        final first = await CopilotCliService.instance.fetchAvailableModels();
        expect(first, isEmpty);
        expect(fetchCalls, 1);

        // Segundo intento inmediato sin forceRefresh respeta cooldown (no relanza ACP).
        final cooled = await CopilotCliService.instance.fetchAvailableModels();
        expect(cooled, isEmpty);
        expect(fetchCalls, 1);

        // Con forceRefresh: true omite cooldown y puebla la caché.
        returnEmpty = false;
        final refreshed = await CopilotCliService.instance.fetchAvailableModels(
          forceRefresh: true,
        );
        expect(refreshed, hasLength(1));
        expect(fetchCalls, 2);

        // Llamada posterior sin forceRefresh devuelve la lista cacheada sin invocar ACP.
        final cached = await CopilotCliService.instance.fetchAvailableModels();
        expect(cached, hasLength(1));
        expect(fetchCalls, 2);
      },
    );

    testWidgets(
      'warmUp precarga sesión, modelos y MCPs para que WorkItemCopilotDialog abra sin relanzar validaciones',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var versionCalls = 0;
        var ghCalls = 0;
        var modelCalls = 0;

        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting((
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) async {
            if (executable == 'gh') {
              ghCalls++;
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'Logged in to github.com account eoliva',
                stderr: '',
              );
            }
            if (arguments.contains('--version')) {
              versionCalls++;
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: '1.0.130-6',
                stderr: '',
              );
            }
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'OK',
              stderr: '',
            );
          }),
        );
        CopilotCliService.setModelsFetcherForTesting(({
          String? overrideCliPath,
          Duration? timeout,
        }) async {
          modelCalls++;
          return const <CopilotModelInfo>[
            CopilotModelInfo(
              id: 'gpt-6.2-sol',
              name: 'GPT-6.2 Sol',
              description: 'Modelo precargado al arranque',
              usageMultiplier: '1x',
            ),
          ];
        });

        // 1. Precarga al arranque (deduplicada incluso con dos llamadas concurrentes).
        await tester.runAsync(
          () => Future.wait([
            CopilotConfigService.instance.warmUp(),
            CopilotConfigService.instance.warmUp(),
          ]),
        );
        expect(versionCalls, 1);
        expect(ghCalls, 1);
        expect(modelCalls, 1);
        expect(CopilotConfigService.instance.status.value?.installed, isTrue);
        expect(
          CopilotConfigService.instance.availableModels.value,
          hasLength(1),
        );
        expect(CopilotConfigService.instance.mcpDiagnostics.value, isNotNull);

        // 2. Al abrir WorkItemCopilotDialog NO debe volver a lanzar --version, gh ni --acp.
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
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

        expect(versionCalls, 1);
        expect(ghCalls, 1);
        expect(modelCalls, 1);
      },
    );

    testWidgets(
      'CopilotActivityPanel inicia colapsado en vivo, anima transiciones y expande timeline al hacer clic',
      (tester) async {
        final step1 = CopilotActivityStep(
          id: 'step_1',
          kind: CopilotActivityKind.phase,
          title: 'Inicializando análisis',
          status: CopilotActivityStatus.completed,
          startedAt: DateTime(2026, 4, 1, 10, 0, 0),
          durationMs: 420,
        );
        final step2 = CopilotActivityStep(
          id: 'step_2',
          kind: CopilotActivityKind.mcpCall,
          title: 'azure · wit_work_item',
          detail: 'Consultando detalle #4242',
          status: CopilotActivityStatus.running,
          startedAt: DateTime(2026, 4, 1, 10, 0, 1),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: CopilotActivityPanel(
                  steps: [step1, step2],
                  isLive: true,
                  elapsed: const Duration(milliseconds: 1400),
                  initiallyExpanded: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // En vivo colapsado: muestra paso activo en el header y oculta pasos previos del timeline.
        expect(find.text('azure · wit_work_item'), findsOneWidget);
        expect(find.text('2 pasos'), findsOneWidget);
        expect(find.text('Inicializando análisis'), findsNothing);

        // Al hacer clic en el header se expande el timeline con todos los pasos.
        await tester.tap(
          find.byKey(const ValueKey('copilot_activity_panel_toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Inicializando análisis'), findsOneWidget);
        expect(find.text('azure · wit_work_item'), findsNWidgets(2));

        // Transición a un nuevo paso activo sin errores de layout.
        final step3 = CopilotActivityStep(
          id: 'step_3',
          kind: CopilotActivityKind.toolCall,
          title: 'read_file',
          detail: 'Leyendo contrato',
          status: CopilotActivityStatus.running,
          startedAt: DateTime(2026, 4, 1, 10, 0, 3),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: CopilotActivityPanel(
                  steps: [
                    step1,
                    step2.copyWith(
                      status: CopilotActivityStatus.completed,
                      durationMs: 950,
                    ),
                    step3,
                  ],
                  isLive: true,
                  elapsed: const Duration(milliseconds: 3100),
                  initiallyExpanded: false,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('read_file'), findsNWidgets(2));
        expect(find.text('3 pasos'), findsOneWidget);

        // Al volver a hacer clic se colapsa de nuevo.
        await tester.tap(
          find.byKey(const ValueKey('copilot_activity_panel_toggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Inicializando análisis'), findsNothing);
        expect(find.text('read_file'), findsOneWidget);
      },
    );

    testWidgets(
      'WorkItemCopilotDialog reutiliza snapshot de sesión de agente/skills sin releer disco en cada turno',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tempDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('copilot_agent_reload_'),
        );
        expect(tempDir, isNotNull);
        addTearDown(() async {
          if (tempDir!.existsSync()) {
            tempDir.deleteSync(recursive: true);
          }
        });
        final agentsDir = Directory('${tempDir!.path}/.github/agents');
        agentsDir.createSync(recursive: true);
        final agentFile = File('${agentsDir.path}/orquestador.agent.md');
        agentFile.writeAsStringSync(
          '---\nname: Orquestador Operaciones\n---\nREGLA_AGENTE_V1',
        );

        await CopilotConfigService.instance.saveConfig(
          CopilotConfig(
            operationsProjectPath: tempDir.path,
            selectedAgentId: 'agent:orquestador.agent.md',
            ttsAutoRead: false,
          ),
        );

        final capturedPrompts = <String>[];
        CopilotCliService.setModelsFetcherForTesting(
          ({String? overrideCliPath, Duration? timeout}) async =>
              const <CopilotModelInfo>[],
        );
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting((
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) async {
            if (arguments.contains('--version')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: '1.0.130-6',
                stderr: '',
              );
            }
            if (executable == 'gh' || arguments.contains('whoami')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'Logged in to github.com account eoliva',
                stderr: '',
              );
            }
            String effectivePrompt = stdinText ?? arguments.join(' ');
            if (workingDirectory != null) {
              final dir = Directory(workingDirectory);
              if (dir.existsSync()) {
                final tempFiles = dir
                    .listSync()
                    .whereType<File>()
                    .where((f) => f.path.contains('.copilot_prompt_'))
                    .toList();
                if (tempFiles.isNotEmpty) {
                  effectivePrompt = tempFiles.first.readAsStringSync();
                }
              }
            }
            capturedPrompts.add(effectivePrompt);
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'Respuesta recibida.',
              stderr: '',
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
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

        // Primer envío: usa REGLA_AGENTE_V1.
        await tester.enterText(find.byType(TextField), 'Primera consulta');
        await tester.tap(find.text('Enviar'));
        for (var i = 0; i < 30 && capturedPrompts.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 100));

        expect(capturedPrompts, hasLength(1));
        expect(capturedPrompts.first, contains('REGLA_AGENTE_V1'));

        // Modificamos el archivo del agente en disco SIN recargar la caché de sesión.
        agentFile.writeAsStringSync(
          '---\nname: Orquestador Operaciones\n---\nREGLA_AGENTE_V2_NUEVA',
        );

        // Segundo envío: reutiliza la caché de sesión ya cargada sin re-escanear
        // disco en cada turno (la recarga se hace solo bajo demanda o en warmUp).
        await tester.enterText(find.byType(TextField), 'Segunda consulta');
        await tester.tap(find.text('Enviar'));
        for (var i = 0; i < 30 && capturedPrompts.length < 2; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 100));

        expect(capturedPrompts, hasLength(2));
        expect(capturedPrompts.last, contains('REGLA_AGENTE_V1'));
        expect(capturedPrompts.last, isNot(contains('REGLA_AGENTE_V2_NUEVA')));
      },
    );

    testWidgets(
      'WorkItemCopilotDialog renderiza tarjeta askQuestion y envía respuesta al agente',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final capturedPrompts = <String>[];
        CopilotCliService.setModelsFetcherForTesting(
          ({String? overrideCliPath, Duration? timeout}) async =>
              const <CopilotModelInfo>[],
        );
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting((
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) async {
            if (arguments.contains('--version')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: '1.0.130-6',
                stderr: '',
              );
            }
            if (executable == 'gh' || arguments.contains('whoami')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'Logged in to github.com account eoliva',
                stderr: '',
              );
            }
            String effectivePrompt = stdinText ?? arguments.join(' ');
            final pathMatch = RegExp(
              r'\(ruta:\s*([^)]+)\)',
            ).firstMatch(effectivePrompt);
            if (pathMatch != null) {
              final f = File(pathMatch.group(1)!.trim());
              if (f.existsSync()) {
                effectivePrompt = f.readAsStringSync();
              }
            }
            capturedPrompts.add(effectivePrompt);
            if (capturedPrompts.length == 1) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: '''
Antes de avanzar, confirma el ambiente.

```copilot-ask-question
{
  "questions": [
    {
      "id": "q_env",
      "header": "Ambiente",
      "question": "¿En qué ambiente ejecutamos el pase?",
      "options": [
        {"label": "QA", "description": "Validación en pruebas", "recommended": true},
        {"label": "Producción", "description": "Pase final"}
      ]
    }
  ]
}
```
''',
                stderr: '',
              );
            }
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: 'Perfecto, preparo el plan para QA.',
              stderr: '',
            );
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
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

        // Estado vacío muestra las tarjetas de bienvenida.
        expect(
          find.byKey(const ValueKey('work_item_copilot_welcome_cards')),
          findsOneWidget,
        );

        // Enviar consulta que dispara una pregunta interactiva del agente.
        await tester.enterText(
          find.byType(TextField),
          'Prepara el plan de pase',
        );
        await tester.tap(find.text('Enviar'));
        for (var i = 0; i < 30 && capturedPrompts.isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 150));

        // Debe aparecer la tarjeta interactiva de askQuestion.
        expect(
          find.byKey(const ValueKey('copilot_ask_question_card')),
          findsOneWidget,
        );
        expect(
          find.text('¿En qué ambiente ejecutamos el pase?'),
          findsOneWidget,
        );
        expect(find.text('Recomendado'), findsOneWidget);

        // El usuario selecciona QA y envía su respuesta desde la tarjeta.
        final qaOpt = find.byKey(const ValueKey('copilot_ask_q_q_env_opt_0'));
        await tester.ensureVisible(qaOpt);
        await tester.tap(qaOpt);
        await tester.pump();

        final submitAskBtn = find.byKey(
          const ValueKey('copilot_ask_question_submit_btn'),
        );
        await tester.ensureVisible(submitAskBtn);
        await tester.tap(submitAskBtn);
        for (var i = 0; i < 30 && capturedPrompts.length < 2; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 150));

        expect(capturedPrompts, hasLength(2));
        expect(capturedPrompts.last, contains('**Ambiente:** QA'));
        expect(
          find.byKey(const ValueKey('copilot_ask_question_resolved')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Perfecto, preparo el plan para QA.'),
          findsOneWidget,
        );
        // El mensaje enviado por el usuario se renderiza como Markdown (sin '**' crudos).
        expect(find.textContaining('**Ambiente:**'), findsNothing);
        expect(find.textContaining('Ambiente:'), findsWidgets);

        // La caja de texto del chat tiene altura cómoda para Markdown multilínea.
        final composerField = tester.widget<TextField>(find.byType(TextField));
        expect(composerField.minLines, greaterThanOrEqualTo(3));
        expect(composerField.maxLines, greaterThanOrEqualTo(10));
      },
    );

    testWidgets(
      'WorkItemCopilotDialog envía con Enter limpiando el input al instante y respeta Shift+Enter para nueva línea',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final promptStarted = Completer<void>();
        final releasePrompt = Completer<CopilotProcessOutput>();
        var promptCalls = 0;

        CopilotCliService.setModelsFetcherForTesting(
          ({String? overrideCliPath, Duration? timeout}) async =>
              const <CopilotModelInfo>[],
        );
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting((
            executable,
            arguments, {
            stdinText,
            workingDirectory,
            required timeout,
            cancelToken,
          }) async {
            if (arguments.contains('--version')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: '1.0.130-6',
                stderr: '',
              );
            }
            if (executable == 'gh' || arguments.contains('whoami')) {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'Logged in to github.com account eoliva',
                stderr: '',
              );
            }
            promptCalls++;
            if (!promptStarted.isCompleted) {
              promptStarted.complete();
            }
            return releasePrompt.future;
          }),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: sampleDetail,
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

        final textFieldFinder = find.byType(TextField);
        await tester.tap(textFieldFinder);
        await tester.enterText(textFieldFinder, 'Consulta rápida con Enter');
        await tester.pump();

        // 1) Shift+Enter NO debe enviar el mensaje.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();

        expect(promptCalls, 0);
        expect(
          find.byKey(const ValueKey('work_item_copilot_stop_btn')),
          findsNothing,
        );

        // 2) Enter sin Shift envía y limpia el input de forma inmediata (0 ms)
        //    incluso antes de que responda el proceso CLI.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        final tfAfterEnter = tester.widget<TextField>(textFieldFinder);
        expect(tfAfterEnter.controller?.text, isEmpty);
        expect(
          find.byKey(const ValueKey('work_item_copilot_stop_btn')),
          findsOneWidget,
        );
        expect(find.text('Consulta rápida con Enter'), findsOneWidget);

        // Liberar el proceso simulado para limpiar el estado del test.
        releasePrompt.complete(
          const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'Listo con Enter.',
            stderr: '',
          ),
        );
        for (var i = 0; i < 30 && promptCalls == 0; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(promptCalls, 1);
        expect(find.textContaining('Listo con Enter.'), findsOneWidget);
      },
    );
  });
}

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_checkpoint_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_conversation_store.dart';
import 'package:proc_dynamic_sirweb/services/git_service.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/work_item_copilot_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<Directory> _createTempGitRepo() async {
  final dir = await Directory.systemTemp.createTemp('copilot_chk_test_');
  final git = GitService(workingDirectory: dir.path);
  await git.runGit(const <String>['init']);
  await git.runGit(const <String>['config', 'user.email', 'test@example.com']);
  await git.runGit(const <String>['config', 'user.name', 'Test User']);
  await git.runGit(const <String>['config', 'core.autocrlf', 'false']);

  File(
    '${dir.path}${Platform.pathSeparator}.gitignore',
  ).writeAsStringSync('ignored.log\n');
  File(
    '${dir.path}${Platform.pathSeparator}a.txt',
  ).writeAsStringSync('contenido inicial A\n');
  File(
    '${dir.path}${Platform.pathSeparator}b.txt',
  ).writeAsStringSync('contenido inicial B\n');
  File(
    '${dir.path}${Platform.pathSeparator}ignored.log',
  ).writeAsStringSync('log inicial\n');

  await git.runGit(const <String>['add', '.gitignore', 'a.txt', 'b.txt']);
  await git.runGit(const <String>['commit', '-m', 'Initial commit']);
  return dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CopilotTurnCheckpoint serialization', () {
    test('serializa y deserializa CopilotChatMessage con checkpoint', () {
      final cp = CopilotTurnCheckpoint(
        gitRepoPath: r'C:\repo\ops',
        commitHash: 'abc123def456',
        refName: 'refs/copilot-checkpoints/wi_99/msg_1',
        branchName: 'main',
        capturedAt: DateTime(2026, 12, 26, 10, 30),
        hadUncommittedChanges: true,
      );
      final msg = CopilotChatMessage(
        id: 'msg_1',
        role: CopilotChatRole.user,
        content: 'Analiza el procedimiento',
        timestamp: DateTime(2026, 12, 26, 10, 30),
        checkpoint: cp,
      );

      final decoded = CopilotChatMessage.fromJson(msg.toJson());
      expect(decoded.checkpoint, isNotNull);
      expect(decoded.checkpoint!.gitRepoPath, r'C:\repo\ops');
      expect(decoded.checkpoint!.commitHash, 'abc123def456');
      expect(
        decoded.checkpoint!.refName,
        'refs/copilot-checkpoints/wi_99/msg_1',
      );
      expect(decoded.checkpoint!.branchName, 'main');
      expect(decoded.checkpoint!.hadUncommittedChanges, isTrue);
    });
  });

  group('CopilotCheckpointService (Git temp repo)', () {
    late Directory tempRepo;

    setUp(() async {
      tempRepo = await _createTempGitRepo();
    });

    tearDown(() async {
      if (tempRepo.existsSync()) {
        await tempRepo.delete(recursive: true);
      }
    });

    test(
      'captura checkpoint sin alterar HEAD ni stash y restaura modificados, eliminados y untracked respetando .gitignore',
      () async {
        final git = GitService(workingDirectory: tempRepo.path);
        final headBefore = (await git.runGit(const <String>[
          'rev-parse',
          'HEAD',
        ])).stdout.trim();
        final stashBefore = (await git.runGit(const <String>[
          'stash',
          'list',
        ])).stdout.trim();

        final cp = await CopilotCheckpointService.instance.captureCheckpoint(
          workingDirectory: tempRepo.path,
          workItemId: 555,
          messageId: 'msg_1',
        );
        expect(cp, isNotNull);
        expect(cp!.isValid, isTrue);

        // HEAD y stash intactos
        final headAfter = (await git.runGit(const <String>[
          'rev-parse',
          'HEAD',
        ])).stdout.trim();
        final stashAfter = (await git.runGit(const <String>[
          'stash',
          'list',
        ])).stdout.trim();
        expect(headAfter, headBefore);
        expect(stashAfter, stashBefore);

        // Simular cambios hechos por Copilot en el turno:
        // 1) modificar a.txt
        // 2) eliminar b.txt
        // 3) crear archivo nuevo untracked
        // 4) modificar archivo ignorado por .gitignore
        File(
          '${tempRepo.path}${Platform.pathSeparator}a.txt',
        ).writeAsStringSync('modificado por copilot\n');
        File('${tempRepo.path}${Platform.pathSeparator}b.txt').deleteSync();
        File(
          '${tempRepo.path}${Platform.pathSeparator}nuevo.txt',
        ).writeAsStringSync('archivo nuevo\n');
        File(
          '${tempRepo.path}${Platform.pathSeparator}ignored.log',
        ).writeAsStringSync('log actualizado\n');

        final preview = await CopilotCheckpointService.instance
            .previewRestoreDiff(checkpoint: cp);
        expect(preview.available, isTrue);
        expect(preview.hasChanges, isTrue);

        final actionsByPath = {
          for (final ch in preview.changes) ch.relativePath: ch.action,
        };
        expect(actionsByPath['a.txt'], 'restore');
        expect(actionsByPath['b.txt'], 'restore');
        expect(actionsByPath['nuevo.txt'], 'delete');
        expect(actionsByPath.containsKey('ignored.log'), isFalse);

        final result = await CopilotCheckpointService.instance
            .restoreCheckpoint(checkpoint: cp);
        expect(result.success, isTrue);
        expect(result.restoredFiles, 2);
        expect(result.deletedFiles, 1);

        expect(
          File(
            '${tempRepo.path}${Platform.pathSeparator}a.txt',
          ).readAsStringSync(),
          'contenido inicial A\n',
        );
        expect(
          File(
            '${tempRepo.path}${Platform.pathSeparator}b.txt',
          ).readAsStringSync(),
          'contenido inicial B\n',
        );
        expect(
          File(
            '${tempRepo.path}${Platform.pathSeparator}nuevo.txt',
          ).existsSync(),
          isFalse,
        );
        // Archivo ignorado intacto
        expect(
          File(
            '${tempRepo.path}${Platform.pathSeparator}ignored.log',
          ).readAsStringSync(),
          'log actualizado\n',
        );
      },
    );

    test(
      'cleanupCheckpoints elimina refs descartadas y conserva vigentes',
      () async {
        final cp1 = await CopilotCheckpointService.instance.captureCheckpoint(
          workingDirectory: tempRepo.path,
          workItemId: 777,
          messageId: 'msg_1',
        );
        final cp2 = await CopilotCheckpointService.instance.captureCheckpoint(
          workingDirectory: tempRepo.path,
          workItemId: 777,
          messageId: 'msg_2',
        );
        expect(cp1, isNotNull);
        expect(cp2, isNotNull);

        await CopilotCheckpointService.instance.cleanupCheckpoints(
          workingDirectory: tempRepo.path,
          workItemId: 777,
          keepMessageIds: const <String>['msg_1'],
        );

        final git = GitService(workingDirectory: tempRepo.path);
        final refsOut = (await git.runGit(const <String>[
          'for-each-ref',
          '--format=%(refname)',
          'refs/copilot-checkpoints/wi_777/',
        ])).stdout.trim();
        expect(refsOut, contains('msg_1'));
        expect(refsOut, isNot(contains('msg_2')));
      },
    );

    test(
      'detectDbMutationSteps detecta mutaciones SQL/MCP y omite solo lectura',
      () {
        final msgs = <CopilotChatMessage>[
          CopilotChatMessage(
            id: 'a1',
            role: CopilotChatRole.assistant,
            content: 'Listo',
            timestamp: DateTime(2026, 12, 26),
            activitySteps: <CopilotActivityStep>[
              CopilotActivityStep(
                id: 's1',
                kind: CopilotActivityKind.mcpCall,
                status: CopilotActivityStatus.completed,
                title: 'Buscar dato',
                serverName: 'Sirweb-MCP-Server',
                toolName: 'buscar_dato',
                startedAt: DateTime(2026, 12, 26),
              ),
              CopilotActivityStep(
                id: 's2',
                kind: CopilotActivityKind.mcpCall,
                status: CopilotActivityStatus.completed,
                title: 'Actualizar procedimiento dinámico',
                serverName: 'Sirweb-MCP-Server',
                toolName: 'actualizar_procedimiento',
                startedAt: DateTime(2026, 12, 26),
              ),
              CopilotActivityStep(
                id: 's3',
                kind: CopilotActivityKind.mcpCall,
                status: CopilotActivityStatus.completed,
                title: 'Ejecutar UPDATE en Oracle',
                serverName: 'sqlcl-mcp-server',
                toolName: 'sql_run',
                detail: 'UPDATE PRODUCTO SET ...',
                startedAt: DateTime(2026, 12, 26),
              ),
            ],
          ),
        ];

        final detected = CopilotCheckpointService.detectDbMutationSteps(msgs);
        expect(
          detected,
          contains('Sirweb-MCP-Server · actualizar_procedimiento'),
        );
        expect(detected, contains('sqlcl-mcp-server · sql_run'));
        expect(detected.any((d) => d.contains('buscar_dato')), isFalse);
      },
    );

    test(
      'collectWorkedFiles combina cambios Git (created/modified/deleted) con scripts mencionados y readFileAtCheckpoint devuelve versión original',
      () async {
        final refScript = File(
          '${tempRepo.path}${Platform.pathSeparator}consulta_base.sql',
        )..writeAsStringSync('SELECT 1 FROM DUAL;\n');
        final git = GitService(workingDirectory: tempRepo.path);
        await git.runGit(const <String>['add', 'consulta_base.sql']);
        await git.runGit(const <String>['commit', '-m', 'Add ref script']);

        final cp = await CopilotCheckpointService.instance.captureCheckpoint(
          workingDirectory: tempRepo.path,
          workItemId: 901,
          messageId: 'msg_1',
        );
        expect(cp, isNotNull);

        File(
          '${tempRepo.path}${Platform.pathSeparator}pase_fix.sql',
        ).writeAsStringSync('UPDATE PRODUCTO SET ST = 1;\n');
        File(
          '${tempRepo.path}${Platform.pathSeparator}a.txt',
        ).writeAsStringSync('contenido modificado A\n');
        File('${tempRepo.path}${Platform.pathSeparator}b.txt').deleteSync();

        final msgs = <CopilotChatMessage>[
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Crea el script del pase',
            timestamp: DateTime(2026, 12, 26, 10, 0),
            checkpoint: cp,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content:
                'Creé `pase_fix.sql`, revisé `${refScript.path}` y también ignoré `no_existe.sql`.',
            timestamp: DateTime(2026, 12, 26, 10, 1),
          ),
        ];

        final worked = await CopilotCheckpointService.instance
            .collectWorkedFiles(
              messages: msgs,
              workingDirectory: tempRepo.path,
            );

        final byName = {for (final f in worked) f.fileName: f};
        expect(byName['pase_fix.sql']?.kind, CopilotWorkedFileKind.created);
        expect(byName['pase_fix.sql']?.isScript, isTrue);
        expect(byName['a.txt']?.kind, CopilotWorkedFileKind.modified);
        expect(byName['b.txt']?.kind, CopilotWorkedFileKind.deleted);
        expect(
          byName['consulta_base.sql']?.kind,
          CopilotWorkedFileKind.referenced,
        );
        expect(byName.containsKey('no_existe.sql'), isFalse);

        final origA = await CopilotCheckpointService.instance
            .readFileAtCheckpoint(checkpoint: cp!, relativePath: 'a.txt');
        expect(origA, contains('contenido inicial A'));
        final origNew = await CopilotCheckpointService.instance
            .readFileAtCheckpoint(checkpoint: cp, relativePath: 'pase_fix.sql');
        expect(origNew, isEmpty);
      },
    );
  });

  group('WorkItemCopilotDialog rewind & overwrite UI', () {
    final sampleDetail = AzureDevOpsWorkItemDetail(
      summary: const AzureDevOpsWorkItemSummary(
        id: 8888,
        rev: 1,
        title: 'Prueba de reversión de chat',
        workItemType: 'Task',
        state: 'En Curso',
      ),
      description: 'Descripción de prueba',
      comments: const <AzureDevOpsComment>[],
      attachments: const <AzureDevOpsAttachmentSummary>[],
      relations: const <AzureDevOpsWorkItemRelation>[],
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
          checkedAt: DateTime(2026, 12, 26),
        ),
      );
    });

    tearDown(() {
      CopilotCliService.setInstanceForTesting(null);
      CopilotCliService.setModelsFetcherForTesting(null);
    });

    Future<void> pumpDialog(WidgetTester tester, {int delayMs = 200}) async {
      await tester.runAsync(
        () => Future<void>.delayed(Duration(milliseconds: delayMs)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    testWidgets(
      'Sobreescribir petición pide confirmación, descarta turnos posteriores y carga texto en el compositor',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime(2026, 12, 26, 11, 0);
        await CopilotConversationStore.instance.saveMessages(8888, [
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Primera pregunta',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content: 'Primera respuesta',
            timestamp: now.add(const Duration(seconds: 5)),
          ),
          CopilotChatMessage(
            id: 'msg_3',
            role: CopilotChatRole.user,
            content: 'Segunda pregunta equivocada',
            timestamp: now.add(const Duration(seconds: 10)),
          ),
          CopilotChatMessage(
            id: 'msg_4',
            role: CopilotChatRole.assistant,
            content: 'Segunda respuesta a descartar',
            timestamp: now.add(const Duration(seconds: 15)),
          ),
        ]);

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
        await pumpDialog(tester);

        expect(find.text('Segunda pregunta equivocada'), findsOneWidget);
        expect(find.text('Segunda respuesta a descartar'), findsOneWidget);

        // Pulsar "Sobreescribir" en msg_3
        final editBtn = find.byKey(
          const ValueKey('work_item_copilot_edit_msg_3'),
        );
        expect(editBtn, findsOneWidget);
        await tester.tap(editBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Confirmar en el diálogo
        final confirmBtn = find.byKey(
          const ValueKey('work_item_copilot_confirm_rewind_btn'),
        );
        expect(confirmBtn, findsOneWidget);
        await tester.tap(confirmBtn);
        await pumpDialog(tester);

        // msg_3 y msg_4 descartados; msg_1 y msg_2 conservados
        expect(find.text('Primera pregunta'), findsOneWidget);
        expect(find.text('Primera respuesta'), findsOneWidget);
        expect(find.text('Segunda respuesta a descartar'), findsNothing);

        // Banner de edición visible y texto cargado en TextField
        expect(
          find.byKey(const ValueKey('work_item_copilot_editing_banner')),
          findsOneWidget,
        );
        final tf = tester.widget<TextField>(find.byType(TextField).last);
        expect(tf.controller?.text, 'Segunda pregunta equivocada');

        // Persistido con solo 2 mensajes
        final persisted = await CopilotConversationStore.instance.loadMessages(
          8888,
          forceReload: true,
        );
        expect(persisted, hasLength(2));
        expect(persisted.last.id, 'msg_2');
      },
    );

    testWidgets(
      'Volver a un mensaje del asistente conserva hasta ese punto y descarta posteriores',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final now = DateTime(2026, 12, 26, 12, 0);
        await CopilotConversationStore.instance.saveMessages(8888, [
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Turno 1',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content: 'Respuesta 1 estable',
            timestamp: now.add(const Duration(seconds: 5)),
          ),
          CopilotChatMessage(
            id: 'msg_3',
            role: CopilotChatRole.user,
            content: 'Turno 2',
            timestamp: now.add(const Duration(seconds: 10)),
          ),
          CopilotChatMessage(
            id: 'msg_4',
            role: CopilotChatRole.assistant,
            content: 'Respuesta 2 descartada',
            timestamp: now.add(const Duration(seconds: 15)),
          ),
        ]);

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
        await pumpDialog(tester);

        // El último mensaje del asistente (msg_4) no muestra "Volver aquí",
        // pero msg_2 sí.
        expect(
          find.byKey(const ValueKey('work_item_copilot_rewind_msg_4')),
          findsNothing,
        );
        final rewindBtn = find.byKey(
          const ValueKey('work_item_copilot_rewind_msg_2'),
        );
        expect(rewindBtn, findsOneWidget);

        await tester.tap(rewindBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_confirm_rewind_btn')),
        );
        await pumpDialog(tester);

        expect(find.text('Respuesta 1 estable'), findsOneWidget);
        expect(find.text('Respuesta 2 descartada'), findsNothing);
        expect(
          find.byKey(const ValueKey('work_item_copilot_editing_banner')),
          findsNothing,
        );

        final persisted = await CopilotConversationStore.instance.loadMessages(
          8888,
          forceReload: true,
        );
        expect(persisted, hasLength(2));
      },
    );

    testWidgets(
      'Bandeja de Archivos trabajados lista scripts mencionados y abre el visor integrado al hacer clic',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tempDir = await tester.runAsync(
          () => Directory.systemTemp.createTemp('copilot_worked_ui_'),
        );
        addTearDown(() async {
          if (tempDir != null && tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });
        final scriptFile = File(
          '${tempDir!.path}${Platform.pathSeparator}ajuste_prima.sql',
        )..writeAsStringSync('SELECT CD_PROCEDIMIENTO FROM PROCEDIMIENTO;\n');

        await CopilotConfigService.instance.saveConfig(
          CopilotConfig(
            ttsAutoRead: false,
            operationsProjectPath: tempDir.path,
          ),
        );

        final now = DateTime(2026, 12, 26, 13, 0);
        await CopilotConversationStore.instance.saveMessages(8888, [
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Genera el script de ajuste',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content:
                'Se generó el script `${scriptFile.path}` listo para revisar.',
            timestamp: now.add(const Duration(seconds: 4)),
          ),
        ]);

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
        await pumpDialog(tester);

        // Aparece el chip contador y la bandeja colapsable
        expect(
          find.byKey(const ValueKey('work_item_copilot_worked_files_chip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('work_item_copilot_worked_files_tray')),
          findsOneWidget,
        );

        // Expandir bandeja
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_worked_files_header')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('ajuste_prima.sql'), findsOneWidget);

        // Abrir en el visor integrado
        await tester.tap(
          find.byKey(const ValueKey('work_item_copilot_worked_file_0')),
        );
        await pumpDialog(tester);

        // El visor modal muestra el contenido del script SQL
        expect(
          find.textContaining('SELECT CD_PROCEDIMIENTO FROM PROCEDIMIENTO;'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Barra "¿Te fue de ayuda esta respuesta?" permite aprobar aprendizaje en .copilot-memory o descartar con No',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tempOps = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('copilot_learning_feedback_'),
        ))!;
        addTearDown(() async {
          if (tempOps.existsSync()) {
            await tempOps.delete(recursive: true);
          }
        });

        await CopilotConfigService.instance.saveConfig(
          CopilotConfig(
            ttsAutoRead: false,
            operationsProjectPath: tempOps.path,
          ),
        );

        final now = DateTime(2026, 12, 26, 14, 0);
        await CopilotConversationStore.instance.saveMessages(8888, [
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Analiza el error de prima',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content: 'Solución verificada en PKG_PRIMA_AUTO.',
            timestamp: now.add(const Duration(seconds: 5)),
          ),
        ]);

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
        await pumpDialog(tester);

        // Aparece la barra inline debajo de la última respuesta del asistente
        expect(
          find.byKey(
            const ValueKey('work_item_copilot_learning_feedback_msg_2'),
          ),
          findsOneWidget,
        );
        expect(find.text('¿Te fue de ayuda esta respuesta?'), findsOneWidget);

        // Aprobar aprendizaje (ejecutar dentro de runAsync porque saveCase realiza I/O real)
        await tester.runAsync(() async {
          await tester.tap(
            find.byKey(
              const ValueKey('work_item_copilot_approve_learning_msg_2'),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(
          find.text('Aprendizaje aprobado y guardado en .copilot-memory'),
          findsOneWidget,
        );
        final savedCaseFile = File(
          '${tempOps.path}${Platform.pathSeparator}.copilot-memory${Platform.pathSeparator}cases${Platform.pathSeparator}wi-8888.md',
        );
        expect(savedCaseFile.existsSync(), isTrue);

        // Desmontar el diálogo antes del tearDown para liberar handles en Windows
        await tester.pumpWidget(const MaterialApp(home: Scaffold()));
        await tester.pump();
      },
    );

    testWidgets(
      'Pulsar "No" en la barra de aprendizaje la descarta sin guardar en .copilot-memory',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final tempOps = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('copilot_learning_dismiss_'),
        ))!;
        addTearDown(() async {
          if (tempOps.existsSync()) {
            await tempOps.delete(recursive: true);
          }
        });

        await CopilotConfigService.instance.saveConfig(
          CopilotConfig(
            ttsAutoRead: false,
            operationsProjectPath: tempOps.path,
          ),
        );

        final now = DateTime(2026, 12, 26, 14, 10);
        await CopilotConversationStore.instance.saveMessages(8888, [
          CopilotChatMessage(
            id: 'msg_1',
            role: CopilotChatRole.user,
            content: 'Pregunta de prueba',
            timestamp: now,
          ),
          CopilotChatMessage(
            id: 'msg_2',
            role: CopilotChatRole.assistant,
            content: 'Respuesta incompleta.',
            timestamp: now.add(const Duration(seconds: 3)),
          ),
        ]);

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
        await pumpDialog(tester);

        await tester.tap(
          find.byKey(
            const ValueKey('work_item_copilot_dismiss_learning_msg_2'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(
          find.byKey(
            const ValueKey('work_item_copilot_learning_feedback_msg_2'),
          ),
          findsNothing,
        );
        final savedCaseFile = File(
          '${tempOps.path}${Platform.pathSeparator}.copilot-memory${Platform.pathSeparator}cases${Platform.pathSeparator}wi-8888.md',
        );
        expect(savedCaseFile.existsSync(), isFalse);
      },
    );
  });
}

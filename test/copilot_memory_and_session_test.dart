import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/operations_project_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_memory_service.dart';
import 'package:proc_dynamic_sirweb/services/operations_project_service.dart';
import 'package:proc_dynamic_sirweb/services/work_item_copilot_context_builder.dart';

void main() {
  group('CopilotMemoryService', () {
    late Directory tempProject;

    setUp(() async {
      tempProject = await Directory.systemTemp.createTemp(
        'copilot_memory_test_',
      );
    });

    tearDown(() async {
      if (tempProject.existsSync()) {
        await tempProject.delete(recursive: true);
      }
    });

    test('guarda caso en Markdown + index.json y recupera similares', () async {
      final saved = await CopilotMemoryService.instance.saveCase(
        workItemId: 4001,
        title: 'Error en cálculo de prima emisión póliza vehículo',
        workItemType: 'Bug',
        areaPath: 'SirWeb\\Emision',
        tags: const <String>['Oracle', 'Emision', 'Prima'],
        summary:
            'Causa raíz: el procedimiento PKG_PRIMA_AUTO no validaba tasa nula. '
            'Solución: agregar NVL en PKG_PRIMA_AUTO.CALCULAR.',
        savedBy: 'eoliva',
        operationsProjectPath: tempProject.path,
      );

      final mdFile = File(
        '${tempProject.path}${Platform.pathSeparator}.copilot-memory'
        '${Platform.pathSeparator}cases${Platform.pathSeparator}wi-4001.md',
      );
      expect(mdFile.existsSync(), isTrue);
      final mdContent = await mdFile.readAsString();
      expect(mdContent, contains('work_item_id: 4001'));
      expect(mdContent, contains('PKG_PRIMA_AUTO'));
      expect(saved.relativePath, '.copilot-memory/cases/wi-4001.md');

      final retrieval = await CopilotMemoryService.instance
          .retrieveRelevantContext(
            currentWorkItemId: 4099,
            queryText: 'Fallo al calcular prima de emisión en vehículo',
            areaPath: 'SirWeb\\Emision',
            tags: const <String>['Oracle'],
            operationsProjectPath: tempProject.path,
          );

      expect(retrieval.isEmpty, isFalse);
      expect(retrieval.similarCases, hasLength(1));
      expect(retrieval.similarCases.first.workItemId, 4001);
      final promptSection = retrieval.toPromptSection();
      expect(promptSection, contains('WI #4001'));
      expect(promptSection, contains('PKG_PRIMA_AUTO'));
    });

    test(
      'devuelve el mismo Work Item como exactCase (sin duplicarlo en similarCases) y genera hint compacto para /find',
      () async {
        await CopilotMemoryService.instance.saveCase(
          workItemId: 5001,
          title: 'Ajuste de validación siniestros',
          summary:
              'Objetos revisados: PRODUCTO.PROC_BUSCA_VALORES_PP y regla BUSCA_VALORES_PP. '
              'Causa raíz: NO_DATA_FOUND en COTIZACIONITEMBIENDATO.',
          operationsProjectPath: tempProject.path,
        );

        final retrieval = await CopilotMemoryService.instance
            .retrieveRelevantContext(
              currentWorkItemId: 5001,
              queryText: 'Ajuste de validación siniestros',
              operationsProjectPath: tempProject.path,
            );

        expect(retrieval.exactCase, isNotNull);
        expect(retrieval.exactCase!.workItemId, 5001);
        expect(retrieval.similarCases, isEmpty);
        expect(
          retrieval.toPromptSection(),
          contains('Análisis previo verificado para este mismo Work Item'),
        );

        final compactHint = retrieval.toCompactSlashHint();
        expect(compactHint, contains('PRODUCTO.PROC_BUSCA_VALORES_PP'));
        final slashPrompt =
            WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
              '/find -az:wi 5001',
              memorySection: compactHint,
            );
        expect(slashPrompt, startsWith('/find -az:wi 5001'));
        expect(slashPrompt.length, lessThan(2500));
      },
    );

    test(
      'syncMemoryToGit ejecuta add, commit acotado a .copilot-memory y push',
      () async {
        final executed = <List<String>>[];
        final res = await CopilotMemoryService.instance.syncMemoryToGit(
          operationsProjectPath: tempProject.path,
          workItemId: 359568,
          title: 'INC-62153 Error en renovación BUSCA_VALORES_PP',
          gitRunner: (args, {required workingDirectory, environment}) async {
            executed.add(args);
            if (args.first == 'rev-parse' &&
                args.contains('--is-inside-work-tree')) {
              return ProcessResult(0, 0, 'true\n', '');
            }
            if (args.first == 'rev-parse' && args.contains('--abbrev-ref')) {
              return ProcessResult(0, 0, 'develop\n', '');
            }
            if (args.first == 'diff') {
              // exitCode 1 indica que sí hay cambios staged en .copilot-memory
              return ProcessResult(0, 1, '', '');
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        expect(res.attempted, isTrue);
        expect(res.committed, isTrue);
        expect(res.pushed, isTrue);
        expect(res.isError, isFalse);
        expect(res.branch, 'develop');

        final addCmd = executed.firstWhere((c) => c.first == 'add');
        expect(addCmd, contains('.copilot-memory/cases/wi-359568.md'));
        expect(addCmd, contains('.copilot-memory/index.json'));

        final commitCmd = executed.firstWhere((c) => c.first == 'commit');
        expect(commitCmd, contains('--'));
        expect(commitCmd, contains('.copilot-memory/cases/wi-359568.md'));
        expect(commitCmd, contains('.copilot-memory/index.json'));

        expect(executed.any((c) => c.first == 'push'), isTrue);
      },
    );

    test(
      'syncMemoryToGit informa commit local cuando falla git push',
      () async {
        final res = await CopilotMemoryService.instance.syncMemoryToGit(
          operationsProjectPath: tempProject.path,
          workItemId: 359568,
          gitRunner: (args, {required workingDirectory, environment}) async {
            if (args.first == 'rev-parse' &&
                args.contains('--is-inside-work-tree')) {
              return ProcessResult(0, 0, 'true\n', '');
            }
            if (args.first == 'rev-parse' && args.contains('--abbrev-ref')) {
              return ProcessResult(0, 0, 'main\n', '');
            }
            if (args.first == 'diff') {
              return ProcessResult(0, 1, '', '');
            }
            if (args.first == 'push') {
              return ProcessResult(0, 1, '', 'rejected: non-fast-forward');
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        expect(res.attempted, isTrue);
        expect(res.committed, isTrue);
        expect(res.pushed, isFalse);
        expect(res.isError, isTrue);
        expect(res.message, contains('non-fast-forward'));
      },
    );

    test(
      'extrae pistas relevantes desde graphify-out/GRAPH_REPORT.md',
      () async {
        final graphDir = Directory(
          '${tempProject.path}${Platform.pathSeparator}graphify-out',
        );
        graphDir.createSync(recursive: true);
        await File(
          '${graphDir.path}${Platform.pathSeparator}GRAPH_REPORT.md',
        ).writeAsString(
          '# Graph Report\n'
          '## Community Hubs\n'
          '- PKG_PRIMA_AUTO y cálculo de emisión\n'
          '- schema_browser_modal.dart\n'
          '- transfer_diff_page.dart\n',
        );

        final retrieval = await CopilotMemoryService.instance
            .retrieveRelevantContext(
              currentWorkItemId: 6001,
              queryText: 'Revisar PKG_PRIMA_AUTO en cálculo de emisión',
              operationsProjectPath: tempProject.path,
            );

        expect(retrieval.graphHints, isNotEmpty);
        expect(retrieval.graphHints.first, contains('PKG_PRIMA_AUTO'));
      },
    );
  });

  group('CopilotCliService session resume', () {
    test(
      'captura sessionId desde session.start y pasa --resume en runPrompt',
      () async {
        final parser = CopilotCliEventParser();
        parser.processStdoutLine(
          jsonEncode(<String, dynamic>{
            'type': 'session.start',
            'data': <String, dynamic>{
              'sessionId': 'sess-abc-123',
              'copilotVersion': '1.0.0',
            },
          }),
        );
        expect(parser.sessionId, 'sess-abc-123');

        List<String>? capturedArgs;
        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs = arguments;
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'Respuesta rápida en sesión reanudada.',
            stderr: '',
          );
        });

        final result = await service.runPrompt(
          prompt: '¿Qué archivo debo modificar?',
          config: const CopilotConfig(cliPath: 'copilot'),
          resumeSessionId: 'sess-abc-123',
        );

        expect(capturedArgs, isNotNull);
        final idx = capturedArgs!.indexOf('--resume');
        expect(idx, greaterThanOrEqualTo(0));
        expect(capturedArgs![idx + 1], 'sess-abc-123');
        expect(result.sessionId, 'sess-abc-123');
      },
    );

    test(
      'marca isSessionError cuando Copilot CLI responde SessionInUseError',
      () async {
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
            stderr:
                "Error: Session '7e13ee2c-218c-40f6-89e0-028e60bbdfb6' was found but could not be loaded.\n"
                'SessionInUseError: Session 7e13ee2c-218c-40f6-89e0-028e60bbdfb6 is in use by another Copilot process.',
          );
        });

        await expectLater(
          () => service.runPrompt(
            prompt: 'Siguiente pregunta',
            config: const CopilotConfig(cliPath: 'copilot'),
            resumeSessionId: '7e13ee2c-218c-40f6-89e0-028e60bbdfb6',
          ),
          throwsA(
            isA<CopilotCliException>().having(
              (e) => e.isSessionError,
              'isSessionError',
              isTrue,
            ),
          ),
        );
      },
    );

    test(
      'envía comandos slash con memoria extensa (hasta 4000 chars) directo en -p sin archivo temporal',
      () async {
        List<String>? capturedArgs;
        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs = List<String>.from(arguments);
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'OK sin archivo temporal',
            stderr: '',
          );
        });

        final bigMemory = 'Memoria: ${'SIRWEB_BUSCA_POLIZA ' * 120}';
        final slashPrompt =
            WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
              '/find -az:wi 17326',
              databaseEnv: 'QA',
              memorySection: bigMemory,
            );

        await service.runPrompt(
          prompt: slashPrompt,
          config: const CopilotConfig(cliPath: 'copilot'),
        );

        expect(capturedArgs, isNotNull);
        final pIdx = capturedArgs!.indexOf('-p');
        expect(pIdx, greaterThanOrEqualTo(0));
        final pVal = capturedArgs![pIdx + 1];
        expect(pVal, startsWith('/find -az:wi 17326'));
        expect(pVal, contains('copilot-ask-question'));
        expect(pVal, contains('"QA"'));
        expect(pVal, isNot(contains('.copilot_prompt_')));
      },
    );
  });

  group('CopilotMemoryService — memoria por objeto, pre-contexto local y git pull', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('copilot_mem_obj_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'genera fichas en .copilot-memory/objects/ y pre-localiza archivos locales del proyecto',
      () async {
        final svc = CopilotMemoryService.instance;
        final sqlFile = File(
          '${tempDir.path}${Platform.pathSeparator}packages${Platform.pathSeparator}SIRWEB_BUSCA_POLIZA.sql',
        )..createSync(recursive: true);
        sqlFile.writeAsStringSync('-- stub');

        final saved = await svc.saveCase(
          workItemId: 501,
          title: 'Ajuste en SIRWEB.BUSCA_POLIZA por prima',
          summary:
              'Se corrigió el cálculo en SIRWEB_BUSCA_POLIZA y PKG_EMISION_AUTOS.',
          operationsProjectPath: tempDir.path,
        );

        expect(saved.objects, contains('SIRWEB_BUSCA_POLIZA'));
        expect(saved.objects, contains('PKG_EMISION_AUTOS'));

        final objFile = File(
          '${tempDir.path}${Platform.pathSeparator}.copilot-memory'
          '${Platform.pathSeparator}objects${Platform.pathSeparator}SIRWEB_BUSCA_POLIZA.md',
        );
        expect(objFile.existsSync(), isTrue);

        final retrieval = await svc.retrieveRelevantContext(
          currentWorkItemId: 502,
          queryText: 'Error en SIRWEB_BUSCA_POLIZA al cotizar',
          operationsProjectPath: tempDir.path,
        );

        expect(retrieval.objectHints, isNotEmpty);
        expect(
          retrieval.localFileHints,
          contains('packages/SIRWEB_BUSCA_POLIZA.sql'),
        );
        final compact = retrieval.toCompactSlashHint();
        expect(compact, contains('Objetos conocidos:'));
        expect(compact, contains('packages/SIRWEB_BUSCA_POLIZA.sql'));
      },
    );

    test(
      'pullMemoryFromGit ejecuta git pull --ff-only en repositorios válidos',
      () async {
        final calls = <List<String>>[];
        final ok = await CopilotMemoryService.instance.pullMemoryFromGit(
          operationsProjectPath: tempDir.path,
          force: true,
          gitRunner: (args, {required workingDirectory, environment}) async {
            calls.add(args);
            if (args.first == 'rev-parse') {
              return ProcessResult(0, 0, 'true\n', '');
            }
            return ProcessResult(0, 0, '', '');
          },
        );

        expect(ok, isTrue);
        expect(
          calls.any((c) => c.first == 'pull' && c.contains('--ff-only')),
          isTrue,
        );
      },
    );

    test(
      'buildSlashCommandPrompt no hardcodea campos de /find, respeta opciones del skill y aplica prioridad SirWeb MCP',
      () {
        final prompt = WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
          '/find -az:wi 17326',
          databaseEnv: 'Demo',
          prioritizeSirwebMcp: true,
        );
        expect(prompt, startsWith('/find -az:wi 17326'));
        expect(prompt, contains('Demo'));
        expect(prompt, contains('TODAS las opciones'));
        expect(
          prompt,
          isNot(contains('FORMULARIO INTERACTIVO OBLIGATORIO DE /find')),
        );
        expect(prompt, isNot(contains('"QA", "DESA" y "Replica"')));
        expect(prompt, contains('Sirweb-MCP-Server'));
        expect(prompt, contains('NO invoques sqlcl-mcp-server'));
        expect(CopilotConfig.databaseEnvOptions, contains('Demo'));
      },
    );

    test(
      'OperationsProjectService recarga automáticamente skills modificados en disco vía watcher',
      () async {
        final dir = await Directory.systemTemp.createTemp('ops_proj_watch_');
        addTearDown(() async {
          await OperationsProjectService.instance.stopWatching();
          CopilotConfigService.instance.setOperationsProject(null);
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });

        final skillDir = Directory(
          '${dir.path}${Platform.pathSeparator}.github${Platform.pathSeparator}skills${Platform.pathSeparator}find',
        );
        await skillDir.create(recursive: true);
        final skillFile = File(
          '${skillDir.path}${Platform.pathSeparator}SKILL.md',
        );
        await skillFile.writeAsString(
          '---\nname: find\ndescription: Skill inicial\n---\nOpciones: QA, DESA\n',
        );

        final initial = await OperationsProjectService.instance.loadProject(
          dir.path,
          updateSharedState: true,
          enableWatch: true,
        );
        expect(initial.skills.length, 1);
        expect(initial.skills.first.content, contains('QA, DESA'));

        // Dar margen breve al watcher para suscribirse y modificar el archivo
        await Future<void>.delayed(const Duration(milliseconds: 120));
        await skillFile.writeAsString(
          '---\nname: find\ndescription: Skill actualizado\n---\nOpciones: QA, DESA, Demo, Replica\n',
        );

        // Esperar al debounce del watcher (máx 2s)
        var updated = false;
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          final current = CopilotConfigService.instance.operationsProject.value;
          if (current != null &&
              current.skills.isNotEmpty &&
              current.skills.first.content.contains('Demo')) {
            updated = true;
            break;
          }
        }
        expect(updated, isTrue);
      },
    );

    test(
      'runPrompt pasa --agent, --additional-mcp-config y --disable-mcp-server para forzar Sirweb MCP',
      () async {
        List<String>? capturedArgs;
        final service = CopilotCliService.forTesting((
          executable,
          arguments, {
          stdinText,
          workingDirectory,
          required timeout,
          cancelToken,
        }) async {
          capturedArgs = List<String>.from(arguments);
          return const CopilotProcessOutput(
            exitCode: 0,
            stdout: 'OK con Sirweb MCP prioritario',
            stderr: '',
          );
        });

        final diagnostics = McpDiagnosticsSnapshot(
          servers: <McpServerStatus>[
            const McpServerStatus(
              requiredId: RequiredMcpId.sirweb,
              serverKey: 'Sirweb-MCP-Server',
              displayName: 'Sirweb-MCP-Server',
              shortLabel: 'SirWeb',
              installed: true,
              enabled: true,
              sourceFile: r'C:\repo\.vscode\mcp.json',
              rawConfig: <String, dynamic>{
                'type': 'http',
                'url': 'http://localhost:5050/mcp',
              },
            ),
            const McpServerStatus(
              requiredId: RequiredMcpId.oracleSqlcl,
              serverKey: 'sqlcl-mcp-server',
              displayName: 'Oracle SQLcl MCP',
              shortLabel: 'Oracle',
              installed: true,
              enabled: true,
              sourceFile: r'C:\Users\me\.copilot\mcp-config.json',
              rawConfig: <String, dynamic>{'command': 'sql'},
            ),
          ],
          checkedFiles: const <String>[],
          checkedAt: DateTime(2026),
        );

        await service.runPrompt(
          prompt: '/find -az:wi 17326',
          config: const CopilotConfig(cliPath: 'copilot'),
          useOperationsContext: true,
          mcpDiagnostics: diagnostics,
          agentName: 'sirweb-orchestrator',
          extraDisabledMcpServers: const <String>['sqlcl-mcp-server'],
        );

        expect(capturedArgs, isNotNull);
        final args = capturedArgs!;
        final agentIdx = args.indexOf('--agent');
        expect(agentIdx, greaterThanOrEqualTo(0));
        expect(args[agentIdx + 1], 'sirweb-orchestrator');

        final disableIdx = args.indexOf('--disable-mcp-server');
        expect(disableIdx, greaterThanOrEqualTo(0));
        expect(args[disableIdx + 1], 'sqlcl-mcp-server');

        final denyIdx = args.indexOf('--deny-tool');
        expect(denyIdx, greaterThanOrEqualTo(0));
        expect(args[denyIdx + 1], 'sqlcl-mcp-server');

        final mcpCfgIdx = args.indexOf('--additional-mcp-config');
        expect(mcpCfgIdx, greaterThanOrEqualTo(0));
        final decoded = jsonDecode(args[mcpCfgIdx + 1]) as Map<String, dynamic>;
        final servers = decoded['mcpServers'] as Map<String, dynamic>;
        expect(servers.containsKey('Sirweb-MCP-Server'), isTrue);
        // El que ya venía de ~/.copilot/mcp-config.json no necesita re-inyectarse.
        expect(servers.containsKey('sqlcl-mcp-server'), isFalse);
      },
    );
  });
}

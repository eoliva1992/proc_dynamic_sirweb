import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/operations_project_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/mcp_diagnostics_service.dart';
import 'package:proc_dynamic_sirweb/services/operations_project_service.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/operations_mcp_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('OperationsProjectService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ops_proj_test_');
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConfigService.instance.resetInMemoryState();
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'carga orquestador, agentes e instrucciones desde .github/ con frontmatter',
      () async {
        final githubDir = Directory('${tempDir.path}/.github');
        final agentsDir = Directory('${githubDir.path}/agents');
        final instDir = Directory('${githubDir.path}/instructions');
        await agentsDir.create(recursive: true);
        await instDir.create(recursive: true);

        await File('${githubDir.path}/copilot-instructions.md').writeAsString(
          '# Instrucciones generales\nSiempre validar el ambiente.',
        );
        await File('${instDir.path}/oracle.instructions.md').writeAsString(
          '---\nname: Reglas Oracle\ndescription: Estándares SQL\n---\nNo ejecutar DDL en Prod.',
        );
        await File('${agentsDir.path}/orquestador.agent.md').writeAsString(
          '---\nname: Orquestador Operaciones\ndescription: Coordina agentes\ntools:\n  - mcp_azure_devops__wit_work_item\n  - mcp_sirweb_mcp_se_buscar_dato\n---\nEres el orquestador principal.',
        );
        await File('${agentsDir.path}/oracle-dba.agent.md').writeAsString(
          '---\nname: DBA Oracle\ndescription: Revisa scripts\ntools: [sql_run, schema_information]\n---\nAnaliza planes de ejecución.',
        );

        final snap = await OperationsProjectService.instance.loadProject(
          tempDir.path,
          updateSharedState: false,
        );

        expect(snap.exists, isTrue);
        expect(snap.orchestrator, isNotNull);
        expect(snap.orchestrator!.name, 'Orquestador Operaciones');
        expect(snap.orchestrator!.kind, OperationsAssetKind.orchestrator);
        expect(
          snap.orchestrator!.declaredTools,
          containsAll(<String>[
            'mcp_azure_devops__wit_work_item',
            'mcp_sirweb_mcp_se_buscar_dato',
          ]),
        );

        expect(snap.agents, hasLength(1));
        expect(snap.agents.first.name, 'DBA Oracle');
        expect(
          snap.agents.first.declaredTools,
          containsAll(<String>['sql_run', 'schema_information']),
        );

        expect(snap.instructions, hasLength(2));
        expect(snap.totalCount, 4);
      },
    );

    test('reporta advertencia cuando la carpeta no existe', () async {
      final snap = await OperationsProjectService.instance.loadProject(
        '${tempDir.path}/no_existe_12345',
        updateSharedState: false,
      );
      expect(snap.exists, isFalse);
      expect(snap.warnings, isNotEmpty);
    });

    test(
      'escanea skills en .github/skills/ y .agents/skills/ y refleja ediciones en disco al recargar',
      () async {
        final ghSkillDir = Directory('${tempDir.path}/.github/skills/pase-qa');
        final agentsSkillDir = Directory(
          '${tempDir.path}/.agents/skills/oracle-tune',
        );
        final agentsDir = Directory('${tempDir.path}/.github/agents');
        await ghSkillDir.create(recursive: true);
        await agentsSkillDir.create(recursive: true);
        await agentsDir.create(recursive: true);

        await File('${ghSkillDir.path}/SKILL.md').writeAsString(
          '---\nname: Checklist Pase QA\ndescription: Valida requisitos de pase\n---\nPaso 1: Revisar ticket.',
        );
        await File('${agentsSkillDir.path}/SKILL.md').writeAsString(
          '---\ndescription: Optimiza consultas Oracle\n---\nRevisar plan de ejecución.',
        );
        final agentFile = File('${agentsDir.path}/orquestador.agent.md');
        await agentFile.writeAsString(
          '---\nname: Orquestador Operaciones\n---\nVersión inicial v1.',
        );

        final first = await OperationsProjectService.instance.loadProject(
          tempDir.path,
          updateSharedState: true,
        );

        expect(first.exists, isTrue);
        expect(first.skills, hasLength(2));
        expect(
          first.skills.map((s) => s.name),
          containsAll(<String>['Checklist Pase QA', 'oracle tune']),
        );
        expect(
          first.skills.every((s) => s.kind == OperationsAssetKind.skill),
          isTrue,
        );
        expect(first.skills.every((s) => s.lastModified != null), isTrue);
        expect(first.orchestrator!.content, contains('Versión inicial v1.'));

        // Editar el agente en disco y recargar: debe asumir inmediatamente la versión v2.
        await agentFile.writeAsString(
          '---\nname: Orquestador Operaciones\n---\nVersión actualizada v2.',
        );
        final reloaded = await OperationsProjectService.instance.loadProject(
          tempDir.path,
          updateSharedState: true,
        );
        expect(
          reloaded.orchestrator!.content,
          contains('Versión actualizada v2.'),
        );
        expect(
          CopilotConfigService
              .instance
              .operationsProject
              .value
              ?.orchestrator
              ?.content,
          contains('Versión actualizada v2.'),
        );
      },
    );

    test(
      'computeAssetsSignature coincide con snapshot.assetsSignature y cambia al editar un skill',
      () async {
        final skillDir = Directory('${tempDir.path}/.github/skills/mi-skill');
        await skillDir.create(recursive: true);
        final skillFile = File('${skillDir.path}/SKILL.md');
        await skillFile.writeAsString('---\nname: Mi Skill\n---\nRegla v1.');

        final snap1 = await OperationsProjectService.instance.loadProject(
          tempDir.path,
          updateSharedState: false,
        );
        final sig1 = await OperationsProjectService.instance
            .computeAssetsSignature(tempDir.path);
        expect(sig1, snap1.assetsSignature);
        expect(sig1, isNotEmpty);

        // Simular edición posterior (avanzar lastModified explícitamente)
        final futureTime = DateTime.now().add(const Duration(seconds: 5));
        await skillFile.writeAsString('---\nname: Mi Skill\n---\nRegla v2.');
        await skillFile.setLastModified(futureTime);

        final sig2 = await OperationsProjectService.instance
            .computeAssetsSignature(tempDir.path);
        expect(sig2, isNot(equals(sig1)));

        final snap2 = await OperationsProjectService.instance.loadProject(
          tempDir.path,
          updateSharedState: false,
        );
        expect(sig2, snap2.assetsSignature);
      },
    );
  });

  group('McpDiagnosticsService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('mcp_diag_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('parsea JSONC con comentarios y comas finales', () {
      const raw = '''
      {
        // comentario de linea
        "servers": {
          "azure-devops": {
            "type": "stdio",
            "command": "npx",
            "args": ["-y", "@azure-devops/mcp",],
          },
          /* bloque */
          "Sirweb-MCP-Server": {
            "type": "http",
            "url": "http://localhost:5050/mcp",
          },
        },
      }
      ''';
      final parsed = McpDiagnosticsService.parseMcpConfigJson(raw);
      expect(
        parsed.keys,
        containsAll(<String>['azure-devops', 'Sirweb-MCP-Server']),
      );
      expect(parsed['Sirweb-MCP-Server']!['url'], 'http://localhost:5050/mcp');
    });

    test(
      'detecta los 3 MCP requeridos, faltantes y aplica estado de herramientas deshabilitadas',
      () async {
        final vscodeDir = Directory('${tempDir.path}/.vscode');
        await vscodeDir.create(recursive: true);
        final mcpFile = File('${vscodeDir.path}/mcp.json');
        await mcpFile.writeAsString('''
        {
          "servers": {
            "azure-devops": { "type": "stdio", "command": "npx" },
            "Sirweb-MCP-Server": { "type": "http", "url": "http://localhost:5050/mcp" },
            "custom-extra": { "type": "stdio", "command": "node", "tools": ["ping"] }
          }
        }
        ''');

        const cfg = CopilotConfig(
          mcpServerEnabled: <String, bool>{'Sirweb-MCP-Server': false},
          disabledMcpTools: <String, List<String>>{
            'azure-devops': <String>['wit_work_item_write'],
          },
        );

        final snap = await McpDiagnosticsService.instance.inspect(
          projectPath: tempDir.path,
          config: cfg,
          overrideConfigPaths: <String>[mcpFile.path],
          updateSharedState: false,
        );

        expect(snap.installedRequiredCount, 2);
        expect(snap.allRequiredInstalled, isFalse);
        expect(snap.missingRequired, hasLength(1));
        expect(
          snap.missingRequired.first.requiredId,
          RequiredMcpId.oracleSqlcl,
        );

        final ado = snap.byRequiredId(RequiredMcpId.azureDevOps)!;
        expect(ado.installed, isTrue);
        expect(ado.enabled, isTrue);
        expect(ado.isToolEnabled('wit_work_item_write'), isFalse);
        expect(ado.isToolEnabled('wit_work_item'), isTrue);

        final sirweb = snap.byRequiredId(RequiredMcpId.sirweb)!;
        expect(sirweb.installed, isTrue);
        expect(sirweb.enabled, isFalse);
        expect(sirweb.isActive, isFalse);

        expect(snap.extraServers, hasLength(1));
        expect(snap.extraServers.first.serverKey, 'custom-extra');
      },
    );

    test(
      'genera prompt y guía de instalación estática para MCPs faltantes',
      () {
        final snap = McpDiagnosticsSnapshot(
          checkedAt: DateTime(2026),
          checkedFiles: const <String>[],
          servers: <McpServerStatus>[
            McpServerStatus(
              requiredId: RequiredMcpId.oracleSqlcl,
              serverKey: RequiredMcpId.oracleSqlcl.canonicalKey,
              displayName: RequiredMcpId.oracleSqlcl.displayName,
              shortLabel: RequiredMcpId.oracleSqlcl.shortLabel,
              installed: false,
            ),
          ],
        );
        final prompt = McpDiagnosticsService.buildAiInstallGuidePrompt(
          snap,
          projectPath: r'C:\Ops',
        );
        expect(prompt, contains('Oracle SQLcl MCP'));
        expect(prompt, contains(r'C:\Ops'));

        final fallback = McpDiagnosticsService.buildStaticInstallFallbackGuide(
          snap.missingRequired,
        );
        expect(fallback, contains('sqlcl-mcp-server'));
        expect(fallback, contains(r'.vscode\mcp.json'));
      },
    );
  });

  group('CopilotConfigService & CopilotCliService MCP flags', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConfigService.instance.resetInMemoryState();
    });

    test(
      'persiste proyecto de operaciones, agente y herramientas deshabilitadas',
      () async {
        const cfg = CopilotConfig(
          operationsProjectPath: r'C:\Proyectos\ops',
          selectedAgentId: 'agents/orquestador.agent.md',
          enableMcpServers: true,
          mcpServerEnabled: <String, bool>{'sqlcl-mcp-server': false},
          disabledMcpTools: <String, List<String>>{
            'azure-devops': <String>['wit_work_item_write', 'repo_file_write'],
          },
        );

        await CopilotConfigService.instance.saveConfig(cfg);
        CopilotConfigService.instance.resetInMemoryState();

        final loaded = await CopilotConfigService.instance.loadConfig(
          forceReload: true,
        );
        expect(loaded.operationsProjectPath, r'C:\Proyectos\ops');
        expect(loaded.selectedAgentId, 'agents/orquestador.agent.md');
        expect(loaded.enableMcpServers, isTrue);
        expect(loaded.isMcpServerEnabled('sqlcl-mcp-server'), isFalse);
        expect(
          loaded.disabledToolsForServer('azure-devops'),
          containsAll(<String>['wit_work_item_write', 'repo_file_write']),
        );
      },
    );

    test(
      'buildMcpDenyToolFlags genera --deny-tool por servidor y por herramienta',
      () {
        const cfg = CopilotConfig(
          mcpServerEnabled: <String, bool>{'sqlcl-mcp-server': false},
          disabledMcpTools: <String, List<String>>{
            'azure-devops': <String>['wit_work_item_write'],
            'sqlcl-mcp-server': <String>['sql_run'],
          },
        );

        final flags = CopilotCliService.buildMcpDenyToolFlags(config: cfg);
        expect(
          flags,
          containsAllInOrder(<String>['--deny-tool', 'sqlcl-mcp-server']),
        );
        expect(
          flags,
          containsAllInOrder(<String>[
            '--deny-tool',
            'azure-devops(wit_work_item_write)',
          ]),
        );
        // Si el servidor entero está deshabilitado, no duplica herramientas individuales.
        expect(flags, isNot(contains('sqlcl-mcp-server(sql_run)')));
      },
    );
  });

  group('UI Widgets: McpStatusIndicatorsRow & OperationsProjectAndMcpPanel', () {
    testWidgets(
      'McpStatusIndicatorsRow renderiza los 3 indicadores requeridos',
      (tester) async {
        final snap = McpDiagnosticsSnapshot(
          checkedAt: DateTime(2026),
          checkedFiles: const <String>[],
          servers: <McpServerStatus>[
            const McpServerStatus(
              requiredId: RequiredMcpId.azureDevOps,
              serverKey: 'azure-devops',
              displayName: 'Azure DevOps MCP',
              shortLabel: 'ADO',
              installed: true,
              enabled: true,
              availableTools: <String>['wit_work_item'],
            ),
            const McpServerStatus(
              requiredId: RequiredMcpId.sirweb,
              serverKey: 'Sirweb-MCP-Server',
              displayName: 'Sirweb-MCP-Server',
              shortLabel: 'SirWeb',
              installed: true,
              enabled: false,
              availableTools: <String>['buscar_dato'],
            ),
            const McpServerStatus(
              requiredId: RequiredMcpId.oracleSqlcl,
              serverKey: 'sqlcl-mcp-server',
              displayName: 'Oracle SQLcl MCP',
              shortLabel: 'Oracle',
              installed: false,
            ),
          ],
        );

        var tapped = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: McpStatusIndicatorsRow(
                snapshot: snap,
                onTapConfigure: () => tapped = true,
              ),
            ),
          ),
        );

        expect(find.text('ADO'), findsOneWidget);
        expect(find.text('SirWeb'), findsOneWidget);
        expect(find.text('Oracle'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('mcp_indicator_oracleSqlcl')),
        );
        expect(tapped, isTrue);
      },
    );

    testWidgets(
      'OperationsProjectAndMcpPanel permite alternar servidor, herramientas y solicitar guía con IA',
      (tester) async {
        final ctrl = TextEditingController(text: r'C:\Ops');
        addTearDown(ctrl.dispose);

        String? toggledServer;
        String? toggledTool;
        bool? toggledToolState;
        var aiGuideRequested = false;

        final snap = McpDiagnosticsSnapshot(
          checkedAt: DateTime(2026),
          checkedFiles: const <String>[],
          servers: const <McpServerStatus>[
            McpServerStatus(
              requiredId: RequiredMcpId.azureDevOps,
              serverKey: 'azure-devops',
              displayName: 'Azure DevOps MCP',
              shortLabel: 'ADO',
              installed: true,
              enabled: true,
              availableTools: <String>['wit_work_item', 'wit_work_item_write'],
            ),
            McpServerStatus(
              requiredId: RequiredMcpId.sirweb,
              serverKey: 'Sirweb-MCP-Server',
              displayName: 'Sirweb-MCP-Server',
              shortLabel: 'SirWeb',
              installed: false,
            ),
            McpServerStatus(
              requiredId: RequiredMcpId.oracleSqlcl,
              serverKey: 'sqlcl-mcp-server',
              displayName: 'Oracle SQLcl MCP',
              shortLabel: 'Oracle',
              installed: false,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: OperationsProjectAndMcpPanel(
                  projectPathCtrl: ctrl,
                  projectSnapshot: null,
                  loadingProject: false,
                  selectedAgentId: '',
                  onSelectedAgentChanged: (_) {},
                  onPickProjectFolder: () {},
                  onReloadProject: () {},
                  enableMcpServers: true,
                  onEnableMcpServersChanged: (_) {},
                  mcpSnapshot: snap,
                  loadingMcp: false,
                  onRevalidateMcps: () {},
                  onToggleMcpServer: (k, v) => toggledServer = '$k:$v',
                  onToggleMcpTool: (k, t, v) {
                    toggledTool = '$k/$t';
                    toggledToolState = v;
                  },
                  onToggleAllMcpTools: (_, _, _) {},
                  generatingGuide: false,
                  installGuideMarkdown: null,
                  installGuideError: null,
                  onGenerateAiInstallGuide: () => aiGuideRequested = true,
                  onShowQuickInstallGuide: () {},
                  onDismissInstallGuide: () {},
                ),
              ),
            ),
          ),
        );

        // Expande herramientas de Azure DevOps y deshabilita una herramienta.
        await tester.tap(
          find.byKey(const ValueKey('mcp_tools_expand_azure-devops')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(
            const ValueKey('mcp_tool_azure-devops_wit_work_item_write'),
          ),
        );
        expect(toggledTool, 'azure-devops/wit_work_item_write');
        expect(toggledToolState, isFalse);

        // Alterna el switch del servidor.
        await tester.tap(
          find.byKey(const ValueKey('mcp_server_switch_azure-devops')),
        );
        expect(toggledServer, 'azure-devops:false');

        // Pulsa "Generar guía de instalación con IA" en el banner de faltantes.
        final aiBtn = find.byKey(const ValueKey('copilot_mcp_ai_guide_btn'));
        await tester.ensureVisible(aiBtn);
        await tester.tap(aiBtn);
        expect(aiGuideRequested, isTrue);
      },
    );

    testWidgets(
      'OperationsProjectAndMcpPanel muestra skills detectados y abre vista previa al hacer clic',
      (tester) async {
        final ctrl = TextEditingController(text: r'C:\Ops');
        addTearDown(ctrl.dispose);

        final projectSnap = OperationsProjectSnapshot(
          rootPath: r'C:\Ops',
          exists: true,
          loadedAt: DateTime(2026, 4, 1, 14, 30, 5),
          skills: <OperationsAsset>[
            OperationsAsset(
              id: 'skill:.github/skills/pase-qa/SKILL.md',
              name: 'Checklist Pase QA',
              description: 'Valida prerrequisitos de pase',
              relativePath: '.github/skills/pase-qa/SKILL.md',
              fullPath: r'C:\Ops\.github\skills\pase-qa\SKILL.md',
              kind: OperationsAssetKind.skill,
              content: 'Contenido detallado del skill de pase QA.',
              lastModified: DateTime(2026, 4, 1, 14, 25, 0),
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: OperationsProjectAndMcpPanel(
                  projectPathCtrl: ctrl,
                  projectSnapshot: projectSnap,
                  loadingProject: false,
                  selectedAgentId: '',
                  onSelectedAgentChanged: (_) {},
                  onPickProjectFolder: () {},
                  onReloadProject: () {},
                  enableMcpServers: true,
                  onEnableMcpServersChanged: (_) {},
                  mcpSnapshot: null,
                  loadingMcp: false,
                  onRevalidateMcps: () {},
                  onToggleMcpServer: (_, _) {},
                  onToggleMcpTool: (_, _, _) {},
                  onToggleAllMcpTools: (_, _, _) {},
                  generatingGuide: false,
                  installGuideMarkdown: null,
                  installGuideError: null,
                  onGenerateAiInstallGuide: () {},
                  onShowQuickInstallGuide: () {},
                  onDismissInstallGuide: () {},
                ),
              ),
            ),
          ),
        );

        expect(find.text('1 skill(s)'), findsOneWidget);
        expect(find.text('Skills detectados (1)'), findsOneWidget);
        expect(find.text('Checklist Pase QA'), findsOneWidget);
        expect(find.text('Actualizado 14:30:05'), findsOneWidget);

        await tester.tap(find.text('Checklist Pase QA'));
        await tester.pumpAndSettle();

        expect(find.text('Skill: Checklist Pase QA'), findsOneWidget);
        expect(
          find.textContaining('Contenido detallado del skill de pase QA.'),
          findsOneWidget,
        );
      },
    );
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/models/operations_project_models.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/mcp_diagnostics_service.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/operations_mcp_panel.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    CopilotConfigService.instance.resetInMemoryState();
    CopilotCliService.setInstanceForTesting(null);
    CopilotCliService.setModelsFetcherForTesting(null);
    McpDiagnosticsService.setLiveToolsDiscovererForTesting(null);
  });

  tearDown(() {
    CopilotCliService.setInstanceForTesting(null);
    CopilotCliService.setModelsFetcherForTesting(null);
    McpDiagnosticsService.setLiveToolsDiscovererForTesting(null);
  });

  group('McpDiagnosticsService — descubrimiento en vivo (tools/list)', () {
    test('parseToolsListResponseBody soporta JSON-RPC directo y SSE data:', () {
      final jsonBody = jsonEncode({
        'jsonrpc': '2.0',
        'id': 2,
        'result': {
          'tools': [
            {'name': 'ejecutar_consulta_sql'},
            {'name': 'listar_procedimientos'},
            {'name': 'buscar_dato'},
          ],
        },
      });
      expect(McpDiagnosticsService.parseToolsListResponseBody(jsonBody), [
        'buscar_dato',
        'ejecutar_consulta_sql',
        'listar_procedimientos',
      ]);

      final sseBody = '''
event: message
data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"consultar_ticket_despliegue"},{"name":"compilar_procedimiento"}]}}

''';
      expect(McpDiagnosticsService.parseToolsListResponseBody(sseBody), [
        'compilar_procedimiento',
        'consultar_ticket_despliegue',
      ]);
    });

    test(
      'inspect() fusiona tools reales descubiertos para Sirweb-MCP-Server con defaultTools y respeta disabledTools',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'mcp_diag_live_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final cfgFile = File(
          '${tempDir.path}${Platform.pathSeparator}mcp.json',
        );
        await cfgFile.writeAsString(
          jsonEncode({
            'mcpServers': {
              'Sirweb-MCP-Server': {
                'type': 'http',
                'url': 'http://localhost:5055/mcp',
              },
            },
          }),
        );

        McpDiagnosticsService.setLiveToolsDiscovererForTesting((
          serverKey,
          rawConfig, {
          required timeout,
        }) async {
          if (serverKey == 'Sirweb-MCP-Server') {
            return const <String>[
              'obtener_historial_procedimiento',
              'comparar_procedimientos_ambientes',
              'buscar_dato',
            ];
          }
          return const <String>[];
        });

        const cfg = CopilotConfig(
          disabledMcpTools: <String, List<String>>{
            'Sirweb-MCP-Server': <String>['comparar_procedimientos_ambientes'],
          },
        );

        final snapshot = await McpDiagnosticsService.instance.inspect(
          config: cfg,
          overrideConfigPaths: <String>[cfgFile.path],
          updateSharedState: false,
          discoverLiveTools: true,
        );

        final sirweb = snapshot.servers.firstWhere(
          (s) => s.requiredId == RequiredMcpId.sirweb,
        );
        expect(sirweb.installed, isTrue);
        expect(
          sirweb.availableTools,
          containsAll(<String>[
            'buscar_dato',
            'obtener_historial_procedimiento',
            'comparar_procedimientos_ambientes',
          ]),
        );
        expect(sirweb.isToolEnabled('obtener_historial_procedimiento'), isTrue);
        expect(
          sirweb.isToolEnabled('comparar_procedimientos_ambientes'),
          isFalse,
        );
      },
    );

    test(
      'discoverServerTools realiza handshake Streamable HTTP (initialize + tools/list) sobre un HttpServer local',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));

        server.listen((req) async {
          final body = await utf8.decoder.bind(req).join();
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          final method = decoded['method']?.toString();

          if (method == 'initialize') {
            req.response.headers.set('Mcp-Session-Id', 'sess-123');
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': decoded['id'],
                'result': {'protocolVersion': '2025-03-26'},
              }),
            );
          } else if (method == 'notifications/initialized') {
            req.response.statusCode = HttpStatus.accepted;
          } else if (method == 'tools/list') {
            expect(req.headers.value('mcp-session-id'), 'sess-123');
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': decoded['id'],
                'result': {
                  'tools': [
                    {'name': 'tool_alpha'},
                    {'name': 'tool_beta'},
                  ],
                },
              }),
            );
          }
          await req.response.close();
        });

        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);
        final tools = await McpDiagnosticsService.discoverServerTools({
          'type': 'http',
          'url': 'http://127.0.0.1:${server.port}/mcp',
        });

        expect(tools, ['tool_alpha', 'tool_beta']);
      },
    );
  });

  group(
    'CopilotCliService — detección de autenticación sin falso Sin autenticar',
    () {
      test(
        'fetchAvailableModels con modelos válidos promueve status.authenticated a true y detectAndVerifyStatus(testPrompt: false) lo conserva',
        () async {
          final fakeCli = CopilotCliService.forTesting((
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
                stdout: 'copilot 1.0.2',
                stderr: '',
              );
            }
            if (executable == 'gh') {
              return const CopilotProcessOutput(
                exitCode: 0,
                stdout: 'Logged in to github.com account eoliva',
                stderr: '',
              );
            }
            return const CopilotProcessOutput(
              exitCode: 0,
              stdout: '',
              stderr: '',
            );
          });
          CopilotCliService.setInstanceForTesting(fakeCli);
          CopilotCliService.setModelsFetcherForTesting(({
            overrideCliPath,
            timeout = const Duration(seconds: 12),
          }) async {
            return const <CopilotModelInfo>[
              CopilotModelInfo(
                id: 'gemini-4-neon',
                name: 'Gemini 4 Neon',
                usageMultiplier: '1x',
              ),
            ];
          });

          // 1) Primera verificación sin testPrompt (antes de cargar modelos):
          final initial = await fakeCli.detectAndVerifyStatus(
            testPrompt: false,
            forceRefresh: true,
          );
          expect(initial.installed, isTrue);
          expect(initial.authenticated, isFalse);

          // 2) Al cargar modelos por ACP, debe promover status a authenticated: true
          final models = await fakeCli.fetchAvailableModels(forceRefresh: true);
          expect(models, hasLength(1));
          expect(
            CopilotConfigService.instance.status.value?.authenticated,
            isTrue,
          );
          expect(
            CopilotConfigService.instance.status.value?.shortLabel,
            startsWith('Enlazado'),
          );

          // 3) Una nueva llamada con testPrompt: false conserva authenticated: true
          final after = await fakeCli.detectAndVerifyStatus(
            testPrompt: false,
            forceRefresh: true,
          );
          expect(after.authenticated, isTrue);
          expect(after.shortLabel, startsWith('Enlazado'));
        },
      );
    },
  );

  group('Preset automático de herramientas recomendadas y UI MCP', () {
    test(
      'inspect() aplica automáticamente "Solo recomendadas" la primera vez que descubre >12 tools en Sirweb-MCP-Server y respeta cambios manuales después',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'mcp_diag_preset_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final cfgFile = File(
          '${tempDir.path}${Platform.pathSeparator}mcp.json',
        );
        await cfgFile.writeAsString(
          jsonEncode({
            'mcpServers': {
              'Sirweb-MCP-Server': {
                'type': 'http',
                'url': 'http://localhost:5055/mcp',
              },
            },
          }),
        );

        final discoveredSirwebTools = <String>[
          ...RequiredMcpId.sirweb.recommendedTools,
          'actualizar_credenciales_oracle',
          'eliminar_procedimiento',
          'guardar_nota_interna',
          'exportar_masivo_tickets',
        ];
        McpDiagnosticsService.setLiveToolsDiscovererForTesting((
          serverKey,
          rawConfig, {
          required timeout,
        }) async {
          if (serverKey == 'Sirweb-MCP-Server') {
            return discoveredSirwebTools;
          }
          return const <String>[];
        });

        // 1) Primera inspección sin preferencias guardadas: aplica preset automáticamente.
        final firstSnap = await McpDiagnosticsService.instance.inspect(
          config: const CopilotConfig(),
          overrideConfigPaths: <String>[cfgFile.path],
          updateSharedState: false,
          discoverLiveTools: true,
        );
        final firstSirweb = firstSnap.servers.firstWhere(
          (s) => s.requiredId == RequiredMcpId.sirweb,
        );
        expect(firstSirweb.isUsingRecommendedPreset, isTrue);
        expect(firstSirweb.isToolEnabled('buscar_dato'), isTrue);
        expect(
          firstSirweb.isToolEnabled('actualizar_credenciales_oracle'),
          isFalse,
        );
        expect(
          await CopilotConfigService.instance.isMcpRecommendedPresetApplied(),
          isTrue,
        );

        // 2) Si el usuario decide habilitar todas manualmente, la siguiente
        //    inspección NO vuelve a sobrescribir su decisión.
        final secondSnap = await McpDiagnosticsService.instance.inspect(
          config: const CopilotConfig(
            disabledMcpTools: <String, List<String>>{},
          ),
          overrideConfigPaths: <String>[cfgFile.path],
          updateSharedState: false,
          discoverLiveTools: true,
        );
        final secondSirweb = secondSnap.servers.firstWhere(
          (s) => s.requiredId == RequiredMcpId.sirweb,
        );
        expect(secondSirweb.disabledTools, isEmpty);
        expect(
          secondSirweb.isToolEnabled('actualizar_credenciales_oracle'),
          isTrue,
        );
      },
    );

    testWidgets(
      'OperationsProjectAndMcpPanel muestra botón Solo recomendadas, filtros de estado y buscador',
      (tester) async {
        McpServerStatus? presetAppliedFor;
        final ctrl = TextEditingController();
        addTearDown(ctrl.dispose);

        final server = McpServerStatus(
          requiredId: RequiredMcpId.sirweb,
          serverKey: 'Sirweb-MCP-Server',
          displayName: 'Sirweb-MCP-Server',
          shortLabel: 'SirWeb',
          installed: true,
          enabled: true,
          availableTools: const <String>[
            'buscar_dato',
            'obtener_procedimiento',
            'actualizar_credenciales_oracle',
            'eliminar_procedimiento',
            'tool_extra_1',
            'tool_extra_2',
            'tool_extra_3',
            'tool_extra_4',
            'tool_extra_5',
          ],
          disabledTools: const <String>{'actualizar_credenciales_oracle'},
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
                  mcpSnapshot: McpDiagnosticsSnapshot(
                    servers: <McpServerStatus>[server],
                    checkedFiles: const <String>[],
                    checkedAt: DateTime(2026, 12, 26),
                  ),
                  loadingMcp: false,
                  onRevalidateMcps: () {},
                  onToggleMcpServer: (_, _) {},
                  onToggleMcpTool: (_, _, _) {},
                  onToggleAllMcpTools: (_, _, _) {},
                  onApplyRecommendedMcpTools: (s) => presetAppliedFor = s,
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

        // Expandir herramientas del servidor
        await tester.tap(
          find.byKey(const ValueKey('mcp_tools_expand_Sirweb-MCP-Server')),
        );
        await tester.pumpAndSettle();

        // Botón "Solo recomendadas" visible y funcional
        final recBtn = find.byKey(
          const ValueKey('mcp_tools_recommended_Sirweb-MCP-Server'),
        );
        expect(recBtn, findsOneWidget);
        await tester.tap(recBtn);
        await tester.pump();
        expect(presetAppliedFor?.serverKey, 'Sirweb-MCP-Server');

        // Filtro "Inactivas" muestra solo la herramienta deshabilitada
        await tester.tap(
          find.byKey(const ValueKey('mcp_filter_disabled_Sirweb-MCP-Server')),
        );
        await tester.pump();
        expect(find.text('actualizar_credenciales_oracle'), findsOneWidget);
        expect(find.text('buscar_dato'), findsNothing);

        // Filtro "Recomendadas" muestra solo las recomendadas
        await tester.tap(
          find.byKey(
            const ValueKey('mcp_filter_recommended_Sirweb-MCP-Server'),
          ),
        );
        await tester.pump();
        expect(find.text('buscar_dato'), findsOneWidget);
        expect(find.text('obtener_procedimiento'), findsOneWidget);
        expect(find.text('actualizar_credenciales_oracle'), findsNothing);
      },
    );

    test(
      'buildMcpDenyToolFlags y buildAdditionalMcpConfigFlags normalizan nombres de servidor con espacios para Copilot CLI',
      () {
        final serverWithSpaces = McpServerStatus(
          requiredId: RequiredMcpId.sirweb,
          serverKey: 'Sirweb MCP Server',
          displayName: 'Sirweb MCP Server',
          shortLabel: 'SirWeb',
          installed: true,
          enabled: true,
          sourceFile: r'C:\Users\test\AppData\Roaming\Code\User\mcp.json',
          rawConfig: const <String, dynamic>{
            'type': 'http',
            'url': 'http://localhost:5180/mcp',
          },
          availableTools: const <String>[
            'buscar_dato',
            'actualizar_credenciales_oracle',
          ],
          disabledTools: const <String>{'actualizar_credenciales_oracle'},
        );
        final snap = McpDiagnosticsSnapshot(
          servers: <McpServerStatus>[serverWithSpaces],
          checkedFiles: const <String>[],
          checkedAt: DateTime(2026, 12, 26),
        );

        final denyFlags = CopilotCliService.buildMcpDenyToolFlags(
          config: const CopilotConfig(
            disabledMcpTools: <String, List<String>>{
              'Sirweb MCP Server': <String>['actualizar_credenciales_oracle'],
            },
          ),
          diagnostics: snap,
        );
        expect(
          denyFlags,
          equals(<String>[
            '--deny-tool',
            'Sirweb-MCP-Server(actualizar_credenciales_oracle)',
          ]),
        );

        final addFlags = CopilotCliService.buildAdditionalMcpConfigFlags(
          diagnostics: snap,
        );
        expect(addFlags, hasLength(2));
        expect(addFlags.first, '--additional-mcp-config');
        final decoded = jsonDecode(addFlags.last) as Map<String, dynamic>;
        final servers = decoded['mcpServers'] as Map<String, dynamic>;
        expect(servers.containsKey('Sirweb-MCP-Server'), isTrue);
        expect(servers.containsKey('Sirweb MCP Server'), isFalse);
      },
    );
  });
}

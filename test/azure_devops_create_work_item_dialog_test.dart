import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/app_navigator.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_create_wi_draft_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_create_work_item_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_pases_views.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_editor_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_editor.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory draftTempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'server_base_url': 'http://localhost:5180',
    });
    draftTempDir = await Directory.systemTemp.createTemp(
      'create_wi_dialog_draft_test_',
    );
    AzureDevOpsCreateWorkItemDraftService.instance
        .setStorageDirectoryForTesting(draftTempDir);
    AzureDevOpsAuthService.instance.resetInMemoryState();
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
  });

  tearDown(() async {
    ConnectionStatusService.instance.stopHeartbeatForTesting();
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsCreateWorkItemDraftService.instance
        .setStorageDirectoryForTesting(null);
    if (await draftTempDir.exists()) {
      await draftTempDir.delete(recursive: true);
    }
  });

  Widget buildHarness(Widget child) {
    return MaterialApp(home: Scaffold(body: child));
  }

  testWidgets(
    'wizard guiado valida pasos obligatorios, JSON y envía POST /workitems',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Map<String, dynamic>? sentBody;
      var typesRequested = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            typesRequested++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'description': 'Elemento del backlog',
                    'color': '009CCC',
                  },
                  {
                    'name': 'Bug',
                    'description': 'Defecto en software',
                    'color': 'CC293D',
                  },
                  {
                    'name': 'Solicitud Mesa Ayuda',
                    'description': 'Atención de soporte',
                    'color': '773B93',
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
                  {
                    'name': 'Desarrollo',
                    'color': '007acc',
                    'category': 'InProgress',
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 350101,
                  'rev': 1,
                  'workItemType': sentBody?['workItemType'],
                  'title': sentBody?['title'],
                  'state': sentBody?['estadoInicial'] ?? 'Nuevo',
                  'assignedTo': sentBody?['asignadoA'],
                  'priority': sentBody?['prioridad'],
                  'tags': ['SirWeb', 'Pase'],
                  'webUrl':
                      'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/350101',
                },
              }),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      AzureDevOpsCreateWorkItemResult? dialogResult;
      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                dialogResult = await showAzureDevOpsCreateWorkItemDialog(
                  ctx,
                  initialIterationPath: r'SirWeb\Sprint 50',
                );
              },
              child: const Text('Abrir wizard'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard'));
      await tester.pumpAndSettle();

      // Paso 1: verificar que consultó los tipos al servidor y bloquear avance si falta título
      expect(typesRequested, 1);
      expect(find.byKey(const ValueKey('create_wi_step_0')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();
      expect(
        find.text('El título del Work Item es obligatorio.'),
        findsOneWidget,
      );

      // Abrir combo de tipo, seleccionar Bug y escribir título
      await tester.tap(find.byKey(const ValueKey('create_wi_type_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_type_option_Bug')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Corregir validación en cotizador',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 2: Descripción y Padre
      expect(find.byKey(const ValueKey('create_wi_step_1')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_parent_field')),
        '339737',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 3: Clasificación y Asignación
      expect(find.byKey(const ValueKey('create_wi_step_2')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_assigned_to_field')),
        'eoliva@humano.com.do',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_tags_field')),
        'SirWeb, Pase',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_priority_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 4: Adjuntos (opcional)
      expect(find.byKey(const ValueKey('create_wi_step_3')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 5: Validar JSON inválido primero
      expect(find.byKey(const ValueKey('create_wi_step_4')), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_custom_fields_field')),
        '{invalido',
      );
      await tester.pumpAndSettle();
      expect(
        find.text('JSON inválido. Verifica comillas dobles y llaves.'),
        findsOneWidget,
      );

      // Corregir JSON, agregar comentario inicial y marcar creación de ficha local
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_custom_fields_field')),
        '{"Custom.Ambiente": "QA"}',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_comment_field')),
        'Creado desde wizard',
      );
      final localTicketCheckbox = find.byKey(
        const ValueKey('create_wi_create_local_ticket_checkbox'),
      );
      await tester.ensureVisible(localTicketCheckbox);
      await tester.pumpAndSettle();
      await tester.tap(localTicketCheckbox);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody?['workItemType'], 'Bug');
      expect(sentBody?['titulo'], 'Corregir validación en cotizador');
      expect(sentBody?['project'], 'SirWeb');
      expect(sentBody?['comentario'], '<p>Creado desde wizard</p>');
      expect(sentBody?['parentWorkItemId'], 339737);
      expect(sentBody?['asignadoA'], 'eoliva@humano.com.do');
      expect(sentBody?['prioridad'], 1);
      expect(sentBody?['tags'], 'SirWeb, Pase');
      expect(sentBody?['iterationPath'], r'SirWeb\Sprint 50');
      expect(sentBody?['camposAdicionalesJson'], {'Custom.Ambiente': 'QA'});

      expect(dialogResult, isNotNull);
      expect(dialogResult!.workItem.id, 350101);
      expect(dialogResult!.createLocalTicket, isTrue);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView muestra el botón Nuevo WI y abre el asistente guiado',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Product Backlog Item', 'color': '009CCC'},
                  {'name': 'Bug', 'color': 'CC293D'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(buildHarness(const AzureDevOpsCandidatesView()));
      await tester.pumpAndSettle();

      final createBtn = find.byKey(const ValueKey('candidates_create_wi_btn'));
      expect(createBtn, findsOneWidget);

      await tester.tap(createBtn);
      await tester.pumpAndSettle();

      expect(find.text('Nuevo Work Item en Azure DevOps'), findsOneWidget);
      expect(find.byKey(const ValueKey('create_wi_step_0')), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard usa states embebidos de /workitem-types sin llamar /workitem-states y recarga tipos al cambiar proyecto',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final requestedProjects = <String?>[];
      var statesEndpointCalls = 0;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'PortalClientes'},
                  {'id': '2', 'name': 'SirWeb'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            final project = req.url.queryParameters['project'];
            requestedProjects.add(project);
            if (project == 'PortalClientes') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': [
                    {
                      'name': 'User Story',
                      'referenceName': 'Microsoft.VSTS.WorkItemTypes.UserStory',
                      'description': 'Historia de usuario',
                      'color': '009CCC',
                      'project': 'PortalClientes',
                      'isDisabled': false,
                      'states': [
                        {
                          'name': 'Active',
                          'color': '007acc',
                          'category': 'InProgress',
                        },
                        {
                          'name': 'Resolved',
                          'color': 'ff9d00',
                          'category': 'Resolved',
                        },
                      ],
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'referenceName':
                        'Microsoft.VSTS.WorkItemTypes.ProductBacklogItem',
                    'description': 'Elemento del backlog',
                    'color': '009CCC',
                    'project': 'SirWeb',
                    'isDisabled': false,
                    'states': [
                      {
                        'name': 'Approved',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                      {
                        'name': 'Committed',
                        'color': '007acc',
                        'category': 'InProgress',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            statesEndpointCalls++;
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () {
                showAzureDevOpsCreateWorkItemDialog(ctx);
              },
              child: const Text('Abrir wizard proyecto'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard proyecto'));
      await tester.pumpAndSettle();

      // Al abrir, consultó /workitem-types con project SirWeb y NO llamó /workitem-states
      expect(requestedProjects, ['SirWeb']);
      expect(statesEndpointCalls, 0);
      expect(find.text('1 tipos · SirWeb'), findsOneWidget);

      // Abrir combo de Estado inicial y verificar que muestra los states embebidos
      await tester.tap(find.byKey(const ValueKey('create_wi_state_selector')));
      await tester.pumpAndSettle();
      expect(find.text('Approved'), findsOneWidget);
      expect(find.text('Committed'), findsOneWidget);
      await tester.tap(find.text('Committed'));
      await tester.pumpAndSettle();

      // Cambiar el proyecto a PortalClientes mediante el selector de proyectos
      await tester.tap(
        find.byKey(const ValueKey('create_wi_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_portalclientes')),
      );
      await tester.pumpAndSettle();

      expect(requestedProjects, ['SirWeb', 'PortalClientes']);
      expect(statesEndpointCalls, 0);
      expect(find.text('User Story'), findsOneWidget);
      expect(find.text('1 tipos · PortalClientes'), findsOneWidget);

      // Verificar que los estados embebidos se actualizaron al nuevo tipo/proyecto
      await tester.tap(find.byKey(const ValueKey('create_wi_state_selector')));
      await tester.pumpAndSettle();
      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Resolved'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView cambia de proyecto, limpia filtros dependientes y envía project a /workitems-pase',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final paseQueries = <Map<String, String>>[];
      var statesEndpointCalls = 0;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'App_Intermediarios'},
                  {'id': '2', 'name': 'SirWeb'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            final project = req.url.queryParameters['project'] ?? 'SirWeb';
            if (project == 'App_Intermediarios') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': [
                    {
                      'name': 'User Story',
                      'project': 'App_Intermediarios',
                      'states': [
                        {
                          'name': 'New',
                          'color': 'b2b2b2',
                          'category': 'Proposed',
                        },
                        {
                          'name': 'Done',
                          'color': '339933',
                          'category': 'Completed',
                        },
                      ],
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'states': [
                      {
                        'name': 'Nuevo',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                      {
                        'name': 'Prueba',
                        'color': 'f2cb1d',
                        'category': 'InProgress',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            statesEndpointCalls++;
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            paseQueries.add(Map<String, String>.from(req.url.queryParameters));
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(buildHarness(const AzureDevOpsCandidatesView()));
      await tester.pumpAndSettle();

      // Inicialmente consulta SirWeb y reutiliza states embebidos sin llamar /workitem-states
      expect(statesEndpointCalls, 0);
      expect(paseQueries, isNotEmpty);
      expect(paseQueries.first['projects'], 'SirWeb');
      expect(paseQueries.first['estados'], contains('Nuevo'));

      // Seleccionar solo proyecto App_Intermediarios (marcar App_Intermediarios y pulsar "Solo")
      await tester.tap(
        find.byKey(const ValueKey('candidates_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_app_intermediarios')),
      );
      await tester.pumpAndSettle();

      expect(statesEndpointCalls, 0);
      expect(paseQueries.last['projects'], 'App_Intermediarios');
      // Estados, tipos, iteration y area se limpiaron al cambiar de proyecto
      expect(paseQueries.last.containsKey('estados'), isFalse);
      expect(paseQueries.last.containsKey('workItemTypes'), isFalse);
      expect(paseQueries.last.containsKey('iterationPath'), isFalse);
      expect(paseQueries.last.containsKey('areaPath'), isFalse);

      // Verificar que el selector de tipos precargó SOLO los tipos del nuevo proyecto
      await tester.tap(find.byKey(const ValueKey('candidates_types_selector')));
      await tester.pumpAndSettle();
      expect(find.text('User Story'), findsWidgets);
      expect(find.text('Product Backlog Item'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Verificar que el selector de estados precargó SOLO los estados del nuevo proyecto
      await tester.tap(
        find.byKey(const ValueKey('candidates_states_selector')),
      );
      await tester.pumpAndSettle();
      expect(find.text('New'), findsWidgets);
      expect(find.text('Done'), findsWidgets);
      expect(find.text('Nuevo'), findsNothing);
      expect(find.text('Prueba'), findsNothing);
      // Preset "Activos" (Nuevo/Prueba/Desarrollo) no aplica a App_Intermediarios
      expect(find.text('Activos'), findsNothing);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'Wizard de creación precarga tipos y consulta /workitem-states como fallback al cambiar de proyecto',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final stateQueries = <Map<String, String>>[];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'ProyectoSinEstadosEmbebidos'},
                  {'id': '2', 'name': 'SirWeb'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            final project = req.url.queryParameters['project'];
            if (project == 'ProyectoSinEstadosEmbebidos') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': [
                    {
                      'name': 'Incident',
                      'project': 'ProyectoSinEstadosEmbebidos',
                      'isDisabled': false,
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'isDisabled': false,
                    'states': [
                      {
                        'name': 'Nuevo',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            stateQueries.add(Map<String, String>.from(req.url.queryParameters));
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Triaged',
                    'color': '007acc',
                    'category': 'InProgress',
                  },
                  {
                    'name': 'Mitigated',
                    'color': '339933',
                    'category': 'Completed',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () {
                showAzureDevOpsCreateWorkItemDialog(ctx);
              },
              child: const Text('Abrir wizard fallback'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard fallback'));
      await tester.pumpAndSettle();

      // Inicialmente SirWeb tiene estados embebidos → no consulta /workitem-states
      expect(stateQueries, isEmpty);
      expect(find.text('Product Backlog Item'), findsOneWidget);

      // Cambiar a ProyectoSinEstadosEmbebidos
      await tester.tap(
        find.byKey(const ValueKey('create_wi_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const ValueKey('devops_project_option_proyectosinestadosembebidos'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Incident'), findsOneWidget);
      expect(stateQueries, hasLength(1));
      expect(stateQueries.single['project'], 'ProyectoSinEstadosEmbebidos');
      expect(stateQueries.single['workItemTypes'], 'Incident');
      expect(find.text('2 estados · Opcional'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('create_wi_state_selector')));
      await tester.pumpAndSettle();
      expect(find.text('Triaged'), findsOneWidget);
      expect(find.text('Mitigated'), findsOneWidget);
      expect(find.text('Nuevo'), findsNothing);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard soporta imágenes arrastradas en Descripción y Comentario, y archivos en paso Adjuntos',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // PNG 1x1 transparente válido
      final pngBytes = Uint8List.fromList(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        ),
      );
      final sqlBytes = Uint8List.fromList(utf8.encode('SELECT 1 FROM DUAL;'));

      Map<String, dynamic>? createBody;
      Map<String, dynamic>? patchBody;
      Map<String, dynamic>? commentBody;
      final uploadedAttachments = <String>[];
      var attachmentCounter = 0;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Bug',
                    'color': 'CC293D',
                    'states': [
                      {'name': 'Nuevo', 'color': 'b2b2b2'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            createBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 410200,
                  'rev': 1,
                  'workItemType': 'Bug',
                  'title': createBody?['titulo'],
                  'state': 'Nuevo',
                },
              }),
              201,
            );
          }
          if ((req.url.path == '/tools/azure-devops/adjuntos/subir' ||
                  req.url.path ==
                      '/tools/azure-devops/workitems/410200/adjuntos') &&
              req.method == 'POST') {
            attachmentCounter++;
            final bodyStr = utf8.decode(req.bodyBytes, allowMalformed: true);
            final fileNameMatch = RegExp(
              r'name="fileName"\r?\n\r?\n([^\r\n]+)',
            ).firstMatch(bodyStr);
            final fileName =
                fileNameMatch?.group(1) ?? 'file_$attachmentCounter';
            uploadedAttachments.add(fileName);
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 'att-id-$attachmentCounter',
                  'fileName': fileName,
                  'url':
                      'https://dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/att-id-$attachmentCounter?fileName=$fileName',
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/410200' &&
              req.method == 'PATCH') {
            patchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 410200,
                  'rev': 2,
                  'workItemType': 'Bug',
                  'title': createBody?['titulo'],
                  'state': 'Nuevo',
                },
              }),
              200,
            );
          }
          if (req.url.path ==
                  '/tools/azure-devops/workitems/410200/comentarios' &&
              req.method == 'POST') {
            commentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 99,
                  'text': commentBody?['comentario'],
                  'createdBy': 'eoliva',
                },
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      AzureDevOpsCreateWorkItemResult? dialogResult;
      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                dialogResult = await showAzureDevOpsCreateWorkItemDialog(ctx);
              },
              child: const Text('Abrir wizard media'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard media'));
      await tester.pumpAndSettle();

      // Paso 1: título
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Bug con capturas y script',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 2: verificar que el editor de Descripción acepta imágenes y simular drop
      final descEditor = tester.widget<DevOpsMarkdownEditor>(
        find.byKey(const ValueKey('create_wi_description_editor')),
      );
      expect(descEditor.onUploadImage, isNotNull);
      expect(descEditor.localImageResolver, isNotNull);

      final descDrop = tester.widget<DropTarget>(
        find.descendant(
          of: find.byKey(const ValueKey('create_wi_description_editor')),
          matching: find.byType(DropTarget),
        ),
      );
      descDrop.onDragDone?.call(
        DropDoneDetails(
          files: [_MemoryDropItem(name: 'captura_desc.png', bytes: pngBytes)],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      expect(descEditor.controller.text, contains('draft-image://img_1'));
      expect(
        descEditor.localImageResolver!('draft-image://img_1'),
        equals(pngBytes),
      );

      // Avanzar a Paso 3 (Clasificación) y luego Paso 4 (Adjuntos)
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('create_wi_step_3')), findsOneWidget);
      final attDrop = tester.widget<DropTarget>(
        find.ancestor(
          of: find.byKey(const ValueKey('create_wi_attachments_dropzone')),
          matching: find.byType(DropTarget),
        ),
      );
      attDrop.onDragDone?.call(
        DropDoneDetails(
          files: [_MemoryDropItem(name: 'fix_cotizador.sql', bytes: sqlBytes)],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('fix_cotizador.sql'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_attachment_comment_att_1')),
        'Script de corrección',
      );

      // Avanzar a Paso 5 (Confirmación) y arrastrar imagen al Comentario inicial
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('create_wi_step_4')), findsOneWidget);

      final commentEditorFinder = find.byKey(
        const ValueKey('create_wi_comment_editor'),
      );
      await tester.ensureVisible(commentEditorFinder);
      await tester.pumpAndSettle();
      final commentEditor = tester.widget<DevOpsMarkdownEditor>(
        commentEditorFinder,
      );
      expect(commentEditor.onUploadImage, isNotNull);

      final commentDrop = tester.widget<DropTarget>(
        find.descendant(
          of: commentEditorFinder,
          matching: find.byType(DropTarget),
        ),
      );
      commentDrop.onDragDone?.call(
        DropDoneDetails(
          files: [
            _MemoryDropItem(name: 'evidencia_comment.png', bytes: pngBytes),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();
      expect(commentEditor.controller.text, contains('draft-image://img_2'));

      // Enviar
      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      // Verificar pipeline completo:
      // 1) POST /workitems sin URLs draft-image://
      expect(createBody, isNotNull);
      expect(createBody!.containsKey('descripcion'), isFalse);
      expect(createBody!.containsKey('comentario'), isFalse);

      // 2) Se subieron las 2 imágenes inline + el adjunto SQL
      expect(
        uploadedAttachments,
        containsAll([
          'captura_desc.png',
          'evidencia_comment.png',
          'fix_cotizador.sql',
        ]),
      );

      // 3) PATCH /workitems/410200 actualizó System.Description con URL real
      expect(patchBody, isNotNull);
      final patchedFields =
          patchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      expect(
        patchedFields['System.Description'],
        contains('dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/'),
      );
      expect(
        patchedFields['System.Description'],
        isNot(contains('draft-image://')),
      );

      // 4) POST /workitems/410200/comentarios publicó comentario con URL real
      expect(commentBody, isNotNull);
      expect(
        commentBody!['comentario'],
        contains('dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/'),
      );
      expect(commentBody!['comentario'], isNot(contains('draft-image://')));

      expect(dialogResult, isNotNull);
      expect(dialogResult!.workItem.id, 410200);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DevOpsMarkdownView renderiza imágenes locales usando localImageResolver',
    (tester) async {
      final pngBytes = Uint8List.fromList(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
        ),
      );
      await tester.pumpWidget(
        buildHarness(
          DevOpsMarkdownView(
            data: 'Evidencia:\n\n![captura.png](draft-image://img_1)',
            localImageResolver: (src) =>
                src == 'draft-image://img_1' ? pngBytes : null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'wizard persiste borrador al cerrar, restaura automáticamente al reabrir y permite descartarlo',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'description': 'Backlog',
                    'color': '009CCC',
                    'states': [
                      {
                        'name': 'Nuevo',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                      {
                        'name': 'Desarrollo',
                        'color': '007acc',
                        'category': 'InProgress',
                      },
                    ],
                  },
                  {
                    'name': 'Bug',
                    'description': 'Defecto',
                    'color': 'CC293D',
                    'states': [
                      {
                        'name': 'Nuevo',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () {
                showAzureDevOpsCreateWorkItemDialog(ctx);
              },
              child: const Text('Abrir wizard borrador'),
            ),
          ),
        ),
      );

      // 1) Abrir, llenar título + descripción + adjunto y cerrar con Cancelar
      await tester.tap(find.text('Abrir wizard borrador'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Borrador persistente en curso',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      final descEditor = tester.widget<DevOpsMarkdownEditor>(
        find.byKey(const ValueKey('create_wi_description_editor')),
      );
      descEditor.controller.text = 'Descripción guardada antes del cierre';
      await tester.pump(const Duration(milliseconds: 900));

      await tester.tap(find.byKey(const ValueKey('create_wi_cancel_btn')));
      await tester.pumpAndSettle();

      // Verificar que el borrador quedó guardado en disco/prefs
      final savedDraft = await AzureDevOpsCreateWorkItemDraftService.instance
          .load();
      expect(savedDraft, isNotNull);
      expect(savedDraft!.title, 'Borrador persistente en curso');
      expect(savedDraft.description, 'Descripción guardada antes del cierre');
      expect(savedDraft.currentStep, 1);

      // 2) Reabrir: debe restaurar automáticamente paso, campos y mostrar banner
      await tester.tap(find.text('Abrir wizard borrador'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('create_wi_draft_banner')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('create_wi_step_1')), findsOneWidget);
      final restoredDescEditor = tester.widget<DevOpsMarkdownEditor>(
        find.byKey(const ValueKey('create_wi_description_editor')),
      );
      expect(
        restoredDescEditor.controller.text,
        'Descripción guardada antes del cierre',
      );

      // 3) Descartar borrador: limpia estado, vuelve a paso 0, oculta banner y borra storage
      await tester.tap(
        find.byKey(const ValueKey('create_wi_discard_draft_btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('create_wi_draft_banner')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('create_wi_step_0')), findsOneWidget);
      final titleField = tester.widget<TextField>(
        find.byKey(const ValueKey('create_wi_title_field')),
      );
      expect(titleField.controller?.text ?? '', isEmpty);
      expect(
        await AzureDevOpsCreateWorkItemDraftService.instance.load(),
        isNull,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard limpia automáticamente el borrador al crear el Work Item exitosamente',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'description': 'Backlog',
                    'color': '009CCC',
                    'states': [
                      {
                        'name': 'Nuevo',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 555001,
                  'rev': 1,
                  'workItemType': 'Product Backlog Item',
                  'title': 'WI enviado correctamente',
                  'state': 'Nuevo',
                },
              }),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      // Precargar un borrador existente en paso 4 (último paso) listo para enviar
      await AzureDevOpsCreateWorkItemDraftService.instance.save(
        AzureDevOpsCreateWorkItemDraft(
          savedAt: DateTime(2026, 4, 10, 12, 0),
          currentStep: 4,
          project: 'SirWeb',
          workItemType: 'Product Backlog Item',
          title: 'WI enviado correctamente',
          description: 'Detalle listo para crear',
        ),
      );

      AzureDevOpsCreateWorkItemResult? result;
      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await showAzureDevOpsCreateWorkItemDialog(ctx);
              },
              child: const Text('Abrir wizard submit'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard submit'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('create_wi_draft_banner')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('create_wi_step_4')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.workItem.id, 555001);
      expect(
        await AzureDevOpsCreateWorkItemDraftService.instance.load(),
        isNull,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard adapta Priority según /workitem-types/metadata (oculta si no aplica y filtra allowedValues)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Map<String, dynamic>? sentBody;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Impediment',
                    'description': 'Sin prioridad',
                    'color': 'B4009E',
                    'states': [
                      {
                        'name': 'Open',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                  {
                    'name': 'Bug',
                    'description': 'Prioridad acotada',
                    'color': 'CC293D',
                    'states': [
                      {
                        'name': 'New',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types/metadata') {
            final type = req.url.queryParameters['workItemType'] ?? '';
            if (type == 'Impediment') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': {
                    'workItemType': 'Impediment',
                    'project': 'SirWeb',
                    'states': [
                      {
                        'name': 'Open',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                    'fields': [
                      {
                        'referenceName': 'System.Title',
                        'name': 'Title',
                        'type': 'string',
                        'alwaysRequired': true,
                        'allowedValues': [],
                      },
                    ],
                  },
                }),
                200,
              );
            }
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Bug',
                  'project': 'SirWeb',
                  'states': [
                    {'name': 'New', 'color': 'b2b2b2', 'category': 'Proposed'},
                  ],
                  'fields': [
                    {
                      'referenceName': 'Microsoft.VSTS.Common.Priority',
                      'name': 'Priority',
                      'type': 'integer',
                      'alwaysRequired': false,
                      'allowedValues': ['1', '3'],
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 660101,
                  'rev': 1,
                  'workItemType': sentBody?['workItemType'] ?? 'Impediment',
                  'title': sentBody?['titulo'] ?? '',
                  'state': 'Open',
                },
              }),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showAzureDevOpsCreateWorkItemDialog(
                ctx,
                initialWorkItemType: 'Impediment',
              ),
              child: const Text('Abrir wizard metadata'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir wizard metadata'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Bloqueo sin prioridad',
      );
      // Paso 2 -> Paso 3 (Clasificación)
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Para Impediment, Priority no existe en metadata -> campo oculto
      expect(find.byKey(const ValueKey('create_wi_priority_1')), findsNothing);
      expect(find.byKey(const ValueKey('create_wi_priority_2')), findsNothing);

      // Volver a Paso 1 y cambiar a Bug (allowedValues: ["1", "3"])
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_type_selector')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bug').last);
      await tester.pumpAndSettle();

      // Ir a Paso 3 y verificar solo chips 1 y 3 (y 1 seleccionado por reconciliación)
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_2')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('create_wi_priority_1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('create_wi_priority_3')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('create_wi_priority_2')), findsNothing);
      expect(find.byKey(const ValueKey('create_wi_priority_4')), findsNothing);

      // Seleccionar prioridad 3 y enviar
      await tester.tap(find.byKey(const ValueKey('create_wi_priority_3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_4')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!['workItemType'], 'Bug');
      expect(sentBody!['prioridad'], 3);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard omite prioridad en POST /workitems cuando el tipo no soporta Priority',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Map<String, dynamic>? sentBody;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Impediment',
                    'states': [
                      {
                        'name': 'Open',
                        'color': 'b2b2b2',
                        'category': 'Proposed',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types/metadata') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Impediment',
                  'project': 'SirWeb',
                  'states': [
                    {'name': 'Open', 'color': 'b2b2b2', 'category': 'Proposed'},
                  ],
                  'fields': [
                    {
                      'referenceName': 'System.Title',
                      'name': 'Title',
                      'type': 'string',
                      'alwaysRequired': true,
                      'allowedValues': [],
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 660102,
                  'rev': 1,
                  'workItemType': 'Impediment',
                  'title': sentBody?['titulo'] ?? '',
                  'state': 'Open',
                },
              }),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showAzureDevOpsCreateWorkItemDialog(
                ctx,
                initialWorkItemType: 'Impediment',
              ),
              child: const Text('Abrir sin prioridad'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir sin prioridad'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Impedimento sin prioridad',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_4')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      expect(sentBody, isNotNull);
      expect(sentBody!.containsKey('prioridad'), isFalse);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'abre el editor de ficha local aunque AzureDevOpsCandidatesView se desmonte mientras el wizard está abierto',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const createdId = 359901;
      const createdUrl =
          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/$createdId';

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Product Backlog Item', 'color': '009CCC'},
                  {'name': 'Bug', 'color': 'CC293D'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            final body = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': createdId,
                  'rev': 1,
                  'workItemType':
                      body['workItemType'] ?? 'Product Backlog Item',
                  'title': body['titulo'] ?? '',
                  'state': 'Nuevo',
                  'webUrl': createdUrl,
                },
              }),
              201,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      final showCandidates = ValueNotifier<bool>(true);
      addTearDown(showCandidates.dispose);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: showCandidates,
              builder: (_, visible, _) => visible
                  ? const AzureDevOpsCandidatesView()
                  : const Center(child: Text('Otra pestaña')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abrir wizard desde la vista de candidatos
      final newWiBtn = find.byKey(const ValueKey('candidates_create_wi_btn'));
      expect(newWiBtn, findsOneWidget);
      await tester.tap(newWiBtn);
      await tester.pumpAndSettle();

      // Completar título e ir al paso 5
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'WI con ventana padre desmontada',
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_4')));
      await tester.pumpAndSettle();

      // Marcar el checkbox de abrir el editor de ficha local
      final localTicketCheckbox = find.byKey(
        const ValueKey('create_wi_create_local_ticket_checkbox'),
      );
      await tester.ensureVisible(localTicketCheckbox);
      await tester.pumpAndSettle();
      await tester.tap(localTicketCheckbox);
      await tester.pumpAndSettle();

      // Simular cambio de pestaña / minimizado / cierre de la ventana padre
      showCandidates.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(AzureDevOpsCandidatesView), findsNothing);

      // Crear el Work Item con la vista padre ya desmontada
      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();

      // Verificar que el editor de ficha local se abrió en el overlay raíz
      // con el #ID y la URL del Work Item pre-rellenados
      expect(find.byType(DeployTicketEditorDialog), findsOneWidget);
      final editorWidget = tester.widget<DeployTicketEditorDialog>(
        find.byType(DeployTicketEditorDialog),
      );
      expect(editorWidget.initialTicket, isNotNull);
      expect(editorWidget.initialTicket!.numeroSolicitud, '$createdId');
      expect(editorWidget.initialTicket!.url, createdUrl);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'wizard soporta plantillas de descripción, vista previa de padre, sugerencias recientes, editor visual clave-valor y enlaces de edición',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({
        'server_base_url': 'http://localhost:5180',
        'create_wi_recent_history_v1_sirweb': jsonEncode({
          'assignedTo': ['dev1@demo.com'],
          'tags': ['SirWeb', 'Urgente'],
          'iterations': [r'SirWeb\Sprint 99'],
          'areas': [r'SirWeb\Core'],
        }),
      });

      Map<String, dynamic>? sentBody;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Bug', 'description': 'Defecto', 'color': 'CC293D'},
                  {
                    'name': 'Product Backlog Item',
                    'description': 'PBI',
                    'color': '009CCC',
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/445566' &&
              req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 445566,
                    'rev': 3,
                    'workItemType': 'Product Backlog Item',
                    'title': 'Épica padre de prueba',
                    'state': 'Desarrollo',
                    'assignedTo': 'lider@demo.com',
                  },
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems' &&
              req.method == 'POST') {
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 350222,
                  'rev': 1,
                  'workItemType': sentBody?['workItemType'],
                  'title': sentBody?['title'],
                  'state': 'Nuevo',
                },
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        buildHarness(
          Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () {
                showAzureDevOpsCreateWorkItemDialog(
                  ctx,
                  initialProject: 'SirWeb',
                  initialWorkItemType: 'Bug',
                );
              },
              child: const Text('Abrir'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();

      // Paso 1: título y avanzar al Paso 2
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_title_field')),
        'Bug con mejoras UX',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();

      // Paso 2: aplicar plantilla de Bug y verificar Work Item padre
      await tester.tap(find.byKey(const ValueKey('create_wi_desc_template_0')));
      await tester.pumpAndSettle();
      final descField = tester.widget<TextField>(
        find.byKey(const ValueKey('create_wi_description_field')),
      );
      expect(descField.controller?.text, contains('Pasos para reproducir'));

      await tester.enterText(
        find.byKey(const ValueKey('create_wi_parent_field')),
        '445566',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('create_wi_verify_parent_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('create_wi_parent_preview_card')),
        findsOneWidget,
      );
      expect(find.textContaining('Épica padre de prueba'), findsOneWidget);

      // Paso 3: usar chips de sugerencias recientes
      await tester.tap(find.byKey(const ValueKey('create_wi_next_btn')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_wi_recent_assigned_0')),
      );
      await tester.tap(
        find.byKey(const ValueKey('create_wi_recent_assigned_0')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_wi_recent_tag_0')),
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_recent_tag_0')));
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_wi_recent_iteration_0')),
      );
      await tester.tap(
        find.byKey(const ValueKey('create_wi_recent_iteration_0')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('create_wi_recent_area_0')),
      );
      await tester.tap(find.byKey(const ValueKey('create_wi_recent_area_0')));
      await tester.pumpAndSettle();

      // Saltar al Paso 5 y probar enlace "Editar Clasificación" y modo Visual clave-valor
      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_4')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Épica padre de prueba'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('create_wi_summary_edit_2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('create_wi_step_2')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('create_wi_step_tab_4')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Visual'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Visual'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('create_wi_custom_fields_visual_editor')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_cf_key_0')),
        'Custom.Ambiente',
      );
      await tester.enterText(
        find.byKey(const ValueKey('create_wi_cf_val_0')),
        'QA',
      );
      await tester.pumpAndSettle();

      // Enviar y confirmar payload
      await tester.tap(find.byKey(const ValueKey('create_wi_submit_btn')));
      await tester.pumpAndSettle();
      expect(sentBody, isNotNull);
      expect(sentBody?['asignadoA'], 'dev1@demo.com');
      expect(sentBody?['iterationPath'], r'SirWeb\Sprint 99');
      expect(sentBody?['areaPath'], r'SirWeb\Core');
      expect(sentBody?['tags'], contains('SirWeb'));
      expect(sentBody?['parentWorkItemId'], 445566);
      expect(sentBody?['camposAdicionalesJson'], {'Custom.Ambiente': 'QA'});
    },
  );
}

class _MemoryDropItem extends DropItemFile {
  final Uint8List bytes;
  final String _name;

  _MemoryDropItem({required String name, required this.bytes})
    : _name = name,
      super(name, name: name);

  @override
  String get name => _name;

  @override
  Future<Uint8List> readAsBytes() async => bytes;
}

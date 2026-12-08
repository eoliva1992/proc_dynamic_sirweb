import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_create_work_item_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_pases_views.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'server_base_url': 'http://localhost:5180',
    });
    AzureDevOpsAuthService.instance.resetInMemoryState();
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
  });

  tearDown(() {
    ConnectionStatusService.instance.stopHeartbeatForTesting();
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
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

      // Paso 4: Validar JSON inválido primero
      expect(find.byKey(const ValueKey('create_wi_step_3')), findsOneWidget);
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
      expect(sentBody?['comentario'], 'Creado desde wizard');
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
      expect(paseQueries.first['project'], 'SirWeb');
      expect(paseQueries.first['estados'], contains('Nuevo'));

      // Seleccionar proyecto App_Intermediarios
      await tester.tap(
        find.byKey(const ValueKey('candidates_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();

      expect(statesEndpointCalls, 0);
      expect(paseQueries.last['project'], 'App_Intermediarios');
      // Estados, tipos, iteration y area se limpiaron al cambiar de proyecto
      expect(paseQueries.last.containsKey('estados'), isFalse);
      expect(paseQueries.last.containsKey('workItemTypes'), isFalse);
      expect(paseQueries.last.containsKey('iterationPath'), isFalse);
      expect(paseQueries.last.containsKey('areaPath'), isFalse);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );
}

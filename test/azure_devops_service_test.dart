import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_view.dart';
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
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
  });

  group('AzureDevOpsAuthService & headers', () {
    test('envía X-AzDo-Pat cuando el modo es PAT', () async {
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'mi-pat-secreto',
      );

      String? capturedPat;
      String? capturedBearer;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          capturedPat = req.headers['X-AzDo-Pat'];
          capturedBearer = req.headers['X-AzDo-Bearer'];
          return http.Response(
            jsonEncode({
              'success': true,
              'message': 'OK',
              'data': {
                'scheme': 'Basic',
                'source': 'Header:X-AzDo-Pat',
                'displayName': 'Elvis Oliva',
                'email': 'eoliva@humano.com.do',
              },
            }),
            200,
          );
        }),
      );

      final ctx = await AzureDevOpsService.instance.getAuthStatus();
      expect(capturedPat, 'mi-pat-secreto');
      expect(capturedBearer, isNull);
      expect(ctx.displayName, 'Elvis Oliva');
      expect(ctx.source, 'Header:X-AzDo-Pat');
      expect(
        AzureDevOpsAuthService.instance.authContext.value?.email,
        'eoliva@humano.com.do',
      );
      expect(AzureDevOpsAuthService.instance.needsRenewal.value, isFalse);
    });

    test('envía X-AzDo-Bearer cuando el modo es Entra ID Bearer', () async {
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.bearer,
        token: 'jwt-token-xyz',
      );

      String? capturedBearer;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          capturedBearer = req.headers['X-AzDo-Bearer'];
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'scheme': 'Bearer',
                'source': 'Header:X-AzDo-Bearer',
                'displayName': 'Elvis Oliva',
              },
            }),
            200,
          );
        }),
      );

      final ctx = await AzureDevOpsService.instance.getAuthStatus();
      expect(capturedBearer, 'jwt-token-xyz');
      expect(ctx.scheme, 'Bearer');
    });

    test(
      'marca needsRenewal cuando ToolResult devuelve error de credencial',
      () async {
        await AzureDevOpsAuthService.instance.saveCredentials(
          mode: AzureDevOpsAuthMode.pat,
          token: 'pat-expirado',
        );

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((_) async {
            return http.Response(
              jsonEncode({
                'success': false,
                'error': 'Credencial expirada o PAT inválido (401).',
              }),
              200,
            );
          }),
        );

        await expectLater(
          () => AzureDevOpsService.instance.getPasesRegistrados(),
          throwsA(
            isA<AzureDevOpsApiException>().having(
              (e) => e.isAuthError,
              'isAuthError',
              isTrue,
            ),
          ),
        );
        expect(AzureDevOpsAuthService.instance.needsRenewal.value, isTrue);
      },
    );
  });

  group('Endpoints REST AzureDevOpsService', () {
    test('parsea pases-registrados consolidados correctamente', () async {
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          expect(req.url.path, '/tools/azure-devops/pases-registrados');
          expect(req.url.queryParameters['databaseDestino'], 'QA');
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'pagina': 1,
                'top': 50,
                'tieneSiguiente': false,
                'tienePrevio': false,
                'totalVinculadosDevOps': 1,
                'totalSinWorkItemId': 0,
                'items': [
                  {
                    'ticketDespliegueId': 'tk-1',
                    'version': 2,
                    'tipoSolicitud': 'Freshserver',
                    'numeroSolicitud': '339737',
                    'autoriza': 'JPEREZ',
                    'usuarioCrea': 'EOLIVA',
                    'database': 'DESA',
                    'databaseDestino': 'QA',
                    'workItemId': 339737,
                    'estadoVinculo': 'Vinculado',
                    'workItem': {
                      'id': 339737,
                      'rev': 5,
                      'workItemType': 'Task',
                      'title': 'Pase SirWeb',
                      'state': 'En Curso',
                      'assignedTo': 'Elvis Oliva',
                      'tags': ['Pase', 'QA'],
                      'tieneTicketDespliegueLocal': true,
                    },
                  },
                ],
              },
            }),
            200,
          );
        }),
      );

      final res = await AzureDevOpsService.instance.getPasesRegistrados(
        databaseDestino: 'QA',
      );
      expect(res.totalVinculadosDevOps, 1);
      expect(res.items, hasLength(1));
      expect(res.items.first.isVinculado, isTrue);
      expect(res.items.first.workItem?.state, 'En Curso');
      expect(res.items.first.workItem?.rev, 5);
      expect(res.items.first.workItem?.tags, ['Pase', 'QA']);
    });

    test(
      'getPasesRegistrados envía estados y excluirEstados solo cuando tienen valor',
      () async {
        final capturedQueries = <Map<String, String>>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                  'totalVinculadosDevOps': 0,
                  'totalSinWorkItemId': 0,
                  'items': const [],
                },
              }),
              200,
            );
          }),
        );

        await AzureDevOpsService.instance.getPasesRegistrados(
          project: 'App_Intermediarios',
          estados: 'Prueba,En Curso',
          excluirEstados: 'Hecho,Closed',
          workItemTypes: 'Product Backlog Item,Solicitud Mesa Ayuda',
          fechaDesde: '2026-11-01',
          fechaHasta: '2026-11-30',
          top: 25,
          pagina: 1,
        );
        await AzureDevOpsService.instance.getPasesRegistrados(
          project: '   ',
          estados: '   ',
          excluirEstados: '',
          workItemTypes: '   ',
          fechaDesde: '  ',
          fechaHasta: '',
          top: 25,
          pagina: 1,
        );

        expect(capturedQueries[0]['project'], 'App_Intermediarios');
        expect(capturedQueries[0]['estados'], 'Prueba,En Curso');
        expect(capturedQueries[0]['excluirEstados'], 'Hecho,Closed');
        expect(
          capturedQueries[0]['workItemTypes'],
          'Product Backlog Item,Solicitud Mesa Ayuda',
        );
        expect(capturedQueries[0]['fechaDesde'], '2026-11-01');
        expect(capturedQueries[0]['fechaHasta'], '2026-11-30');
        expect(capturedQueries[1].containsKey('project'), isFalse);
        expect(capturedQueries[1].containsKey('estados'), isFalse);
        expect(capturedQueries[1].containsKey('excluirEstados'), isFalse);
        expect(capturedQueries[1].containsKey('workItemTypes'), isFalse);
        expect(capturedQueries[1].containsKey('fechaDesde'), isFalse);
        expect(capturedQueries[1].containsKey('fechaHasta'), isFalse);
      },
    );

    test(
      'getWorkItemsPase envía workItemTypes, assignedTo y excluirEstados solo cuando tienen valor y parsea createdDate',
      () async {
        final capturedQueries = <Map<String, String>>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            expect(req.url.path, '/tools/azure-devops/workitems-pase');
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 777,
                    'rev': 2,
                    'workItemType': 'Product Backlog Item',
                    'title': 'Pase prueba',
                    'state': 'En Curso',
                    'assignedTo': 'Edison Oliva',
                    'createdBy': 'Ana Lider',
                    'createdDate': '2026-12-01T14:30:00Z',
                  },
                ],
              }),
              200,
            );
          }),
        );

        final items = await AzureDevOpsService.instance.getWorkItemsPase(
          project: 'App_Intermediarios',
          estados: 'Prueba',
          excluirEstados: 'Hecho,Closed',
          workItemTypes: 'Product Backlog Item,Bug',
          assignedTo: '  eoliva@empresa.com  ',
          top: 50,
        );
        await AzureDevOpsService.instance.getWorkItemsPase(
          project: '   ',
          estados: '  ',
          excluirEstados: '',
          workItemTypes: '',
          assignedTo: '   ',
          top: 50,
        );

        expect(capturedQueries[0]['project'], 'App_Intermediarios');
        expect(capturedQueries[0]['estados'], 'Prueba');
        expect(capturedQueries[0]['excluirEstados'], 'Hecho,Closed');
        expect(capturedQueries[0]['workItemTypes'], 'Product Backlog Item,Bug');
        expect(capturedQueries[0]['assignedTo'], 'eoliva@empresa.com');
        expect(capturedQueries[1].containsKey('project'), isFalse);
        expect(capturedQueries[1].containsKey('estados'), isFalse);
        expect(capturedQueries[1].containsKey('excluirEstados'), isFalse);
        expect(capturedQueries[1].containsKey('workItemTypes'), isFalse);
        expect(capturedQueries[1].containsKey('assignedTo'), isFalse);
        expect(items.length, 1);
        expect(items.first.createdBy, 'Ana Lider');
        expect(items.first.createdDate, '2026-12-01T14:30:00Z');
      },
    );

    test(
      'getProjects consulta /projects sin caché global, envía stateFilter/top y ordena por name',
      () async {
        var callCount = 0;
        final capturedQueries = <Map<String, String>>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            callCount++;
            expect(req.url.path, '/tools/azure-devops/projects');
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'message': 'Se obtuvieron 3 proyectos.',
                'data': [
                  {
                    'id': '2',
                    'name': 'SirWeb',
                    'description': 'Portal principal',
                    'state': 'wellFormed',
                    'visibility': 'private',
                  },
                  {
                    'id': '1',
                    'name': 'App_Intermediarios',
                    'description': 'App móvil',
                    'state': 'wellFormed',
                    'visibility': 'private',
                  },
                  {'id': '3', 'name': 'SOA', 'state': 'wellFormed'},
                ],
              }),
              200,
            );
          }),
        );

        final first = await AzureDevOpsService.instance.getProjects();
        final second = await AzureDevOpsService.instance.getProjects(
          stateFilter: 'all',
          top: 999,
        );

        expect(callCount, 2);
        expect(capturedQueries[0]['stateFilter'], 'wellFormed');
        expect(capturedQueries[0]['top'], '200');
        expect(capturedQueries[1]['stateFilter'], 'all');
        expect(capturedQueries[1]['top'], '500');
        expect(first.map((e) => e.name).toList(), [
          'App_Intermediarios',
          'SirWeb',
          'SOA',
        ]);
        expect(first.first.description, 'App móvil');
        expect(second.length, 3);
      },
    );

    test(
      'getWorkItemStates consulta el endpoint real, cachea por (project, tipos) y parsea color y category',
      () async {
        var callCount = 0;
        final capturedQueries = <Map<String, String>>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            callCount++;
            expect(req.url.path, '/tools/azure-devops/workitem-states');
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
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
                  {
                    'name': 'Prueba',
                    'color': 'f2cb1d',
                    'category': 'InProgress',
                  },
                  {'name': 'Hecho', 'color': '339933', 'category': 'Completed'},
                ],
              }),
              200,
            );
          }),
        );

        final first = await AzureDevOpsService.instance.getWorkItemStates(
          workItemTypes: 'Product Backlog Item, Bug',
        );
        final cached = await AzureDevOpsService.instance.getWorkItemStates(
          workItemTypes: 'bug, Product Backlog Item',
        );
        final otherProject = await AzureDevOpsService.instance
            .getWorkItemStates(
              workItemTypes: 'Product Backlog Item, Bug',
              project: 'App_Intermediarios',
            );
        final refreshed = await AzureDevOpsService.instance.getWorkItemStates(
          workItemTypes: 'Product Backlog Item, Bug',
          forceRefresh: true,
        );

        expect(callCount, 3);
        expect(capturedQueries[0]['workItemTypes'], 'Product Backlog Item,Bug');
        expect(capturedQueries[0].containsKey('project'), isFalse);
        expect(capturedQueries[1]['project'], 'App_Intermediarios');
        expect(first.map((e) => e.name).toList(), [
          'Nuevo',
          'Desarrollo',
          'Prueba',
          'Hecho',
        ]);
        expect(first[1].color, '007acc');
        expect(first[1].category, 'InProgress');
        expect(cached.length, 4);
        expect(otherProject.length, 4);
        expect(refreshed.length, 4);
      },
    );

    test(
      'getWorkItemTypes consulta /workitem-types, filtra deshabilitados/duplicados y cachea',
      () async {
        var callCount = 0;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            callCount++;
            expect(req.url.path, '/tools/azure-devops/workitem-types');
            expect(req.method, 'GET');
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'description': 'Elemento del backlog',
                    'color': '009CCC',
                    'isDisabled': false,
                  },
                  {
                    'name': 'Bug',
                    'description': 'Defecto',
                    'color': 'CC293D',
                    'isDisabled': false,
                  },
                  {
                    'name': 'Tipo Deshabilitado',
                    'color': '999999',
                    'isDisabled': true,
                  },
                  'Task',
                  'bug',
                ],
              }),
              200,
            );
          }),
        );

        final first = await AzureDevOpsService.instance.getWorkItemTypes();
        final cached = await AzureDevOpsService.instance.getWorkItemTypes();
        final refreshed = await AzureDevOpsService.instance.getWorkItemTypes(
          forceRefresh: true,
        );

        expect(callCount, 2);
        expect(first.map((e) => e.name).toList(), [
          'Product Backlog Item',
          'Bug',
          'Task',
        ]);
        expect(first.first.color, '009CCC');
        expect(first.first.description, 'Elemento del backlog');
        expect(cached.length, 3);
        expect(refreshed.length, 3);
      },
    );

    test(
      'cambiarEstado envía expectedRev y detecta conflicto de revisión',
      () async {
        Map<String, dynamic>? sentBody;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            expect(req.url.path, '/tools/azure-devops/workitems/339737/estado');
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': false,
                'error':
                    'Conflicto de revisión: expectedRev 5 no coincide con rev actual 6.',
              }),
              200,
            );
          }),
        );

        await expectLater(
          () => AzureDevOpsService.instance.cambiarEstado(
            workItemId: 339737,
            nuevoEstado: 'Hecho',
            usuarioEjecuta: 'DOMAIN\\EOLIVA',
            comentario: 'Pase ejecutado en QA',
            expectedRev: 5,
          ),
          throwsA(
            isA<AzureDevOpsApiException>().having(
              (e) => e.isRevisionConflict,
              'isRevisionConflict',
              isTrue,
            ),
          ),
        );
        expect(sentBody?['nuevoEstado'], 'Hecho');
        expect(sentBody?['usuarioEjecuta'], 'eoliva');
        expect(sentBody?['expectedRev'], 5);
      },
    );

    test(
      'HTTP 404 TF401232 NO se clasifica como error de autenticación aunque contenga "401"',
      () {
        const msg =
            'Error en ConsultarWorkItemAzureDevOps: Azure DevOps devolvió HTTP 404: '
            'TF401232: Work item 1366 does not exist, or you do not have permissions to read it.';
        expect(AzureDevOpsApiException.looksLikeAuthError(msg), isFalse);
        expect(AzureDevOpsApiException.looksLikeNotFound(msg), isTrue);
        expect(
          AzureDevOpsApiException.looksLikeAuthError(
            'Azure DevOps devolvió HTTP 401 Unauthorized',
          ),
          isTrue,
        );
      },
    );

    test(
      'getWorkItemDetail marca isNotFound=true cuando Azure devuelve HTTP 404 / TF401232',
      () async {
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            expect(req.url.path, '/tools/azure-devops/workitems/1366');
            expect(req.url.queryParameters['incluirComentarios'], 'false');
            return http.Response(
              jsonEncode({
                'success': false,
                'error':
                    'Azure DevOps devolvió HTTP 404: TF401232: Work item 1366 does not exist.',
              }),
              404,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        await expectLater(
          () => AzureDevOpsService.instance.getWorkItemDetail(
            1366,
            incluirComentarios: false,
          ),
          throwsA(
            isA<AzureDevOpsApiException>()
                .having((e) => e.isNotFound, 'isNotFound', isTrue)
                .having((e) => e.isAuthError, 'isAuthError', isFalse)
                .having((e) => e.statusCode, 'statusCode', 404),
          ),
        );
      },
    );

    test(
      'isAzureDevOpsBlockedForDeployTicketState detecta eliminados/cancelados/cerrados/hecho y permite activos',
      () {
        for (final blocked in [
          'Removed',
          'Eliminado',
          'Eliminada',
          'Deleted',
          'Cancelado',
          'Cancelled',
          'Rechazado',
          'Cerrado',
          'Closed',
          'Hecho',
          'Done',
          'Completado',
          'Completed',
        ]) {
          expect(
            isAzureDevOpsBlockedForDeployTicketState(blocked),
            isTrue,
            reason: 'Estado "$blocked" debería bloquear creación de ficha',
          );
        }

        for (final allowed in [
          'Nuevo',
          'New',
          'Desarrollo',
          'En Curso',
          'Prueba',
          'Active',
          'Por Hacer',
          'Aprobado',
        ]) {
          expect(
            isAzureDevOpsBlockedForDeployTicketState(allowed),
            isFalse,
            reason: 'Estado "$allowed" debería permitir creación de ficha',
          );
        }
      },
    );

    test(
      'PATCH actualizarWorkItem solo envía campos modificados y asignadoA vacío al desasignar',
      () async {
        Map<String, dynamic>? sentBody;
        String? method;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            method = req.method;
            expect(req.url.path, '/tools/azure-devops/workitems/339737');
            sentBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 339737,
                  'rev': 6,
                  'workItemType': 'Task',
                  'title': 'Pase SirWeb',
                  'state': 'En Curso',
                  'tags': ['Pase', 'QA-OK'],
                  'tieneTicketDespliegueLocal': true,
                },
              }),
              200,
            );
          }),
        );

        final updated = await AzureDevOpsService.instance.actualizarWorkItem(
          339737,
          usuarioEjecuta: 'eoliva',
          clearAsignadoA: true,
          agregarTags: 'Pase,QA-OK',
          expectedRev: 5,
        );

        expect(method, 'PATCH');
        expect(sentBody?['asignadoA'], '');
        expect(sentBody?['agregarTags'], 'Pase,QA-OK');
        expect(sentBody?.containsKey('quitarTags'), isFalse);
        expect(sentBody?.containsKey('prioridad'), isFalse);
        expect(updated.rev, 6);
      },
    );

    test(
      'crearWorkItem envía POST /workitems solo con campos provistos y parsea el resumen',
      () async {
        await AzureDevOpsAuthService.instance.saveCredentials(
          mode: AzureDevOpsAuthMode.pat,
          token: 'pat-create-test',
        );

        String? capturedMethod;
        String? capturedPath;
        String? capturedPat;
        Map<String, dynamic>? capturedBody;

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            capturedMethod = req.method;
            capturedPath = req.url.path;
            capturedPat = req.headers['X-AzDo-Pat'];
            capturedBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 348120,
                  'rev': 1,
                  'workItemType': 'Product Backlog Item',
                  'title': 'Nuevo requerimiento SirWeb',
                  'state': 'Nuevo',
                  'assignedTo': 'Elvis Oliva',
                  'assignedToEmail': 'eoliva@humano.com.do',
                  'priority': 2,
                  'tags': ['SirWeb', 'QA'],
                  'webUrl':
                      'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/348120',
                },
              }),
              201,
            );
          }),
        );

        final created = await AzureDevOpsService.instance.crearWorkItem(
          const AzureDevOpsCreateWorkItemRequest(
            workItemType: 'Product Backlog Item',
            title: 'Nuevo requerimiento SirWeb',
            project: 'App_Intermediarios',
            description: '<p>Detalle técnico</p>',
            asignadoA: 'eoliva@humano.com.do',
            prioridad: 2,
            tags: ['SirWeb', 'QA', 'SirWeb'],
            parentWorkItemId: 339000,
            camposAdicionalesJson: {'Custom.Ambiente': 'QA'},
            comentario: 'Creado desde pruebas unitarias',
            usuarioEjecuta: 'HUMANO\\EOLIVA',
            notificarInvolucrados: true,
          ),
        );

        expect(capturedMethod, 'POST');
        expect(capturedPath, '/tools/azure-devops/workitems');
        expect(capturedPat, 'pat-create-test');
        expect(capturedBody?['workItemType'], 'Product Backlog Item');
        expect(capturedBody?['titulo'], 'Nuevo requerimiento SirWeb');
        expect(capturedBody?['project'], 'App_Intermediarios');
        expect(capturedBody?['descripcion'], '<p>Detalle técnico</p>');
        expect(capturedBody?['asignadoA'], 'eoliva@humano.com.do');
        expect(capturedBody?['prioridad'], 2);
        expect(capturedBody?['tags'], 'SirWeb, QA');
        expect(capturedBody?['parentWorkItemId'], 339000);
        expect(capturedBody?['camposAdicionalesJson'], {
          'Custom.Ambiente': 'QA',
        });
        expect(capturedBody?['comentario'], 'Creado desde pruebas unitarias');
        expect(capturedBody?['usuarioEjecuta'], 'eoliva');
        expect(capturedBody?.containsKey('title'), isFalse);
        expect(capturedBody?.containsKey('description'), isFalse);
        expect(capturedBody?.containsKey('iterationPath'), isFalse);
        expect(capturedBody?.containsKey('areaPath'), isFalse);
        expect(capturedBody?.containsKey('estadoInicial'), isFalse);

        expect(created.id, 348120);
        expect(created.rev, 1);
        expect(created.workItemType, 'Product Backlog Item');
        expect(created.state, 'Nuevo');
        expect(created.tags, ['SirWeb', 'QA']);
      },
    );

    test('crearWorkItem marca needsRenewal ante 401/403', () async {
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.bearer,
        token: 'expired-jwt',
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((_) async {
          return http.Response(
            jsonEncode({'success': false, 'error': 'Token expirado (401).'}),
            401,
          );
        }),
      );

      await expectLater(
        () => AzureDevOpsService.instance.crearWorkItem(
          const AzureDevOpsCreateWorkItemRequest(
            workItemType: 'Bug',
            title: 'Error en cálculo',
          ),
        ),
        throwsA(
          isA<AzureDevOpsApiException>().having(
            (e) => e.isAuthError,
            'isAuthError',
            isTrue,
          ),
        ),
      );
      expect(AzureDevOpsAuthService.instance.needsRenewal.value, isTrue);
    });

    test(
      'getWorkItemTypes consulta por project e incluirDeshabilitados, parsea metadatos/states y segmenta la caché',
      () async {
        final requestedUris = <Uri>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            requestedUris.add(req.url);
            final project = req.url.queryParameters['project'] ?? 'SirWeb';
            final includeDisabled =
                req.url.queryParameters['incluirDeshabilitados'] == 'true';
            return http.Response(
              jsonEncode({
                'success': true,
                'message': 'Tipos cargados para $project',
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'referenceName':
                        'Microsoft.VSTS.WorkItemTypes.ProductBacklogItem',
                    'description': 'Elemento del backlog',
                    'color': '009CCC',
                    'iconUrl': 'https://dev.azure.com/icon/pbi.svg',
                    'isDisabled': false,
                    'project': project,
                    'states': [
                      {
                        'name': 'New',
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
                  {
                    'name': 'Tipo Deshabilitado',
                    'referenceName': 'Custom.DisabledType',
                    'color': '999999',
                    'isDisabled': true,
                    'project': project,
                    'states': [],
                  },
                  if (includeDisabled)
                    {
                      'name': 'Bug',
                      'referenceName': 'Microsoft.VSTS.WorkItemTypes.Bug',
                      'color': 'CC293D',
                      'isDisabled': false,
                      'project': project,
                      'states': [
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
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );

        // 1. Consulta por defecto (sin query params): filtra isDisabled=true
        final defaultTypes = await AzureDevOpsService.instance
            .getWorkItemTypes();
        expect(requestedUris.length, 1);
        expect(requestedUris.last.path, '/tools/azure-devops/workitem-types');
        expect(requestedUris.last.queryParameters, isEmpty);
        expect(defaultTypes.map((t) => t.name), ['Product Backlog Item']);
        expect(
          defaultTypes.first.referenceName,
          'Microsoft.VSTS.WorkItemTypes.ProductBacklogItem',
        );
        expect(
          defaultTypes.first.iconUrl,
          'https://dev.azure.com/icon/pbi.svg',
        );
        expect(defaultTypes.first.project, 'SirWeb');
        expect(defaultTypes.first.states.map((s) => s.name), [
          'New',
          'Committed',
        ]);
        expect(defaultTypes.first.states.first.category, 'Proposed');

        // 2. Segunda llamada con mismos parámetros usa caché
        final cachedDefault = await AzureDevOpsService.instance
            .getWorkItemTypes();
        expect(requestedUris.length, 1);
        expect(cachedDefault.length, 1);

        // 3. Consulta para otro proyecto envía ?project=App_Intermediarios
        final otherProjectTypes = await AzureDevOpsService.instance
            .getWorkItemTypes(project: 'App_Intermediarios');
        expect(requestedUris.length, 2);
        expect(
          requestedUris.last.queryParameters['project'],
          'App_Intermediarios',
        );
        expect(
          requestedUris.last.queryParameters.containsKey(
            'incluirDeshabilitados',
          ),
          isFalse,
        );
        expect(otherProjectTypes.first.project, 'App_Intermediarios');
        expect(otherProjectTypes.length, 1);

        // 4. incluirDeshabilitados=true envía query param y conserva isDisabled=true
        final withDisabled = await AzureDevOpsService.instance.getWorkItemTypes(
          project: 'App_Intermediarios',
          incluirDeshabilitados: true,
        );
        expect(requestedUris.length, 3);
        expect(
          requestedUris.last.queryParameters['project'],
          'App_Intermediarios',
        );
        expect(
          requestedUris.last.queryParameters['incluirDeshabilitados'],
          'true',
        );
        expect(withDisabled.map((t) => t.name), [
          'Product Backlog Item',
          'Tipo Deshabilitado',
          'Bug',
        ]);
        expect(withDisabled[1].isDisabled, isTrue);

        // 5. forceRefresh=true vuelve a consultar el servidor
        await AzureDevOpsService.instance.getWorkItemTypes(
          project: 'App_Intermediarios',
          forceRefresh: true,
        );
        expect(requestedUris.length, 4);
      },
    );

    test(
      'getWorkItemTypeMetadata consulta /workitem-types/metadata, cachea por (project, workItemType) y calcula helpers de Priority',
      () async {
        final requestedUris = <Uri>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            if (req.url.path == '/tools/azure-devops/workitem-types/metadata') {
              requestedUris.add(req.url);
              final type = req.url.queryParameters['workItemType'] ?? '';
              final project = req.url.queryParameters['project'] ?? 'SirWeb';
              if (type == 'Bug') {
                return http.Response(
                  jsonEncode({
                    'success': true,
                    'data': {
                      'workItemType': 'Bug',
                      'project': project,
                      'states': [
                        {
                          'name': 'New',
                          'color': 'b2b2b2',
                          'category': 'Proposed',
                        },
                      ],
                      'fields': [
                        {
                          'referenceName': 'Microsoft.VSTS.Common.Priority',
                          'name': 'Priority',
                          'type': 'integer',
                          'alwaysRequired': false,
                          'allowedValues': ['3', '1', '1'],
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
                    'workItemType': type,
                    'project': project,
                    'states': [
                      {
                        'name': 'Open',
                        'color': '007acc',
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
            return http.Response('Not found', 404);
          }),
        );

        final bugMeta = await AzureDevOpsService.instance
            .getWorkItemTypeMetadata(workItemType: 'Bug', project: 'SirWeb');
        expect(requestedUris.length, 1);
        expect(requestedUris.first.queryParameters['workItemType'], 'Bug');
        expect(requestedUris.first.queryParameters['project'], 'SirWeb');
        expect(bugMeta.supportsPriority, isTrue);
        expect(bugMeta.allowedPriorityValues, [1, 3]);
        expect(bugMeta.states.first.name, 'New');

        // Segunda llamada con mismos parámetros usa caché
        final cached = await AzureDevOpsService.instance
            .getWorkItemTypeMetadata(workItemType: 'Bug', project: 'SirWeb');
        expect(requestedUris.length, 1);
        expect(cached.allowedPriorityValues, [1, 3]);

        // Otro tipo sin Priority en fields
        final impedimentMeta = await AzureDevOpsService.instance
            .getWorkItemTypeMetadata(
              workItemType: 'Impediment',
              project: 'SirWeb',
            );
        expect(requestedUris.length, 2);
        expect(impedimentMeta.hasFieldMetadata, isTrue);
        expect(impedimentMeta.supportsPriority, isFalse);
        expect(impedimentMeta.allowedPriorityValues, isEmpty);

        // forceRefresh=true vuelve a consultar al servidor
        await AzureDevOpsService.instance.getWorkItemTypeMetadata(
          workItemType: 'Bug',
          project: 'SirWeb',
          forceRefresh: true,
        );
        expect(requestedUris.length, 3);

        // Fallback cuando fields viene vacío
        const emptyMeta = AzureDevOpsWorkItemTypeMetadata(
          workItemType: 'Legacy',
          project: 'SirWeb',
        );
        expect(emptyMeta.hasFieldMetadata, isFalse);
        expect(emptyMeta.supportsPriority, isTrue);
        expect(emptyMeta.allowedPriorityValues, [1, 2, 3, 4]);
      },
    );

    test(
      'soporta parámetro projects (lista y *) en getPasesRegistrados y getWorkItemsPase y parsea workItem.project',
      () async {
        final capturedUris = <Uri>[];
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            capturedUris.add(req.url);
            if (req.url.path == '/tools/azure-devops/pases-registrados') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': {
                    'pagina': 1,
                    'top': 25,
                    'tieneSiguiente': false,
                    'tienePrevio': false,
                    'totalVinculadosDevOps': 1,
                    'totalSinWorkItemId': 0,
                    'items': [
                      {
                        'ticketDespliegueId': 'T-1',
                        'numeroTicket': '20260401-001',
                        'workItemId': 12345,
                        'estadoVinculo': 'Vinculado',
                        'workItem': {
                          'id': 12345,
                          'title': 'Pase multi-proyecto',
                          'workItemType': 'User Story',
                          'state': 'Active',
                          'project': 'App_Intermediarios',
                        },
                      },
                    ],
                  },
                }),
                200,
              );
            }
            if (req.url.path == '/tools/azure-devops/workitems-pase') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': [
                    {
                      'id': 98765,
                      'title': 'Candidato global',
                      'workItemType': 'Product Backlog Item',
                      'state': 'Nuevo',
                      'project': 'SirWeb',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response('Not found', 404);
          }),
        );

        final pases = await AzureDevOpsService.instance.getPasesRegistrados(
          projects: 'SirWeb,App_Intermediarios',
        );
        expect(
          capturedUris.last.queryParameters['projects'],
          'SirWeb,App_Intermediarios',
        );
        expect(
          capturedUris.last.queryParameters.containsKey('project'),
          isFalse,
        );
        expect(pases.items.single.workItem?.project, 'App_Intermediarios');

        final candidatos = await AzureDevOpsService.instance.getWorkItemsPase(
          projects: '*',
        );
        expect(capturedUris.last.queryParameters['projects'], '*');
        expect(
          capturedUris.last.queryParameters.containsKey('project'),
          isFalse,
        );
        expect(candidatos.single.project, 'SirWeb');

        // Compatibilidad hacia atrás cuando solo se envía project
        await AzureDevOpsService.instance.getWorkItemsPase(project: 'SirWeb');
        expect(capturedUris.last.queryParameters['project'], 'SirWeb');
        expect(
          capturedUris.last.queryParameters.containsKey('projects'),
          isFalse,
        );
      },
    );

    test(
      'getWorkItemTypesForProjects y getWorkItemStatesForProjects combinan y deduplican metadatos de varios proyectos',
      () async {
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            final project = req.url.queryParameters['project'] ?? 'SirWeb';
            if (req.url.path == '/tools/azure-devops/workitem-types') {
              if (project == 'App_Intermediarios') {
                return http.Response(
                  jsonEncode({
                    'success': true,
                    'data': [
                      {
                        'name': 'Bug',
                        'project': 'App_Intermediarios',
                        'states': [
                          {'name': 'Active', 'color': '007acc'},
                          {'name': 'Resolved', 'color': 'ff9d00'},
                        ],
                      },
                      {
                        'name': 'User Story',
                        'project': 'App_Intermediarios',
                        'states': [
                          {'name': 'New', 'color': 'b2b2b2'},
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
                      'name': 'Bug',
                      'project': 'SirWeb',
                      'states': [
                        {'name': 'Nuevo', 'color': 'b2b2b2'},
                        {'name': 'Active', 'color': '007acc'},
                      ],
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
                  'data': project == 'App_Intermediarios'
                      ? [
                          {'name': 'Active', 'color': '007acc'},
                          {'name': 'Closed', 'color': '339933'},
                        ]
                      : [
                          {'name': 'Nuevo', 'color': 'b2b2b2'},
                          {'name': 'Active', 'color': '007acc'},
                        ],
                }),
                200,
              );
            }
            return http.Response('Not found', 404);
          }),
        );

        final mergedTypes = await AzureDevOpsService.instance
            .getWorkItemTypesForProjects(['SirWeb', 'App_Intermediarios']);
        expect(mergedTypes.map((t) => t.name).toList(), ['Bug', 'User Story']);
        final bugType = mergedTypes.firstWhere((t) => t.name == 'Bug');
        expect(bugType.states.map((s) => s.name).toSet(), {
          'Nuevo',
          'Active',
          'Resolved',
        });

        final mergedStates = await AzureDevOpsService.instance
            .getWorkItemStatesForProjects(['SirWeb', 'App_Intermediarios']);
        expect(mergedStates.map((s) => s.name).toSet(), {
          'Nuevo',
          'Active',
          'Closed',
        });
      },
    );

    test(
      'getWorkItemHistory consulta /workitems/{id}/historial y parsea updates, cambios de campo, relaciones y participantes',
      () async {
        Uri? capturedUri;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            if (req.url.path ==
                '/tools/azure-devops/workitems/339737/historial') {
              capturedUri = req.url;
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': {
                    'workItemId': 339737,
                    'totalUpdates': 2,
                    'participants': [
                      {
                        'displayName': 'Elvis Oliva',
                        'email': 'eoliva@humano.com.do',
                        'roles': ['Creador', 'Cambió estado'],
                        'eventCount': 2,
                        'lastActivityDate': '2026-12-20T15:30:00Z',
                      },
                    ],
                    'updates': [
                      {
                        'id': 1,
                        'rev': 1,
                        'revisedBy': 'Elvis Oliva',
                        'revisedByEmail': 'eoliva@humano.com.do',
                        'revisedDate': '2026-12-19T10:00:00Z',
                        'changes': [
                          {
                            'fieldReferenceName': 'System.State',
                            'displayName': 'Estado',
                            'newValue': 'Nuevo',
                          },
                        ],
                      },
                      {
                        'id': 2,
                        'rev': 2,
                        'revisedBy': 'Juan Pérez',
                        'revisedByEmail': 'jperez@humano.com.do',
                        'revisedDate': '2026-12-20T15:30:00Z',
                        'changes': [
                          {
                            'fieldReferenceName': 'System.State',
                            'displayName': 'Estado',
                            'oldValue': 'Nuevo',
                            'newValue': 'Desarrollo',
                          },
                        ],
                        'relationsAdded': ['Work Item #340100'],
                        'comment': 'Tomado para desarrollo.',
                      },
                    ],
                  },
                }),
                200,
              );
            }
            return http.Response('Not found', 404);
          }),
        );

        final hist = await AzureDevOpsService.instance.getWorkItemHistory(
          339737,
          top: 50,
        );
        expect(capturedUri?.queryParameters['top'], '50');
        expect(hist.fromFallback, isFalse);
        expect(hist.totalUpdates, 2);
        expect(hist.entries, hasLength(2));
        // Ordenado más reciente primero
        expect(hist.entries.first.rev, 2);
        expect(hist.entries.first.revisedBy, 'Juan Pérez');
        expect(hist.entries.first.changes.first.oldValue, 'Nuevo');
        expect(hist.entries.first.changes.first.newValue, 'Desarrollo');
        expect(hist.entries.first.relationsAdded, ['Work Item #340100']);
        expect(hist.entries.first.comment, 'Tomado para desarrollo.');
        expect(hist.participants.single.displayName, 'Elvis Oliva');
      },
    );
  });

  group('Helpers de vinculación WorkItem', () {
    test(
      'extrae ID exclusivamente desde el número final de la URL (múltiples proyectos)',
      () {
        expect(
          extractAzureDevOpsWorkItemId(
            url:
                'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025',
          ),
          347025,
        );
        expect(
          extractAzureDevOpsWorkItemId(
            url:
                'https://dev.azure.com/humanoseguros/App_Intermediarios/_workitems/edit/347025?foo=bar',
          ),
          347025,
        );
        expect(
          extractAzureDevOpsWorkItemId(url: 'https://matriz.local/ticket/abc'),
          isNull,
        );
        expect(extractAzureDevOpsWorkItemId(url: ''), isNull);
        expect(extractAzureDevOpsWorkItemId(url: null), isNull);
        expect(
          buildAzureDevOpsWorkItemUrl(339737),
          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/339737',
        );
      },
    );

    test(
      'parseAzureDevOpsWorkItemIds soporta ID único, #ID, múltiples IDs, URLs y reporta inválidos',
      () {
        final single = parseAzureDevOpsWorkItemIds('339737');
        expect(single.ids, [339737]);
        expect(single.invalidTokens, isEmpty);

        final withPrefix = parseAzureDevOpsWorkItemIds('#339737, WI-339740');
        expect(withPrefix.ids, [339737, 339740]);
        expect(withPrefix.invalidTokens, isEmpty);

        final mixedAndDedup = parseAzureDevOpsWorkItemIds(
          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025, '
          '339737; #347025 '
          'https://dev.azure.com/humanoseguros/SirWeb/_boards/board/t/SirWeb?workitem=347099 '
          'foo-bar 0',
        );
        expect(mixedAndDedup.ids, [347025, 339737, 347099]);
        expect(mixedAndDedup.invalidTokens, ['foo-bar', '0']);

        final empty = parseAzureDevOpsWorkItemIds('   ');
        expect(empty.ids, isEmpty);
        expect(empty.invalidTokens, isEmpty);
      },
    );

    test(
      'resolveAzureDevOpsProjectName resuelve proyecto por campo explícito, areaPath o URL',
      () {
        expect(
          resolveAzureDevOpsProjectName(
            project: 'SirWeb',
            areaPath: 'Otro\\Area',
            url:
                'https://dev.azure.com/humanoseguros/Tercero/_workitems/edit/1',
          ),
          'SirWeb',
        );
        expect(
          resolveAzureDevOpsProjectName(
            areaPath: r'App_Intermediarios\Backend',
          ),
          'App_Intermediarios',
        );
        expect(
          resolveAzureDevOpsProjectName(areaPath: 'PortalWeb/Frontend'),
          'PortalWeb',
        );
        expect(
          resolveAzureDevOpsProjectName(
            url:
                'https://dev.azure.com/humanoseguros/Mi%20Proyecto/_workitems/edit/347025',
          ),
          'Mi Proyecto',
        );
        expect(
          resolveAzureDevOpsProjectName(url: 'https://matriz.local/ticket/1'),
          isNull,
        );
        expect(resolveAzureDevOpsProjectName(), isNull);
      },
    );
  });

  group('Metadata, campos dinámicos y adjuntos', () {
    test('parsea AzureDevOpsWorkItemTypeMetadata y resuelve campos', () async {
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          expect(req.url.path, '/tools/azure-devops/workitems/339737/metadata');
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'workItemType': 'Product Backlog Item',
                'project': 'SirWeb',
                'states': [
                  {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
                  {
                    'name': 'En Curso',
                    'color': '007acc',
                    'category': 'InProgress',
                  },
                  {'name': 'Hecho', 'color': '339933', 'category': 'Completed'},
                ],
                'fields': [
                  {
                    'referenceName': 'Microsoft.VSTS.Common.AcceptanceCriteria',
                    'name': 'Acceptance Criteria',
                    'type': 'html',
                    'alwaysRequired': false,
                    'allowedValues': [],
                  },
                  {
                    'referenceName': 'Custom.Resolucion',
                    'name': 'Resolución',
                    'type': 'html',
                    'alwaysRequired': false,
                    'allowedValues': [],
                  },
                  {
                    'referenceName': 'Custom.Certificacion',
                    'name': 'Certificación QA',
                    'type': 'string',
                    'alwaysRequired': false,
                    'allowedValues': ['Pendiente', 'Certificado', 'Rechazado'],
                  },
                ],
              },
            }),
            200,
          );
        }),
      );

      final meta = await AzureDevOpsService.instance.getWorkItemMetadata(
        339737,
      );
      expect(meta.workItemType, 'Product Backlog Item');
      expect(meta.states, hasLength(3));
      expect(meta.states[1].color, '007acc');
      expect(
        meta.acceptanceCriteriaField?.referenceName,
        'Microsoft.VSTS.Common.AcceptanceCriteria',
      );
      expect(meta.resolutionField?.referenceName, 'Custom.Resolucion');
      expect(meta.certificationField?.referenceName, 'Custom.Certificacion');
      expect(meta.certificationField?.allowedValues, [
        'Pendiente',
        'Certificado',
        'Rechazado',
      ]);
    });

    test(
      'AzureDevOpsWorkItemDetail extrae adjuntos desde relations cuando attachments no viene',
      () {
        final detail = AzureDevOpsWorkItemDetail.fromJson({
          'summary': {
            'id': 339737,
            'rev': 4,
            'workItemType': 'Task',
            'title': 'Pase',
            'state': 'En Curso',
          },
          'relations': [
            {
              'rel': 'AttachedFile',
              'url':
                  'https://dev.azure.com/org/proj/_apis/wit/attachments/a1b2c3d4-0000-1111-2222-333344445555?fileName=evidencia.pdf',
              'attributes': {
                'name': 'evidencia.pdf',
                'resourceSize': 2048,
                'comment': 'Evidencia QA',
              },
            },
          ],
          'extraFields': {'Custom.Resolucion': '<p>Aplicado</p>'},
        });

        expect(detail.attachments, hasLength(1));
        expect(
          detail.attachments.first.id,
          'a1b2c3d4-0000-1111-2222-333344445555',
        );
        expect(detail.attachments.first.fileName, 'evidencia.pdf');
        expect(detail.attachments.first.size, 2048);
        expect(detail.readExtraField('custom.resolucion'), '<p>Aplicado</p>');
      },
    );

    test(
      'uploadAttachment, downloadAttachment y deleteAttachment llaman a los endpoints correctos',
      () async {
        String? lastMethod;
        Uri? lastUri;
        String? lastRequestBody;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            lastMethod = req.method;
            lastUri = req.url;
            lastRequestBody = req.body;
            if (req.url.path ==
                '/tools/azure-devops/workitems/339737/adjuntos') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': {
                    'id': 'att-guid-1',
                    'fileName': 'captura.png',
                    'url':
                        'https://dev.azure.com/org/proj/_apis/wit/attachments/att-guid-1',
                    'size': 4,
                    'comment': 'Prueba',
                    'relationIndex': 0,
                  },
                }),
                200,
              );
            }
            if (req.url.path == '/tools/azure-devops/adjuntos/att-guid-1') {
              return http.Response.bytes([1, 2, 3, 4], 200);
            }
            if (req.url.path ==
                '/tools/azure-devops/workitems/339737/adjuntos/att-guid-1') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': {'rev': 7},
                }),
                200,
              );
            }
            return http.Response('Not found', 404);
          }),
        );

        final uploaded = await AzureDevOpsService.instance.uploadAttachment(
          339737,
          fileName: 'captura.png',
          bytes: Uint8List.fromList([1, 2, 3, 4]),
          comentario: 'Prueba',
          expectedRev: 5,
          project: 'CoreSalud',
        );
        expect(lastMethod, 'POST');
        expect(lastRequestBody, contains('name="project"'));
        expect(lastRequestBody, contains('CoreSalud'));
        expect(uploaded.id, 'att-guid-1');
        expect(uploaded.fileName, 'captura.png');

        // Sin project: no debe enviar el campo project (backend resuelve System.TeamProject)
        await AzureDevOpsService.instance.uploadAttachment(
          339737,
          fileName: 'captura.png',
          bytes: Uint8List.fromList([1, 2, 3, 4]),
        );
        expect(lastRequestBody, isNot(contains('name="project"')));

        final bytes = await AzureDevOpsService.instance.downloadAttachment(
          'att-guid-1',
          fileName: 'captura.png',
          project: 'CoreSalud',
        );
        expect(lastMethod, 'GET');
        expect(lastUri?.queryParameters['fileName'], 'captura.png');
        expect(lastUri?.queryParameters['project'], 'CoreSalud');
        expect(bytes, [1, 2, 3, 4]);

        // Sin project: omite el query param para usar endpoint de organización
        await AzureDevOpsService.instance.downloadAttachment(
          'att-guid-1',
          fileName: 'captura.png',
        );
        expect(lastUri?.queryParameters['fileName'], 'captura.png');
        expect(lastUri?.queryParameters.containsKey('project'), isFalse);

        await AzureDevOpsService.instance.deleteAttachment(
          339737,
          'att-guid-1',
          expectedRev: 6,
        );
        expect(lastMethod, 'DELETE');
        expect(lastUri?.queryParameters['expectedRev'], '6');
      },
    );

    test(
      'uploadInlineAttachment envía POST /adjuntos/subir sin adjuntar al Work Item',
      () async {
        String? lastMethod;
        Uri? lastUri;
        String? lastRequestBody;
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            lastMethod = req.method;
            lastUri = req.url;
            lastRequestBody = latin1.decode(req.bodyBytes);
            if (req.url.path == '/tools/azure-devops/adjuntos/subir') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'message': "Archivo 'captura.png' subido exitosamente.",
                  'data': {
                    'id': 'inline-guid-1',
                    'fileName': 'captura.png',
                    'url':
                        'https://dev.azure.com/org/CoreSalud/_apis/wit/attachments/inline-guid-1',
                    'size': 4,
                    'comment': null,
                    'relationIndex': -1,
                  },
                }),
                200,
              );
            }
            return http.Response('Not found', 404);
          }),
        );

        final uploaded = await AzureDevOpsService.instance
            .uploadInlineAttachment(
              fileName: 'captura.png',
              bytes: Uint8List.fromList([137, 80, 78, 71]),
              project: 'CoreSalud',
              workItemId: 339737,
              usuarioEjecuta: 'DOMAIN\\EOLIVA',
            );
        expect(lastMethod, 'POST');
        expect(lastUri?.path, '/tools/azure-devops/adjuntos/subir');
        expect(lastRequestBody, contains('name="fileName"'));
        expect(lastRequestBody, contains('captura.png'));
        expect(lastRequestBody, contains('name="project"'));
        expect(lastRequestBody, contains('CoreSalud'));
        expect(lastRequestBody, contains('name="workItemId"'));
        expect(lastRequestBody, contains('339737'));
        expect(lastRequestBody, contains('name="usuarioEjecuta"'));
        expect(lastRequestBody, contains('eoliva'));
        expect(uploaded.id, 'inline-guid-1');
        expect(uploaded.relationIndex, -1);
        expect(
          uploaded.url,
          'https://dev.azure.com/org/CoreSalud/_apis/wit/attachments/inline-guid-1',
        );
      },
    );

    test(
      'eliminarComentario envía DELETE con headers de auth, query params y acepta 200/204',
      () async {
        await AzureDevOpsAuthService.instance.saveCredentials(
          mode: AzureDevOpsAuthMode.pat,
          token: 'pat-delete-comment',
        );

        String? lastMethod;
        Uri? lastUri;
        Map<String, String>? lastHeaders;

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            lastMethod = req.method;
            lastUri = req.url;
            lastHeaders = req.headers;
            if (req.url.path ==
                '/tools/azure-devops/workitems/339737/comentarios/42') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'message': 'Comentario #42 eliminado exitosamente.',
                }),
                200,
              );
            }
            if (req.url.path ==
                '/tools/azure-devops/workitems/339737/comentarios/43') {
              return http.Response('', 204);
            }
            return http.Response(
              jsonEncode({'success': false, 'error': 'No encontrado'}),
              404,
            );
          }),
        );

        await AzureDevOpsService.instance.eliminarComentario(
          339737,
          42,
          usuarioEjecuta: 'DOMAIN\\EOLIVA',
          ticketDespliegueId: 'tk-339737',
          notificarInvolucrados: false,
        );
        expect(lastMethod, 'DELETE');
        expect(
          lastUri?.path,
          '/tools/azure-devops/workitems/339737/comentarios/42',
        );
        expect(lastUri?.queryParameters['usuarioEjecuta'], 'eoliva');
        expect(lastUri?.queryParameters['ticketDespliegueId'], 'tk-339737');
        expect(lastUri?.queryParameters['notificarInvolucrados'], 'false');
        expect(lastHeaders?['X-AzDo-Pat'], 'pat-delete-comment');

        // También debe aceptar 204 No Content con cuerpo vacío y default notificarInvolucrados=true
        await AzureDevOpsService.instance.eliminarComentario(339737, 43);
        expect(lastMethod, 'DELETE');
        expect(
          lastUri?.path,
          '/tools/azure-devops/workitems/339737/comentarios/43',
        );
        expect(lastUri?.queryParameters['notificarInvolucrados'], 'true');
        expect(
          lastUri?.queryParameters.containsKey('ticketDespliegueId'),
          isFalse,
        );
      },
    );

    test(
      'eliminarComentario valida commentId <= 0 y clasifica errores 403/404',
      () async {
        await expectLater(
          AzureDevOpsService.instance.eliminarComentario(339737, 0),
          throwsA(isA<AzureDevOpsApiException>()),
        );

        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            if (req.url.path.endsWith('/comentarios/99')) {
              return http.Response(
                jsonEncode({
                  'success': false,
                  'error': 'Sin permisos para eliminar comentario',
                }),
                403,
              );
            }
            return http.Response(
              jsonEncode({
                'success': false,
                'error': 'Comentario no encontrado',
              }),
              404,
            );
          }),
        );

        await expectLater(
          AzureDevOpsService.instance.eliminarComentario(339737, 99),
          throwsA(
            isA<AzureDevOpsApiException>()
                .having((e) => e.isAuthError, 'isAuthError', isTrue)
                .having((e) => e.statusCode, 'statusCode', 403),
          ),
        );

        await expectLater(
          AzureDevOpsService.instance.eliminarComentario(339737, 100),
          throwsA(
            isA<AzureDevOpsApiException>()
                .having((e) => e.isNotFound, 'isNotFound', isTrue)
                .having((e) => e.statusCode, 'statusCode', 404),
          ),
        );
      },
    );

    test(
      'normalizeDevOpsRichTextToMarkdown separa bloques div/p y markdownToDevOpsHtml convierte de vuelta',
      () {
        const html =
            '<div>Primer bloque</div><div>Segundo bloque</div><ul><li>Item 1</li><li>Item 2</li></ul>';
        final md = normalizeDevOpsRichTextToMarkdown(html);
        expect(md, contains('Primer bloque\n\nSegundo bloque'));
        expect(md, contains('- Item 1'));
        expect(md, contains('- Item 2'));

        final backToHtml = markdownToDevOpsHtml('## Título\n\n- **Aprobado**');
        expect(backToHtml, contains('<h2>Título</h2>'));
        expect(backToHtml, contains('<strong>Aprobado</strong>'));
      },
    );

    test(
      'normalizeDevOpsRichTextToMarkdown preserva listas anidadas directas, negrita multipárrafo e imágenes en <li>',
      () {
        const complexHtml = '''
<b><p>Encabezado uno</p><p>Párrafo dos</p></b>
<ul>
  <li>Paso principal <img src="https://dev.azure.com/img1.png" alt="captura" /></li>
  <ul>
    <li>Subpaso anidado directo</li>
  </ul>
  <div>Nota adicional dentro de la lista</div>
</ul>
<ol>
  <li>Primero</li>
  <ol><li>Sub-ordenado</li></ol>
</ol>
''';
        final md = normalizeDevOpsRichTextToMarkdown(complexHtml);
        expect(md, contains('**Encabezado uno**'));
        expect(md, contains('**Párrafo dos**'));
        expect(md, contains('Paso principal'));
        expect(md, contains('![captura](https://dev.azure.com/img1.png)'));
        expect(md, contains('Subpaso anidado directo'));
        expect(md, contains('Nota adicional dentro de la lista'));
        expect(md, contains('1. Primero'));
        expect(md, contains('Sub-ordenado'));
      },
    );
  });
}

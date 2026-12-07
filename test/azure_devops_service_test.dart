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
          estados: 'Prueba,En Curso',
          excluirEstados: 'Hecho,Closed',
          workItemTypes: 'Product Backlog Item,Solicitud Mesa Ayuda',
          fechaDesde: '2026-11-01',
          fechaHasta: '2026-11-30',
          top: 25,
          pagina: 1,
        );
        await AzureDevOpsService.instance.getPasesRegistrados(
          estados: '   ',
          excluirEstados: '',
          workItemTypes: '   ',
          fechaDesde: '  ',
          fechaHasta: '',
          top: 25,
          pagina: 1,
        );

        expect(capturedQueries[0]['estados'], 'Prueba,En Curso');
        expect(capturedQueries[0]['excluirEstados'], 'Hecho,Closed');
        expect(
          capturedQueries[0]['workItemTypes'],
          'Product Backlog Item,Solicitud Mesa Ayuda',
        );
        expect(capturedQueries[0]['fechaDesde'], '2026-11-01');
        expect(capturedQueries[0]['fechaHasta'], '2026-11-30');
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
          estados: 'Prueba',
          excluirEstados: 'Hecho,Closed',
          workItemTypes: 'Product Backlog Item,Bug',
          assignedTo: '  eoliva@empresa.com  ',
          top: 50,
        );
        await AzureDevOpsService.instance.getWorkItemsPase(
          estados: '  ',
          excluirEstados: '',
          workItemTypes: '',
          assignedTo: '   ',
          top: 50,
        );

        expect(capturedQueries[0]['estados'], 'Prueba');
        expect(capturedQueries[0]['excluirEstados'], 'Hecho,Closed');
        expect(capturedQueries[0]['workItemTypes'], 'Product Backlog Item,Bug');
        expect(capturedQueries[0]['assignedTo'], 'eoliva@empresa.com');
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
      'getWorkItemStates consulta el endpoint real, cachea por tipos y parsea color y category',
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
        final refreshed = await AzureDevOpsService.instance.getWorkItemStates(
          workItemTypes: 'Product Backlog Item, Bug',
          forceRefresh: true,
        );

        expect(callCount, 2);
        expect(capturedQueries[0]['workItemTypes'], 'Product Backlog Item,Bug');
        expect(first.map((e) => e.name).toList(), [
          'Nuevo',
          'Desarrollo',
          'Prueba',
          'Hecho',
        ]);
        expect(first[1].color, '007acc');
        expect(first[1].category, 'InProgress');
        expect(cached.length, 4);
        expect(refreshed.length, 4);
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
        expect(
          AzureDevOpsApiException.looksLikeAuthError(
            'Azure DevOps devolvió HTTP 401 Unauthorized',
          ),
          isTrue,
        );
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
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((req) async {
            lastMethod = req.method;
            lastUri = req.url;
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
        );
        expect(lastMethod, 'POST');
        expect(uploaded.id, 'att-guid-1');
        expect(uploaded.fileName, 'captura.png');

        final bytes = await AzureDevOpsService.instance.downloadAttachment(
          'att-guid-1',
          fileName: 'captura.png',
        );
        expect(lastMethod, 'GET');
        expect(lastUri?.queryParameters['fileName'], 'captura.png');
        expect(bytes, [1, 2, 3, 4]);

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

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/devops_user_mention_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_quick_action_dialogs.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_card_menu.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_editor.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_mention_utils.dart';

Map<String, dynamic> _detailPayload({
  int id = 301,
  String? project,
  String workItemType = 'Solicitud Mesa Ayuda',
  String state = 'Prueba',
  String? certValue = '<p>Pendiente de evidencia QA</p>',
}) {
  return {
    'summary': {
      'id': id,
      'rev': 7,
      'project': ?project,
      'workItemType': workItemType,
      'title': 'Pase rápido #$id',
      'state': state,
      'reason': 'Moved to state $state',
      'assignedTo': 'Erick Oliva',
      'tags': ['SIRWEB'],
    },
    'description': '<p>Descripción de prueba</p>',
    'extraFields': {'Custom.Certificacion': ?certValue},
    'relations': [],
    'comments': [],
    'attachments': [],
  };
}

Map<String, dynamic> _metadataPayload({
  required String workItemType,
  bool withTextCertification = true,
  bool withBoolCertification = false,
}) {
  return {
    'workItemType': workItemType,
    'states': [
      {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
      {'name': 'Prueba', 'color': '007acc', 'category': 'InProgress'},
      {'name': 'Certificado', 'color': '339933', 'category': 'Resolved'},
      {'name': 'Hecho', 'color': '107c10', 'category': 'Completed'},
    ],
    'fields': [
      {
        'referenceName': 'System.Description',
        'name': 'Descripción',
        'type': 'html',
        'alwaysRequired': false,
        'allowedValues': [],
      },
      if (withTextCertification)
        {
          'referenceName': 'Custom.Certificacion',
          'name': 'Certificación',
          'type': 'html',
          'alwaysRequired': false,
          'allowedValues': ['Pendiente', 'Certificado', 'Observado'],
        },
      if (withBoolCertification)
        {
          'referenceName': 'Custom.Certificacion',
          'name': 'Certificación',
          'type': 'boolean',
          'alwaysRequired': false,
          'allowedValues': [],
        },
    ],
  };
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NoteService.setHttpClientForTesting(
      MockClient((_) async => http.Response('{}', 200)),
    );
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    await AzureDevOpsAuthService.instance.saveCredentials(
      mode: AzureDevOpsAuthMode.pat,
      token: 'pat-quick-dialogs-test',
    );
  });

  tearDown(() {
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    NoteService.setHttpClientForTesting(null);
    ConnectionStatusService.instance.stopHeartbeatForTesting();
  });

  test(
    'local and tracked identity searches retain their separate contracts',
    () async {
      final paths = <String>[];
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          paths.add(req.url.path);
          final item = {
            'id': 'id-1',
            'displayName': 'Elena',
            'uniqueName': 'elena@example.com',
          };
          return http.Response(
            jsonEncode({
              'success': true,
              'data': [item, item],
            }),
            200,
          );
        }),
      );
      final local = await AzureDevOpsService.instance.searchIdentities(
        query: 'elena',
      );
      final tracked = await AzureDevOpsService.instance.searchMentionIdentities(
        query: 'elena',
      );
      expect(local.first['id'], 'id-1');
      expect(local.length, 2);
      expect(tracked.single.id, 'id-1');
      expect(paths, [
        '/tools/azure-devops/identidades',
        '/tools/azure-devops/identities',
      ]);
    },
  );

  test(
    'tracked mentions retain identity without changing code spans',
    () async {
      DevOpsUserMentionService.instance.resetForTesting();
      addTearDown(DevOpsUserMentionService.instance.resetForTesting);
      AzureDevOpsService.setHttpClientForTesting(
        MockClient(
          (_) async => http.Response('{"success":true,"data":[]}', 200),
        ),
      );
      final tracker = DevOpsMentionTracker()
        ..register(
          const AzureDevOpsIdentity(id: 'selected-id', displayName: 'Elena'),
        );
      final html = await formatTrackedDevOpsCommentToHtml(
        'Hola @Elena y `@Elena`',
        tracker: tracker,
      );
      expect(html, contains('data-vss-mention="version:2.0,selected-id"'));
      expect(html, contains('<code>@Elena</code>'));
      expect('data-vss-mention'.allMatches(html).length, 1);
      DevOpsUserMentionService.instance.registerUser(
        displayName: 'Elena',
        identityId: 'other-id',
      );
      final existing = await formatTrackedDevOpsCommentToHtml(
        'Hola @Elena',
        tracker: tracker,
      );
      expect(existing, contains('data-vss-mention="version:2.0,selected-id"'));
      expect(existing, isNot(contains('other-id')));
    },
  );

  test(
    'prefetchMetadataForTypes cachea 1 request por tipo y distingue hasCertificationCommentBox',
    () async {
      int metadataRequests = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/metadata')) {
            metadataRequests++;
            if (req.url.path.contains('/workitems/101/')) {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': _metadataPayload(
                    workItemType: 'Solicitud Mesa Ayuda',
                    withTextCertification: true,
                  ),
                }),
                200,
              );
            }
            if (req.url.path.contains('/workitems/202/')) {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': _metadataPayload(
                    workItemType: 'Bug',
                    withTextCertification: false,
                    withBoolCertification: true,
                  ),
                }),
                200,
              );
            }
            if (req.url.path.contains('/workitems/303/')) {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': _metadataPayload(
                    workItemType: 'Task',
                    withTextCertification: false,
                  ),
                }),
                200,
              );
            }
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      final firstUpdated = await AzureDevOpsService.instance
          .prefetchMetadataForTypes({
            'Solicitud Mesa Ayuda': 101,
            'Bug': 202,
            'Task': 303,
          });
      expect(firstUpdated, isTrue);
      expect(metadataRequests, 3);

      // Segunda invocación para los mismos tipos no debe hacer nuevas llamadas HTTP
      final secondUpdated = await AzureDevOpsService.instance
          .prefetchMetadataForTypes({'solicitud mesa ayuda': 999, 'BUG': 888});
      expect(secondUpdated, isFalse);
      expect(metadataRequests, 3);

      expect(
        AzureDevOpsService.instance
            .getCachedMetadataForType('Solicitud Mesa Ayuda')
            ?.hasCertificationCommentBox,
        isTrue,
      );
      expect(
        AzureDevOpsService.instance
            .getCachedMetadataForType('Bug')
            ?.hasCertificationCommentBox,
        isFalse,
      );
      expect(
        AzureDevOpsService.instance
            .getCachedMetadataForType('Task')
            ?.hasCertificationCommentBox,
        isFalse,
      );
    },
  );

  testWidgets(
    'showAzureDevOpsStateChangeDialog cambia estado con MenuAnchor, motivo, comentario y emoji',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? sentEstadoBody;
      bool mutatedCalled = false;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/301/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _metadataPayload(workItemType: 'Solicitud Mesa Ayuda'),
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/301')) {
            return http.Response(
              jsonEncode({'success': true, 'data': _detailPayload(id: 301)}),
              200,
            );
          }
          if (req.method == 'POST' &&
              req.url.path.endsWith('/workitems/301/estado')) {
            sentEstadoBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 301,
                  'rev': 8,
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'title': 'Pase rápido #301',
                  'state': sentEstadoBody!['nuevoEstado'],
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      AzureDevOpsWorkItemSummary? dialogResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 301,
                      ticketDespliegueId: 'tk-301',
                      initialState: 'Prueba',
                      workItemTitle: 'Pase rápido #301',
                      workItemType: 'Solicitud Mesa Ayuda',
                      onMutated: () => mutatedCalled = true,
                    );
                  },
                  child: const Text('Abrir estado'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir estado'));
      await tester.pumpAndSettle();

      expect(find.text('Cambiar estado · Work Item #301'), findsOneWidget);
      expect(find.byType(MenuAnchor), findsOneWidget);

      // Seleccionar estado "Certificado" desde MenuAnchor
      await tester.tap(find.byType(MenuAnchor));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'Certificado'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.compare_arrows_rounded), findsOneWidget);

      // Escribir motivo
      await tester.enterText(
        find.widgetWithText(TextField, 'Motivo (opcional)'),
        'Aprobado en QA',
      );
      await tester.pumpAndSettle();

      // Escribir comentario y agregar emoji
      final commentField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor),
        matching: find.byType(TextField),
      );
      await tester.enterText(commentField, 'Listo para producción ');
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byTooltip('Insertar emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Insertar emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('✅'));
      await tester.pumpAndSettle();

      // Enviar cambio de estado
      await tester.tap(find.text('Aplicar estado'));
      await tester.pumpAndSettle();

      expect(sentEstadoBody, isNotNull);
      expect(sentEstadoBody!['nuevoEstado'], 'Certificado');
      expect(sentEstadoBody!['motivo'], 'Aprobado en QA');
      expect(sentEstadoBody!['comentario'], contains('✅'));
      expect(sentEstadoBody!['expectedRev'], 7);
      expect(mutatedCalled, isTrue);
      expect(dialogResult?.state, 'Certificado');
    },
  );

  testWidgets(
    'showAzureDevOpsCertificationDialog edita Custom.Certificacion y guarda PATCH con auditoría',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? sentPatchBody;
      bool mutatedCalled = false;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/302/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _metadataPayload(workItemType: 'Solicitud Mesa Ayuda'),
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/302')) {
            return http.Response(
              jsonEncode({'success': true, 'data': _detailPayload(id: 302)}),
              200,
            );
          }
          if (req.method == 'PATCH' &&
              req.url.path.endsWith('/workitems/302')) {
            sentPatchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 302,
                  'rev': 8,
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'title': 'Pase rápido #302',
                  'state': 'Prueba',
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      AzureDevOpsWorkItemSummary? dialogResult;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    dialogResult = await showAzureDevOpsCertificationDialog(
                      ctx,
                      workItemId: 302,
                      ticketDespliegueId: 'tk-302',
                      workItemTitle: 'Pase rápido #302',
                      workItemType: 'Solicitud Mesa Ayuda',
                      onMutated: () => mutatedCalled = true,
                    );
                  },
                  child: const Text('Abrir certificación'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir certificación'));
      await tester.pumpAndSettle();

      expect(find.text('Certificación · Work Item #302'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'Certificado'), findsOneWidget);

      // Editar texto de certificación
      final certField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor).first,
        matching: find.byType(TextField),
      );
      await tester.enterText(certField, '**QA Certificado** sin observaciones');
      await tester.pumpAndSettle();

      // Agregar comentario de auditoría (ahora también DevOpsMarkdownEditor)
      final auditField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor).last,
        matching: find.byType(TextField),
      );
      await tester.enterText(auditField, 'Evidencia cargada desde consulta');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Guardar certificación'));
      await tester.pumpAndSettle();

      expect(sentPatchBody, isNotNull);
      final extra =
          sentPatchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      expect(
        extra['Custom.Certificacion'],
        contains('<strong>QA Certificado</strong>'),
      );
      expect(
        sentPatchBody!['comentario'],
        '<p>Evidencia cargada desde consulta</p>',
      );
      expect(sentPatchBody!['expectedRev'], 7);
      expect(mutatedCalled, isTrue);
      expect(dialogResult?.id, 302);
    },
  );

  testWidgets(
    'showAzureDevOpsCertificationDialog sube imagen inline por /adjuntos/subir propagando project sin alterar expectedRev del PATCH',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? uploadBody;
      Map<String, dynamic>? sentPatchBody;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/303/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _metadataPayload(workItemType: 'Solicitud Mesa Ayuda'),
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/303')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _detailPayload(id: 303, project: 'CoreSalud'),
              }),
              200,
            );
          }
          if (req.method == 'POST' &&
              req.url.path.endsWith('/adjuntos/subir')) {
            uploadBody = latin1.decode(req.bodyBytes);
            return http.Response(
              jsonEncode({
                'success': true,
                'message': "Archivo 'evidencia.png' subido exitosamente.",
                'data': {
                  'id': 'att-cert-1',
                  'fileName': 'evidencia.png',
                  'url':
                      'https://dev.azure.com/org/CoreSalud/_apis/wit/attachments/att-cert-1',
                  'size': 4,
                  'comment': null,
                  'relationIndex': -1,
                },
              }),
              200,
            );
          }
          if (req.method == 'PATCH' &&
              req.url.path.endsWith('/workitems/303')) {
            sentPatchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 303,
                  'rev': 8,
                  'project': 'CoreSalud',
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'title': 'Pase rápido #303',
                  'state': 'Prueba',
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsCertificationDialog(
                      ctx,
                      workItemId: 303,
                      workItemTitle: 'Pase rápido #303',
                      workItemType: 'Solicitud Mesa Ayuda',
                    );
                  },
                  child: const Text('Abrir certificación'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir certificación'));
      await tester.pumpAndSettle();

      final editor = tester.widget<DevOpsMarkdownEditor>(
        find.byType(DevOpsMarkdownEditor).first,
      );
      expect(editor.onUploadImage, isNotNull);

      final url = await editor.onUploadImage!(
        'evidencia.png',
        Uint8List.fromList([137, 80, 78, 71]),
      );
      await tester.pumpAndSettle();

      expect(
        url,
        'https://dev.azure.com/org/CoreSalud/_apis/wit/attachments/att-cert-1',
      );
      expect(uploadBody, contains('name="project"'));
      expect(uploadBody, contains('CoreSalud'));
      expect(uploadBody, contains('name="workItemId"'));
      expect(uploadBody, contains('303'));

      final certField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor).first,
        matching: find.byType(TextField),
      );
      await tester.enterText(
        certField,
        'Evidencia adjunta: ![evidencia]($url)',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Guardar certificación'));
      await tester.pumpAndSettle();

      expect(sentPatchBody, isNotNull);
      // /adjuntos/subir no modifica el Work Item, por lo que rev sigue siendo 7.
      expect(sentPatchBody!['expectedRev'], 7);
      final campos =
          sentPatchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      expect(
        campos['Custom.Certificacion'],
        contains(
          '<img src="https://dev.azure.com/org/CoreSalud/_apis/wit/attachments/att-cert-1" alt="evidencia"',
        ),
      );
    },
  );

  testWidgets(
    'showAzureDevOpsCertificationDialog convierte imagen pegada a HTML aunque metadata de Custom.Certification venga sin type html',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? sentPatchBody;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/309/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'states': [
                    {
                      'name': 'Prueba',
                      'color': '007acc',
                      'category': 'InProgress',
                    },
                  ],
                  'fields': [
                    {
                      'referenceName': 'Custom.Certification',
                      'name': 'Certification',
                      'type': 'plainText',
                      'alwaysRequired': false,
                      'allowedValues': [],
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/309')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _detailPayload(id: 309, project: 'SirWeb'),
              }),
              200,
            );
          }
          if (req.method == 'PATCH' &&
              req.url.path.endsWith('/workitems/309')) {
            sentPatchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 309,
                  'rev': 8,
                  'project': 'SirWeb',
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'title': 'Pase #309',
                  'state': 'Prueba',
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsCertificationDialog(
                      ctx,
                      workItemId: 309,
                      workItemTitle: 'Pase #309',
                      workItemType: 'Solicitud Mesa Ayuda',
                    );
                  },
                  child: const Text('Abrir certificación 309'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir certificación 309'));
      await tester.pumpAndSettle();

      const imgUrl =
          'https://dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/att-309?fileName=captura.png';
      final certField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor).first,
        matching: find.byType(TextField),
      );
      await tester.enterText(certField, '![captura.png]($imgUrl)');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Guardar certificación'));
      await tester.pumpAndSettle();

      expect(sentPatchBody, isNotNull);
      final campos =
          sentPatchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      expect(
        campos['Custom.Certification'],
        contains('<img src="$imgUrl" alt="captura.png"'),
      );
      expect(campos['Custom.Certification'], isNot(contains('![captura.png]')));
    },
  );

  testWidgets(
    'DeployTicketCardMenu muestra Cambiar estado y condiciona Certificación según callback',
    (tester) async {
      final ticket = DeployTicket(
        id: 'tk-1',
        numeroSolicitud: '1001',
        tipoSolicitud: 'Mesa Ayuda',
        autoriza: 'AUT',
        usuarioCrea: 'EOLIVA',
        database: 'DESA',
        databaseDestino: 'PROD',
      );

      bool stateClicked = false;
      bool certClicked = false;
      bool commentClicked = false;

      // Caso 1: Con los 3 callbacks (tipo con caja de certificación)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeployTicketCardMenu(
                ticket: ticket,
                onChangeWorkItemState: () => stateClicked = true,
                onCertifyWorkItem: () => certClicked = true,
                onCommentWorkItem: () => commentClicked = true,
                onCreateHotfix: () {},
                onPushHotfix: () {},
                onExport: () {},
                onCreateFolder: () {},
                onCopyIndex: () {},
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      expect(find.text('Cambiar estado Work Item'), findsOneWidget);
      expect(find.text('Certificación Work Item'), findsOneWidget);
      expect(find.text('Comentarios Work Item'), findsOneWidget);

      await tester.tap(find.text('Certificación Work Item'));
      await tester.pumpAndSettle();
      expect(certClicked, isTrue);

      // Reabrir y probar Cambiar estado
      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cambiar estado Work Item'));
      await tester.pumpAndSettle();
      expect(stateClicked, isTrue);

      // Reabrir y probar Comentarios
      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Comentarios Work Item'));
      await tester.pumpAndSettle();
      expect(commentClicked, isTrue);

      // Caso 2: Estado + Comentarios sin Certificación (tipo sin caja de certificación)
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeployTicketCardMenu(
                ticket: ticket,
                onChangeWorkItemState: () {},
                onCertifyWorkItem: null,
                onCommentWorkItem: () {},
                onCreateHotfix: () {},
                onPushHotfix: () {},
                onExport: () {},
                onCreateFolder: () {},
                onCopyIndex: () {},
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      expect(find.text('Cambiar estado Work Item'), findsOneWidget);
      expect(find.text('Certificación Work Item'), findsNothing);
      expect(find.text('Comentarios Work Item'), findsOneWidget);
    },
  );

  testWidgets(
    'showAzureDevOpsCommentsDialog separa Histórico y Nuevo comentario, publica con emoji y refresca histórico',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? sentCommentBody;
      bool mutatedCalled = false;
      final commentsStore = <Map<String, dynamic>>[
        {
          'id': 1,
          'text': '<p>Comentario inicial de QA</p>',
          'createdBy': 'Ana QA',
          'createdByEmail': 'ana@empresa.com',
          'createdDate': '2026-12-05T10:00:00Z',
        },
      ];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/305')) {
            final payload = _detailPayload(id: 305);
            payload['comments'] = commentsStore;
            return http.Response(
              jsonEncode({'success': true, 'data': payload}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'POST' &&
              req.url.path.endsWith('/workitems/305/comentarios')) {
            sentCommentBody = jsonDecode(req.body) as Map<String, dynamic>;
            final created = {
              'id': 2,
              'text': sentCommentBody!['comentario'],
              'createdBy': 'Erick Oliva',
              'createdByEmail': 'eoliva@empresa.com',
              'createdDate': '2026-12-06T12:00:00Z',
            };
            commentsStore.add(created);
            return http.Response(
              jsonEncode({'success': true, 'data': created}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsCommentsDialog(
                      ctx,
                      workItemId: 305,
                      ticketDespliegueId: 'tk-305',
                      workItemTitle: 'Pase rápido #305',
                      workItemType: 'Solicitud Mesa Ayuda',
                      onMutated: () => mutatedCalled = true,
                    );
                  },
                  child: const Text('Abrir comentarios'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir comentarios'));
      await tester.pumpAndSettle();

      // 1) Verifica vista tipo chat: histórico y compositor visibles a la vez
      expect(find.text('Comentarios · Work Item #305'), findsOneWidget);
      expect(find.text('1 mensaje'), findsOneWidget);
      expect(find.text('Ana QA'), findsOneWidget);
      expect(find.textContaining('Comentario inicial de QA'), findsOneWidget);
      expect(find.byType(DevOpsMarkdownEditor), findsOneWidget);

      // 2) Verifica controles de ventana flotante: minimizar, restaurar, maximizar
      expect(find.byTooltip('Minimizar'), findsOneWidget);
      expect(find.byTooltip('Maximizar (F11)'), findsOneWidget);

      await tester.tap(find.byTooltip('Minimizar'));
      await tester.pumpAndSettle();
      expect(find.text('Chat #305'), findsOneWidget);

      await tester.tap(find.text('Chat #305'));
      await tester.pumpAndSettle();
      expect(find.text('Comentarios · Work Item #305'), findsOneWidget);

      await tester.tap(find.byTooltip('Maximizar (F11)'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Restaurar (F11)'), findsOneWidget);

      await tester.tap(find.byTooltip('Restaurar (F11)'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Maximizar (F11)'), findsOneWidget);

      // 3) Escribir comentario directamente en la caja inferior con emoji
      final editorField = find.descendant(
        of: find.byType(DevOpsMarkdownEditor),
        matching: find.byType(TextField),
      );
      await tester.enterText(editorField, '**Validado** en ambiente QA ');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Insertar emoji'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('✅'));
      await tester.pumpAndSettle();

      // 4) Enviar comentario y verificar actualización en el chat
      await tester.tap(find.text('Comentar #305'));
      await tester.pumpAndSettle();

      expect(sentCommentBody, isNotNull);
      expect(
        sentCommentBody!['comentario'],
        contains('<strong>Validado</strong>'),
      );
      expect(sentCommentBody!['comentario'], contains('✅'));
      expect(mutatedCalled, isTrue);

      expect(find.text('2 mensajes'), findsOneWidget);
      expect(find.text('Erick Oliva'), findsOneWidget);
    },
  );

  testWidgets(
    'showAzureDevOpsCommentsDialog exige confirmación antes de eliminar y refresca histórico al confirmar',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      int deleteCalls = 0;
      int? deletedCommentId;
      bool mutatedCalled = false;
      final commentsStore = <Map<String, dynamic>>[
        {
          'id': 11,
          'text': '<p>Comentario de Ana QA</p>',
          'createdBy': 'Ana QA',
          'createdByEmail': 'ana@empresa.com',
          'createdDate': '2026-12-05T10:00:00Z',
        },
        {
          'id': 12,
          'text': '<p>Comentario propio a eliminar</p>',
          'createdBy': 'Elvis Oliva',
          'createdByEmail': 'eoliva@empresa.com',
          'createdDate': '2026-12-06T11:00:00Z',
        },
      ];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/306')) {
            final payload = _detailPayload(id: 306);
            payload['comments'] = List<Map<String, dynamic>>.from(
              commentsStore,
            );
            return http.Response(
              jsonEncode({'success': true, 'data': payload}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'DELETE' &&
              req.url.path.contains('/workitems/306/comentarios/')) {
            deleteCalls++;
            deletedCommentId = int.tryParse(req.url.pathSegments.last);
            commentsStore.removeWhere((c) => c['id'] == deletedCommentId);
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'deleted': true},
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsCommentsDialog(
                      ctx,
                      workItemId: 306,
                      ticketDespliegueId: 'tk-306',
                      onMutated: () => mutatedCalled = true,
                    );
                  },
                  child: const Text('Abrir comentarios 306'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir comentarios 306'));
      await tester.pumpAndSettle();

      expect(find.text('2 mensajes'), findsOneWidget);
      final deleteButtons = find.byTooltip('Eliminar comentario');
      expect(deleteButtons, findsNWidgets(2));

      // 1) Abrir confirmación en comentario de otro autor y cancelar → no debe llamar DELETE
      await tester.tap(deleteButtons.first);
      await tester.pumpAndSettle();
      expect(find.text('Eliminar comentario'), findsOneWidget);
      expect(
        find.textContaining('Este comentario pertenece a otro usuario'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      expect(deleteCalls, 0);
      expect(find.text('2 mensajes'), findsOneWidget);

      // 2) Abrir confirmación en el segundo comentario y confirmar → debe llamar DELETE y refrescar
      await tester.tap(deleteButtons.last);
      await tester.pumpAndSettle();
      expect(find.text('Eliminar comentario'), findsOneWidget);
      await tester.tap(find.text('Eliminar'));
      await tester.pumpAndSettle();

      expect(deleteCalls, 1);
      expect(deletedCommentId, 12);
      expect(mutatedCalled, isTrue);
      expect(find.text('1 mensaje'), findsOneWidget);
      expect(find.textContaining('Comentario propio a eliminar'), findsNothing);
    },
  );

  testWidgets(
    'Mesa de Ayuda al pasar a Hecho abre diálogo opcional, anexa System Info y encadena rev al cambiar estado',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Map<String, dynamic>? sentPatchBody;
      Map<String, dynamic>? sentStateBody;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/401')) {
            final payload = _detailPayload(
              id: 401,
              workItemType: 'Mesa de Ayuda',
              state: 'Prueba',
            );
            (payload['extraFields']
                    as Map<String, dynamic>)['Microsoft.VSTS.TCM.SystemInfo'] =
                '<p>Dato previo de soporte</p>';
            return http.Response(
              jsonEncode({'success': true, 'data': payload}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/metadata')) {
            final meta = _metadataPayload(workItemType: 'Mesa de Ayuda');
            (meta['fields'] as List).add({
              'referenceName': 'Microsoft.VSTS.TCM.SystemInfo',
              'name': 'System Info',
              'type': 'html',
              'alwaysRequired': false,
              'allowedValues': [],
            });
            return http.Response(
              jsonEncode({'success': true, 'data': meta}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'PATCH' &&
              req.url.path.endsWith('/workitems/401')) {
            sentPatchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 401,
                  'rev': 8,
                  'workItemType': 'Mesa de Ayuda',
                  'title': 'Pase rápido #401',
                  'state': 'Prueba',
                },
              }),
              200,
            );
          }
          if (req.method == 'POST' &&
              req.url.path.endsWith('/workitems/401/estado')) {
            sentStateBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 401,
                  'rev': 9,
                  'workItemType': 'Mesa de Ayuda',
                  'title': 'Pase rápido #401',
                  'state': 'Hecho',
                },
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      AzureDevOpsWorkItemSummary? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () async {
                    result = await showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 401,
                      initialState: 'Prueba',
                      workItemTitle: 'Pase rápido #401',
                      workItemType: 'Mesa de Ayuda',
                    );
                  },
                  child: const Text('Abrir estado MA'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir estado MA'));
      await tester.pumpAndSettle();

      // Cambiar estado a Hecho en el combobox: debe abrir el diálogo de cierre técnico de inmediato
      await tester.tap(find.text('Prueba').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hecho').last);
      await tester.pumpAndSettle();

      // Debe abrirse el diálogo opcional de cierre técnico sin pulsar "Aplicar estado"
      expect(find.text('Cierre técnico · Mesa de Ayuda'), findsOneWidget);
      expect(sentPatchBody, isNull);
      expect(sentStateBody, isNull);

      final causaEditor = find.byWidgetPredicate(
        (w) =>
            w is DevOpsMarkdownEditor && w.title == 'Causa técnica (opcional)',
      );
      final solucionEditor = find.byWidgetPredicate(
        (w) =>
            w is DevOpsMarkdownEditor &&
            w.title == 'Solución técnica (opcional)',
      );
      await tester.enterText(
        find.descendant(of: causaEditor, matching: find.byType(TextField)),
        'Índice faltante en tabla',
      );
      await tester.enterText(
        find.descendant(of: solucionEditor, matching: find.byType(TextField)),
        'Se creó índice compuesto',
      );
      final defChip = find.widgetWithText(ChoiceChip, 'Definitivo');
      await tester.ensureVisible(defChip);
      await tester.pumpAndSettle();
      await tester.tap(defChip);
      final siFirst = find.widgetWithText(ChoiceChip, 'Sí').first;
      await tester.ensureVisible(siFirst);
      await tester.pumpAndSettle();
      await tester.tap(siFirst);
      final siLast = find.widgetWithText(ChoiceChip, 'Sí').last;
      await tester.ensureVisible(siLast);
      await tester.pumpAndSettle();
      await tester.tap(siLast);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Guardar y continuar'));
      await tester.pumpAndSettle();

      // Aún no se ha guardado hasta aplicar el estado
      expect(sentPatchBody, isNull);
      expect(sentStateBody, isNull);
      expect(
        find.text(
          'Detalle técnico listo para anexarse en System Info al aplicar el estado.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('Aplicar estado'));
      await tester.pumpAndSettle();

      expect(sentPatchBody, isNotNull);
      final extra =
          sentPatchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      final sysInfo = extra['Microsoft.VSTS.TCM.SystemInfo'] as String;
      expect(sysInfo, startsWith('<p>Dato previo de soporte</p><hr/>'));
      expect(sysInfo, contains('Índice faltante en tabla'));
      expect(sysInfo, contains('Definitivo'));
      expect(sentPatchBody!['expectedRev'], 7);

      expect(sentStateBody, isNotNull);
      expect(sentStateBody!['nuevoEstado'], 'Hecho');
      expect(sentStateBody!['expectedRev'], 8);
      expect(result?.state, 'Hecho');
    },
  );

  testWidgets(
    'Mesa de Ayuda ya cerrado sin System Info auto-abre diálogo opcional 1 vez y permite omitir',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/402')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _detailPayload(
                  id: 402,
                  workItemType: 'Mesa de Ayuda',
                  state: 'Hecho',
                ),
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _metadataPayload(workItemType: 'Mesa de Ayuda'),
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 402,
                      initialState: 'Hecho',
                      workItemTitle: 'Ticket ya cerrado',
                      workItemType: 'Mesa de Ayuda',
                    );
                  },
                  child: const Text('Abrir cerrado'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir cerrado'));
      await tester.pumpAndSettle();

      // Auto-abierto 1 vez
      expect(find.text('Cierre técnico · Mesa de Ayuda'), findsOneWidget);
      await tester.tap(find.text('Omitir por ahora'));
      await tester.pumpAndSettle();

      // Tras omitir, el diálogo se cierra y queda el banner con botón manual
      expect(find.text('Cierre técnico · Mesa de Ayuda'), findsNothing);
      expect(find.text('Completar'), findsOneWidget);
    },
  );

  testWidgets(
    'showAzureDevOpsStateChangeDialog no mezcla knownStates de otros proyectos ni reutiliza caché entre proyectos distintos',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/501')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 501,
                    'rev': 1,
                    'project': 'SirWeb',
                    'workItemType': 'Bug',
                    'title': 'Bug SirWeb',
                    'state': 'Nuevo',
                    'areaPath': r'SirWeb\Backend',
                  },
                  'description': '',
                  'extraFields': {},
                  'relations': [],
                  'comments': [],
                  'attachments': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/501/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Bug',
                  'project': 'SirWeb',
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
                    {
                      'name': 'Prueba',
                      'color': 'ff9d00',
                      'category': 'InProgress',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/502')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 502,
                    'rev': 1,
                    'project': 'App_Intermediarios',
                    'workItemType': 'Bug',
                    'title': 'Bug Intermediarios',
                    'state': 'New',
                    'areaPath': r'App_Intermediarios\Mobile',
                  },
                  'description': '',
                  'extraFields': {},
                  'relations': [],
                  'comments': [],
                  'attachments': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/502/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Bug',
                  'project': 'App_Intermediarios',
                  'states': [
                    {'name': 'New', 'color': 'b2b2b2', 'category': 'Proposed'},
                    {
                      'name': 'Active',
                      'color': '007acc',
                      'category': 'InProgress',
                    },
                    {
                      'name': 'Resolved',
                      'color': '339933',
                      'category': 'Resolved',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ElevatedButton(
                    onPressed: () {
                      showAzureDevOpsStateChangeDialog(
                        ctx,
                        workItemId: 501,
                        project: 'SirWeb',
                        initialState: 'Nuevo',
                        workItemTitle: 'Bug SirWeb',
                        workItemType: 'Bug',
                        // Simular knownStates contaminados de otro proyecto
                        knownStates: const ['Active', 'Resolved'],
                      );
                    },
                    child: const Text('Abrir Bug SirWeb'),
                  ),
                  ElevatedButton(
                    onPressed: () {
                      showAzureDevOpsStateChangeDialog(
                        ctx,
                        workItemId: 502,
                        project: 'App_Intermediarios',
                        initialState: 'New',
                        workItemTitle: 'Bug Intermediarios',
                        workItemType: 'Bug',
                        knownStates: const ['Nuevo', 'Desarrollo'],
                      );
                    },
                    child: const Text('Abrir Bug Intermediarios'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1) Abrir Bug de SirWeb: debe mostrar solo Nuevo, Desarrollo, Prueba (NO Active/Resolved)
      await tester.tap(find.text('Abrir Bug SirWeb'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nuevo').first);
      await tester.pumpAndSettle();

      expect(find.text('Desarrollo'), findsOneWidget);
      expect(find.text('Prueba'), findsOneWidget);
      expect(find.text('Active'), findsNothing);
      expect(find.text('Resolved'), findsNothing);

      // Cerrar diálogo de SirWeb
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      // 2) Abrir Bug de App_Intermediarios: NO debe reusar caché de SirWeb
      await tester.tap(find.text('Abrir Bug Intermediarios'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New').first);
      await tester.pumpAndSettle();

      expect(find.text('Active'), findsOneWidget);
      expect(find.text('Resolved'), findsOneWidget);
      expect(find.text('Desarrollo'), findsNothing);
      expect(find.text('Prueba'), findsNothing);
    },
  );

  testWidgets(
    'showAzureDevOpsStateChangeDialog usa fallback /workitem-types/metadata con proyecto resuelto cuando /workitems/{id}/metadata falla',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Uri? capturedTypeMetaUri;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/503')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 503,
                    'rev': 1,
                    'workItemType': 'User Story',
                    'title': 'Historia Intermediarios',
                    'state': 'New',
                    'areaPath': r'App_Intermediarios\Web',
                  },
                  'description': '',
                  'extraFields': {},
                  'relations': [],
                  'comments': [],
                  'attachments': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' &&
              req.url.path == '/tools/azure-devops/workitem-types/metadata') {
            capturedTypeMetaUri = req.url;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'User Story',
                  'project': 'App_Intermediarios',
                  'states': [
                    {'name': 'New', 'color': 'b2b2b2', 'category': 'Proposed'},
                    {
                      'name': 'In Progress',
                      'color': '007acc',
                      'category': 'InProgress',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 503,
                      initialState: 'New',
                      workItemTitle: 'Historia Intermediarios',
                      workItemType: 'User Story',
                      knownStates: const ['Nuevo', 'Prueba'],
                    );
                  },
                  child: const Text('Abrir 503'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir 503'));
      await tester.pumpAndSettle();

      expect(capturedTypeMetaUri, isNotNull);
      expect(
        capturedTypeMetaUri!.queryParameters['project'],
        'App_Intermediarios',
      );
      expect(
        capturedTypeMetaUri!.queryParameters['workItemType'],
        'User Story',
      );

      await tester.tap(find.text('New').first);
      await tester.pumpAndSettle();
      expect(find.text('In Progress'), findsOneWidget);
      expect(find.text('Nuevo'), findsNothing);
      expect(find.text('Prueba'), findsNothing);
    },
  );

  testWidgets(
    'showAzureDevOpsStateChangeDialog muestra solo estados del proyecto y no mezcla knownStates de otros proyectos',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/501/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'project': 'SirWeb',
                  'workItemType': 'Bug',
                  'states': [
                    {
                      'name': 'Nuevo',
                      'color': 'b2b2b2',
                      'category': 'Proposed',
                    },
                    {
                      'name': 'En QA SirWeb',
                      'color': '007acc',
                      'category': 'InProgress',
                    },
                    {
                      'name': 'Hecho',
                      'color': '107c10',
                      'category': 'Completed',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/501')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _detailPayload(
                  id: 501,
                  project: 'SirWeb',
                  workItemType: 'Bug',
                  state: 'Nuevo',
                ),
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 501,
                      project: 'SirWeb',
                      initialState: 'Nuevo',
                      workItemTitle: 'Bug de SirWeb',
                      workItemType: 'Bug',
                      knownStates: const [
                        'EstadoOtroProyecto',
                        'AprobadoExterno',
                      ],
                    );
                  },
                  child: const Text('Abrir estado proyecto'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir estado proyecto'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(MenuAnchor));
      await tester.pumpAndSettle();

      expect(find.text('En QA SirWeb'), findsOneWidget);
      expect(find.text('Hecho'), findsOneWidget);
      expect(find.text('EstadoOtroProyecto'), findsNothing);
      expect(find.text('AprobadoExterno'), findsNothing);
    },
  );

  testWidgets(
    'showAzureDevOpsStateChangeDialog no reutiliza caché de otro proyecto con el mismo workItemType y hace fallback por proyecto',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? requestedTypeMetaProject;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          // 1) Precarga de caché con un Bug del ProyectoA
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/601/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'project': 'ProyectoA',
                  'workItemType': 'Bug',
                  'states': [
                    {
                      'name': 'EstadoSoloA',
                      'color': 'b2b2b2',
                      'category': 'Proposed',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          // 2) Para el Bug #602 de ProyectoB simulamos fallo de /workitems/602/metadata
          //    para validar también el fallback a /workitem-types/metadata?project=ProyectoB
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/602/metadata')) {
            return http.Response('{"success":false,"error":"not found"}', 404);
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitem-types/metadata')) {
            requestedTypeMetaProject = req.url.queryParameters['project'];
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'project': 'ProyectoB',
                  'workItemType': 'Bug',
                  'states': [
                    {
                      'name': 'AbiertoB',
                      'color': 'b2b2b2',
                      'category': 'Proposed',
                    },
                    {
                      'name': 'ValidadoB',
                      'color': '107c10',
                      'category': 'Completed',
                    },
                  ],
                  'fields': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/602')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': _detailPayload(
                  id: 602,
                  project: 'ProyectoB',
                  workItemType: 'Bug',
                  state: 'AbiertoB',
                ),
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      // Poblar caché con ProyectoA / Bug
      await AzureDevOpsService.instance.getWorkItemMetadata(601);
      expect(
        AzureDevOpsService.instance
            .getCachedMetadataForType('Bug', project: 'ProyectoA')
            ?.states
            .map((e) => e.name),
        contains('EstadoSoloA'),
      );
      expect(
        AzureDevOpsService.instance.getCachedMetadataForType(
          'Bug',
          project: 'ProyectoB',
        ),
        isNull,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showAzureDevOpsStateChangeDialog(
                      ctx,
                      workItemId: 602,
                      project: 'ProyectoB',
                      initialState: 'AbiertoB',
                      workItemTitle: 'Bug en ProyectoB',
                      workItemType: 'Bug',
                      knownStates: const ['EstadoSoloA'],
                    );
                  },
                  child: const Text('Abrir ProyectoB'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir ProyectoB'));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(MenuAnchor));
      await tester.pumpAndSettle();

      expect(requestedTypeMetaProject, 'ProyectoB');
      expect(find.text('ValidadoB'), findsOneWidget);
      expect(find.text('EstadoSoloA'), findsNothing);
    },
  );
}

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/clipboard_image_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/devops_user_mention_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_work_item_panel.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_work_item_window.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_editor.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_editor_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

MockClient _buildWorkItemMockClient({
  void Function(Map<String, dynamic> patchBody)? onPatch,
  void Function(String fileName)? onUploadAttachment,
}) {
  return MockClient((req) async {
    final path = req.url.path;
    if (path == '/tools/azure-devops/workitems/339737' && req.method == 'GET') {
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'summary': {
              'id': 339737,
              'rev': 5,
              'workItemType': 'Product Backlog Item',
              'title': 'Pase de prueba SirWeb',
              'state': 'En Curso',
              'assignedTo': 'Elvis Oliva',
              'tags': ['Pase', 'QA'],
              'tieneTicketDespliegueLocal': true,
            },
            'description': '<p>Descripción inicial</p>',
            'extraFields': {
              'Microsoft.VSTS.Common.AcceptanceCriteria':
                  '<p>Debe compilar sin errores</p>',
              'Custom.Resolucion': 'Aplicado en QA',
              'Custom.Certificacion': 'Pendiente',
              'Custom.AmbienteDestino': 'QA-SIRWEB',
            },
            'relations': const [],
            'comments': const [],
            'attachments': [
              {
                'id': 'att-1',
                'fileName': 'evidencia_qa.txt',
                'url':
                    'https://dev.azure.com/org/proj/_apis/wit/attachments/att-1',
                'size': 4096,
                'comment': 'Evidencia inicial',
                'relationIndex': 0,
              },
            ],
          },
        }),
        200,
      );
    }
    if (path == '/tools/azure-devops/adjuntos/att-1' && req.method == 'GET') {
      return http.Response('Resultado QA: OK sin errores', 200);
    }
    if (path == '/tools/azure-devops/workitems/339737/metadata') {
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'workItemType': 'Product Backlog Item',
            'project': 'SirWeb',
            'states': [
              {'name': 'Nuevo', 'color': 'b2b2b2', 'category': 'Proposed'},
              {'name': 'En Curso', 'color': '007acc', 'category': 'InProgress'},
              {
                'name': 'Certificado',
                'color': '339933',
                'category': 'Completed',
              },
            ],
            'fields': [
              {
                'referenceName': 'Microsoft.VSTS.Common.AcceptanceCriteria',
                'name': 'Criterios de Aceptación',
                'type': 'html',
                'alwaysRequired': false,
                'allowedValues': const [],
              },
              {
                'referenceName': 'Custom.Resolucion',
                'name': 'Resolución',
                'type': 'plaintext',
                'alwaysRequired': false,
                'allowedValues': const [],
              },
              {
                'referenceName': 'Custom.Certificacion',
                'name': 'Certificación',
                'type': 'string',
                'alwaysRequired': false,
                'allowedValues': ['Pendiente', 'Certificado', 'Rechazado'],
              },
            ],
          },
        }),
        200,
      );
    }
    if (path == '/tools/azure-devops/workitems/339737/pipelines') {
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {'builds': const [], 'releases': const []},
        }),
        200,
      );
    }
    if ((path == '/tools/azure-devops/adjuntos/subir' ||
            path == '/tools/azure-devops/workitems/339737/adjuntos') &&
        req.method == 'POST') {
      final fileName = 'pasted_capture.png';
      onUploadAttachment?.call(fileName);
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'id': 'att-pasted-1',
            'fileName': fileName,
            'url':
                'https://dev.azure.com/org/proj/_apis/wit/attachments/att-pasted-1',
            'size': 128,
            'relationIndex': -1,
          },
        }),
        200,
      );
    }
    if (path == '/tools/azure-devops/workitems/339737' &&
        req.method == 'PATCH') {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      onPatch?.call(body);
      return http.Response(
        jsonEncode({
          'success': true,
          'data': {
            'id': 339737,
            'rev': 6,
            'workItemType': 'Product Backlog Item',
            'title': 'Pase de prueba SirWeb',
            'state': 'En Curso',
            'assignedTo': 'Elvis Oliva',
            'tags': ['Pase', 'QA'],
            'tieneTicketDespliegueLocal': true,
          },
        }),
        200,
      );
    }
    return http.Response(jsonEncode({'success': true, 'data': const {}}), 200);
  });
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'server_base_url': 'http://localhost:5180',
    });
    AzureDevOpsAuthService.instance.resetInMemoryState();
    AzureDevOpsService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(
      MockClient(
        (_) async =>
            http.Response(jsonEncode({'success': true, 'data': const []}), 200),
      ),
    );
  });

  tearDown(() {
    ClipboardImageService.setImageReaderForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    ConnectionStatusService.instance.stopHeartbeatForTesting();
  });

  testWidgets(
    'AzureDevOpsWorkItemPanel muestra estados dinámicos, edita campos de contenido y lista adjuntos',
    (tester) async {
      Map<String, dynamic>? capturedPatch;
      AzureDevOpsService.setHttpClientForTesting(
        _buildWorkItemMockClient(onPatch: (body) => capturedPatch = body),
      );

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 339737)),
        ),
      );
      await tester.pumpAndSettle();

      // 4 tabs unificados: Detalle, Comentarios, Adjuntos, Pipelines (sin tab "Editar")
      expect(find.text('Detalle'), findsOneWidget);
      expect(find.text('Editar'), findsNothing);
      expect(find.text('Adjuntos (1)'), findsOneWidget);

      // En Detalle: selector de estado profesional (MenuAnchor, sin ChoiceChip de estado)
      expect(find.byType(MenuAnchor), findsOneWidget);
      await tester.tap(find.byType(MenuAnchor));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(MenuItemButton, 'Nuevo'), findsOneWidget);
      expect(find.text('Actual'), findsOneWidget);
      final certMenuItem = find.widgetWithText(MenuItemButton, 'Certificado');
      expect(certMenuItem, findsOneWidget);
      await tester.tap(certMenuItem);
      await tester.pumpAndSettle();
      // Indicador de transición visible al seleccionar un estado distinto
      expect(find.byIcon(Icons.compare_arrows_rounded), findsOneWidget);
      // Volver al estado actual para no mezclar con la prueba de PATCH
      await tester.tap(find.byType(MenuAnchor));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, 'En Curso'));
      await tester.pumpAndSettle();

      final detailScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('CONTENIDO DEL WORK ITEM'),
        200,
        scrollable: detailScrollable,
      );
      await tester.pumpAndSettle();

      expect(find.text('CONTENIDO DEL WORK ITEM'), findsOneWidget);
      expect(find.text('Descripción'), findsOneWidget);

      // Editar Descripción en modo Markdown (aseguramos que no se muestra HTML crudo)
      expect(find.textContaining('<p>'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Escribir').first,
        200,
        scrollable: detailScrollable,
      );
      await tester.tap(find.text('Escribir').first);
      await tester.pumpAndSettle();
      final descField = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.controller?.text.contains('Descripción inicial') ?? false),
      );
      expect(descField, findsOneWidget);
      await tester.enterText(descField, '## Resumen\n\n- Cambio validado');
      await tester.pumpAndSettle();

      // Desplazar hasta Criterios, Resolución, Certificación y Otros campos
      await tester.scrollUntilVisible(
        find.text('Criterios de Aceptación'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('Criterios de Aceptación'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Certificación'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('Resolución'), findsOneWidget);
      expect(find.text('Certificación'), findsOneWidget);

      // Verificar que Resolución y Certificación también son DevOpsMarkdownEditor
      expect(
        find.byWidgetPredicate(
          (w) => w is DevOpsMarkdownEditor && w.title == 'Resolución',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is DevOpsMarkdownEditor && w.title == 'Certificación',
        ),
        findsOneWidget,
      );

      // Cambiar Certificación vía ChoiceChip
      final certChip = find.widgetWithText(ChoiceChip, 'Certificado').last;
      await tester.scrollUntilVisible(
        certChip,
        200,
        scrollable: detailScrollable,
      );
      await tester.ensureVisible(certChip);
      await tester.pumpAndSettle();
      await tester.tap(certChip);
      await tester.pumpAndSettle();

      // Verificar sección colapsable de otros campos
      await tester.scrollUntilVisible(
        find.text('OTROS CAMPOS DEL WORK ITEM (1)'),
        200,
        scrollable: detailScrollable,
      );
      expect(find.text('OTROS CAMPOS DEL WORK ITEM (1)'), findsOneWidget);

      // Guardar desde la barra sticky inferior
      final saveBtn = find.text('Guardar cambios');
      expect(saveBtn, findsOneWidget);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(capturedPatch, isNotNull);
      final campos =
          capturedPatch!['camposAdicionalesJson'] as Map<String, dynamic>?;
      expect(campos?['Custom.Certificacion'], 'Certificado');
      expect(
        campos?['System.Description'] as String?,
        allOf(
          contains('<h2>Resumen</h2>'),
          contains('<li>Cambio validado</li>'),
        ),
      );

      // Pestaña Comentarios: caja de escritura con altura ampliada (minLines >= 6)
      await tester.tap(find.text('Comentarios (0)'));
      await tester.pumpAndSettle();
      final commentField = tester.widget<TextField>(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.hintText?.contains('Escribe un comentario') ??
                  false),
        ),
      );
      expect(commentField.minLines, greaterThanOrEqualTo(6));

      // Pestaña Adjuntos: listado y visor integrado de adjuntos
      await tester.tap(find.text('Adjuntos (1)'));
      await tester.pumpAndSettle();
      expect(find.text('evidencia_qa.txt'), findsOneWidget);
      expect(find.text('Adjuntar archivo'), findsOneWidget);

      await tester.tap(find.byTooltip('Visualizar archivo'));
      await tester.pumpAndSettle();
      expect(find.text('Resultado QA: OK sin errores'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar'));
      await tester.pumpAndSettle();

      // Abrir ventana ampliada con controles de Minimizar / Maximizar / Cerrar
      await tester.tap(find.byTooltip('Abrir en ventana ampliada'));
      await tester.pumpAndSettle();
      expect(find.byType(AzureDevOpsWorkItemWindow), findsOneWidget);
      expect(find.byTooltip('Minimizar'), findsOneWidget);
      expect(find.byTooltip('Maximizar'), findsOneWidget);
      await tester.tap(find.byTooltip('Cerrar'));
      await tester.pumpAndSettle();

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketEditorDialog incluye pestaña Work Item vinculada al ticket',
    (tester) async {
      AzureDevOpsService.setHttpClientForTesting(_buildWorkItemMockClient());

      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ticket = DeployTicket(
        id: 'tk-339737',
        numeroSolicitud: '339737',
        tipoSolicitud: 'Azure DevOps',
        url:
            'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/339737',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeployTicketEditorDialog(
              initialTicket: ticket,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final workItemTab = find.text('Work Item #339737');
      expect(workItemTab, findsOneWidget);
      await tester.ensureVisible(workItemTab);
      await tester.pumpAndSettle();
      await tester.tap(workItemTab);
      await tester.pumpAndSettle();

      expect(find.byType(AzureDevOpsWorkItemPanel), findsOneWidget);
      expect(find.text('Adjuntos (1)'), findsOneWidget);
      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'Secciones colapsables + Colapsar todo, indicaciones de campos, maximizar comentario y pegar imagen Ctrl+V',
    (tester) async {
      var uploadedCount = 0;
      AzureDevOpsService.setHttpClientForTesting(
        _buildWorkItemMockClient(onUploadAttachment: (_) => uploadedCount++),
      );
      ClipboardImageService.setImageReaderForTesting(
        () async => ClipboardImagePayload(
          fileName: 'pasted_capture.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 339737)),
        ),
      );
      await tester.pumpAndSettle();

      // Indicaciones de Motivo y Comentario del cambio de estado
      expect(find.textContaining('System.Reason'), findsOneWidget);
      expect(
        find.textContaining('Discussion / Comentarios (System.History)'),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DevOpsMarkdownEditor &&
              w.title == 'Comentario del cambio de estado (opcional)',
        ),
        findsOneWidget,
      );

      // Botón Colapsar todo -> colapsa las 5 secciones y cambia a Expandir todo
      expect(find.text('Colapsar todo'), findsOneWidget);
      await tester.tap(find.text('Colapsar todo'));
      await tester.pumpAndSettle();
      expect(find.text('Expandir todo'), findsOneWidget);
      expect(find.text('Secciones (0/5 visibles)'), findsOneWidget);
      expect(find.byType(MenuAnchor), findsNothing);

      // Expandir todo -> muestra todas las secciones (incluyendo Otros campos)
      await tester.tap(find.text('Expandir todo'));
      await tester.pumpAndSettle();
      expect(find.text('Colapsar todo'), findsOneWidget);
      expect(find.text('Secciones (5/5 visibles)'), findsOneWidget);
      expect(find.byType(MenuAnchor), findsOneWidget);

      // Colapsar una sección individual tocando su encabezado
      await tester.tap(find.text('RESUMEN Y METADATOS'));
      await tester.pumpAndSettle();
      expect(find.text('Secciones (4/5 visibles)'), findsOneWidget);

      // Maximizar / restaurar Comentario del cambio de estado en Detalle
      final stateCommentEditor = find.byWidgetPredicate(
        (w) =>
            w is DevOpsMarkdownEditor &&
            w.title == 'Comentario del cambio de estado (opcional)',
      );
      final stateExpandBtn = find.descendant(
        of: stateCommentEditor,
        matching: find.byTooltip('Maximizar editor'),
      );
      expect(stateExpandBtn, findsOneWidget);
      await tester.tap(stateExpandBtn);
      await tester.pumpAndSettle();
      expect(find.text('Colapsar todo'), findsNothing);
      expect(find.text('Vista expandida'), findsOneWidget);
      expect(find.text('Aplicar estado'), findsOneWidget);
      expect(find.byTooltip('Restaurar tamaño'), findsOneWidget);
      await tester.tap(find.text('Restaurar'));
      await tester.pumpAndSettle();
      expect(find.text('Colapsar todo'), findsOneWidget);
      expect(find.text('Vista expandida'), findsNothing);

      // Maximizar / restaurar editores de contenido: Descripción, Criterios, Resolución y Certificación
      final detailScrollable = find.byType(Scrollable).first;
      for (final title in [
        'Descripción',
        'Criterios de Aceptación',
        'Resolución',
        'Certificación',
      ]) {
        final editorFinder = find.byWidgetPredicate(
          (w) => w is DevOpsMarkdownEditor && w.title == title,
        );
        await tester.scrollUntilVisible(
          editorFinder,
          200,
          scrollable: detailScrollable,
        );
        final expandBtn = find.descendant(
          of: editorFinder,
          matching: find.byTooltip('Maximizar editor'),
        );
        await tester.ensureVisible(expandBtn);
        await tester.pumpAndSettle();
        expect(expandBtn, findsOneWidget);
        await tester.tap(expandBtn);
        await tester.pumpAndSettle();

        expect(find.text('Colapsar todo'), findsNothing);
        expect(find.text('Vista expandida'), findsOneWidget);
        expect(find.text('Guardar cambios'), findsOneWidget);
        if (title == 'Certificación') {
          expect(
            find.widgetWithText(ChoiceChip, 'Certificado'),
            findsOneWidget,
          );
        }
        await tester.tap(find.text('Restaurar'));
        await tester.pumpAndSettle();
        expect(find.text('Colapsar todo'), findsOneWidget);
        expect(find.text('Vista expandida'), findsNothing);
      }

      // Modificar un campo para mostrar Comentario de auditoría y maximizarlo / restaurarlo
      final certChip2 = find.widgetWithText(ChoiceChip, 'Certificado').last;
      await tester.scrollUntilVisible(
        certChip2,
        200,
        scrollable: detailScrollable,
      );
      await tester.ensureVisible(certChip2);
      await tester.pumpAndSettle();
      await tester.tap(certChip2);
      await tester.pumpAndSettle();

      final auditCommentEditor = find.byWidgetPredicate(
        (w) =>
            w is DevOpsMarkdownEditor &&
            w.title == 'Comentario de auditoría (opcional)',
      );
      expect(auditCommentEditor, findsOneWidget);
      final auditExpandBtn = find.descendant(
        of: auditCommentEditor,
        matching: find.byTooltip('Maximizar editor'),
      );
      expect(auditExpandBtn, findsOneWidget);
      await tester.tap(auditExpandBtn);
      await tester.pumpAndSettle();
      expect(find.text('Colapsar todo'), findsNothing);
      expect(find.text('Vista expandida'), findsOneWidget);
      expect(find.text('Guardar cambios'), findsOneWidget);
      expect(find.byTooltip('Restaurar tamaño'), findsOneWidget);
      await tester.tap(find.byTooltip('Restaurar tamaño'));
      await tester.pumpAndSettle();
      expect(find.text('Colapsar todo'), findsOneWidget);

      // Pestaña Comentarios: maximizar / restaurar caja + pegar imagen con Ctrl+V
      await tester.tap(find.text('Comentarios (0)'));
      await tester.pumpAndSettle();
      expect(find.text('Sin comentarios registrados.'), findsOneWidget);
      expect(find.byTooltip('Maximizar editor'), findsOneWidget);

      await tester.tap(find.byTooltip('Maximizar editor'));
      await tester.pumpAndSettle();
      expect(find.text('Sin comentarios registrados.'), findsNothing);
      expect(find.text('Vista expandida'), findsOneWidget);
      expect(find.byTooltip('Restaurar tamaño'), findsOneWidget);

      // Pegar imagen con Ctrl+V dentro del compositor de comentarios
      final commentFieldFinder = find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.hintText?.contains('Escribe un comentario') ??
                false),
      );
      expect(commentFieldFinder, findsOneWidget);
      await tester.tap(commentFieldFinder);
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(uploadedCount, 1);
      final commentField = tester.widget<TextField>(commentFieldFinder);
      expect(
        commentField.controller?.text,
        contains(
          '![pasted_capture.png](https://dev.azure.com/org/proj/_apis/wit/attachments/att-pasted-1)',
        ),
      );

      // Insertar emoji desde el selector de la barra de herramientas
      expect(find.byTooltip('Insertar emoji'), findsOneWidget);
      await tester.tap(find.byTooltip('Insertar emoji'));
      await tester.pumpAndSettle();
      expect(find.text('Estado y revisión'), findsOneWidget);
      await tester.tap(find.text('🚀'));
      await tester.pumpAndSettle();
      expect(commentField.controller?.text, contains('🚀'));

      // Restaurar tamaño vuelve a mostrar la lista de comentarios
      await tester.tap(find.byTooltip('Restaurar tamaño'));
      await tester.pumpAndSettle();
      expect(find.text('Sin comentarios registrados.'), findsOneWidget);

      // Pestaña Adjuntos: la imagen inline no se agrega a Adjuntos (sigue en 1)
      await tester.tap(find.text('Adjuntos (1)'));
      await tester.pumpAndSettle();
      expect(find.text('evidencia_qa.txt'), findsOneWidget);
      expect(
        find.textContaining('no crea un comentario en Discussion'),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DevOpsMarkdownEditor &&
              w.title == 'Comentario del adjunto (opcional)',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Maximizar editor'));
      await tester.pumpAndSettle();
      expect(find.text('evidencia_qa.txt'), findsNothing);
      expect(find.text('Vista expandida'), findsOneWidget);
      expect(find.text('Adjuntar archivo'), findsOneWidget);
      expect(find.byTooltip('Restaurar tamaño'), findsOneWidget);

      await tester.tap(find.byTooltip('Restaurar tamaño'));
      await tester.pumpAndSettle();
      expect(find.text('evidencia_qa.txt'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsWorkItemPanel renderiza campos guiados por metadata (System Info, Repro Steps y oculta Criterios si el tipo no los define)',
    (tester) async {
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems/501' &&
              req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 501,
                    'rev': 3,
                    'workItemType': 'Mesa de Ayuda',
                    'title': 'Incidencia en facturación',
                    'state': 'En Curso',
                    'assignedTo': 'Elvis Oliva',
                    'tags': const [],
                    'tieneTicketDespliegueLocal': false,
                  },
                  'description': '<p>Error al emitir factura</p>',
                  'extraFields': const {},
                  'relations': const [],
                  'comments': const [],
                  'attachments': const [],
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/501/metadata') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Mesa de Ayuda',
                  'project': 'SirWeb',
                  'states': [
                    {'name': 'En Curso', 'color': '007acc'},
                    {'name': 'Cerrado', 'color': '107c10'},
                  ],
                  'fields': [
                    {
                      'referenceName': 'System.Description',
                      'name': 'Descripción',
                      'type': 'html',
                    },
                    {
                      'referenceName': 'Microsoft.VSTS.TCM.SystemInfo',
                      'name': 'System Info',
                      'type': 'html',
                    },
                    {
                      'referenceName': 'Microsoft.VSTS.TCM.ReproSteps',
                      'name': 'Pasos para reproducir',
                      'type': 'html',
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/501/pipelines') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': const [], 'releases': const []},
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"unexpected"}', 404);
        }),
      );

      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 501)),
        ),
      );
      await tester.pumpAndSettle();

      // Debe mostrar System Info y Repro Steps aunque vengan vacíos desde Azure DevOps
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DevOpsMarkdownEditor &&
              w.referenceName == 'Microsoft.VSTS.TCM.SystemInfo',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DevOpsMarkdownEditor &&
              w.referenceName == 'Microsoft.VSTS.TCM.ReproSteps',
        ),
        findsOneWidget,
      );
      // Criterios de Aceptación NO debe renderizarse porque Mesa de Ayuda no lo define en metadata
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is DevOpsMarkdownEditor &&
              w.referenceName == 'Microsoft.VSTS.Common.AcceptanceCriteria',
        ),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsWorkItemPanel oculta Prioridad cuando el tipo no la soporta y usa Dropdown con allowedValues cuando sí la define',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 1) Tipo SIN Priority en metadata -> campo Prioridad oculto
      AzureDevOpsService.setHttpClientForTesting(_buildWorkItemMockClient());

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 339737)),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('wi_panel_priority_field')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('wi_panel_priority_dropdown')),
        findsNothing,
      );

      // 2) Tipo CON Priority y allowedValues: ['1', '3'] -> renderiza Dropdown acotado
      AzureDevOpsService.instance.clearMetadataCacheForTesting();
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems/602' &&
              req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 602,
                    'rev': 2,
                    'workItemType': 'Bug',
                    'title': 'Bug con prioridad restringida',
                    'state': 'New',
                    'priority': 1,
                  },
                  'description': '<p>Detalle</p>',
                  'extraFields': const {},
                  'relations': const [],
                  'comments': const [],
                  'attachments': const [],
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/602/metadata') {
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
          if (req.url.path == '/tools/azure-devops/workitems/602/pipelines') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': const [], 'releases': const []},
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AzureDevOpsWorkItemPanel(
              key: ValueKey('wi_panel_602'),
              workItemId: 602,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expandir la sección "PROPIEDADES Y CLASIFICACIÓN" para ver Area Path y Prioridad
      final propiedadesHeader = find.text('PROPIEDADES Y CLASIFICACIÓN');
      final scrollView = find.byType(Scrollable).last;
      await tester.scrollUntilVisible(
        propiedadesHeader,
        250,
        scrollable: scrollView,
      );
      await tester.pumpAndSettle();
      if (find
          .byKey(const ValueKey('wi_panel_priority_dropdown'))
          .evaluate()
          .isEmpty) {
        await tester.tap(propiedadesHeader);
        await tester.pumpAndSettle();
      }

      final dropdownFinder = find.byKey(
        const ValueKey('wi_panel_priority_dropdown'),
      );
      expect(dropdownFinder, findsOneWidget);
      await tester.tap(dropdownFinder);
      await tester.pumpAndSettle();
      expect(find.text('—'), findsWidgets);
      expect(find.text('1'), findsWidgets);
      expect(find.text('3'), findsWidgets);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsWorkItemPanel guarda imagen pegada en Custom.Certification como HTML aunque metadata no sea type html',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Map<String, dynamic>? sentPatchBody;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/workitems/505')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 505,
                    'rev': 3,
                    'project': 'SirWeb',
                    'workItemType': 'Solicitud Mesa Ayuda',
                    'title': 'INC-60581 | Error en producto TRP',
                    'state': 'Prueba',
                  },
                  'description': '',
                  'comments': const [],
                  'attachments': const [],
                  'relations': const [],
                  'extraFields': {'Custom.Certification': ''},
                },
              }),
              200,
            );
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/505/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'project': 'SirWeb',
                  'states': [
                    {'name': 'Prueba', 'color': '007acc'},
                  ],
                  'fields': [
                    {
                      'referenceName': 'Custom.Certification',
                      'name': 'Certification',
                      'type': 'plainText',
                      'allowedValues': const [],
                    },
                  ],
                },
              }),
              200,
            );
          }
          if (req.method == 'GET' &&
              req.url.path.endsWith('/workitems/505/pipelines')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': const [], 'releases': const []},
              }),
              200,
            );
          }
          if (req.method == 'PATCH' &&
              req.url.path.endsWith('/workitems/505')) {
            sentPatchBody = jsonDecode(req.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'id': 505,
                  'rev': 4,
                  'project': 'SirWeb',
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'title': 'INC-60581 | Error en producto TRP',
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
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 505)),
        ),
      );
      await tester.pumpAndSettle();

      const imgUrl =
          'https://dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/att-505?fileName=captura.png';
      final certEditor = find.byWidgetPredicate(
        (w) =>
            w is DevOpsMarkdownEditor &&
            w.referenceName == 'Custom.Certification',
      );
      expect(certEditor, findsOneWidget);
      final certField = find.descendant(
        of: certEditor,
        matching: find.byType(TextField),
      );
      await tester.enterText(certField, '![captura.png]($imgUrl)');
      await tester.pumpAndSettle();

      await tester.tap(find.text('Guardar cambios'));
      await tester.pumpAndSettle();

      expect(sentPatchBody, isNotNull);
      final campos =
          sentPatchBody!['camposAdicionalesJson'] as Map<String, dynamic>;
      expect(
        campos['Custom.Certification'],
        contains('<img src="$imgUrl" alt="captura.png"'),
      );
      expect(campos['Custom.Certification'], isNot(contains('![captura.png]')));

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DevOpsMarkdownEditor muestra indicador de progreso al leer portapapeles y subir imagen y soporta PasteTextIntent (Win+V / clic derecho)',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      final clipCompleter = Completer<ClipboardImagePayload?>();
      final uploadCompleter = Completer<String?>();
      addTearDown(() => ClipboardImageService.setImageReaderForTesting(null));
      ClipboardImageService.setImageReaderForTesting(
        () => clipCompleter.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: DevOpsMarkdownEditor(
                title: 'Certificación',
                hintText: 'Escribe evidencia...',
                controller: controller,
                onUploadImage: (fileName, bytes) => uploadCompleter.future,
              ),
            ),
          ),
        ),
      );

      // Enfocar el TextField e invocar PasteTextIntent (cubre Ctrl+V, Win+V,
      // Shift+Insert y clic derecho -> Pegar).
      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      final fieldCtx = tester.element(textField);
      Actions.invoke(
        fieldCtx,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();

      // Etapa 1: leyendo imagen del portapapeles
      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.byType(LinearProgressIndicator),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.text('Leyendo imagen del portapapeles...'),
        ),
        findsOneWidget,
      );

      // Completar lectura del portapapeles -> pasa a etapa 2: subiendo imagen
      clipCompleter.complete(
        ClipboardImagePayload(
          fileName: 'cert_evidencia.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.text('Subiendo imagen...'),
        ),
        findsOneWidget,
      );

      // Completar subida -> desaparece el indicador y se inserta el Markdown
      uploadCompleter.complete(
        'https://dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/att-99?fileName=cert_evidencia.png',
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
      expect(
        controller.text,
        contains(
          '![cert_evidencia.png](https://dev.azure.com/humanoseguros/SirWeb/_apis/wit/attachments/att-99?fileName=cert_evidencia.png)',
        ),
      );
    },
  );

  testWidgets(
    'AzureDevOpsWorkItemPanel muestra Participantes en Detalle y pestaña Historial filtrable por persona',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          final path = req.url.path;
          if (path == '/tools/azure-devops/workitems/777') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 777,
                    'rev': 3,
                    'workItemType': 'Product Backlog Item',
                    'title': 'Historial y participantes de prueba',
                    'state': 'Prueba',
                    'assignedTo': 'Juan Pérez',
                    'assignedToEmail': 'jperez@humano.com.do',
                    'createdBy': 'Elvis Oliva',
                    'createdByEmail': 'eoliva@humano.com.do',
                    'createdDate': '2026-12-18T09:00:00Z',
                    'changedDate': '2026-12-20T14:00:00Z',
                  },
                  'description': '<p>Descripción</p>',
                  'extraFields': {},
                  'relations': [],
                  'comments': [
                    {
                      'id': 11,
                      'text': 'Revisando en QA',
                      'createdBy': 'María Gómez',
                      'createdByEmail': 'mgomez@humano.com.do',
                      'createdDate': '2026-12-20T12:00:00Z',
                    },
                  ],
                  'attachments': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (path == '/tools/azure-devops/workitems/777/historial') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemId': 777,
                  'totalUpdates': 2,
                  'updates': [
                    {
                      'id': 1,
                      'rev': 1,
                      'revisedBy': 'Elvis Oliva',
                      'revisedByEmail': 'eoliva@humano.com.do',
                      'revisedDate': '2026-12-18T09:00:00Z',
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
                      'revisedDate': '2026-12-20T14:00:00Z',
                      'changes': [
                        {
                          'fieldReferenceName': 'System.State',
                          'displayName': 'Estado',
                          'oldValue': 'Nuevo',
                          'newValue': 'Prueba',
                        },
                      ],
                      'comment': 'Pasado a QA',
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (path == '/tools/azure-devops/pipelines-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': [], 'releases': []},
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 777)),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Bloque de Participantes visible en Detalle con las 3 personas consolidadas
      expect(
        find.byKey(const ValueKey('wi_detail_participants_strip')),
        findsOneWidget,
      );
      expect(find.text('PARTICIPANTES (3)'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('wi_panel_history_tab')),
        findsOneWidget,
      );

      // 2) Tocar a Juan Pérez en Detalle abre la pestaña Historial filtrada por él
      await tester.tap(
        find.byKey(
          const ValueKey('wi_detail_participant_jperez@humano.com.do'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('wi_history_tab_listview')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('wi_history_fallback_banner')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('wi_history_entry_rev_2')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('wi_history_entry_rev_1')),
        findsNothing,
      );

      // 3) Limpiar filtro muestra todas las revisiones
      await tester.tap(
        find.byKey(const ValueKey('wi_history_clear_person_filter_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('wi_history_entry_rev_1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('wi_history_entry_rev_2')),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsWorkItemPanel usa fallback en Historial cuando el servidor devuelve 404',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          final path = req.url.path;
          if (path == '/tools/azure-devops/workitems/778') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 778,
                    'rev': 2,
                    'workItemType': 'Bug',
                    'title': 'Fallback historial 404',
                    'state': 'Desarrollo',
                    'assignedTo': 'Elvis Oliva',
                    'assignedToEmail': 'eoliva@humano.com.do',
                    'createdBy': 'Ana Ruiz',
                    'createdByEmail': 'aruiz@humano.com.do',
                    'createdDate': '2026-12-19T08:00:00Z',
                  },
                  'description': '<p>Desc</p>',
                  'extraFields': {},
                  'relations': [],
                  'comments': [
                    {
                      'id': 1,
                      'text': 'Primer comentario',
                      'createdBy': 'Elvis Oliva',
                      'createdByEmail': 'eoliva@humano.com.do',
                      'createdDate': '2026-12-19T10:00:00Z',
                    },
                  ],
                  'attachments': [],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (path == '/tools/azure-devops/pipelines-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': [], 'releases': []},
              }),
              200,
            );
          }
          return http.Response('{"success":false,"error":"Not found"}', 404);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AzureDevOpsWorkItemPanel(workItemId: 778)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('wi_panel_history_tab')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('wi_history_fallback_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('wi_history_participant_aruiz@humano.com.do'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const ValueKey('wi_history_participant_eoliva@humano.com.do'),
        ),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DevOpsMarkdownEditor soporta menciones @usuario desde teclado y botón @ sin dispararse dentro de correos',
    (tester) async {
      DevOpsUserMentionService.instance.resetForTesting();
      DevOpsUserMentionService.instance.registerUser(
        displayName: 'Juan Pérez',
        email: 'jperez@humano.com.do',
        roleHint: 'Asignado',
      );
      DevOpsUserMentionService.instance.registerUser(
        displayName: 'María Gómez',
        email: 'mgomez@humano.com.do',
        roleHint: 'Comentó',
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: DevOpsMarkdownEditor(
                title: 'Comentario',
                hintText: 'Escribe aquí...',
                controller: controller,
                startInPreviewWhenNotEmpty: false,
              ),
            ),
          ),
        ),
      );

      final field = find.byType(TextField);
      await tester.tap(field);
      await tester.pump();

      // 1) No debe abrir popover dentro de un correo electrónico
      await tester.enterText(field, 'Enviar a soporte@humano.com.do');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_md_mention_popover')),
        findsNothing,
      );

      // 2) Escribir @jp abre el popover filtrado por Juan Pérez y lo inserta al hacer clic
      await tester.enterText(field, 'Revisar con @jp');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_md_mention_popover')),
        findsOneWidget,
      );
      final juanOption = find.byKey(
        const ValueKey('devops_md_mention_opt_jperez@humano.com.do'),
      );
      expect(juanOption, findsOneWidget);

      await tester.tap(juanOption);
      await tester.pumpAndSettle();
      expect(controller.text, 'Revisar con @Juan Pérez ');
      expect(
        find.byKey(const ValueKey('devops_md_mention_popover')),
        findsNothing,
      );

      // 3) Botón @ en la toolbar inserta @ y despliega sugerencias
      await tester.tap(find.byKey(const ValueKey('devops_md_mention_btn')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_md_mention_popover')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey('devops_md_mention_opt_mgomez@humano.com.do'),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.text, 'Revisar con @Juan Pérez @María Gómez ');
    },
  );

  testWidgets(
    'DevOpsMarkdownEditor resalta menciones estilo Azure DevOps, muestra pill en vista previa y soporta Mención rápida al final',
    (tester) async {
      DevOpsUserMentionService.instance.resetForTesting();
      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Elvis Oliva',
            email: 'eoliva@humano.com.do',
          );

      const ticketUsers = <DevOpsUserMention>[
        DevOpsUserMention(
          displayName: 'Elvis Oliva',
          email: 'eoliva@humano.com.do',
          roleHint: 'Creador',
        ),
        DevOpsUserMention(
          displayName: 'Juan Pérez',
          email: 'jperez@humano.com.do',
          roleHint: 'Asignado',
        ),
        DevOpsUserMention(
          displayName: 'María Gómez',
          email: 'mgomez@humano.com.do',
          roleHint: 'Comentó',
        ),
      ];

      final controller = TextEditingController(text: 'Favor validar en QA');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: DevOpsMarkdownEditor(
                title: 'Comentario',
                hintText: 'Escribe aquí...',
                controller: controller,
                startInPreviewWhenNotEmpty: false,
                mentionUsers: ticketUsers,
              ),
            ),
          ),
        ),
      );

      // 1) Pulsar Mención rápida agrega al final a los demás participantes del ticket (excluyendo al usuario actual)
      final quickBtn = find.byKey(
        const ValueKey('devops_md_quick_mention_all_btn'),
      );
      expect(quickBtn, findsOneWidget);
      await tester.tap(quickBtn);
      await tester.pumpAndSettle();

      expect(controller.text, 'Favor validar en QA\n@Juan Pérez @María Gómez ');

      // 2) Pulsar nuevamente no duplica las menciones ya presentes
      await tester.tap(quickBtn);
      await tester.pumpAndSettle();
      expect(controller.text, 'Favor validar en QA\n@Juan Pérez @María Gómez ');

      // 3) En el TextField, el controlador de visualización resalta @Juan Pérez con estilo de referencia azul
      final textField = tester.widget<TextField>(find.byType(TextField));
      final span = textField.controller!.buildTextSpan(
        context: tester.element(find.byType(TextField)),
        withComposing: false,
      );
      final highlightedSpans = (span.children ?? const <InlineSpan>[])
          .whereType<TextSpan>()
          .where(
            (s) => s.text == '@Juan Pérez' && s.style?.backgroundColor != null,
          )
          .toList();
      expect(highlightedSpans, hasLength(1));

      // 4) Cambiar a Vista previa renderiza las menciones como pills de Azure DevOps
      await tester.tap(find.text('Vista previa'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_mention_badge_@juan pérez')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_mention_badge_@maría gómez')),
        findsOneWidget,
      );
    },
  );
}

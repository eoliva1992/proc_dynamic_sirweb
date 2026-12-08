import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/clipboard_image_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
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
    if (path == '/tools/azure-devops/workitems/339737/adjuntos' &&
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
            'relationIndex': 1,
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

      // Pestaña Adjuntos: editor unificado con indicación clara + maximizar / restaurar
      await tester.tap(find.text('Adjuntos (2)'));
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
}

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/app_navigator.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/providers/procedimientos_provider.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_pases_views.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_card_menu.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_group_header.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_tickets_browser_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_editor_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_order_tab.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/create_hotfix_branch_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/git_auth_recovery_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/push_hotfix_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/reverse_sql_config_dialog.dart';
import 'package:proc_dynamic_sirweb/services/git_repository_config_service.dart';
import 'package:proc_dynamic_sirweb/services/git_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsAuthService.instance.resetInMemoryState();
  });

  tearDown(() {
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    ConnectionStatusService.instance.stopHeartbeatForTesting();
  });

  testWidgets(
    'DeployTicketsBrowserDialog abre DeployTicketEditorDialog al presionar Nuevo Ticket',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Verificar que existe el botón "Nuevo Ticket"
      final newBtn = find.text('Nuevo Ticket');
      expect(newBtn, findsOneWidget);

      // Hacer clic en "Nuevo Ticket"
      await tester.tap(newBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Debe renderizarse el editor de ticket
      expect(find.byType(DeployTicketEditorDialog), findsOneWidget);
      expect(find.text('Nuevo Ticket de Despliegue Git'), findsOneWidget);
    },
  );

  testWidgets(
    'showDeployTicketsBrowser abre el diálogo de mantenimiento desde contexto con overlay',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: ElevatedButton(
                  onPressed: () => showDeployTicketsBrowser(ctx),
                  child: const Text('Abrir Mantenimiento'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pump();
      await tester.tap(find.text('Abrir Mantenimiento'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(DeployTicketsBrowserDialog), findsOneWidget);
      expect(
        find.text('Mantenimiento de Tickets de Despliegue'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'DeployTicketEditorDialog muestra sugerencias de Tipo de Solicitud (TPSOL) al interactuar',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketEditorDialog(onClose: () {})),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final tipoSolField = find.widgetWithText(
        TextFormField,
        'Tipo de Solicitud (TPSOL) *',
      );
      expect(tipoSolField, findsOneWidget);

      // Limpiar o escribir texto para disparar sugerencias
      await tester.enterText(tipoSolField, 'Mat');
      await tester.pumpAndSettle();

      // Debe aparecer la sugerencia "Matriz"
      expect(find.text('Matriz'), findsOneWidget);

      // Al tocar la sugerencia "Matriz", debe seleccionarse
      await tester.tap(find.text('Matriz'));
      await tester.pumpAndSettle();

      // El campo debe contener 'Matriz'
      final textFormFieldWidget = tester.widget<TextFormField>(tipoSolField);
      expect(textFormFieldWidget.controller?.text, 'Matriz');
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog inicializa el filtro Creado por con cdUsuario del provider',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      procedimientosProvider.setCdUsuario('USR_TEST');

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      final userCreaField = find.widgetWithText(
        TextField,
        'Creado por (USR)...',
      );
      expect(userCreaField, findsOneWidget);

      final textFieldWidget = tester.widget<TextField>(userCreaField);
      expect(textFieldWidget.controller?.text, 'USR_TEST');
      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'Guardar configuración YAML abierta desde Artefactos en consulta de tickets guarda en el ticket',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      Map<String, dynamic>? putPayload;

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 'ticket-rsql-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'Freshserver',
                    'numeroSolicitud': 'INC-99999',
                    'usuarioCrea': 'EOLIVA',
                    'reverseSql': [
                      {
                        'nombre': 'configReverse01112026',
                        'contenido': '''
dbconfig:
  tables:
    - dml: MERGE
      name: PRODUCTO
      filters:
        CD_PRODUCTO: "= 10"
''',
                      },
                    ],
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        } else if (request.method == 'PUT' &&
            request.url.path.endsWith('/ticket-rsql-1')) {
          putPayload = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'id': 'ticket-rsql-1',
                'version': 1,
                'autoriza': 'ARTORRES',
                'tipoSolicitud': 'Freshserver',
                'numeroSolicitud': 'INC-99999',
                'usuarioCrea': 'EOLIVA',
                'usuarioActualiza': putPayload!['usuarioActualiza'],
                'reverseSql': putPayload!['reverseSql'],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });

      DeployTicketService.setHttpClientForTesting(mockClient);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // Abrir el modal lateral del inspector para acceder a la pestaña "Artefactos"
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();

      // Ir a la pestaña "Artefactos" del inspector
      final artifactsTab = find.text('Artefactos (1)');
      expect(artifactsTab, findsOneWidget);
      await tester.tap(artifactsTab);
      await tester.pumpAndSettle();

      // Hacer clic sobre el artefacto RSQL
      final rsqlChip = find.text('configReverse01112026');
      expect(rsqlChip, findsOneWidget);
      await tester.tap(rsqlChip);
      await tester.pumpAndSettle();

      // Verificar que se abrió ReverseSqlConfigDialog
      expect(find.byType(ReverseSqlConfigDialog), findsOneWidget);

      // Expandir y modificar filtro
      await tester.tap(find.text('Expandir todo'));
      await tester.pump();

      final filterField = find.widgetWithText(TextField, '= 10');
      expect(filterField, findsOneWidget);
      await tester.enterText(filterField, '= 777');
      await tester.pump();

      // Pulsar "Aplicar a Ticket"
      await tester.tap(find.text('Aplicar a Ticket'));
      await tester.pumpAndSettle();

      // Debe haberse enviado el PUT al servidor con el YAML actualizado
      expect(putPayload, isNotNull);
      final updatedRsql = putPayload!['reverseSql'] as List<dynamic>;
      expect(updatedRsql, hasLength(1));
      expect(updatedRsql.first['nombre'], 'configReverse01112026');
      expect(updatedRsql.first['contenido'], contains('= 777'));

      // El diálogo se cerró y al reabrir el artefacto debe tener el nuevo contenido
      expect(find.byType(ReverseSqlConfigDialog), findsNothing);
      await tester.tap(find.text('configReverse01112026'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Expandir todo'));
      await tester.pump();
      expect(find.widgetWithText(TextField, '= 777'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'PushHotfixDialog permite seleccionar/deseleccionar todos e ítems individuales',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const ticket = DeployTicket(
        id: 't-push-1',
        numeroSolicitud: 'CHN-2884',
        tipoSolicitud: 'Satelite',
        version: 1,
        objetos: [
          'INTEGRACION.OBJ_ARTICULO_EMPRESA_API',
          'INTEGRACION.C_ARTICULO_EMPRESA_API',
        ],
        sql: [
          DeployTicketScript(
            nombre: 'script_extra.sql',
            contenido: 'SELECT 1 FROM DUAL;',
          ),
        ],
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PushHotfixDialog(ticket: ticket)),
        ),
      );

      await tester.pumpAndSettle();

      // Inicialmente todos los 3 artefactos están seleccionados
      final artifactCheckboxes = find.byWidgetPredicate(
        (w) =>
            w is Checkbox &&
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith(
              'push_artifact_checkbox_',
            ),
      );
      expect(find.text('Archivos / Scripts a subir (3/3):'), findsOneWidget);
      expect(artifactCheckboxes, findsNWidgets(3));
      for (final cb in tester.widgetList<Checkbox>(artifactCheckboxes)) {
        expect(cb.value, isTrue);
      }

      // Pulsar "Deseleccionar todos"
      await tester.tap(find.text('Deseleccionar todos'));
      await tester.pump();

      expect(find.text('Archivos / Scripts a subir (0/3):'), findsOneWidget);
      for (final cb in tester.widgetList<Checkbox>(artifactCheckboxes)) {
        expect(cb.value, isFalse);
      }

      // El botón de hacer push debe quedar deshabilitado cuando hay 0 seleccionados
      final pushBtn = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Generar Scripts y Hacer Push'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(pushBtn.onPressed, isNull);

      // Seleccionar un único archivo individualmente
      await tester.tap(find.text('INTEGRACION.C_ARTICULO_EMPRESA_API'));
      await tester.pump();

      expect(find.text('Archivos / Scripts a subir (1/3):'), findsOneWidget);
      final pushBtnAfterOne = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Generar Scripts y Hacer Push'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );
      expect(pushBtnAfterOne.onPressed, isNotNull);

      // Pulsar "Seleccionar todos"
      await tester.tap(find.text('Seleccionar todos'));
      await tester.pump();

      expect(find.text('Archivos / Scripts a subir (3/3):'), findsOneWidget);
      for (final cb in tester.widgetList<Checkbox>(artifactCheckboxes)) {
        expect(cb.value, isTrue);
      }
    },
  );

  test(
    'saveExportRootDir y getExportRootDir persisten ruta por ticket y fallback global',
    () async {
      SharedPreferences.setMockInitialValues({});

      await DeployTicketExporterService.saveExportRootDir(
        r'C:\Pases\Ticket123',
        ticketId: 't-123',
      );
      await DeployTicketExporterService.saveExportRootDir(
        r'C:\Pases\GlobalDir',
      );

      const t123 = DeployTicket(
        id: 't-123',
        numeroSolicitud: '123',
        tipoSolicitud: 'Normal',
      );
      const tOtherWithLocal = DeployTicket(
        id: 't-other',
        numeroSolicitud: '456',
        tipoSolicitud: 'Normal',
        rutaDirectorioLocal: r'C:\Repos\Local456',
      );
      const tNoLocal = DeployTicket(
        id: 't-empty',
        numeroSolicitud: '789',
        tipoSolicitud: 'Normal',
      );

      expect(
        await DeployTicketExporterService.getExportRootDir(ticket: t123),
        r'C:\Pases\Ticket123',
      );
      expect(
        await DeployTicketExporterService.getExportRootDir(
          ticket: tOtherWithLocal,
        ),
        r'C:\Repos\Local456',
      );
      expect(
        await DeployTicketExporterService.getExportRootDir(
          ticket: tNoLocal,
          includeGlobalFallback: false,
        ),
        isNull,
      );
      expect(
        await DeployTicketExporterService.getExportRootDir(
          ticket: tNoLocal,
          includeGlobalFallback: true,
        ),
        r'C:\Pases\GlobalDir',
      );
    },
  );

  testWidgets(
    'DeployTicketEditorDialog permite registrar Directorio Raíz Local en ticket existente',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      NoteService.setHttpClientForTesting(
        MockClient(
          (_) async => http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      const existingTicket = DeployTicket(
        id: 't-edit-dir-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Normal',
        numeroSolicitud: 'SR-59716',
        usuarioCrea: 'EOLIVA',
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: DeployTicketEditorDialog(
              initialTicket: existingTicket,
              onClose: () {},
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      final dirField = find.widgetWithText(
        TextFormField,
        'Directorio Raíz de Archivos / Exportación (Opcional)',
      );
      expect(dirField, findsOneWidget);
      await tester.enterText(dirField, r'C:\Proyectos\Solicitud-2026');
      await tester.pump();

      expect(
        find.widgetWithText(TextFormField, r'C:\Proyectos\Solicitud-2026'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog muestra botón Abrir directorio raíz destino en cada fila',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 't-browser-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'Normal',
                    'numeroSolicitud': 'SR-59716',
                    'usuarioCrea': 'EOLIVA',
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pumpAndSettle();

      expect(find.byTooltip('Abrir directorio raíz destino'), findsOneWidget);
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog copia número de ticket al dar clic y abre edición con doble clic',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      NoteService.setHttpClientForTesting(
        MockClient(
          (_) async => http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 't-browser-copy-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'Normal',
                    'numeroSolicitud': 'SR-59716',
                    'usuarioCrea': 'EOLIVA',
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pumpAndSettle();

      // 1) Clic en el número de ticket lo copia al portapapeles sin abrir edición
      final ticketNumberFinder = find.descendant(
        of: find.byType(ListTile),
        matching: find.text('SR-59716'),
      );
      expect(ticketNumberFinder, findsOneWidget);
      await tester.tap(ticketNumberFinder);
      await tester.pump();

      expect(copiedText, 'SR-59716');
      expect(find.byType(DeployTicketEditorDialog), findsNothing);

      // 2) Doble clic en la fila del ticket abre DeployTicketEditorDialog
      final tileSubtitle = find.textContaining('Autoriza: ARTORRES');
      expect(tileSubtitle, findsOneWidget);
      await tester.tap(tileSubtitle);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(tileSubtitle);
      await tester.pumpAndSettle();

      expect(find.byType(DeployTicketEditorDialog), findsOneWidget);
    },
  );

  testWidgets(
    'Selector de Filas en ventana flotante de tickets se muestra por delante y permite cambiar cantidad',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final requestedTops = <String?>[];
      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          requestedTops.add(request.url.queryParameters['top']);
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 't-rows-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'Normal',
                    'numeroSolicitud': 'SR-59716',
                    'usuarioCrea': 'EOLIVA',
                  },
                ],
                'pagina': 1,
                'top': int.tryParse(request.url.queryParameters['top'] ?? '25'),
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      late VoidCallback closeWindow;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  closeWindow = showDeployTicketsBrowser(context);
                },
                child: const Text('Abrir Consulta'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir Consulta'));
      await tester.pumpAndSettle();

      // Abrir menú de "Filas: 25" y verificar que "50" es clickeable por delante de la ventana flotante
      await tester.tap(find.text('25'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('50'));
      await tester.pumpAndSettle();

      expect(requestedTops, contains('50'));

      closeWindow();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'DeployTicketOrderTab muestra etiqueta .yaml en RSQL y permite arrastrar (drag-and-drop) cualquier item del index',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      var items = const <DeployTicketOrderItem>[
        DeployTicketOrderItem(categoria: 'PROC', nombre: 'PR_UNO', nuOrden: 1),
        DeployTicketOrderItem(categoria: 'PROC', nombre: 'PR_DOS', nuOrden: 2),
        DeployTicketOrderItem(
          categoria: 'SQL',
          nombre: 'script_1.sql',
          nuOrden: 3,
        ),
        DeployTicketOrderItem(
          categoria: 'RSQL',
          nombre: 'script_2.yaml',
          nuOrden: 4,
        ),
        DeployTicketOrderItem(
          categoria: 'RSQL',
          nombre: 'script_3',
          nuOrden: 5,
        ),
        DeployTicketOrderItem(categoria: 'RN', nombre: 'RN_4', nuOrden: 6),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setModalState) => DeployTicketOrderTab(
                items: items,
                isDark: true,
                onChanged: (next) {
                  setModalState(() => items = next);
                },
                onResetDefaultOrder: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Debe mostrar los nombres y la insignia de orden interno para los RSQL (.yaml)
      expect(find.text('PR_UNO'), findsOneWidget);
      expect(find.text('script_2.yaml'), findsOneWidget);
      expect(find.text('script_3.yaml'), findsOneWidget);
      expect(find.text('.yaml cambia orden internamente'), findsNWidgets(2));

      // Arrastrar directamente desde el cuerpo/texto "RN_4" hacia arriba (encima de PR_UNO)
      final rnCenter = tester.getCenter(find.text('RN_4'));
      final prUnoCenter = tester.getCenter(find.text('PR_UNO'));
      final totalDelta = Offset(0, prUnoCenter.dy - rnCenter.dy - 24);
      await tester.timedDragFrom(
        rnCenter,
        totalDelta,
        const Duration(milliseconds: 400),
      );
      await tester.pumpAndSettle();

      expect(items.first.nombre, 'RN_4');
      expect(items.first.nuOrden, 1);
      expect(items[1].nombre, 'PR_UNO');
      expect(items[1].nuOrden, 2);
    },
  );

  testWidgets(
    'DeployTicketEditorDialog pestaña Orden muestra todos los artefactos de un ticket existente',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const existingTicket = DeployTicket(
        id: 't-existing-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Matriz',
        numeroSolicitud: '1501',
        reglasNegocio: [
          'VALIDACIONES_PRODUCTO_CANCER',
          'VALIDACIONES_PRODUCTO_ULGA',
          'VALIDACIONES_PRODUCTO_AP',
        ],
        procedimientos: ['PRO_VALIDA_CLIENTE_DUPLICADO'],
        reverseSql: [DeployTicketScript(nombre: 'config')],
      );

      NoteService.setHttpClientForTesting(
        MockClient((_) async {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {'items': []},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: DeployTicketEditorDialog(
              initialTicket: existingTicket,
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Orden (5)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Orden (5)'));
      await tester.pumpAndSettle();

      expect(find.byType(DeployTicketOrderTab), findsOneWidget);
      expect(find.text('VALIDACIONES_PRODUCTO_CANCER'), findsOneWidget);
      expect(find.text('VALIDACIONES_PRODUCTO_ULGA'), findsOneWidget);
      expect(find.text('VALIDACIONES_PRODUCTO_AP'), findsOneWidget);
      expect(find.text('PRO_VALIDA_CLIENTE_DUPLICADO'), findsOneWidget);
      expect(find.text('config.yaml'), findsOneWidget);

      // Abrir visualización previa en vivo dentro de la pestaña Orden
      await tester.tap(find.text('Vista previa'));
      await tester.pumpAndSettle();

      expect(find.text('Vista previa en tiempo real'), findsOneWidget);
      expect(find.text('Excel (.xlsx)'), findsOneWidget);
      expect(find.text('NU_ORDEN'), findsOneWidget);

      // Verificar scroll horizontal con arrastre de ratón en la tabla de Vista Previa (.xlsx)
      await tester.drag(
        find.byType(DataTable),
        const Offset(-250, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();

      final horizScrollables = tester
          .widgetList<Scrollable>(find.byType(Scrollable))
          .where((s) => s.axisDirection == AxisDirection.right)
          .toList();
      final scrolledHoriz = horizScrollables.any((s) {
        final state = tester.state<ScrollableState>(find.byWidget(s));
        return state.position.pixels > 0;
      });
      expect(scrolledHoriz, isTrue);

      await tester.tap(find.text('Auditoría (SQL)'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('INSERT INTO PASEAMBIENTESCRIPT('),
        findsOneWidget,
      );
      expect(find.textContaining('\nValues('), findsOneWidget);

      await tester.tap(find.text('index.txt (ORDEN)'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'ORDEN:RN|VALIDACIONES_PRODUCTO_CANCER,RN|VALIDACIONES_PRODUCTO_ULGA',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'DeployTicketOrderTab muestra cada parte split_file como fila separada reordenable y la refleja en Vista previa',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const yamlConSplit = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_UNO
    - dml: insert
      name: TABLA_DOS
      split_file: true
    - dml: update
      name: TABLA_TRES
      split_file: true
''';

      const ticket = DeployTicket(
        id: 't-split-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Matriz',
        numeroSolicitud: '1600',
        usuarioCrea: 'eoliva',
        reverseSql: [
          DeployTicketScript(nombre: 'datos.yaml', contenido: yamlConSplit),
        ],
        procedimientos: ['PR_DESPUES'],
      );

      var items = ticket.resolvedExecutionOrder();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: StatefulBuilder(
                builder: (context, setModalState) => DeployTicketOrderTab(
                  items: items,
                  isDark: false,
                  ticket: ticket,
                  onChanged: (next) => setModalState(() => items = next),
                  onResetDefaultOrder: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cada parte split aparece como una fila independiente con su propio NU_ORDEN (#1, #2, #3) y PR_DESPUES (#4)
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#3'), findsOneWidget);
      expect(find.text('#4'), findsOneWidget);
      expect(find.text('datos.yaml'), findsNWidgets(3));
      expect(find.text('P1 · lote'), findsOneWidget);
      expect(find.text('P2 · split_file'), findsOneWidget);
      expect(find.text('P3 · split_file'), findsOneWidget);
      expect(find.text('TABLA_UNO'), findsOneWidget);
      expect(find.text('TABLA_DOS'), findsOneWidget);
      expect(find.text('TABLA_TRES'), findsOneWidget);
      expect(find.text('Vista previa (4 SQL)'), findsOneWidget);

      // Mover P3 (índice 2) hacia abajo para intercalarlo después de PR_DESPUES
      final downButtons = find.byIcon(Icons.arrow_downward_rounded);
      await tester.tap(downButtons.at(2));
      await tester.pumpAndSettle();

      expect(items.map((e) => e.identityKey).toList(), [
        'RSQL::datos#P1',
        'RSQL::datos#P2',
        'PROC::pr_despues',
        'RSQL::datos#P3',
      ]);

      await tester.tap(find.text('Vista previa (4 SQL)'));
      await tester.pumpAndSettle();

      // En Vista previa Excel se muestran los 3 archivos independientes + PR_DESPUES manteniendo sufijos P2/P3
      expect(find.textContaining('datosReverse'), findsNWidgets(3));
      expect(find.textContaining('P2-'), findsOneWidget);
      expect(find.textContaining('P3-'), findsOneWidget);
      expect(find.text('SIR.PR_DESPUES.sql'), findsOneWidget);

      // En Auditoría (SQL) aparecen los 4 INSERT con NU_ORDEN 1..4
      await tester.tap(find.text('Auditoría (SQL)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('P2-'), findsOneWidget);
      expect(find.textContaining('P3-'), findsOneWidget);

      // En index.txt (ORDEN) cada parte split refleja su posición exacta con #P1/#P2/#P3
      await tester.tap(find.text('index.txt (ORDEN)'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'ORDEN:RSQL|datos.yaml#P1,RSQL|datos.yaml#P2,PROC|PR_DESPUES,RSQL|datos.yaml#P3',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'CreateHotfixBranchDialog usa ruta Git global en lugar de carpeta de archivos del ticket y permite abrir autenticación Git',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const ticketWithFilesFolder = DeployTicket(
        id: 't-hotfix-path-1',
        numeroSolicitud: '55100',
        tipoSolicitud: 'Hotfix',
        rutaDirectorioLocal: r'C:\ArchivosTicket\Pase_55100',
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: CreateHotfixBranchDialog(ticket: ticketWithFilesFolder),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Debe precargar el clon Git global y NO la carpeta de archivos del ticket
      expect(find.text(r'C:\GitClones\SirwebRepo'), findsOneWidget);
      expect(find.text(r'C:\ArchivosTicket\Pase_55100'), findsNothing);

      // Abrir el modal de recuperación/autenticación Git desde el encabezado
      await tester.tap(
        find.byTooltip('Autenticar Git (PAT / Sistema GCM / SSH)'),
      );
      await tester.pumpAndSettle();

      expect(find.byType(GitAuthRecoveryDialog), findsOneWidget);
      expect(
        find.text('Autenticación de Repositorio Git Requerida'),
        findsOneWidget,
      );
      expect(find.text('Token PAT'), findsOneWidget);
      expect(find.text('Sistema / Navegador'), findsOneWidget);
      expect(find.text('SSH Local'), findsOneWidget);
    },
  );

  testWidgets(
    'CreateHotfixBranchDialog muestra botón Publicar / Push Scripts al lado de Listo y transiciona en la misma ventana',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const completedTicket = DeployTicket(
        id: 't-hotfix-pub-1',
        numeroSolicitud: '55101',
        tipoSolicitud: 'Hotfix',
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        reglasNegocio: ['RN_TEST_01'],
      );

      DeployTicket? closedResult;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: CreateHotfixBranchDialog(
              ticket: completedTicket,
              initiallyCompleted: true,
              onClose: ([res]) => closedResult = res,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Deben mostrarse ambos botones en el footer al completar la creación y el icono de mundo en el header
      expect(find.text('Listo'), findsOneWidget);
      expect(find.text('Publicar / Push Scripts'), findsOneWidget);
      expect(
        find.byTooltip('Abrir repositorio remoto en el navegador'),
        findsOneWidget,
      );

      // Al pulsar "Publicar / Push Scripts", debe cambiar en la misma ventana a PushHotfixDialog
      await tester.tap(find.text('Publicar / Push Scripts'));
      await tester.pumpAndSettle();

      expect(find.byType(PushHotfixDialog), findsOneWidget);
      expect(find.text('Generar Scripts y Realizar Push'), findsOneWidget);
      expect(find.text('RN_TEST_01'), findsOneWidget);
      // Icono de mundo en el header e inline al lado de Autenticar
      expect(
        find.byTooltip('Abrir repositorio remoto en el navegador'),
        findsOneWidget,
      );
      expect(
        find.byTooltip('Ir al repositorio remoto en el navegador'),
        findsOneWidget,
      );

      // Si cancela en la vista de Push, debe conservar y retornar el ticket creado previamente
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();

      expect(closedResult, isNotNull);
      expect(closedResult!.id, equals('t-hotfix-pub-1'));
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog permite abrir la raíz del repositorio Git desde barra superior, fila y panel de resumen',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final launchedUrls = <String>[];
      const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        urlChannel,
        (call) async {
          if (call.method == 'launch' || call.method == 'launchUrl') {
            final args = call.arguments as Map<dynamic, dynamic>;
            launchedUrls.add(args['url'] as String);
            return true;
          }
          if (call.method == 'canLaunch') {
            return true;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          urlChannel,
          null,
        );
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'git@ssh.dev.azure.com:v3/org/proj/global-repo',
        rutaDirectorioLocal: r'C:\GitClones\GlobalRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      final mockClient = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 't-repo-btn-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'Hotfix',
                    'numeroSolicitud': 'SR-77001',
                    'usuarioCrea': 'EOLIVA',
                    'rutaRepositorio':
                        'https://user@dev.azure.com/org/proj/_git/ticket-repo',
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Botón global en barra superior abre la raíz del repositorio global normalizado
      final topBarRepoBtn = find.byTooltip('Ir al repositorio Git remoto');
      expect(topBarRepoBtn, findsOneWidget);
      await tester.tap(topBarRepoBtn);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        contains('https://dev.azure.com/org/proj/_git/global-repo'),
      );

      // 2) Menú contextual en la fila del ticket abre la raíz del repositorio específico del ticket (sin rama)
      launchedUrls.clear();
      await tester.tap(find.byTooltip('Más acciones'));
      await tester.pumpAndSettle();
      final rowRepoItem = find.text('Ir al repositorio Git');
      expect(rowRepoItem, findsOneWidget);
      await tester.tap(rowRepoItem);
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        equals(['https://dev.azure.com/org/proj/_git/ticket-repo']),
      );

      // 3) Seleccionar ticket para ver el panel de detalle (Resumen) y probar sus botones
      await tester.tap(find.textContaining('Autoriza: ARTORRES'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      launchedUrls.clear();
      final detailRowRepoBtn = find.byTooltip(
        'Ir al repositorio en el navegador',
      );
      expect(detailRowRepoBtn, findsOneWidget);
      await tester.tap(detailRowRepoBtn);
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        equals(['https://dev.azure.com/org/proj/_git/ticket-repo']),
      );

      launchedUrls.clear();
      await tester.drag(find.byType(ListView).last, const Offset(0, -300));
      await tester.pumpAndSettle();
      final actionWrapRepoBtn = find.text('Ir al Repositorio');
      expect(actionWrapRepoBtn, findsOneWidget);
      await tester.tap(actionWrapRepoBtn);
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        equals(['https://dev.azure.com/org/proj/_git/ticket-repo']),
      );

      // 4) Cerrar el modal lateral del inspector antes de interactuar con la vista Tarjetas
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_side_modal_backdrop')),
      );
      await tester.pumpAndSettle();

      // Cambiar a vista Tarjetas (Cuadrícula) y probar menú contextual
      await tester.tap(find.byTooltip('Vista Tarjetas'));
      await tester.pumpAndSettle();

      launchedUrls.clear();
      await tester.tap(find.byTooltip('Más acciones'));
      await tester.pumpAndSettle();
      final menuRepoItem = find.text('Ir al repositorio Git');
      expect(menuRepoItem, findsOneWidget);
      await tester.tap(menuRepoItem);
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        equals(['https://dev.azure.com/org/proj/_git/ticket-repo']),
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog unifica Tickets y Pases en 2 tabs, permite cambiar switch lateral Ficha Local / Azure DevOps y redimensionar el panel lateral',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final mockClient = MockClient((request) async {
        if (request.url.path.contains('/tools/ticket-despliegue')) {
          return http.Response(
            jsonEncode({
              'data': {
                'items': [
                  {
                    'id': 't-unificado-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'FreshServer',
                    'numeroSolicitud': '90123',
                    'usuarioCrea': 'EOLIVA',
                    'database': 'DESA',
                    'databaseDestino': 'PROD',
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Solo deben existir 2 secciones: Tickets y Pases + Candidatos (WIQL)
      expect(find.text('Tickets y Pases'), findsOneWidget);
      expect(find.text('Candidatos (WIQL)'), findsOneWidget);
      expect(find.text('Tickets Locales'), findsNothing);
      expect(find.text('Pases Consolidados (DevOps)'), findsNothing);

      // El modal lateral del inspector inicia cerrado y se abre bajo demanda
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();

      // 2) Switch lateral: Ficha Local / Azure DevOps
      expect(find.text('Ficha Local'), findsOneWidget);
      expect(find.text('Azure DevOps'), findsOneWidget);

      await tester.tap(find.text('Azure DevOps'));
      await tester.pumpAndSettle();
      expect(
        find.text('Sin Work Item de Azure DevOps vinculado'),
        findsOneWidget,
      );

      await tester.tap(find.text('Ficha Local'));
      await tester.pumpAndSettle();
      expect(find.text('Resumen'), findsOneWidget);

      // 3) Redimensionar el panel lateral arrastrando el divisor hacia la izquierda
      final panelFinder = find.byKey(
        const ValueKey('deploy_tickets_inspector_panel'),
      );
      final handleFinder = find.byKey(
        const ValueKey('deploy_tickets_inspector_resize_handle'),
      );
      expect(panelFinder, findsOneWidget);
      expect(handleFinder, findsOneWidget);

      final initialWidth = tester.getSize(panelFinder).width;
      expect(initialWidth, closeTo(440.0, 1.0));

      await tester.drag(handleFinder, const Offset(-100, 0));
      await tester.pumpAndSettle();

      final resizedWidth = tester.getSize(panelFinder).width;
      expect(resizedWidth, greaterThan(initialWidth + 70));

      final prefs = await SharedPreferences.getInstance();
      final savedWidth = prefs.getDouble(
        'deploy_tickets_browser_inspector_width',
      );
      expect(savedWidth, isNotNull);
      expect(savedWidth!, closeTo(resizedWidth, 1.0));

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog carga estados reales de Azure DevOps en el sidebar sin toggle Ocultar finalizados y reinicia pagina=1',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-123',
      );

      final capturedPasesRequests = <Map<String, String>>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          return http.Response(
            jsonEncode({
              'data': {
                'items': [
                  {
                    'id': 't-dev-1',
                    'version': 1,
                    'autoriza': 'ARTORRES',
                    'tipoSolicitud': 'FreshServer',
                    'numeroSolicitud': 'SR-59716',
                    'usuarioCrea': 'EOLIVA',
                    'database': 'DESA',
                    'databaseDestino': 'QA',
                    'url':
                        'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025',
                  },
                ],
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/workitem-states')) {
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
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.contains('/pases-registrados')) {
            capturedPasesRequests.add(
              Map<String, String>.from(request.url.queryParameters),
            );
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
                      'ticketDespliegueId': 't-dev-1',
                      'version': 1,
                      'tipoSolicitud': 'FreshServer',
                      'numeroSolicitud': 'SR-59716',
                      'autoriza': 'ARTORRES',
                      'usuarioCrea': 'EOLIVA',
                      'database': 'DESA',
                      'databaseDestino': 'QA',
                      'url':
                          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025',
                      'workItemId': 347025,
                      'estadoVinculo': 'Vinculado',
                      'workItem': {
                        'id': 347025,
                        'rev': 3,
                        'workItemType': 'Task',
                        'title': 'Pase QA',
                        'state': 'Prueba',
                        'tieneTicketDespliegueLocal': true,
                      },
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Desplegar panel colapsable "Más filtros"
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      // No debe existir toggle aparte de "Ocultar finalizados"; el selector
      // multi-selección agrupa todos los estados reales (incluyendo Hecho)
      expect(
        find.byKey(const ValueKey('devops_hide_finished_toggle')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('devops_states_selector')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('devops_state_option_nuevo')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_desarrollo')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_prueba')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_hecho')),
        findsOneWidget,
      );

      // Seleccionar estado "Prueba" en el popover
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_prueba')),
      );
      await tester.pumpAndSettle();

      // Cerrar el popover tocando fuera
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(capturedPasesRequests, isNotEmpty);
      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last.containsKey('excluirEstados'), isFalse);
      expect(capturedPasesRequests.last.containsKey('workItemTypes'), isFalse);
      expect(capturedPasesRequests.last['pagina'], '1');

      // Seleccionar múltiples tipos de Work Item (Product Backlog Item y Bug) desde el combo
      final typesSelector = find.byKey(
        const ValueKey('devops_work_item_types_selector'),
      );
      await tester.ensureVisible(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(typesSelector);
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('devops_type_option_product backlog item')),
      );
      await tester.pumpAndSettle();

      expect(
        capturedPasesRequests.last['workItemTypes'],
        'Product Backlog Item',
      );
      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last.containsKey('excluirEstados'), isFalse);
      expect(capturedPasesRequests.last['pagina'], '1');

      await tester.tap(find.byKey(const ValueKey('devops_type_option_bug')));
      await tester.pumpAndSettle();

      // Cerrar el popover tocando fuera
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(
        capturedPasesRequests.last['workItemTypes'],
        'Product Backlog Item, Bug',
      );
      expect(capturedPasesRequests.last['pagina'], '1');

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog muestra etiquetas de Tipo de solicitud en resultados sin fila redundante de chips',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'items': [
                    {
                      'id': 't-tipo-1',
                      'version': 2,
                      'autoriza': 'ARTORRES',
                      'tipoSolicitud': 'Matriz',
                      'numeroSolicitud': '1366',
                      'usuarioCrea': 'EOLIVA',
                      'database': 'DESA',
                      'databaseDestino': 'PROD',
                    },
                  ],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // La fila redundante de chips de tipo de solicitud ya no debe mostrarse
      expect(
        find.byKey(const ValueKey('tipo_solicitud_chip_matriz')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('tipo_solicitud_chip_freshserver')),
        findsNothing,
      );

      // Badge visible en fila y en encabezado del inspector
      expect(find.text('Matriz'), findsWidgets);

      // Cambiar a vista Tarjetas y confirmar que se muestra el badge sin overflow
      await tester.tap(find.byTooltip('Vista Tarjetas'));
      await tester.pumpAndSettle();
      expect(find.text('Matriz'), findsWidgets);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog conserva y restaura los filtros al cerrar y reabrir',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final capturedPasesRequests = <Map<String, String>>[];
      final capturedLocalRequests = <Map<String, String>>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue')) {
            capturedLocalRequests.add(
              Map<String, String>.from(request.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'data': {
                  'items': const [],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-123',
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/workitem-states')) {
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
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.contains('/pases-registrados')) {
            capturedPasesRequests.add(
              Map<String, String>.from(request.url.queryParameters),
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
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      // 1) Abrir diálogo y aplicar filtros DevOps (estado + tipo WI)
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('devops_states_selector')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_prueba')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      final typesSelector = find.byKey(
        const ValueKey('devops_work_item_types_selector'),
      );
      await tester.ensureVisible(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_type_option_product backlog item')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 2) Desmontar el diálogo (simula cerrar la ventana)
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();

      capturedPasesRequests.clear();
      capturedLocalRequests.clear();

      // 3) Reabrir el diálogo y verificar que restaura y consulta con los filtros guardados
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      expect(capturedPasesRequests, isNotEmpty);
      expect(capturedPasesRequests.first['estados'], 'Prueba');
      expect(
        capturedPasesRequests.first.containsKey('excluirEstados'),
        isFalse,
      );
      expect(
        capturedPasesRequests.first['workItemTypes'],
        'Product Backlog Item',
      );

      // 4) Limpiar filtros y verificar que el estado limpio también se persiste
      await tester.tap(find.textContaining('Limpiar ('));
      await tester.pumpAndSettle();

      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();

      capturedPasesRequests.clear();
      capturedLocalRequests.clear();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Sin filtros DevOps activos, la consulta principal vuelve a tickets locales
      // y cualquier enriquecimiento silencioso de DevOps no envía estados ni tipos WI.
      for (final req in capturedPasesRequests) {
        expect(req.containsKey('estados'), isFalse);
        expect(req.containsKey('workItemTypes'), isFalse);
        expect(req.containsKey('excluirEstados'), isFalse);
      }
      expect(capturedLocalRequests, isNotEmpty);
      expect(capturedLocalRequests.first.containsKey('usuarioCrea'), isFalse);
      expect(capturedLocalRequests.first.containsKey('fechaDesde'), isFalse);
      expect(capturedLocalRequests.first.containsKey('fechaHasta'), isFalse);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog cambia de proyecto DevOps, precarga solo tipos/estados del proyecto y persiste devOpsProject',
    (tester) async {
      tester.view.physicalSize = const Size(1800, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-token',
      );

      final capturedTypesProjects = <String>[];
      final capturedPasesProjects = <String?>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
                'items': const [],
              },
            }),
            200,
          );
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/auth-status') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'scheme': 'pat',
                  'source': 'header',
                  'displayName': 'Elvis Oliva',
                  'email': 'eoliva@humano.com.do',
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'SirWeb'},
                  {'id': '2', 'name': 'App_Intermediarios'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            final project = req.url.queryParameters['project'] ?? 'SirWeb';
            capturedTypesProjects.add(project);
            if (project == 'App_Intermediarios') {
              return http.Response(
                jsonEncode({
                  'success': true,
                  'data': [
                    {
                      'name': 'User Story',
                      'project': 'App_Intermediarios',
                      'states': [
                        {'name': 'New', 'color': 'b2b2b2'},
                        {'name': 'Active', 'color': '007acc'},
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
                      {'name': 'Nuevo', 'color': 'b2b2b2'},
                      {'name': 'Prueba', 'color': 'f2cb1d'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/pases-registrados') {
            capturedPasesProjects.add(
              req.url.queryParameters['projects'] ??
                  req.url.queryParameters['project'],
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
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      // Cambiar a solo proyecto App_Intermediarios
      final projectSelector = find.byKey(
        const ValueKey('devops_project_selector'),
      );
      await tester.ensureVisible(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_app_intermediarios')),
      );
      await tester.pumpAndSettle();

      expect(capturedTypesProjects, contains('App_Intermediarios'));

      // Verificar selector de Estados: solo los de App_Intermediarios, sin los de SirWeb
      final statesSelector = find.byKey(
        const ValueKey('devops_states_selector'),
      );
      await tester.ensureVisible(statesSelector);
      await tester.pumpAndSettle();
      await tester.tap(statesSelector);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_state_option_new')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_active')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_nuevo')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_prueba')),
        findsNothing,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Verificar selector de Tipos: solo User Story, sin Product Backlog Item
      final typesSelector = find.byKey(
        const ValueKey('devops_work_item_types_selector'),
      );
      await tester.ensureVisible(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(typesSelector);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('devops_type_option_user story')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_type_option_product backlog item')),
        findsNothing,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Verificar persistencia en SharedPreferences bajo 'devOpsProject'
      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('deploy_tickets_browser_filters_v1');
      expect(savedRaw, isNotNull);
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      expect(savedMap['devOpsProject'], 'App_Intermediarios');

      // Reabrir diálogo y verificar que restaura App_Intermediarios
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();
      capturedTypesProjects.clear();
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();
      expect(capturedTypesProjects, contains('App_Intermediarios'));
      expect(capturedPasesProjects, contains('App_Intermediarios'));

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog preselecciona últimos 3 meses, permite cambiar a 30 días o Todo y envía fechaDesde/fechaHasta',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final capturedLocalRequests = <Map<String, String>>[];
      final capturedPasesRequests = <Map<String, String>>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue')) {
            capturedLocalRequests.add(
              Map<String, String>.from(request.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'data': {
                  'items': const [],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/workitem-states')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'states': [
                    {'name': 'Nuevo', 'color': 'b2b2b2'},
                    {'name': 'Desarrollo', 'color': '007acc'},
                    {'name': 'Prueba', 'color': 'f2cb1d'},
                    {'name': 'Hecho', 'color': '339933'},
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path.contains('/pases-registrados')) {
            capturedPasesRequests.add(
              Map<String, String>.from(request.url.queryParameters),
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
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      String fmt(DateTime d) =>
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final tomorrow = DateTime(today.year, today.month, today.day + 1);
      final threeMonthsAgo = DateTime(today.year, today.month - 3, today.day);
      final thirtyDaysAgo = today.subtract(const Duration(days: 30));

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Sin preferencias previas, se preseleccionan últimos 3 meses.
      // La UI muestra `today`, pero al API se envía `today + 1 día` para incluir
      // el día seleccionado completo.
      expect(capturedLocalRequests, isNotEmpty);
      expect(capturedLocalRequests.first['fechaDesde'], fmt(threeMonthsAgo));
      expect(capturedLocalRequests.first['fechaHasta'], fmt(tomorrow));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('deploy_tickets_fecha_hasta_btn')),
          matching: find.text(fmt(today)),
        ),
        findsOneWidget,
      );

      // 2) Cambiar a preset "30 días" actualiza rango y reinicia pagina=1
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_date_preset_30d')),
      );
      await tester.pumpAndSettle();

      expect(capturedLocalRequests.last['fechaDesde'], fmt(thirtyDaysAgo));
      expect(capturedLocalRequests.last['fechaHasta'], fmt(tomorrow));
      expect(capturedLocalRequests.last['pagina'], '1');

      // 3) Combinar con filtro DevOps envía fechaDesde/fechaHasta (+1 día) en pases-registrados
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('devops_states_selector')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_prueba')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(capturedPasesRequests, isNotEmpty);
      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last['fechaDesde'], fmt(thirtyDaysAgo));
      expect(capturedPasesRequests.last['fechaHasta'], fmt(tomorrow));
      expect(capturedPasesRequests.last['pagina'], '1');

      // 4) Pulsar "Todo" omite fechaDesde y fechaHasta y reinicia pagina=1
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_date_preset_all')),
      );
      await tester.pumpAndSettle();

      expect(capturedPasesRequests.last.containsKey('fechaDesde'), isFalse);
      expect(capturedPasesRequests.last.containsKey('fechaHasta'), isFalse);
      expect(capturedPasesRequests.last['pagina'], '1');

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog envía fechaHasta + 1 día en rango personalizado de un solo día (incluyendo cambio de año) sin alterar UI ni persistencia',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        DeployTicketService.setHttpClientForTesting(null);
        ConnectionStatusService.instance.stopHeartbeatForTesting();
      });

      SharedPreferences.setMockInitialValues({
        'deploy_tickets_browser_filters_v1': jsonEncode({
          'usuarioCrea': '',
          'fechaDesde': '2026-12-31',
          'fechaHasta': '2026-12-31',
          'datePreset': 'custom',
        }),
      });

      final capturedLocalRequests = <Map<String, String>>[];
      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue')) {
            capturedLocalRequests.add(
              Map<String, String>.from(request.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': const [],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      expect(capturedLocalRequests, isNotEmpty);
      expect(capturedLocalRequests.first['fechaDesde'], '2026-12-31');
      expect(capturedLocalRequests.first['fechaHasta'], '2027-01-01');

      // La UI mantiene la fecha elegida por el usuario (2026-12-31), no el día siguiente
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('deploy_tickets_fecha_desde_btn')),
          matching: find.text('2026-12-31'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('deploy_tickets_fecha_hasta_btn')),
          matching: find.text('2026-12-31'),
        ),
        findsOneWidget,
      );

      // Refrescar no debe desplazar el valor guardado en SharedPreferences
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_refresh_btn')),
      );
      await tester.pumpAndSettle();

      expect(capturedLocalRequests.last['fechaDesde'], '2026-12-31');
      expect(capturedLocalRequests.last['fechaHasta'], '2027-01-01');

      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('deploy_tickets_browser_filters_v1');
      expect(savedRaw, isNotNull);
      final savedJson = jsonDecode(savedRaw!) as Map<String, dynamic>;
      final byProject =
          savedJson['filtersByProject'] as Map<String, dynamic>? ?? {};
      final sirwebFilters =
          byProject['sirweb'] as Map<String, dynamic>? ?? savedJson;
      expect(sirwebFilters['fechaDesde'], '2026-12-31');
      expect(sirwebFilters['fechaHasta'], '2026-12-31');
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog colapsa/expande Más filtros y permite elegir fecha en modal flotante',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final capturedLocalRequests = <Map<String, String>>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue')) {
            capturedLocalRequests.add(
              Map<String, String>.from(request.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'data': {
                  'items': [
                    {
                      'id': 't-panel-anim-1',
                      'version': 1,
                      'autoriza': 'ARTORRES',
                      'tipoSolicitud': 'Normal',
                      'numeroSolicitud': 'SR-99001',
                      'usuarioCrea': 'EOLIVA',
                    },
                  ],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Por defecto el panel "Más filtros" inicia colapsado
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsNothing,
      );

      // Expandir panel "Más filtros"
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsOneWidget,
      );

      // Volver a colapsar
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsNothing,
      );

      // El inspector derecho inicia cerrado y puede abrirse/cerrarse como modal superpuesto
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );

      // Abrir modal flotante de calendario "Desde", ingresar fecha manual YYYY-MM-DD y confirmar
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_fecha_desde_btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('floating_date_picker_dialog')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('floating_date_picker_iso_input')),
        '2026-01-15',
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('floating_date_picker_confirm_btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('floating_date_picker_dialog')),
        findsNothing,
      );
      expect(capturedLocalRequests.last['fechaDesde'], '2026-01-15');

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog muestra ambos laterales como modales superpuestos sin comprimir la lista, con backdrop, Esc y exclusividad',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Incluso si existieran flags viejas en SharedPreferences, ambos modales inician cerrados
      SharedPreferences.setMockInitialValues({
        'deploy_tickets_browser_inspector_open': true,
        'deploy_tickets_browser_advanced_filters_open': true,
      });

      final mockClient = MockClient((request) async {
        if (request.url.path.contains('/tools/ticket-despliegue') &&
            request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': [
                  {
                    'id': 'tk-modal-1',
                    'numeroSolicitud': 'SR-90001',
                    'tipoSolicitud': 'Mesa Ayuda',
                    'autoriza': 'AUT01',
                    'usuarioCrea': 'EOLIVA',
                    'database': 'DESA',
                    'databaseDestino': 'PROD',
                    'artefactos': [],
                  },
                ],
                'total': 1,
                'pagina': 1,
                'tamanoPagina': 20,
                'totalPaginas': 1,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('Not found', 404);
      });
      DeployTicketService.setHttpClientForTesting(mockClient);

      bool dialogClosed = false;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: DeployTicketsBrowserDialog(
              onClose: () => dialogClosed = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Ambos laterales inician cerrados y sin backdrop
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('deploy_tickets_side_modal_backdrop')),
        findsNothing,
      );

      final listFinder = find.byType(CustomScrollView).first;
      final listWidthClosed = tester.getSize(listFinder).width;

      // 2) Abrir modal izquierdo (Filtros avanzados): no comprime la lista y muestra backdrop
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('deploy_tickets_side_modal_backdrop')),
        findsOneWidget,
      );
      expect(tester.getSize(listFinder).width, closeTo(listWidthClosed, 0.5));

      // 3) Exclusividad: abrir Inspector cierra Filtros avanzados automáticamente
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('deploy_tickets_advanced_panel')),
        findsNothing,
      );
      expect(tester.getSize(listFinder).width, closeTo(listWidthClosed, 0.5));

      // 4) Presionar Escape cierra primero el modal lateral sin cerrar el browser
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );
      expect(dialogClosed, isFalse);

      // 5) Reabrir y cerrar haciendo clic en el backdrop
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(260, 450));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsNothing,
      );
      expect(dialogClosed, isFalse);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog expone Estado, Certificación y Comentarios en la barra superior del lateral y Comentarios en la fila',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.setHttpClientForTesting(null);
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });

      SharedPreferences.setMockInitialValues({});
      AzureDevOpsService.instance.clearMetadataCacheForTesting();
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-browser-quick-actions-test',
      );

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/ticket-despliegue') &&
              request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'id': 'tk-qa-1',
                      'numeroSolicitud': '45010',
                      'tipoSolicitud': 'Mesa Ayuda',
                      'autoriza': 'AUT01',
                      'usuarioCrea': 'EOLIVA',
                      'database': 'DESA',
                      'databaseDestino': 'PROD',
                      'azureDevOpsWorkItemId': 45010,
                      'artefactos': [],
                    },
                  ],
                  'total': 1,
                  'pagina': 1,
                  'tamanoPagina': 20,
                  'totalPaginas': 1,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.url.path.contains('/tools/azure-devops/auth/estado') &&
              request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'authenticated': true,
                  'mode': 'pat',
                  'organizationUrl': 'https://dev.azure.com/demo',
                  'project': 'SIRWEB',
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path.contains(
                '/tools/azure-devops/pases-registrados',
              ) &&
              request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'ticketDespliegueId': 'tk-qa-1',
                      'workItemId': 45010,
                      'estadoVinculo': 'Vinculado',
                      'workItem': {
                        'id': 45010,
                        'rev': 3,
                        'workItemType': 'Solicitud Mesa Ayuda',
                        'title': 'Pase QA con certificación',
                        'state': 'Prueba',
                        'tags': ['SIRWEB'],
                      },
                    },
                  ],
                  'total': 1,
                  'pagina': 1,
                  'tamanoPagina': 20,
                  'totalPaginas': 1,
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path.endsWith('/workitems/45010/metadata') &&
              request.method == 'GET') {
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
                      'referenceName': 'Custom.Certificacion',
                      'name': 'Certificación',
                      'type': 'html',
                      'alwaysRequired': false,
                      'allowedValues': [],
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // 1) En la barra de acciones de la fila aparecen las acciones principales (sin Abrir enlace porque este mock no tiene URL)
      expect(find.byTooltip('Cambiar estado Work Item #45010'), findsOneWidget);
      expect(find.byTooltip('Certificación Work Item #45010'), findsOneWidget);
      expect(find.byTooltip('Crear / Enlazar Hotfix en Git'), findsOneWidget);
      expect(find.byTooltip('Abrir directorio raíz destino'), findsOneWidget);
      expect(find.byTooltip('Editar ticket'), findsOneWidget);
      // Comentarios ya no satura la fila: está en el menú "Más acciones"
      expect(find.byTooltip('Comentarios Work Item #45010'), findsNothing);
      await tester.tap(find.byTooltip('Más acciones'));
      await tester.pumpAndSettle();
      expect(find.text('Comentarios Work Item'), findsOneWidget);
      expect(find.text('Sincronizar con Azure DevOps'), findsOneWidget);
      expect(find.text('Eliminar ticket'), findsOneWidget);
      // Cerrar menú antes de abrir el inspector
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 2) Al abrir el modal lateral (Inspector), la barra superior muestra los 3 accesos rápidos
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(
          const ValueKey('deploy_tickets_inspector_quick_actions_bar'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('inspector_quick_state_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('inspector_quick_cert_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('inspector_quick_comments_btn')),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog muestra indicador de carga al refrescar con datos visibles, trae tickets nuevos y actualiza fechaHasta de preset relativo',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        DeployTicketService.setHttpClientForTesting(null);
        ConnectionStatusService.instance.stopHeartbeatForTesting();
      });

      final today = DateTime.now();
      final tomorrow = DateTime(today.year, today.month, today.day + 1);
      final tomorrowIso =
          '${tomorrow.year.toString().padLeft(4, '0')}-${tomorrow.month.toString().padLeft(2, '0')}-${tomorrow.day.toString().padLeft(2, '0')}';

      // Simular un preset relativo guardado de hace 10 días (fechaHasta vieja)
      SharedPreferences.setMockInitialValues({
        'deploy_tickets_browser_filters_v1': jsonEncode({
          'usuarioCrea': '',
          'fechaDesde': '2026-08-27',
          'fechaHasta': '2026-11-27',
          'datePreset': '3m',
        }),
      });

      final capturedUris = <Uri>[];
      Completer<http.Response>? secondLoadCompleter;
      var callCount = 0;

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          capturedUris.add(req.url);
          callCount++;
          if (callCount == 1) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'id': 'tk-old-1',
                      'version': 1,
                      'tipoSolicitud': 'Solicitud Mesa Ayuda',
                      'numeroSolicitud': '88001',
                      'autoriza': 'QA',
                      'usuarioCrea': 'EOLIVA',
                      'database': 'DESA',
                      'databaseDestino': 'QA',
                    },
                  ],
                  'total': 1,
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }

          secondLoadCompleter = Completer<http.Response>();
          return secondLoadCompleter!.future;
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Al restaurar preset '3m' viejo, fechaHasta debe haberse actualizado a hoy
      // (enviando hoy + 1 día al API para incluir el día de hoy completo)
      expect(capturedUris.length, 1);
      expect(capturedUris.first.queryParameters['fechaHasta'], tomorrowIso);
      expect(find.text('88001'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('deploy_tickets_last_updated_label')),
        findsOneWidget,
      );

      // Pulsar Refrescar: mientras responde el backend, deben verse la barra,
      // el texto "Actualizando..." y el botón deshabilitado con spinner
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_refresh_btn')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byKey(const ValueKey('deploy_tickets_loading_bar')),
        findsOneWidget,
      );
      expect(find.text('Actualizando...'), findsOneWidget);
      final refreshBtnDuringLoad = tester.widget<IconButton>(
        find.byKey(const ValueKey('deploy_tickets_refresh_btn')),
      );
      expect(refreshBtnDuringLoad.onPressed, isNull);

      // Completar la recarga devolviendo el ticket nuevo
      secondLoadCompleter!.complete(
        http.Response(
          jsonEncode({
            'success': true,
            'data': {
              'items': [
                {
                  'id': 'tk-new-2',
                  'version': 1,
                  'tipoSolicitud': 'Solicitud Mesa Ayuda',
                  'numeroSolicitud': '88002',
                  'autoriza': 'QA',
                  'usuarioCrea': 'EOLIVA',
                  'database': 'DESA',
                  'databaseDestino': 'QA',
                },
                {
                  'id': 'tk-old-1',
                  'version': 1,
                  'tipoSolicitud': 'Solicitud Mesa Ayuda',
                  'numeroSolicitud': '88001',
                  'autoriza': 'QA',
                  'usuarioCrea': 'EOLIVA',
                  'database': 'DESA',
                  'databaseDestino': 'QA',
                },
              ],
              'total': 2,
              'pagina': 1,
              'top': 25,
              'tieneSiguiente': false,
              'tienePrevio': false,
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      await tester.pumpAndSettle();

      // Desaparece la barra de carga y aparece el ticket nuevo
      expect(
        find.byKey(const ValueKey('deploy_tickets_loading_bar')),
        findsNothing,
      );
      expect(find.text('88002'), findsOneWidget);
      expect(find.text('88001'), findsOneWidget);
      expect(capturedUris.length, 2);
      expect(capturedUris.last.queryParameters['pagina'], '1');
      expect(capturedUris.last.queryParameters['fechaHasta'], tomorrowIso);
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView precarga Asignado a desde authContext y permite alternar Mis WI / limpiar',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      final capturedQueries = <Map<String, String>>[];
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // 1) Precargado desde authContext.email y enviado en el primer fetch
      expect(capturedQueries.length, 1);
      expect(capturedQueries[0]['assignedTo'], 'eoliva@empresa.com');
      final assignedField = tester.widget<TextField>(
        find.byKey(const ValueKey('candidates_assigned_to_field')),
      );
      expect(assignedField.controller?.text, 'eoliva@empresa.com');
      final myWiChip = tester.widget<FilterChip>(
        find.byKey(const ValueKey('candidates_my_wi_chip')),
      );
      expect(myWiChip.selected, isTrue);

      // 2) Tocar "Mis WI" desactiva el filtro y omite assignedTo en el query
      await tester.tap(find.byKey(const ValueKey('candidates_my_wi_chip')));
      await tester.pumpAndSettle();

      expect(capturedQueries.length, 2);
      expect(capturedQueries[1].containsKey('assignedTo'), isFalse);
      expect(assignedField.controller?.text, isEmpty);

      // Debe persistir '' explícito en SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('azure_devops_candidates_filters_v1');
      expect(savedRaw, isNotNull);
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      expect(savedMap['assignedTo'], '');

      // 3) Tocar "Mis WI" nuevamente restaura el usuario desde authContext
      await tester.tap(find.byKey(const ValueKey('candidates_my_wi_chip')));
      await tester.pumpAndSettle();

      expect(capturedQueries.length, 3);
      expect(capturedQueries[2]['assignedTo'], 'eoliva@empresa.com');
      expect(assignedField.controller?.text, 'eoliva@empresa.com');

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView carga estados reales, marca Nuevo/Prueba/Desarrollo por defecto, incluye Hecho en el mismo grupo y muestra metadatos en tarjeta',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      final capturedQueries = <Map<String, String>>[];
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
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
                  {
                    'name': 'Prueba',
                    'color': 'f2cb1d',
                    'category': 'InProgress',
                  },
                  {'name': 'Hecho', 'color': '339933', 'category': 'Completed'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9123,
                    'rev': 4,
                    'workItemType': 'Solicitud Mesa Ayuda',
                    'title': 'Corregir validación de endoso',
                    'state': 'Desarrollo',
                    'assignedTo': 'Edison Oliva',
                    'createdBy': 'Carlos Líder',
                    'createdDate': '2026-12-05T15:20:00',
                    'tags': ['Pase'],
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // 1) No existe chip aparte "Ocultar Hecho"; por defecto marca Nuevo, Prueba, Desarrollo
      expect(
        find.byKey(const ValueKey('candidates_hide_finished_chip')),
        findsNothing,
      );
      expect(capturedQueries.length, 1);
      expect(capturedQueries[0]['estados'], 'Nuevo, Prueba, Desarrollo');
      expect(capturedQueries[0].containsKey('excluirEstados'), isFalse);

      // La tarjeta muestra el tipo de WI como tag, quién asignó y la fecha formateada
      expect(find.text('Solicitud Mesa Ayuda'), findsAtLeastNWidgets(1));
      expect(find.text('Asignó: Carlos Líder'), findsOneWidget);
      expect(find.text('05/12/2026 15:20'), findsOneWidget);

      // 2) Abrir el selector multi-selección de estados y verificar que todos los
      //    estados reales (incluyendo Hecho) están en la misma lista
      await tester.tap(
        find.byKey(const ValueKey('candidates_states_selector')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('devops_state_option_nuevo')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_desarrollo')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_prueba')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('devops_state_option_hecho')),
        findsOneWidget,
      );

      // Tocar "Hecho" lo agrega a los estados activos
      await tester.tap(find.byKey(const ValueKey('devops_state_option_hecho')));
      await tester.pumpAndSettle();

      expect(capturedQueries.length, 2);
      expect(capturedQueries[1]['estados'], 'Nuevo, Prueba, Desarrollo, Hecho');
      expect(capturedQueries[1].containsKey('excluirEstados'), isFalse);

      // 3) Tocar "Prueba" lo desmarca
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_prueba')),
      );
      await tester.pumpAndSettle();

      expect(capturedQueries.length, 3);
      expect(capturedQueries[2]['estados'], 'Nuevo, Desarrollo, Hecho');

      // Cerrar popover antes de finalizar el test
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Verifica persistencia en SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('azure_devops_candidates_filters_v1');
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      expect(savedMap['estados'], 'Nuevo, Desarrollo, Hecho');
      expect(savedMap.containsKey('hideFinished'), isFalse);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView muestra acciones rápidas (Estado, Certificación condicional y Comentarios) en tarjetas y sidebar overlay',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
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
                  {
                    'name': 'Prueba',
                    'color': 'f2cb1d',
                    'category': 'InProgress',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9501,
                    'rev': 3,
                    'workItemType': 'Solicitud Mesa Ayuda',
                    'title': 'Ajuste con certificación',
                    'state': 'Prueba',
                    'assignedTo': 'Edison Oliva',
                  },
                  {
                    'id': 9502,
                    'rev': 1,
                    'workItemType': 'Bug',
                    'title': 'Bug sin certificación',
                    'state': 'Desarrollo',
                    'assignedTo': 'Edison Oliva',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.endsWith('/workitems/9501/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'states': [
                    {
                      'name': 'Prueba',
                      'color': 'f2cb1d',
                      'category': 'InProgress',
                    },
                  ],
                  'fields': [
                    {
                      'referenceName': 'Custom.Certificacion',
                      'name': 'Certificación',
                      'type': 'html',
                      'alwaysRequired': false,
                      'allowedValues': [],
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.endsWith('/workitems/9502/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Bug',
                  'states': [
                    {
                      'name': 'Desarrollo',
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
          if (req.url.path.endsWith('/workitems/9501') ||
              req.url.path.endsWith('/workitems/9502')) {
            final isCert = req.url.path.endsWith('/9501');
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': isCert ? 9501 : 9502,
                    'rev': 3,
                    'workItemType': isCert ? 'Solicitud Mesa Ayuda' : 'Bug',
                    'title': isCert
                        ? 'Ajuste con certificación'
                        : 'Bug sin certificación',
                    'state': isCert ? 'Prueba' : 'Desarrollo',
                  },
                  'comments': [],
                  'relations': [],
                  'attachments': [],
                  'rawFields': {},
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.contains('/pipelines')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': [], 'releases': []},
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // 1) En las tarjetas: #9501 tiene Estado, Certificación y Comentarios; #9502 solo Estado y Comentarios
      expect(
        find.byKey(const ValueKey('candidate_card_quick_state_btn_9501')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_card_quick_cert_btn_9501')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_card_quick_comments_btn_9501')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_card_quick_state_btn_9502')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_card_quick_cert_btn_9502')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('candidate_card_quick_comments_btn_9502')),
        findsOneWidget,
      );

      // 2) Abrir sidebar overlay para #9501 (con certificación)
      await tester.tap(find.text('Ajuste con certificación'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_actions_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_state_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_cert_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_comments_btn')),
        findsOneWidget,
      );

      // 3) Cerrar sidebar y abrir para #9502 (sin certificación)
      await tester.tap(
        find.byKey(const ValueKey('candidates_inspector_close_btn')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Bug sin certificación'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_state_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_cert_btn')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_comments_btn')),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView al presionar Crear ficha bloquea y elimina de la lista si el WI fue eliminado en Azure (404)',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      int listCalls = 0;
      int detailCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            listCalls++;
            final items = listCalls == 1
                ? [
                    {
                      'id': 9601,
                      'rev': 3,
                      'workItemType': 'Task',
                      'title': 'WI eliminado posteriormente en Azure',
                      'state': 'Desarrollo',
                      'tieneTicketDespliegueLocal': false,
                    },
                  ]
                : <Map<String, dynamic>>[];
            return http.Response(
              jsonEncode({'success': true, 'data': items}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/9601') {
            detailCalls++;
            expect(req.url.queryParameters['incluirComentarios'], 'false');
            return http.Response(
              jsonEncode({
                'success': false,
                'error':
                    'Azure DevOps devolvió HTTP 404: TF401232: Work item 9601 does not exist.',
              }),
              404,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9601')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9601')),
      );
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(listCalls, greaterThanOrEqualTo(2));
      expect(find.text('WI eliminado posteriormente en Azure'), findsNothing);
      expect(find.byType(DeployTicketEditorDialog), findsNothing);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView al presionar Crear ficha permite crearla aunque el WI esté en estado cerrado/eliminado en Azure',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      int detailCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9602,
                    'rev': 4,
                    'workItemType': 'Task',
                    'title': 'WI cerrado en Azure',
                    'state': 'Closed',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/9602') {
            detailCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 9602,
                    'rev': 5,
                    'workItemType': 'Task',
                    'title': 'WI cerrado en Azure',
                    'state': 'Closed',
                    'tieneTicketDespliegueLocal': false,
                  },
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          return;
        }
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);

      await tester.tap(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9602')),
      );
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(find.byType(DeployTicketEditorDialog), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView al presionar Crear ficha bloquea ante error de servidor al verificar',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      int detailCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9603,
                    'rev': 2,
                    'workItemType': 'Task',
                    'title': 'WI con error de verificación',
                    'state': 'Prueba',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/9603') {
            detailCalls++;
            return http.Response(
              jsonEncode({
                'success': false,
                'error': 'Error interno temporal de Azure DevOps',
              }),
              500,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9603')),
      );
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(find.byType(DeployTicketEditorDialog), findsNothing);
      // El botón sigue visible para permitir reintentar cuando se recupere el servidor
      expect(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9603')),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView al presionar Crear ficha verifica estado en vivo y abre editor si el WI sigue vigente',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      int detailCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9604,
                    'rev': 2,
                    'workItemType': 'Task',
                    'title': 'WI vigente listo para pase',
                    'state': 'Desarrollo',
                    'webUrl':
                        'https://dev.azure.com/org/proj/_workitems/edit/9604',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/9604') {
            detailCalls++;
            expect(req.url.queryParameters['incluirComentarios'], 'false');
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 9604,
                    'rev': 3,
                    'workItemType': 'Task',
                    'title': 'WI vigente listo para pase',
                    'state': 'Prueba',
                    'webUrl':
                        'https://dev.azure.com/org/proj/_workitems/edit/9604',
                    'tieneTicketDespliegueLocal': false,
                  },
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // Ignorar overflow preexistente del header del editor flotante en el
      // entorno de test (ancho de ventana por defecto), validando la apertura.
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          return;
        }
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);

      await tester.tap(
        find.byKey(const ValueKey('candidate_card_create_ticket_btn_9604')),
      );
      await tester.pumpAndSettle();

      expect(detailCalls, 1);
      expect(find.byType(DeployTicketEditorDialog), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView refresca estados, lista WIQL e inspector abierto al pulsar Refrescar y alterna filtros avanzados',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      var statesCalls = 0;
      var paseCalls = 0;
      var detailCalls = 0;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitem-states') {
            statesCalls++;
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
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            paseCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 9601,
                    'rev': paseCalls,
                    'workItemType': 'Bug',
                    'title': 'Candidato refresco v$paseCalls',
                    'state': 'Desarrollo',
                    'assignedTo': 'Edison Oliva',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.endsWith('/workitems/9601/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'workItemType': 'Bug', 'states': [], 'fields': []},
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.endsWith('/workitems/9601')) {
            detailCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': {
                    'id': 9601,
                    'rev': detailCalls,
                    'workItemType': 'Bug',
                    'title': 'Candidato refresco v$paseCalls',
                    'state': 'Desarrollo',
                  },
                  'comments': [],
                  'relations': [],
                  'attachments': [],
                  'rawFields': {},
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.contains('/pipelines')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {'builds': [], 'releases': []},
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // Carga inicial
      expect(statesCalls, 1);
      expect(paseCalls, 1);
      expect(find.text('Candidato refresco v1'), findsOneWidget);

      // Panel de filtros avanzados inicialmente oculto y desplegable por botón
      expect(
        find.byKey(const ValueKey('candidates_advanced_filters_panel')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('candidates_advanced_filters_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('candidates_advanced_filters_panel')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidates_estados_field')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('candidates_advanced_filters_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('candidates_advanced_filters_panel')),
        findsNothing,
      );

      // Abrir inspector para #9601
      await tester.tap(find.text('Candidato refresco v1'));
      await tester.pumpAndSettle();
      expect(detailCalls, 1);

      // Pulsar botón Refrescar en la toolbar principal: recarga estados, lista e inspector
      await tester.tap(find.byKey(const ValueKey('candidates_refresh_btn')));
      await tester.pumpAndSettle();

      expect(statesCalls, 2);
      expect(paseCalls, 2);
      expect(detailCalls, 2);
      expect(find.text('Candidato refresco v2'), findsAtLeastNWidgets(1));

      // Pulsar botón Refrescar del header del inspector: recarga solo el detalle
      await tester.tap(
        find.byKey(const ValueKey('candidates_inspector_refresh_btn')),
      );
      await tester.pumpAndSettle();
      expect(detailCalls, 3);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog persiste todos los filtros independientemente por proyecto DevOps y migra payloads legados',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });

      // Simular payload legado (sin byProject) guardado previamente para SirWeb
      SharedPreferences.setMockInitialValues({
        'deploy_tickets_browser_filters_v1': jsonEncode({
          'search': 'SOL-SIRWEB',
          'autoriza': 'JEFE_SIRWEB',
          'tipoSolicitud': 'Freshserver',
          'devOpsProject': 'SirWeb',
          'usuarioCrea': 'EOLIVA',
          'selectedDb': 'DESA',
          'selectedDbd': 'PROD',
          'devOpsEstados': 'Prueba',
          'devOpsWorkItemTypes': 'Product Backlog Item',
          'datePreset': 'all',
        }),
      });
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-token',
      );
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      final capturedPasesQueries = <Map<String, String>>[];

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
                'items': const [],
              },
            }),
            200,
          );
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/auth-status') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'scheme': 'pat',
                  'source': 'header',
                  'displayName': 'Edison Oliva',
                  'email': 'eoliva@empresa.com',
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'SirWeb'},
                  {'id': '2', 'name': 'App_Intermediarios'},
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
                        {'name': 'New', 'color': 'b2b2b2'},
                        {'name': 'Active', 'color': '007acc'},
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
                      {'name': 'Nuevo', 'color': 'b2b2b2'},
                      {'name': 'Prueba', 'color': 'f2cb1d'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/pases-registrados') {
            capturedPasesQueries.add(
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
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Verifica que restauró el payload legado para SirWeb
      expect(find.text('SOL-SIRWEB'), findsOneWidget);

      // Abrir panel de filtros avanzados y cambiar a App_Intermediarios
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      final projectSelector = find.byKey(
        const ValueKey('devops_project_selector'),
      );
      await tester.ensureVisible(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(projectSelector);
      await tester.pumpAndSettle();
      // Multi-select: marcar App_Intermediarios y pulsar "Solo" para quedar solo en App_Intermediarios
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_app_intermediarios')),
      );
      await tester.pumpAndSettle();

      // Al ser primera vez en App_Intermediarios, el buscador se limpia (defaults limpios)
      expect(find.text('SOL-SIRWEB'), findsNothing);

      // Seleccionar estado 'Active' y tipo 'User Story' en App_Intermediarios
      final statesSelector = find.byKey(
        const ValueKey('devops_states_selector'),
      );
      await tester.ensureVisible(statesSelector);
      await tester.pumpAndSettle();
      await tester.tap(statesSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_active')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      final typesSelector = find.byKey(
        const ValueKey('devops_work_item_types_selector'),
      );
      await tester.ensureVisible(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(typesSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_type_option_user story')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Regresar a solo SirWeb y verificar que se restauran sus filtros previos
      await tester.ensureVisible(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_sirweb')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_sirweb')),
      );
      await tester.pumpAndSettle();

      expect(find.text('SOL-SIRWEB'), findsOneWidget);
      expect(capturedPasesQueries.last['projects'], 'SirWeb');
      expect(capturedPasesQueries.last['estados'], 'Prueba');
      expect(
        capturedPasesQueries.last['workItemTypes'],
        'Product Backlog Item',
      );

      // Volver a solo App_Intermediarios y verificar que también conservó sus filtros
      await tester.ensureVisible(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(projectSelector);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_app_intermediarios')),
      );
      await tester.pumpAndSettle();

      expect(find.text('SOL-SIRWEB'), findsNothing);
      expect(capturedPasesQueries.last['projects'], 'App_Intermediarios');
      expect(capturedPasesQueries.last['estados'], 'Active');
      expect(capturedPasesQueries.last['workItemTypes'], 'User Story');

      // Verificar estructura persistida en SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('deploy_tickets_browser_filters_v1');
      expect(savedRaw, isNotNull);
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      expect(savedMap['devOpsProject'], 'App_Intermediarios');
      expect(savedMap['devOpsProjects'], ['App_Intermediarios']);
      final byProject = savedMap['byProject'] as Map<String, dynamic>;
      expect(
        (byProject['sirweb'] as Map<String, dynamic>)['search'],
        'SOL-SIRWEB',
      );
      expect(
        (byProject['sirweb'] as Map<String, dynamic>)['devOpsEstados'],
        'Prueba',
      );
      expect(
        (byProject['app_intermediarios']
            as Map<String, dynamic>)['devOpsEstados'],
        'Active',
      );
      expect(
        (byProject['app_intermediarios']
            as Map<String, dynamic>)['devOpsWorkItemTypes'],
        'User Story',
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView persiste filtros por proyecto y deja estados/tipos vacíos en proyecto nuevo',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });

      SharedPreferences.setMockInitialValues({});
      AzureDevOpsService.instance.clearMetadataCacheForTesting();
      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      final capturedQueries = <Map<String, String>>[];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'SirWeb'},
                  {'id': '2', 'name': 'App_Intermediarios'},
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
                        {'name': 'New', 'color': 'b2b2b2'},
                        {'name': 'Active', 'color': '007acc'},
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
                      {'name': 'Nuevo', 'color': 'b2b2b2'},
                      {'name': 'Desarrollo', 'color': '007acc'},
                      {'name': 'Prueba', 'color': 'f2cb1d'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({'success': true, 'data': const []}),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(body: AzureDevOpsCandidatesView()),
        ),
      );
      await tester.pumpAndSettle();

      // SirWeb inicia con estados por defecto y assignedTo del usuario actual
      expect(capturedQueries.last['projects'], 'SirWeb');
      expect(capturedQueries.last['estados'], 'Nuevo, Prueba, Desarrollo');
      expect(capturedQueries.last['assignedTo'], 'eoliva@empresa.com');

      // Personalizar filtros en SirWeb: quitar assignedTo con botón limpiar
      await tester.tap(
        find.byKey(const ValueKey('candidates_assigned_to_clear_btn')),
      );
      await tester.pumpAndSettle();
      expect(capturedQueries.last.containsKey('assignedTo'), isFalse);

      // Cambiar a solo proyecto App_Intermediarios (proyecto nuevo)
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

      // Proyecto nuevo: sin estados ni tipos, pero precarga assignedTo del usuario actual
      expect(capturedQueries.last['projects'], 'App_Intermediarios');
      expect(capturedQueries.last.containsKey('estados'), isFalse);
      expect(capturedQueries.last.containsKey('workItemTypes'), isFalse);
      expect(capturedQueries.last['assignedTo'], 'eoliva@empresa.com');

      // Seleccionar estado 'Active' en App_Intermediarios
      await tester.tap(
        find.byKey(const ValueKey('candidates_states_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_state_option_active')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(capturedQueries.last['estados'], 'Active');

      // Regresar a solo SirWeb: restaura sus estados y assignedTo vacío
      await tester.tap(
        find.byKey(const ValueKey('candidates_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_sirweb')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_only_sirweb')),
      );
      await tester.pumpAndSettle();

      expect(capturedQueries.last['projects'], 'SirWeb');
      expect(capturedQueries.last['estados'], 'Nuevo, Prueba, Desarrollo');
      expect(capturedQueries.last.containsKey('assignedTo'), isFalse);

      // Volver a solo App_Intermediarios y reabrir la vista para validar persistencia en disco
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

      expect(capturedQueries.last['projects'], 'App_Intermediarios');
      expect(capturedQueries.last['estados'], 'Active');
      expect(capturedQueries.last['assignedTo'], 'eoliva@empresa.com');

      // Reabrir vista desde cero y confirmar que mantiene App_Intermediarios y el mapa byProject
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      await tester.pumpAndSettle();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(body: AzureDevOpsCandidatesView()),
        ),
      );
      await tester.pumpAndSettle();

      expect(capturedQueries.last['projects'], 'App_Intermediarios');
      expect(capturedQueries.last['estados'], 'Active');
      expect(capturedQueries.last['assignedTo'], 'eoliva@empresa.com');

      final prefs = await SharedPreferences.getInstance();
      final savedRaw = prefs.getString('azure_devops_candidates_filters_v1');
      final savedMap = jsonDecode(savedRaw!) as Map<String, dynamic>;
      final byProject = savedMap['byProject'] as Map<String, dynamic>;
      expect((byProject['sirweb'] as Map<String, dynamic>)['assignedTo'], '');
      expect(
        (byProject['app_intermediarios'] as Map<String, dynamic>)['estados'],
        'Active',
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView soporta selección multi-proyecto y Todos (*) y muestra el badge project en tarjetas',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });

      SharedPreferences.setMockInitialValues({});
      AzureDevOpsService.instance.clearMetadataCacheForTesting();
      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      final capturedQueries = <Map<String, String>>[];

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'SirWeb'},
                  {'id': '2', 'name': 'App_Intermediarios'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            final project = req.url.queryParameters['project'] ?? 'SirWeb';
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': project == 'App_Intermediarios'
                        ? 'User Story'
                        : 'Product Backlog Item',
                    'project': project,
                    'states': [
                      {
                        'name': project == 'App_Intermediarios'
                            ? 'Active'
                            : 'Nuevo',
                        'color': '007acc',
                      },
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 5001,
                    'title': 'Historia en App_Intermediarios',
                    'workItemType': 'User Story',
                    'state': 'Active',
                    'project': 'App_Intermediarios',
                  },
                  {
                    'id': 5002,
                    'title': 'PBI en SirWeb',
                    'workItemType': 'Product Backlog Item',
                    'state': 'Nuevo',
                    'project': 'SirWeb',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(body: AzureDevOpsCandidatesView()),
        ),
      );
      await tester.pumpAndSettle();

      // Badge de proyecto visible incluso con un solo proyecto seleccionado
      expect(find.text('App_Intermediarios'), findsOneWidget);
      expect(find.text('SirWeb'), findsWidgets);

      // Seleccionar segundo proyecto (SirWeb + App_Intermediarios)
      await tester.tap(
        find.byKey(const ValueKey('candidates_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('devops_project_option_app_intermediarios')),
      );
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(capturedQueries.last['projects'], 'SirWeb,App_Intermediarios');
      expect(find.text('SirWeb +1'), findsOneWidget);

      // Seleccionar "Todos los proyectos" (*)
      await tester.tap(
        find.byKey(const ValueKey('candidates_project_selector')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('devops_project_option_all')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(capturedQueries.last['projects'], '*');
      expect(find.text('Todos los proyectos'), findsOneWidget);

      // Agrupar por proyecto y verificar encabezados destacados + colapsar/expandir
      await tester.tap(find.byKey(const ValueKey('candidates_groupby_btn')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('candidates_groupby_project')),
      );
      await tester.pumpAndSettle();

      expect(find.text('Agrupado: Proyecto'), findsOneWidget);
      final sirWebHeader = find.byKey(
        const ValueKey('candidates_group_header_SirWeb'),
      );
      final interHeader = find.byKey(
        const ValueKey('candidates_group_header_App_Intermediarios'),
      );
      expect(sirWebHeader, findsOneWidget);
      expect(interHeader, findsOneWidget);
      expect(find.text('PBI en SirWeb'), findsOneWidget);

      // Colapsar grupo SirWeb oculta su WI; volver a tocar lo expande
      await tester.tap(sirWebHeader);
      await tester.pumpAndSettle();
      expect(find.text('PBI en SirWeb'), findsNothing);
      expect(find.text('Historia en App_Intermediarios'), findsOneWidget);

      await tester.tap(sirWebHeader);
      await tester.pumpAndSettle();
      expect(find.text('PBI en SirWeb'), findsOneWidget);

      // Volver a Sin agrupar
      await tester.tap(find.byKey(const ValueKey('candidates_groupby_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('candidates_groupby_none')));
      await tester.pumpAndSettle();
      expect(sirWebHeader, findsNothing);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  test(
    'projectGroupAccentColor devuelve colores deterministas distintos por proyecto y neutro para Sin proyecto',
    () {
      final sirWebLight = projectGroupAccentColor('SirWeb', isDark: false);
      final sirWebLightAgain = projectGroupAccentColor('sirweb', isDark: false);
      final interLight = projectGroupAccentColor(
        'App_Intermediarios',
        isDark: false,
      );
      final sinProyectoLight = projectGroupAccentColor(
        'Sin proyecto',
        isDark: false,
      );
      final sinProyectoDark = projectGroupAccentColor(
        'Sin proyecto',
        isDark: true,
      );

      expect(sirWebLight, equals(sirWebLightAgain));
      expect(sirWebLight, isNot(equals(interLight)));
      expect(sinProyectoLight, equals(Colors.blueGrey.shade600));
      expect(sinProyectoDark, equals(Colors.blueGrey.shade300));
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog no recarga Candidatos de Azure DevOps al minimizar/restaurar ni al cambiar de pestaña',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
      });

      SharedPreferences.setMockInitialValues({});
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-token',
      );
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      var candidatesFetchCalls = 0;

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'pagina': 1,
                'top': 25,
                'tieneSiguiente': false,
                'tienePrevio': false,
                'items': const [],
              },
            }),
            200,
          );
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/auth-status') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'scheme': 'pat',
                  'source': 'header',
                  'displayName': 'Edison Oliva',
                  'email': 'eoliva@empresa.com',
                },
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/projects') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {'id': '1', 'name': 'SirWeb'},
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/workitem-types') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'name': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'states': [
                      {'name': 'Nuevo', 'color': 'b2b2b2'},
                    ],
                  },
                ],
              }),
              200,
            );
          }
          if (req.url.path == '/tools/azure-devops/pases-registrados') {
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
          }
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            candidatesFetchCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 7777,
                    'title': 'Item persistente en memoria',
                    'workItemType': 'Product Backlog Item',
                    'state': 'Nuevo',
                    'project': 'SirWeb',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: DeployTicketsBrowserDialog(
              onClose: () {},
              initialSection: DeployBrowserSection.devOpsCandidates,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(candidatesFetchCalls, 1);
      expect(find.text('Item persistente en memoria'), findsOneWidget);

      // Minimizar y restaurar
      await tester.tap(find.byTooltip('Minimizar'));
      await tester.pumpAndSettle();
      expect(find.text('Tickets de Despliegue'), findsOneWidget);

      await tester.tap(find.text('Tickets de Despliegue'));
      await tester.pumpAndSettle();

      expect(candidatesFetchCalls, 1);
      expect(find.text('Item persistente en memoria'), findsOneWidget);

      // Cambiar a Tickets y volver a Candidatos
      await tester.tap(find.text('Tickets y Pases'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Candidatos (WIQL)'));
      await tester.pumpAndSettle();

      expect(candidatesFetchCalls, 1);
      expect(find.text('Item persistente en memoria'), findsOneWidget);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog muestra barra segmentada con 6 acciones principales y menú Más acciones en Lista y Cuadrícula',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        DeployTicketService.setHttpClientForTesting(null);
        AzureDevOpsService.setHttpClientForTesting(null);
        AzureDevOpsService.instance.clearMetadataCacheForTesting();
        ConnectionStatusService.instance.stopHeartbeatForTesting();
      });

      SharedPreferences.setMockInitialValues({});
      await AzureDevOpsAuthService.instance.saveCredentials(
        mode: AzureDevOpsAuthMode.pat,
        token: 'pat-test-token',
      );
      AzureDevOpsService.instance.clearMetadataCacheForTesting();

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path.contains('/tools/ticket-despliegue') &&
              req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'id': 'tk-bar-1',
                      'version': 2,
                      'tipoSolicitud': 'Solicitud Mesa Ayuda',
                      'numeroSolicitud': '55010',
                      'autoriza': 'JPEREZ',
                      'usuarioCrea': 'EOLIVA',
                      'database': 'DESA',
                      'databaseDestino': 'QA',
                      'url':
                          'https://dev.azure.com/demo/SIRWEB/_workitems/edit/55010',
                      'azureDevOpsWorkItemId': 55010,
                      'rutaRepositorio':
                          'https://dev.azure.com/demo/SIRWEB/_git/sirweb',
                      'fechaCreacion': '2026-12-08T10:00:00Z',
                      'reglasNegocio': ['PROC_TEST_1'],
                    },
                  ],
                  'total': 1,
                  'pagina': 1,
                  'tamanoPagina': 20,
                  'totalPaginas': 1,
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path.contains('/tools/azure-devops/auth/estado')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'authenticated': true,
                  'mode': 'pat',
                  'organizationUrl': 'https://dev.azure.com/demo',
                  'project': 'SIRWEB',
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.contains('/tools/azure-devops/pases-registrados')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'ticketDespliegueId': 'tk-bar-1',
                      'workItemId': 55010,
                      'estadoVinculo': 'Vinculado',
                      'workItem': {
                        'id': 55010,
                        'rev': 4,
                        'workItemType': 'Solicitud Mesa Ayuda',
                        'title': 'Ajuste barra acciones',
                        'state': 'Prueba',
                        'url':
                            'https://dev.azure.com/demo/SIRWEB/_workitems/edit/55010',
                        'webUrl':
                            'https://dev.azure.com/demo/SIRWEB/_workitems/edit/55010',
                        'tags': ['SIRWEB'],
                      },
                    },
                  ],
                  'total': 1,
                  'pagina': 1,
                  'tamanoPagina': 20,
                  'totalPaginas': 1,
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path.endsWith('/workitems/55010/metadata')) {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'workItemType': 'Solicitud Mesa Ayuda',
                  'states': [
                    {
                      'name': 'Prueba',
                      'color': '0078d4',
                      'category': 'InProgress',
                    },
                  ],
                  'fields': [
                    {
                      'referenceName': 'Custom.Certificacion',
                      'name': 'Certificación',
                      'type': 'html',
                      'alwaysRequired': false,
                      'allowedValues': [],
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': {}}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> verifyUnifiedBarAndMenu() async {
        // Las 6 acciones principales están visibles directamente en la barra
        expect(
          find.byTooltip('Cambiar estado Work Item #55010'),
          findsOneWidget,
        );
        expect(
          find.byTooltip('Certificación Work Item #55010'),
          findsOneWidget,
        );
        expect(find.byTooltip('Abrir enlace del ticket (URL)'), findsOneWidget);
        expect(find.byTooltip('Crear / Enlazar Hotfix en Git'), findsOneWidget);
        expect(find.byTooltip('Abrir directorio raíz destino'), findsOneWidget);
        expect(find.byTooltip('Editar ticket'), findsOneWidget);

        // Las acciones secundarias NO saturan la barra principal
        expect(find.byTooltip('Comentarios Work Item #55010'), findsNothing);
        expect(find.byTooltip('Sincronizar con Azure DevOps'), findsNothing);
        expect(find.byTooltip('Exportar pase de producción'), findsNothing);
        expect(find.byTooltip('Copiar index.txt'), findsNothing);
        expect(find.byTooltip('Eliminar ticket'), findsNothing);

        // Abrir menú contextual "Más acciones" y verificar categorías e ítems
        await tester.tap(find.byTooltip('Más acciones'));
        await tester.pumpAndSettle();

        expect(find.text('AZURE DEVOPS'), findsOneWidget);
        expect(find.text('GIT Y DESPLIEGUE'), findsOneWidget);
        expect(find.text('PASE Y ARCHIVOS'), findsOneWidget);
        expect(find.text('Comentarios Work Item'), findsOneWidget);
        expect(find.text('Sincronizar con Azure DevOps'), findsOneWidget);
        expect(find.text('Ir al repositorio Git'), findsOneWidget);
        expect(find.text('Exportar Pase'), findsOneWidget);
        expect(find.text('Crear directorio y archivos'), findsOneWidget);
        expect(find.text('Copiar index.txt'), findsOneWidget);
        expect(find.text('Eliminar ticket'), findsOneWidget);

        // Cerrar menú
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
      }

      // 1) Validar en vista Lista (cómoda)
      await verifyUnifiedBarAndMenu();

      // 2) Alternar a densidad compacta (1 línea) y verificar que sigue intacta y persiste
      final densityToggle = find.byKey(
        const ValueKey('deploy_tickets_density_toggle_btn'),
      );
      expect(densityToggle, findsOneWidget);
      await tester.tap(densityToggle);
      await tester.pumpAndSettle();
      await verifyUnifiedBarAndMenu();

      // 3) Click derecho sobre la fila abre el menú contextual en el cursor
      final ticketRowCenter = tester.getCenter(
        find.text('Ajuste barra acciones'),
      );
      await tester.tapAt(ticketRowCenter, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      expect(find.text('AZURE DEVOPS'), findsOneWidget);
      expect(find.text('Exportar Pase'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 4) Cambiar a vista Tarjetas (Cuadrícula) y validar el mismo patrón sin overflow
      await tester.tap(find.byTooltip('Vista Tarjetas'));
      await tester.pumpAndSettle();
      // El botón de densidad permanece montado pero invisible para evitar saltos de layout
      expect(
        tester
            .widget<Visibility>(
              find
                  .ancestor(
                    of: densityToggle,
                    matching: find.byType(Visibility),
                  )
                  .first,
            )
            .visible,
        isFalse,
      );
      await verifyUnifiedBarAndMenu();

      // 5) Chips de filtros activos: aplicar filtro en panel avanzado y removerlo desde el chip
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();
      final autorizaField = find.widgetWithText(TextField, 'Autoriza (AUT)...');
      await tester.enterText(autorizaField, 'JPEREZ');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();
      // Cerrar panel avanzado
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('deploy_tickets_active_filter_chips_bar')),
        findsOneWidget,
      );
      expect(find.text('Autoriza: JPEREZ'), findsOneWidget);

      // Remover chip activo y confirmar que el chip de Autoriza desaparece
      final autorizaChip = find.byKey(
        const ValueKey('active_filter_chip_autoriza'),
      );
      await tester.tap(
        find.descendant(
          of: autorizaChip,
          matching: find.byIcon(Icons.close_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(autorizaChip, findsNothing);

      // 6) Volver a vista Lista, probar agrupación por estado DevOps y cabecera resumen del Inspector
      await tester.tap(find.byTooltip('Vista Lista'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_groupby_btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_groupby_state')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_group_header_Prueba')),
        findsOneWidget,
      );

      // Agrupar por proyecto, verificar pill activo y colapsar/expandir grupo
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_groupby_btn')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_groupby_project')),
      );
      await tester.pumpAndSettle();
      final projectHeader = find.byKey(
        const ValueKey('deploy_tickets_group_header_SIRWEB'),
      );
      expect(projectHeader, findsOneWidget);
      expect(find.text('Proyecto'), findsOneWidget);
      expect(find.textContaining('55010'), findsWidgets);

      // Colapsar oculta las filas del grupo; volver a tocar las restaura
      await tester.tap(projectHeader);
      await tester.pumpAndSettle();
      expect(find.textContaining('55010'), findsNothing);

      await tester.tap(projectHeader);
      await tester.pumpAndSettle();
      expect(find.textContaining('55010'), findsWidgets);

      // Abrir inspector y verificar summary card + filtro de artefactos en 0
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('inspector_overview_summary_card')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('inspector_toggle_empty_artifacts_btn')),
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const ValueKey('inspector_overview_listview')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('RN: 1'), findsOneWidget);
      expect(find.text('SQL: 0'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('inspector_toggle_empty_artifacts_btn')),
      );
      await tester.pumpAndSettle();
      expect(find.text('SQL: 0'), findsOneWidget);
    },
  );

  testWidgets(
    'DeployTicketOrderTab permite excluir e incluir scripts y partes split_file, renumera solo activos y filtra la Vista previa',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const yamlConSplit = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_UNO
    - dml: insert
      name: TABLA_DOS
      split_file: true
''';

      const ticket = DeployTicket(
        id: 't-order-excl-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Matriz',
        numeroSolicitud: '1801',
        usuarioCrea: 'eoliva',
        sql: [
          DeployTicketScript(nombre: '01_base.sql', contenido: 'SELECT 1;'),
        ],
        reverseSql: [
          DeployTicketScript(nombre: 'datos.yaml', contenido: yamlConSplit),
        ],
        procedimientos: ['PR_FINAL'],
      );

      var items = ticket.resolvedExecutionOrder();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: StatefulBuilder(
                builder: (context, setModalState) => DeployTicketOrderTab(
                  items: items,
                  isDark: false,
                  ticket: ticket,
                  onChanged: (next) => setModalState(() => items = next),
                  onResetDefaultOrder: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('4 activos'), findsOneWidget);
      expect(find.text('#4'), findsOneWidget);

      // Excluir la parte P1 de datos.yaml
      await tester.tap(
        find.byKey(const ValueKey('order_item_checkbox_RSQL::datos#P1')),
      );
      await tester.pumpAndSettle();

      expect(find.text('3 activos · 1 excluidos'), findsOneWidget);
      expect(find.text('Excluido'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#3'), findsOneWidget);
      expect(find.text('#4'), findsNothing);
      expect(find.text('Vista previa (3 SQL)'), findsOneWidget);

      final excludedP1 = items.firstWhere(
        (e) => e.identityKey == 'RSQL::datos#P1',
      );
      expect(excludedP1.excluido, isTrue);
      expect(excludedP1.nuOrden, 0);

      // Abrir Vista previa -> solo aparecen los 3 activos en Excel y ! en index.txt
      await tester.tap(find.text('Vista previa (3 SQL)'));
      await tester.pumpAndSettle();

      expect(find.textContaining('P2-'), findsOneWidget);
      expect(find.text('SIR.PR_FINAL.sql'), findsOneWidget);

      await tester.tap(find.text('index.txt (ORDEN)'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'ORDEN:SQL|01_base,!RSQL|datos.yaml#P1,RSQL|datos.yaml#P2,PROC|PR_FINAL',
        ),
        findsOneWidget,
      );

      // Pulsar "Incluir todos" vuelve a activar los 4 scripts
      await tester.tap(
        find.byKey(const ValueKey('order_tab_toggle_all_excluded_btn')),
      );
      await tester.pumpAndSettle();
      expect(find.text('4 activos'), findsOneWidget);
      expect(find.text('Excluido'), findsNothing);
      expect(find.text('#4'), findsOneWidget);
    },
  );

  testWidgets(
    'PushHotfixDialog muestra cada parte split_file de RSQL, pre-deselecciona excluidos, muestra badge Excluido y checkbox de guardar exclusiones',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const yamlConSplit = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_A
    - dml: insert
      name: TABLA_B
      split_file: true
    - dml: update
      name: TABLA_C
      split_file: true
''';

      const ticket = DeployTicket(
        id: 't-push-split-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55200',
        usuarioCrea: 'EOLIVA',
        reverseSql: [
          DeployTicketScript(nombre: 'datos.yaml', contenido: yamlConSplit),
        ],
        procedimientos: ['PR_UNO'],
        ordenEjecucion: [
          DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 1,
            splitPart: 1,
          ),
          DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 0,
            splitPart: 2,
            excluido: true,
          ),
          DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 2,
            splitPart: 3,
          ),
          DeployTicketOrderItem(
            categoria: 'PROC',
            nombre: 'PR_UNO',
            nuOrden: 3,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: PushHotfixDialog(ticket: ticket)),
        ),
      );
      await tester.pumpAndSettle();

      // Deben verse las 3 partes split de datos.yaml + PR_UNO = 4 ítems totales, 3 seleccionados (P2 excluida)
      expect(find.text('Archivos / Scripts a subir (3/4):'), findsOneWidget);
      expect(find.text('P1 · lote'), findsOneWidget);
      expect(find.text('P2 · split_file'), findsOneWidget);
      expect(find.text('P3 · split_file'), findsOneWidget);
      expect(find.text('TABLA_A'), findsOneWidget);
      expect(find.text('TABLA_B'), findsOneWidget);
      expect(find.text('TABLA_C'), findsOneWidget);

      // P2 pre-deseleccionada con badge Excluido; activos numerados #1, #2, #3
      final p2Checkbox = tester.widget<Checkbox>(
        find.byKey(const ValueKey('push_artifact_checkbox_RSQL::datos#P2')),
      );
      expect(p2Checkbox.value, isFalse);
      expect(find.text('Excluido'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#3'), findsOneWidget);
      expect(find.text('#4'), findsNothing);

      // Checkbox de guardar exclusiones al hacer push visible y desmarcado por defecto
      final saveExclCb = tester.widget<Checkbox>(
        find.byKey(const ValueKey('push_save_exclusions_checkbox')),
      );
      expect(saveExclCb.value, isFalse);
      expect(
        find.text('Guardar exclusiones en el ticket al hacer push'),
        findsOneWidget,
      );

      // Re-incluir P2 actualiza conteo a 4/4 y desaparece badge Excluido
      await tester.tap(
        find.byKey(const ValueKey('push_artifact_checkbox_RSQL::datos#P2')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Archivos / Scripts a subir (4/4):'), findsOneWidget);
      expect(find.text('Excluido'), findsNothing);
      expect(find.text('#4'), findsOneWidget);
    },
  );

  testWidgets(
    'PushHotfixDialog muestra selector de ramas disponibles (excluyendo master/main), preselecciona la rama chequeada, permite Pull y Refresh',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const ticket = DeployTicket(
        id: 't-push-branches-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55300',
        usuarioCrea: 'EOLIVA',
        procedimientos: ['PR_UNO'],
      );

      final fetchCalls = <bool>[];
      final pulledBranches = <String>[];
      var includeNewRemoteBranch = false;

      Future<List<GitBranchOption>> mockBranchesLoader(
        String localPath, {
        bool fetchRemote = false,
      }) async {
        fetchCalls.add(fetchRemote);
        if (fetchRemote) {
          includeNewRemoteBranch = true;
        }
        return [
          const GitBranchOption(name: 'master', isLocal: true, isRemote: true),
          const GitBranchOption(
            name: 'hf_activa_local',
            isLocal: true,
            isRemote: true,
            isCurrent: true,
          ),
          const GitBranchOption(
            name: 'hf_otra_remota',
            isLocal: false,
            isRemote: true,
          ),
          if (includeNewRemoteBranch)
            const GitBranchOption(
              name: 'hf_nueva_fetch',
              isLocal: false,
              isRemote: true,
            ),
        ];
      }

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: PushHotfixDialog(
              ticket: ticket,
              branchesLoader: mockBranchesLoader,
              branchPuller: (localPath, branchName) async {
                pulledBranches.add(branchName);
                return const GitCommandResult(
                  exitCode: 0,
                  stdout: 'Already up to date.',
                  stderr: '',
                  command: 'git pull origin',
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Preselecciona por defecto la rama chequeada (hf_activa_local) y excluye master
      expect(fetchCalls, equals([false]));
      expect(
        find.text('Rama: hf_activa_local | Ticket #55300'),
        findsOneWidget,
      );
      expect(find.text('(2 disponibles)'), findsOneWidget);

      // 2) Abrir selector con buscador: aparecen hf_activa_local y hf_otra_remota, pero NO master
      await tester.tap(find.byKey(const ValueKey('push_branch_dropdown')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('push_branch_search_input')),
        findsOneWidget,
      );
      expect(find.text('master'), findsNothing);
      expect(find.text('hf_otra_remota'), findsOneWidget);

      // Filtrar por texto en el buscador
      await tester.enterText(
        find.byKey(const ValueKey('push_branch_search_input')),
        'otra_remota',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('push_branch_option_hf_activa_local')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('push_branch_option_hf_otra_remota')),
        findsOneWidget,
      );

      // Cambiar selección a hf_otra_remota
      await tester.tap(
        find.byKey(const ValueKey('push_branch_option_hf_otra_remota')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Rama: hf_otra_remota | Ticket #55300'), findsOneWidget);

      // 3) Pulsar botón Pull ejecuta branchPuller sobre la rama seleccionada
      await tester.tap(find.byKey(const ValueKey('push_pull_branch_btn')));
      await tester.pumpAndSettle();
      expect(pulledBranches, equals(['hf_otra_remota']));

      // 4) Pulsar botón Refresh invoca branchesLoader con fetchRemote: true y muestra la nueva rama
      await tester.tap(find.byKey(const ValueKey('push_refresh_branches_btn')));
      await tester.pumpAndSettle();
      expect(fetchCalls.contains(true), isTrue);
      expect(find.text('(3 disponibles)'), findsOneWidget);
    },
  );

  testWidgets(
    'PushHotfixDialog deshabilita Push y Pull cuando el clon está en master y no hay rama destino seleccionada',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const ticket = DeployTicket(
        id: 't-push-master-guard-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55400',
        usuarioCrea: 'EOLIVA',
        procedimientos: ['PR_UNO'],
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: PushHotfixDialog(
              ticket: ticket,
              branchesLoader: (localPath, {bool fetchRemote = false}) async => [
                const GitBranchOption(
                  name: 'master',
                  isLocal: true,
                  isRemote: true,
                  isCurrent: true,
                ),
                const GitBranchOption(
                  name: 'hf_disponible',
                  isLocal: true,
                  isRemote: true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Como el clon está en master (protegida) y la sugerida no existe, inicia sin selección
      expect(
        find.text('Rama: (sin seleccionar) | Ticket #55400'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'El clon está en "master" (excluida por seguridad)',
        ),
        findsOneWidget,
      );

      ButtonStyleButton getPushBtn() => tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Generar Scripts y Hacer Push'),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
      );

      ButtonStyleButton getPullBtn() => tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey('push_pull_branch_btn')),
      );

      expect(getPushBtn().onPressed, isNull);
      expect(getPullBtn().onPressed, isNull);

      // Al seleccionar hf_disponible, se habilitan Push y Pull
      await tester.tap(find.byKey(const ValueKey('push_branch_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('hf_disponible').last);
      await tester.pumpAndSettle();

      expect(getPushBtn().onPressed, isNotNull);
      expect(getPullBtn().onPressed, isNotNull);
    },
  );

  testWidgets(
    'PushHotfixDialog permanece abierto al finalizar, muestra banner de éxito y botón Listo que retorna el ticket',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const ticket = DeployTicket(
        id: 't-push-stay-open-1',
        version: 2,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55401',
        usuarioCrea: 'EOLIVA',
        procedimientos: ['PR_UNO'],
      );

      DeployTicket? closedResult;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: PushHotfixDialog(
              ticket: ticket,
              initiallyCompleted: true,
              onClose: ([res]) => closedResult = res,
              branchesLoader: (localPath, {bool fetchRemote = false}) async => [
                const GitBranchOption(
                  name: 'hf_55401',
                  isLocal: true,
                  isRemote: true,
                  isCurrent: true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Permanece abierto mostrando banner de éxito, botón Abrir publish/ y botón Listo en lugar de Cancelar
      expect(find.byKey(const ValueKey('push_success_banner')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('push_open_publish_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('push_open_publish_header_btn')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('push_done_btn')), findsOneWidget);
      expect(find.text('Listo'), findsOneWidget);
      expect(find.text('Cancelar'), findsNothing);
      expect(closedResult, isNull);

      // Al pulsar Listo se cierra manualmente retornando el ticket persistido
      await tester.tap(find.byKey(const ValueKey('push_done_btn')));
      await tester.pumpAndSettle();

      expect(closedResult, isNotNull);
      expect(closedResult!.id, equals('t-push-stay-open-1'));
    },
  );

  testWidgets(
    'PushHotfixDialog permite cancelar y cerrar incluso mientras una operación está en curso o tras un error',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      await GitRepositoryConfigService().saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/sirweb',
        rutaDirectorioLocal: r'C:\GitClones\SirwebRepo',
        authType: GitAuthType.system,
        personalAccessToken: '',
      );

      const ticket = DeployTicket(
        id: 't-push-cancel-busy-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55402',
        usuarioCrea: 'EOLIVA',
        procedimientos: ['PR_UNO'],
      );

      final pullCompleter = Completer<GitCommandResult>();
      var closeCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(
            body: PushHotfixDialog(
              ticket: ticket,
              onClose: ([res]) => closeCount++,
              branchesLoader: (localPath, {bool fetchRemote = false}) async => [
                const GitBranchOption(
                  name: 'hf_55402',
                  isLocal: true,
                  isRemote: true,
                  isCurrent: true,
                ),
              ],
              branchPuller: (localPath, branchName) => pullCompleter.future,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Iniciar pull que queda colgado (simula operación bloqueada)
      await tester.tap(find.byKey(const ValueKey('push_pull_branch_btn')));
      await tester.pump();

      // El botón cambia a "Cancelar operación" y sigue habilitado
      final cancelBusyFinder = find.text('Cancelar operación');
      expect(cancelBusyFinder, findsOneWidget);

      final cancelBtn = tester.widget<OutlinedButton>(
        find.ancestor(
          of: cancelBusyFinder,
          matching: find.byType(OutlinedButton),
        ),
      );
      expect(cancelBtn.onPressed, isNotNull);

      // Pulsar Cancelar operación debe cerrar el modal inmediatamente
      await tester.tap(cancelBusyFinder);
      await tester.pump();

      expect(closeCount, equals(1));

      // Completar el futuro pendiente después de cerrar no debe lanzar excepciones
      pullCompleter.complete(
        const GitCommandResult(
          exitCode: -1,
          stdout: '',
          stderr: 'Operación Git cancelada por el usuario.',
          command: 'git pull origin hf_55402',
        ),
      );
      await tester.pumpAndSettle();
    },
  );

  test(
    'PushHotfixDialog.buildRsqlPreviewYaml y matchesExportedRsqlFile resuelven correctamente partes split_file',
    () {
      const multiPartYaml = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_A
      pk_add: true
    - dml: merge
      name: TABLA_B
      pk_add: true
      split_file: true
    - dml: insert
      name: TABLA_C
      pk_add: false
''';

      // Sin splitPart retorna el YAML íntegro
      expect(
        PushHotfixDialog.buildRsqlPreviewYaml(multiPartYaml),
        equals(multiPartYaml),
      );

      // Parte 1 solo contiene TABLA_A
      final p1 = PushHotfixDialog.buildRsqlPreviewYaml(
        multiPartYaml,
        splitPart: 1,
      );
      expect(p1, contains('TABLA_A'));
      expect(p1, isNot(contains('TABLA_B')));
      expect(p1, isNot(contains('TABLA_C')));

      // Parte 2 (split_file) solo contiene TABLA_B
      final p2 = PushHotfixDialog.buildRsqlPreviewYaml(
        multiPartYaml,
        splitPart: 2,
      );
      expect(p2, contains('TABLA_B'));
      expect(p2, isNot(contains('TABLA_A')));
      expect(p2, isNot(contains('TABLA_C')));

      // Parte 3 solo contiene TABLA_C
      final p3 = PushHotfixDialog.buildRsqlPreviewYaml(
        multiPartYaml,
        splitPart: 3,
      );
      expect(p3, contains('TABLA_C'));
      expect(p3, isNot(contains('TABLA_A')));
      expect(p3, isNot(contains('TABLA_B')));

      // Matching estricto de archivos .sql exportados por parte
      expect(
        PushHotfixDialog.matchesExportedRsqlFile(
          '01-EOLIVA-datosReverse15122026-20261215-V1.sql',
          artifactName: 'datos.yaml',
          splitPart: 1,
        ),
        isTrue,
      );
      expect(
        PushHotfixDialog.matchesExportedRsqlFile(
          '02-EOLIVA-datosReverse15122026P2-20261215-V1.sql',
          artifactName: 'datos.yaml',
          splitPart: 1,
        ),
        isFalse,
      );
      expect(
        PushHotfixDialog.matchesExportedRsqlFile(
          '02-EOLIVA-datosReverse15122026P2-20261215-V1.sql',
          artifactName: 'datos.yaml',
          splitPart: 2,
        ),
        isTrue,
      );
      expect(
        PushHotfixDialog.matchesExportedRsqlFile(
          '03-EOLIVA-otroReverse15122026P2-20261215-V1.sql',
          artifactName: 'datos.yaml',
          splitPart: 2,
        ),
        isFalse,
      );
    },
  );

  testWidgets(
    'DeployTicketCardMenu muestra Regenerar Excel en publish/ habilitado solo cuando hay publicación previa',
    (tester) async {
      const ticket = DeployTicket(
        id: 't-menu-regen-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Hotfix',
        numeroSolicitud: '55900',
        usuarioCrea: 'EOLIVA',
      );

      var regenCalls = 0;

      // 1) Sin publicación previa: aparece deshabilitado y no dispara el callback
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeployTicketCardMenu(
                ticket: ticket,
                onPushHotfix: () {},
                onExport: () {},
                onRegeneratePublishExcel: () => regenCalls++,
                hasLastPublish: false,
                onCreateFolder: () {},
                onCopyIndex: () {},
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Más acciones'));
      await tester.pumpAndSettle();

      expect(
        find.text('Regenerar Excel en publish/ (sin publicación previa)'),
        findsOneWidget,
      );
      await tester.tap(
        find.text('Regenerar Excel en publish/ (sin publicación previa)'),
      );
      await tester.pumpAndSettle();
      expect(regenCalls, 0);

      // Cerrar menú anterior tocando fuera antes de re-montar con hasLastPublish: true
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      // 2) Con publicación previa: aparece habilitado y dispara onRegeneratePublishExcel
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: DeployTicketCardMenu(
                key: const ValueKey('menu_with_publish'),
                ticket: ticket,
                onPushHotfix: () {},
                onExport: () {},
                onRegeneratePublishExcel: () => regenCalls++,
                hasLastPublish: true,
                onCreateFolder: () {},
                onCopyIndex: () {},
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('Más acciones'));
      await tester.pumpAndSettle();

      expect(find.text('Regenerar Excel en publish/'), findsOneWidget);
      await tester.tap(find.text('Regenerar Excel en publish/'));
      await tester.pumpAndSettle();
      expect(regenCalls, 1);
    },
  );

  testWidgets(
    'DevOpsLinkStatusBadge copia solo el ID numérico al hacer clic y no copia en estados sin ID',
    (tester) async {
      String? copiedText;
      var copyCalls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copyCalls++;
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(
            body: Column(
              children: [
                DevOpsLinkStatusBadge(
                  estadoVinculo: 'Vinculado',
                  workItemId: 347025,
                ),
                DevOpsLinkStatusBadge(estadoVinculo: 'SinWorkItem'),
                DevOpsLinkStatusBadge(estadoVinculo: 'NoEncontradoEnDevOps'),
              ],
            ),
          ),
        ),
      );

      // Estados sin ID no copian al portapapeles
      await tester.tap(find.text('Sin WorkItem'));
      await tester.pump();
      await tester.tap(find.text('No encontrado'));
      await tester.pump();
      expect(copyCalls, 0);
      expect(copiedText, isNull);

      // Estado vinculado con workItemId copia solo el valor numérico
      expect(find.text('WI #347025'), findsOneWidget);
      expect(
        find.byTooltip('Clic para copiar ID de Work Item (347025)'),
        findsOneWidget,
      );
      await tester.tap(find.text('WI #347025'));
      await tester.pump();

      expect(copyCalls, 1);
      expect(copiedText, '347025');
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog copia ID numérico al hacer clic en chip WI #ID sin abrir el inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      NoteService.setHttpClientForTesting(
        MockClient(
          (_) async => http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'id': 't-browser-wi-chip-1',
                      'version': 1,
                      'autoriza': 'ARTORRES',
                      'tipoSolicitud': 'Normal',
                      'numeroSolicitud': 'SR-347025',
                      'url':
                          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347025',
                      'usuarioCrea': 'EOLIVA',
                    },
                  ],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );

      await tester.pumpAndSettle();

      final wiChipFinder = find.descendant(
        of: find.byType(ListTile),
        matching: find.text('WI #347025'),
      );
      expect(wiChipFinder, findsOneWidget);

      await tester.tap(wiChipFinder);
      await tester.pump(const Duration(milliseconds: 300));

      expect(copiedText, '347025');
      expect(
        find.byKey(const ValueKey('inspector_overview_listview')),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  test(
    'AzureDevOpsCandidatesView.parseAssignedToUsers y formatAssignedToQuery soportan múltiples usuarios y @usuario',
    () {
      expect(
        AzureDevOpsCandidatesView.parseAssignedToUsers(
          ' @me , eoliva@empresa.com ; @jperez , EOLIVA@EMPRESA.COM , @ ',
        ),
        equals(['@Me', 'eoliva@empresa.com', '@jperez']),
      );
      expect(
        AzureDevOpsCandidatesView.formatAssignedToQuery(
          ' @me , eoliva@empresa.com ; @jperez ',
        ),
        equals('@Me,eoliva@empresa.com,jperez'),
      );
      expect(AzureDevOpsCandidatesView.formatAssignedToQuery('  @  '), isEmpty);
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView soporta múltiples usuarios, autocompletado @usuario y chips removibles individuales',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsAuthService.instance.authContext.value =
          const AzureDevOpsAuthContext(
            scheme: 'Basic',
            source: 'header',
            displayName: 'Edison Oliva',
            email: 'eoliva@empresa.com',
          );

      final capturedQueries = <Map<String, String>>[];
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            capturedQueries.add(
              Map<String, String>.from(req.url.queryParameters),
            );
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 348010,
                    'title': 'Pase multi-usuario',
                    'state': 'Desarrollo',
                    'workItemType': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'assignedTo': 'Juan Perez',
                    'assignedToEmail': 'jperez@empresa.com',
                    'createdBy': 'Maria Gomez',
                    'createdByEmail': 'mgomez@empresa.com',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      final assignedFieldFinder = find.byKey(
        const ValueKey('candidates_assigned_to_field'),
      );
      expect(assignedFieldFinder, findsOneWidget);

      // 1) Escribir `, @jp` para disparar el popover de autocompletado @usuario
      await tester.tap(assignedFieldFinder);
      await tester.pump();
      await tester.enterText(assignedFieldFinder, 'eoliva@empresa.com, @jp');
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidates_assigned_mention_popover')),
        findsOneWidget,
      );
      final jperezOption = find.byKey(
        const ValueKey('candidates_mention_option_jperez@empresa.com'),
      );
      expect(jperezOption, findsOneWidget);

      // 2) Seleccionar la sugerencia agrega ambos usuarios y envía assignedTo separado por comas
      await tester.tap(jperezOption);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidates_assigned_mention_popover')),
        findsNothing,
      );
      expect(
        capturedQueries.last['assignedTo'],
        'eoliva@empresa.com,jperez@empresa.com',
      );

      // 3) Deben existir chips removibles individuales para cada usuario
      final chip0 = find.byKey(
        const ValueKey('candidates_active_chip_assigned_0'),
      );
      final chip1 = find.byKey(
        const ValueKey('candidates_active_chip_assigned_1'),
      );
      expect(chip0, findsOneWidget);
      expect(chip1, findsOneWidget);

      // 4) Quitar solo el segundo usuario conserva el primero y vuelve a consultar
      await tester.tap(
        find.descendant(of: chip1, matching: find.byIcon(Icons.close_rounded)),
      );
      await tester.pumpAndSettle();

      expect(capturedQueries.last['assignedTo'], 'eoliva@empresa.com');
      expect(
        find.byKey(const ValueKey('candidates_active_chip_assigned')),
        findsOneWidget,
      );
      expect(chip1, findsNothing);

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog en modo compacto muestra y copia el ID de Work Item sin abrir el inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({
        'guided_tour_auto_show_v1': false,
        'guided_tour_seen_v1_deploy_tickets': true,
      });

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      NoteService.setHttpClientForTesting(
        MockClient(
          (_) async => http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      DeployTicketService.setHttpClientForTesting(
        MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': [
                    {
                      'id': 't-browser-wi-compact-1',
                      'version': 1,
                      'autoriza': 'ARTORRES',
                      'tipoSolicitud': 'Normal',
                      'numeroSolicitud': 'SR-347099',
                      'url':
                          'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/347099',
                      'usuarioCrea': 'EOLIVA',
                    },
                  ],
                  'pagina': 1,
                  'top': 25,
                  'tieneSiguiente': false,
                  'tienePrevio': false,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('Not found', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Cambiar a vista compacta (1 línea)
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_density_toggle_btn')),
      );
      await tester.pumpAndSettle();

      final compactWiBadge = find.byKey(const ValueKey('copy_wi_id_347099'));
      expect(compactWiBadge, findsOneWidget);
      expect(find.text('WI #347099'), findsOneWidget);

      await tester.tap(compactWiBadge);
      await tester.pump(const Duration(milliseconds: 300));

      expect(copiedText, '347099');
      expect(
        find.byKey(const ValueKey('inspector_overview_listview')),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView en modo compacto copia el ID de Work Item sin abrir el inspector',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments as Map<dynamic, dynamic>;
              copiedText = args['text'] as String?;
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 348001,
                    'title': 'Candidato modo compacto',
                    'state': 'Desarrollo',
                    'workItemType': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'assignedTo': 'Edison Oliva',
                    'assignedToEmail': 'eoliva@empresa.com',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(body: AzureDevOpsCandidatesView()),
        ),
      );
      await tester.pumpAndSettle();

      // Activar modo compacto en candidatos
      await tester.tap(
        find.byTooltip('Cambiar a vista compacta (1 línea por Work Item)'),
      );
      await tester.pumpAndSettle();

      final copyBadge = find.byKey(
        const ValueKey('candidate_copy_wi_id_348001'),
      );
      expect(copyBadge, findsOneWidget);

      await tester.tap(copyBadge);
      await tester.pump(const Duration(milliseconds: 300));

      expect(copiedText, '348001');
      expect(
        find.byKey(const ValueKey('candidates_inspector_quick_actions_bar')),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView muestra chip de proyecto en vista normal y compacta y persiste el colapso de agrupación por proyecto',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [
                  {
                    'id': 349001,
                    'title': 'WI del proyecto SirWeb',
                    'state': 'Desarrollo',
                    'workItemType': 'Product Backlog Item',
                    'project': 'SirWeb',
                    'assignedTo': 'Edison Oliva',
                    'tieneTicketDespliegueLocal': false,
                  },
                  {
                    'id': 349002,
                    'title': 'WI del proyecto Intermediarios',
                    'state': 'Prueba',
                    'workItemType': 'Bug',
                    'project': 'App_Intermediarios',
                    'assignedTo': 'Juan Perez',
                    'tieneTicketDespliegueLocal': false,
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(
            body: AzureDevOpsCandidatesView(key: ValueKey('candidates_v1')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Chip de proyecto visible en modo normal
      final chipSirweb = find.byKey(
        const ValueKey('candidate_project_chip_349001'),
      );
      final chipInterm = find.byKey(
        const ValueKey('candidate_project_chip_349002'),
      );
      expect(chipSirweb, findsOneWidget);
      expect(chipInterm, findsOneWidget);
      expect(
        find.descendant(of: chipSirweb, matching: find.text('SirWeb')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: chipInterm,
          matching: find.text('App_Intermediarios'),
        ),
        findsOneWidget,
      );

      // 2) Chip de proyecto también visible en modo compacto
      await tester.tap(
        find.byTooltip('Cambiar a vista compacta (1 línea por Work Item)'),
      );
      await tester.pumpAndSettle();
      expect(chipSirweb, findsOneWidget);
      expect(chipInterm, findsOneWidget);

      // 3) Agrupar por Proyecto y colapsar SirWeb
      await tester.tap(find.byKey(const ValueKey('candidates_groupby_btn')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('candidates_groupby_project')),
      );
      await tester.pumpAndSettle();

      final sirwebHeader = find.byKey(
        const ValueKey('candidates_group_header_SirWeb'),
      );
      expect(sirwebHeader, findsOneWidget);
      expect(find.text('WI del proyecto SirWeb'), findsOneWidget);
      expect(find.text('WI del proyecto Intermediarios'), findsOneWidget);

      await tester.tap(sirwebHeader);
      await tester.pumpAndSettle();

      expect(find.text('WI del proyecto SirWeb'), findsNothing);
      expect(find.text('WI del proyecto Intermediarios'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getStringList('azure_devops_candidates_collapsed_groups_v1'),
        equals(['project:SirWeb']),
      );

      // 4) Desmontar y volver a montar: la agrupación y el colapso de SirWeb persisten
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: const Scaffold(
            body: AzureDevOpsCandidatesView(key: ValueKey('candidates_v2')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidates_group_header_SirWeb')),
        findsOneWidget,
      );
      expect(find.text('WI del proyecto SirWeb'), findsNothing);
      expect(find.text('WI del proyecto Intermediarios'), findsOneWidget);

      // 5) Expandir nuevamente actualiza estado y SharedPreferences
      await tester.tap(
        find.byKey(const ValueKey('candidates_group_header_SirWeb')),
      );
      await tester.pumpAndSettle();
      expect(find.text('WI del proyecto SirWeb'), findsOneWidget);
      expect(
        prefs.getStringList('azure_devops_candidates_collapsed_groups_v1'),
        isEmpty,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );
}

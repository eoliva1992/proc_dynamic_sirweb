import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/app_navigator.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/providers/procedimientos_provider.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_tickets_browser_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_editor_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_order_tab.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/create_hotfix_branch_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/git_auth_recovery_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/push_hotfix_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/reverse_sql_config_dialog.dart';
import 'package:proc_dynamic_sirweb/services/git_repository_config_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsAuthService.instance.resetInMemoryState();
  });

  tearDown(() {
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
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
      expect(find.text('Archivos / Scripts a subir (3/3):'), findsOneWidget);
      expect(find.byType(Checkbox), findsNWidgets(3));
      for (final cb in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
        expect(cb.value, isTrue);
      }

      // Pulsar "Deseleccionar todos"
      await tester.tap(find.text('Deseleccionar todos'));
      await tester.pump();

      expect(find.text('Archivos / Scripts a subir (0/3):'), findsOneWidget);
      for (final cb in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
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
      for (final cb in tester.widgetList<Checkbox>(find.byType(Checkbox))) {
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
    'DeployTicketOrderTab muestra indicador split_file, rango NU_ORDEN y expande P2/P3 en Vista previa',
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

      final items = ticket.resolvedExecutionOrder();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(12),
              child: DeployTicketOrderTab(
                items: items,
                isDark: false,
                ticket: ticket,
                onChanged: (_) {},
                onResetDefaultOrder: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // La fila RSQL mantiene movimiento como bloque pero muestra rango #1–#3 y badge split_file
      expect(find.text('#1–#3'), findsOneWidget);
      expect(find.text('split_file: 2 · 3 archivos SQL'), findsOneWidget);
      // El procedimiento posterior desplaza su NU_ORDEN a #4
      expect(find.text('#4'), findsOneWidget);
      expect(find.text('Vista previa (4 SQL)'), findsOneWidget);

      await tester.tap(find.text('Vista previa (4 SQL)'));
      await tester.pumpAndSettle();

      // En Vista previa Excel se muestran los 3 archivos independientes + PR_DESPUES
      expect(find.textContaining('datosReverse'), findsNWidgets(3));
      expect(find.textContaining('P2-'), findsOneWidget);
      expect(find.textContaining('P3-'), findsOneWidget);
      expect(find.text('SIR.PR_DESPUES.sql'), findsOneWidget);

      // En Auditoría (SQL) aparecen los 4 INSERT con NU_ORDEN 1..4
      await tester.tap(find.text('Auditoría (SQL)'));
      await tester.pumpAndSettle();
      expect(find.textContaining('P2-'), findsOneWidget);
      expect(find.textContaining('P3-'), findsOneWidget);

      // En index.txt (ORDEN) el .yaml sigue siendo un único ítem en ORDEN:
      await tester.tap(find.text('index.txt (ORDEN)'));
      await tester.pumpAndSettle();
      expect(
        find.text('ORDEN:RSQL|datos.yaml,PROC|PR_DESPUES'),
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

      // 2) Botón en la fila del ticket abre la raíz del repositorio específico del ticket (sin rama)
      launchedUrls.clear();
      final rowRepoBtn = find.byTooltip('Ir al repositorio Git');
      expect(rowRepoBtn, findsOneWidget);
      await tester.tap(rowRepoBtn);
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

      // 4) Cambiar a vista Tarjetas (Cuadrícula) y probar botón y menú contextual
      await tester.tap(find.byTooltip('Vista Tarjetas'));
      await tester.pumpAndSettle();

      launchedUrls.clear();
      final gridRepoBtn = find.byTooltip('Ir al repositorio Git');
      expect(gridRepoBtn, findsOneWidget);
      await tester.tap(gridRepoBtn);
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        equals(['https://dev.azure.com/org/proj/_git/ticket-repo']),
      );

      launchedUrls.clear();
      await tester.tap(find.byTooltip('Acciones de Git y Pase'));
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
    'DeployTicketsBrowserDialog filtra por estados DevOps y Ocultar finalizados reiniciando pagina=1',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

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

      // Activar toggle "Ocultar finalizados"
      await tester.tap(
        find.byKey(const ValueKey('devops_hide_finished_toggle')),
      );
      await tester.pumpAndSettle();

      expect(capturedPasesRequests, isNotEmpty);
      expect(capturedPasesRequests.last['excluirEstados'], 'Hecho,Closed');
      expect(capturedPasesRequests.last['pagina'], '1');

      // Seleccionar chip de estado "Prueba"
      await tester.tap(find.widgetWithText(FilterChip, 'Prueba'));
      await tester.pumpAndSettle();

      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last['excluirEstados'], 'Hecho,Closed');
      expect(capturedPasesRequests.last.containsKey('workItemTypes'), isFalse);
      expect(capturedPasesRequests.last['pagina'], '1');

      // Seleccionar múltiples tipos de Work Item (Product Backlog Item y Bug)
      final pbiChip = find.byKey(
        const ValueKey('devops_wi_type_chip_product backlog item'),
      );
      await tester.ensureVisible(pbiChip);
      await tester.pumpAndSettle();
      await tester.tap(pbiChip);
      await tester.pumpAndSettle();

      expect(
        capturedPasesRequests.last['workItemTypes'],
        'Product Backlog Item',
      );
      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last['excluirEstados'], 'Hecho,Closed');
      expect(capturedPasesRequests.last['pagina'], '1');

      await tester.tap(find.byKey(const ValueKey('devops_wi_type_chip_bug')));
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

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((request) async {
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

      // 1) Abrir diálogo y aplicar filtros DevOps (estado + tipo WI + ocultar finalizados)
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

      await tester.tap(
        find.byKey(const ValueKey('devops_hide_finished_toggle')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilterChip, 'Prueba'));
      await tester.pumpAndSettle();

      final pbiChip = find.byKey(
        const ValueKey('devops_wi_type_chip_product backlog item'),
      );
      await tester.ensureVisible(pbiChip);
      await tester.pumpAndSettle();
      await tester.tap(pbiChip);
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
      expect(capturedPasesRequests.first['excluirEstados'], 'Hecho,Closed');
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

      expect(capturedPasesRequests, isEmpty);
      expect(capturedLocalRequests, isNotEmpty);
      expect(capturedLocalRequests.first.containsKey('usuarioCrea'), isFalse);
      expect(capturedLocalRequests.first.containsKey('fechaDesde'), isFalse);
      expect(capturedLocalRequests.first.containsKey('fechaHasta'), isFalse);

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
      final threeMonthsAgo = DateTime(today.year, today.month - 3, today.day);
      final thirtyDaysAgo = today.subtract(const Duration(days: 30));

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Sin preferencias previas, se preseleccionan últimos 3 meses
      expect(capturedLocalRequests, isNotEmpty);
      expect(capturedLocalRequests.first['fechaDesde'], fmt(threeMonthsAgo));
      expect(capturedLocalRequests.first['fechaHasta'], fmt(today));

      // 2) Cambiar a preset "30 días" actualiza rango y reinicia pagina=1
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_date_preset_30d')),
      );
      await tester.pumpAndSettle();

      expect(capturedLocalRequests.last['fechaDesde'], fmt(thirtyDaysAgo));
      expect(capturedLocalRequests.last['fechaHasta'], fmt(today));
      expect(capturedLocalRequests.last['pagina'], '1');

      // 3) Combinar con filtro DevOps envía fechaDesde/fechaHasta en pases-registrados
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_more_filters_btn')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilterChip, 'Prueba'));
      await tester.pumpAndSettle();

      expect(capturedPasesRequests, isNotEmpty);
      expect(capturedPasesRequests.last['estados'], 'Prueba');
      expect(capturedPasesRequests.last['fechaDesde'], fmt(thirtyDaysAgo));
      expect(capturedPasesRequests.last['fechaHasta'], fmt(today));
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

      // El inspector derecho inicia visible y puede colapsarse/abrirse con animación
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
      await tester.tap(
        find.byKey(const ValueKey('deploy_tickets_inspector_toggle_btn')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('deploy_tickets_inspector_panel')),
        findsOneWidget,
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
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/app_navigator.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/providers/procedimientos_provider.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_tickets_browser_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_editor_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/push_hotfix_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/reverse_sql_config_dialog.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
  });

  tearDown(() {
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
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

      final userCreaField = find.widgetWithText(
        TextField,
        'Creado por (USR)...',
      );
      expect(userCreaField, findsOneWidget);

      final textFieldWidget = tester.widget<TextField>(userCreaField);
      expect(textFieldWidget.controller?.text, 'USR_TEST');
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
        'Directorio Raíz Local (Opcional)',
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
}

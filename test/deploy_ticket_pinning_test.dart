import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/app_navigator.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_auth_service.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/note_service.dart';
import 'package:proc_dynamic_sirweb/services/pinned_items_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_pases_views.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_tickets_browser_dialog.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'guided_tour_auto_show_v1': false,
      'guided_tour_seen_v1_deploy_tickets': true,
    });
    PinnedItemsService.resetForTesting();
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsAuthService.instance.resetInMemoryState();
  });

  tearDown(() {
    PinnedItemsService.resetForTesting();
    DeployTicketService.setHttpClientForTesting(null);
    NoteService.setHttpClientForTesting(null);
    AzureDevOpsService.setHttpClientForTesting(null);
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    ConnectionStatusService.instance.stopHeartbeatForTesting();
  });

  Map<String, dynamic> ticketJson({
    required String id,
    required String numeroSolicitud,
    String autoriza = 'ARTORRES',
    String tipoSolicitud = 'Normal',
    String database = 'DESA',
  }) {
    final now = DateTime.utc(2026, 4, 15, 10, 0).toIso8601String();
    return {
      'id': id,
      'version': 1,
      'numeroSolicitud': numeroSolicitud,
      'autoriza': autoriza,
      'tipoSolicitud': tipoSolicitud,
      'database': database,
      'databaseDestino': 'QA',
      'usuarioCrea': 'EOLIVA',
      'fechaCreacion': now,
      'fechaModificacion': now,
      'noteIds': <String>[],
    };
  }

  Map<String, dynamic> workItemJson({
    required int id,
    required String title,
    String state = 'Desarrollo',
    String project = 'Sirweb',
  }) {
    return {
      'id': id,
      'rev': 1,
      'title': title,
      'state': state,
      'workItemType': 'User Story',
      'project': project,
      'assignedTo': 'Edison Oliva',
      'iterationPath': r'Sirweb\Sprint 12',
      'areaPath': r'Sirweb\Core',
      'tags': <String>['Pase'],
      'webUrl': 'https://dev.azure.com/org/Sirweb/_workitems/edit/$id',
      'changedDate': DateTime.utc(2026, 4, 15, 11, 0).toIso8601String(),
      'priority': 2,
      'tieneTicketDespliegueLocal': false,
    };
  }

  testWidgets(
    'DeployTicketsBrowserDialog ancla ticket, lo mantiene visible fuera de filtro con badge y lo hidrata por ID aunque el filtro devuelva 0 resultados',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final t1 = ticketJson(
        id: 'tk-1',
        numeroSolicitud: 'SOL-001',
        autoriza: 'APROB_INICIAL',
      );
      final t2 = ticketJson(
        id: 'tk-2',
        numeroSolicitud: 'SOL-002',
        autoriza: 'OTRO_APROB',
      );

      var getByIdCalls = 0;
      var returnEmptyOnList = false;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          return http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path.endsWith('/tk-1')) {
            getByIdCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {...t1, 'autoriza': 'APROB_HIDRATADO'},
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }

          if (req.method == 'GET') {
            final search =
                (req.url.queryParameters['busqueda'] ??
                        req.url.queryParameters['numeroSolicitud'] ??
                        '')
                    .trim();
            final items = (returnEmptyOnList || search == 'NO_MATCH')
                ? <Map<String, dynamic>>[]
                : (search == 'SOL-002' ? [t2] : [t1, t2]);
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': items,
                  'total': items.length,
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

          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('SOL-001'), findsOneWidget);
      expect(find.text('SOL-002'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pinned_tickets_section_header')),
        findsNothing,
      );

      // 1) Anclar tk-1 usando el botón inline
      await tester.tap(find.byKey(const ValueKey('ticket_pin_btn_tk-1')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('pinned_tickets_section_header')),
        findsOneWidget,
      );
      expect(PinnedItemsService.isTicketPinned('tk-1'), isTrue);
      // No se duplica: sigue apareciendo una sola vez
      expect(find.text('SOL-001'), findsOneWidget);
      // Como tk-1 está en el filtro actual, aún no debe mostrar badge "Fuera de filtro"
      expect(find.text('Fuera de filtro'), findsNothing);

      // 2) Aplicar filtro que excluye tk-1 y devuelve solo tk-2
      final searchField = find.byType(TextField).first;
      await tester.enterText(searchField, 'SOL-002');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(getByIdCalls, greaterThanOrEqualTo(1));
      expect(
        find.byKey(const ValueKey('pinned_tickets_section_header')),
        findsOneWidget,
      );
      expect(find.text('SOL-001'), findsOneWidget);
      expect(
        PinnedItemsService.getTicketSnapshot('tk-1')?.autoriza,
        'APROB_HIDRATADO',
      );
      expect(find.byKey(const ValueKey('ticket_pin_btn_tk-2')), findsOneWidget);
      expect(find.text('Fuera de filtro'), findsOneWidget);

      // 3) Aplicar filtro que devuelve 0 resultados: la sección Anclados sigue visible
      // y el TTL de hidratación (60s) evita llamadas redundantes a getById
      final getByIdCallsBeforeSecondFilter = getByIdCalls;
      returnEmptyOnList = true;
      await tester.enterText(searchField, 'NO_MATCH');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

      expect(getByIdCalls, getByIdCallsBeforeSecondFilter);
      expect(
        find.byKey(const ValueKey('pinned_tickets_section_header')),
        findsOneWidget,
      );
      expect(find.text('SOL-001'), findsOneWidget);
      expect(find.text('Fuera de filtro'), findsOneWidget);
      expect(
        find.text(
          'No hay otros tickets que coincidan con los filtros aplicados.',
        ),
        findsOneWidget,
      );

      // 4) Desanclar tk-1 oculta la sección Anclados
      await tester.tap(find.byKey(const ValueKey('ticket_pin_btn_tk-1')));
      await tester.pumpAndSettle();

      expect(PinnedItemsService.isTicketPinned('tk-1'), isFalse);
      expect(
        find.byKey(const ValueKey('pinned_tickets_section_header')),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView ancla Work Item, lo mantiene visible con filtro que excluye todo y lo hidrata por getWorkItemDetail',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      // Pre-anclar WI 501 en SharedPreferences usando PinnedItemsService
      await PinnedItemsService.load();
      await PinnedItemsService.toggleWorkItemPin(
        AzureDevOpsWorkItemSummary.fromJson(
          workItemJson(id: 501, title: 'WI Snapshot Inicial'),
        ),
      );

      var detailCalls = 0;
      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            // Simular filtro que no devuelve ningún resultado
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/workitems/501') {
            detailCalls++;
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'summary': workItemJson(
                    id: 501,
                    title: 'WI 501 Hidratado Desde API',
                    state: 'Prueba',
                  ),
                  'descriptionHtml': '<p>Detalle</p>',
                  'comments': <Map<String, dynamic>>[],
                  'attachments': <Map<String, dynamic>>[],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // Aunque workitems-pase devolvió [], el WI 501 anclado se muestra e hidrata por ID
      expect(detailCalls, greaterThanOrEqualTo(1));
      expect(
        find.byKey(const ValueKey('pinned_candidates_section_header')),
        findsOneWidget,
      );
      expect(find.text('WI 501 Hidratado Desde API'), findsOneWidget);
      expect(find.text('Fuera de filtro'), findsOneWidget);
      expect(
        find.text(
          'No hay otros Work Items candidatos que coincidan con los filtros aplicados.',
        ),
        findsOneWidget,
      );

      // Desanclar el WI 501 desde su botón inline
      await tester.tap(find.byKey(const ValueKey('candidate_pin_btn_501')));
      await tester.pumpAndSettle();

      expect(PinnedItemsService.isWorkItemPinned(501), isFalse);
      expect(
        find.byKey(const ValueKey('pinned_candidates_section_header')),
        findsNothing,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'DeployTicketsBrowserDialog mantiene slots fijos de iconos (sin desplazamiento X) y permite reordenar anclados en lista',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final tWithUrl = ticketJson(
        id: 'tk-1',
        numeroSolicitud: 'SOL-101',
        autoriza: 'APROB_1',
      )..['url'] = 'https://dev.azure.com/org/proj/_workitems/edit/7001';
      final tWithoutUrl = ticketJson(
        id: 'tk-2',
        numeroSolicitud: 'SOL-102',
        autoriza: 'APROB_2',
      )..['url'] = null;

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          return http.Response(
            jsonEncode({'success': true, 'data': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.method == 'GET') {
            final items = [tWithUrl, tWithoutUrl];
            return http.Response(
              jsonEncode({
                'success': true,
                'data': {
                  'items': items,
                  'total': items.length,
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
          return http.Response(jsonEncode({'success': true, 'data': []}), 200);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: rootNavigatorKey,
          home: Scaffold(body: DeployTicketsBrowserDialog(onClose: () {})),
        ),
      );
      await tester.pumpAndSettle();

      // Verificar alineación X idéntica entre fila con URL/WorkItem y fila sin URL
      final pinBtn1X = tester
          .getTopLeft(find.byKey(const ValueKey('ticket_pin_btn_tk-1')))
          .dx;
      final pinBtn2X = tester
          .getTopLeft(find.byKey(const ValueKey('ticket_pin_btn_tk-2')))
          .dx;
      expect(pinBtn1X, closeTo(pinBtn2X, 0.5));

      final editButtons = find.byTooltip('Editar ticket');
      expect(editButtons, findsNWidgets(2));
      final edit1X = tester.getTopLeft(editButtons.at(0)).dx;
      final edit2X = tester.getTopLeft(editButtons.at(1)).dx;
      expect(edit1X, closeTo(edit2X, 0.5));

      // Anclar ambos tickets para habilitar el handle de arrastre
      await tester.tap(find.byKey(const ValueKey('ticket_pin_btn_tk-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ticket_pin_btn_tk-2')));
      await tester.pumpAndSettle();

      expect(PinnedItemsService.pinnedTicketIds, ['tk-1', 'tk-2']);
      expect(
        find.byKey(const ValueKey('ticket_pin_drag_handle_tk-1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('ticket_pin_drag_handle_tk-2')),
        findsOneWidget,
      );
      expect(find.text('Arrastra para ordenar'), findsOneWidget);

      final sol101BeforeY = tester.getTopLeft(find.text('SOL-101')).dy;
      final sol102BeforeY = tester.getTopLeft(find.text('SOL-102')).dy;
      expect(sol101BeforeY, lessThan(sol102BeforeY));

      // Reordenar mediante servicio (simula fin de arrastre) y verificar actualización inmediata en UI
      await PinnedItemsService.reorderPinnedTickets(1, 0);
      await tester.pumpAndSettle();

      expect(PinnedItemsService.pinnedTicketIds, ['tk-2', 'tk-1']);
      final sol101AfterY = tester.getTopLeft(find.text('SOL-101')).dy;
      final sol102AfterY = tester.getTopLeft(find.text('SOL-102')).dy;
      expect(sol102AfterY, lessThan(sol101AfterY));

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );

  testWidgets(
    'AzureDevOpsCandidatesView muestra chip de proyecto por fila, agrupa por proyecto ordenadamente, mantiene slots fijos y reordena anclados',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final wiSirweb = workItemJson(
        id: 701,
        title: 'WI Proyecto Sirweb',
        state: 'Listo Para Despliegue',
      );
      wiSirweb['project'] = 'SirWeb';
      wiSirweb['areaPath'] = r'SirWeb\Core';

      final wiAlpha = workItemJson(
        id: 702,
        title: 'WI Proyecto Alpha',
        state: 'Certificación',
      );
      wiAlpha['project'] = 'Alpha';
      wiAlpha['areaPath'] = r'Alpha\Pases';

      final wiSinProyecto = workItemJson(
        id: 703,
        title: 'WI Sin Proyecto',
        state: 'Nuevo',
      );
      wiSinProyecto['project'] = '';
      wiSinProyecto['areaPath'] = '';
      wiSinProyecto['webUrl'] = '';

      AzureDevOpsService.setHttpClientForTesting(
        MockClient((req) async {
          if (req.url.path == '/tools/azure-devops/workitems-pase') {
            return http.Response(
              jsonEncode({
                'success': true,
                'data': [wiSirweb, wiAlpha, wiSinProyecto],
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (req.url.path == '/tools/azure-devops/proyectos') {
            return http.Response(
              jsonEncode({'success': true, 'data': []}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{}', 200);
        }),
      );

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AzureDevOpsCandidatesView())),
      );
      await tester.pumpAndSettle();

      // 1) Verificar chip de proyecto visible en cada fila (modo cómodo)
      expect(
        find.byKey(const ValueKey('candidate_project_chip_701')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_project_chip_702')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_project_chip_703')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('candidate_project_chip_701')),
          matching: find.text('SirWeb'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('candidate_project_chip_702')),
          matching: find.text('Alpha'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('candidate_project_chip_703')),
          matching: find.text('Sin proyecto'),
        ),
        findsOneWidget,
      );

      // 2) Verificar alineación X idéntica entre fila con Certificación (702) y sin Certificación (701)
      final pin701X = tester
          .getTopLeft(find.byKey(const ValueKey('candidate_pin_btn_701')))
          .dx;
      final pin702X = tester
          .getTopLeft(find.byKey(const ValueKey('candidate_pin_btn_702')))
          .dx;
      expect(pin701X, closeTo(pin702X, 0.5));

      final comments701X = tester
          .getTopLeft(
            find.byKey(const ValueKey('candidate_card_quick_comments_btn_701')),
          )
          .dx;
      final comments702X = tester
          .getTopLeft(
            find.byKey(const ValueKey('candidate_card_quick_comments_btn_702')),
          )
          .dx;
      expect(comments701X, closeTo(comments702X, 0.5));

      // 3) Agrupar por proyecto y verificar orden alfabético con "Sin proyecto" al final
      await tester.tap(find.byKey(const ValueKey('candidates_groupby_btn')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('candidates_groupby_project')),
      );
      await tester.pumpAndSettle();

      final alphaHeaderY = tester
          .getTopLeft(
            find.byKey(const ValueKey('candidates_group_header_Alpha')),
          )
          .dy;
      final sirwebHeaderY = tester
          .getTopLeft(
            find.byKey(const ValueKey('candidates_group_header_SirWeb')),
          )
          .dy;
      final sinProyectoHeaderY = tester
          .getTopLeft(
            find.byKey(const ValueKey('candidates_group_header_Sin proyecto')),
          )
          .dy;
      expect(alphaHeaderY, lessThan(sirwebHeaderY));
      expect(sirwebHeaderY, lessThan(sinProyectoHeaderY));

      // 3b) Colapsar grupo "Alpha" y verificar que el estado colapsado persiste al reabrir la vista
      expect(find.text('WI Proyecto Alpha'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('candidates_group_header_Alpha')),
      );
      await tester.pumpAndSettle();
      expect(find.text('WI Proyecto Alpha'), findsNothing);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AzureDevOpsCandidatesView(
              key: ValueKey('reopened_candidates_view'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('WI Proyecto Alpha'), findsNothing);
      expect(find.text('WI Proyecto Sirweb'), findsOneWidget);

      // Expandir nuevamente "Alpha" para continuar con el resto del test
      await tester.tap(
        find.byKey(const ValueKey('candidates_group_header_Alpha')),
      );
      await tester.pumpAndSettle();
      expect(find.text('WI Proyecto Alpha'), findsOneWidget);

      // 4) Anclar 701 y 702 y verificar handle de arrastre, hint y reordenamiento
      await tester.tap(find.byKey(const ValueKey('candidate_pin_btn_701')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('candidate_pin_btn_702')));
      await tester.pumpAndSettle();

      expect(PinnedItemsService.pinnedWorkItemIds, [701, 702]);
      expect(
        find.byKey(const ValueKey('candidate_pin_drag_handle_701')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_pin_drag_handle_702')),
        findsOneWidget,
      );
      expect(find.text('Arrastra para ordenar'), findsOneWidget);

      final wi701BeforeY = tester
          .getTopLeft(find.text('WI Proyecto Sirweb'))
          .dy;
      final wi702BeforeY = tester.getTopLeft(find.text('WI Proyecto Alpha')).dy;
      expect(wi701BeforeY, lessThan(wi702BeforeY));

      await PinnedItemsService.movePinnedWorkItem(1, 0);
      await tester.pumpAndSettle();

      expect(PinnedItemsService.pinnedWorkItemIds, [702, 701]);
      final wi701AfterY = tester.getTopLeft(find.text('WI Proyecto Sirweb')).dy;
      final wi702AfterY = tester.getTopLeft(find.text('WI Proyecto Alpha')).dy;
      expect(wi702AfterY, lessThan(wi701AfterY));

      // 5) Alternar a modo compacto y confirmar que chip de proyecto y drag handle siguen visibles
      await tester.tap(find.text('Cómoda'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('candidate_project_chip_701')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_project_chip_702')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_pin_drag_handle_701')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('candidate_pin_drag_handle_702')),
        findsOneWidget,
      );

      ConnectionStatusService.instance.stopHeartbeatForTesting();
    },
  );
}

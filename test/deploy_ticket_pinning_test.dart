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
                'data': {
                  ...t1,
                  'autoriza': 'APROB_HIDRATADO',
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }

          if (req.method == 'GET') {
            final search = (req.url.queryParameters['busqueda'] ??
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
      returnEmptyOnList = true;
      await tester.enterText(searchField, 'NO_MATCH');
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pumpAndSettle();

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
}

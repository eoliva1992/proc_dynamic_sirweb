import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/connection_status_service.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_service.dart';
import 'package:proc_dynamic_sirweb/services/server_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    DeployTicketService.setHttpClientForTesting(null);
    ConnectionStatusService.instance.stopHeartbeatForTesting();
  });

  test('DeployTicketService baseUrl matches ServerConfigService', () async {
    await ServerConfigService().setBaseUrl('http://localhost:5180');
    final url = await DeployTicketService.getBaseUrl();
    expect(url, 'http://localhost:5180/tools/ticket-despliegue');
  });

  test(
    'Contratos JSON de creación y modificación cumplen con curl especificado',
    () {
      final ticket = DeployTicket(
        id: 'guid-123',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Freshserver',
        numeroSolicitud: 'INC-56430',
        usuarioCrea: 'EOLIVA',
        usuarioActualiza: 'EOLIVA',
        url: '//dev.azure.com/humanoseguros/SirWeb/_workitems/edit/331974',
        reglasNegocio: ['RN_1', 'RN_2'],
        paquetes: ['PCK_1'],
        funciones: ['FN_1'],
        sql: [
          DeployTicketScript(nombre: 'script22102026', contenido: 'SELECT 1;'),
        ],
        reverseSql: [
          DeployTicketScript(nombre: 'rev.yaml', contenido: 'table: TABLA'),
        ],
        objetos: ['OBJ_1'],
        triggers: ['TRG_1'],
        bloqueLogico: [
          DeployTicketScript(nombre: 'BLK_1', contenido: 'BEGIN NULL; END;'),
        ],
        database: 'DESA',
        databaseDestino: 'PROD',
      );

      final createPayload = ticket.toJsonForCreate();
      expect(createPayload['id'], isNull);
      expect(createPayload['version'], 1);
      expect(createPayload['autoriza'], 'ARTORRES');
      expect(createPayload['tipoSolicitud'], 'Freshserver');
      expect(createPayload['numeroSolicitud'], 'INC-56430');
      expect(createPayload['usuarioCrea'], 'EOLIVA');
      expect(createPayload['reglasNegocio'], 'RN_1,RN_2');
      expect(createPayload['database'], 'DESA');
      expect(createPayload['databaseDestino'], 'PROD');

      final updatePayload = ticket.toJsonForUpdate();
      expect(updatePayload.containsKey('id'), isFalse);
      expect(updatePayload['usuarioActualiza'], 'EOLIVA');
      expect(updatePayload['database'], 'DESA');
      expect(updatePayload['databaseDestino'], 'PROD');
      expect(
        updatePayload['sql'],
        equals([
          {'nombre': 'script22102026', 'contenido': 'SELECT 1;'},
        ]),
      );
      expect(
        updatePayload['bloqueLogico'],
        equals([
          {'nombre': 'BLK_1', 'contenido': 'BEGIN NULL; END;'},
        ]),
      );
    },
  );

  test(
    'DeployTicketService.search envía fechaDesde y fechaHasta solo cuando tienen valor y propaga error de rango',
    () async {
      final capturedQueries = <Map<String, String>>[];
      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          capturedQueries.add(
            Map<String, String>.from(req.url.queryParameters),
          );
          if (req.url.queryParameters['fechaDesde'] == '2026-12-10') {
            return http.Response(
              jsonEncode({
                'success': false,
                'error': 'fechaDesde no puede ser mayor que fechaHasta',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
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
        }),
      );

      await DeployTicketService.instance.search(
        fechaDesde: '2026-11-01',
        fechaHasta: '2026-11-30',
        top: 25,
        pagina: 1,
      );
      await DeployTicketService.instance.search(
        fechaDesde: '  ',
        fechaHasta: '',
        top: 25,
        pagina: 1,
      );

      expect(capturedQueries[0]['fechaDesde'], '2026-11-01');
      expect(capturedQueries[0]['fechaHasta'], '2026-11-30');
      expect(capturedQueries[1].containsKey('fechaDesde'), isFalse);
      expect(capturedQueries[1].containsKey('fechaHasta'), isFalse);

      await expectLater(
        () => DeployTicketService.instance.search(
          fechaDesde: '2026-12-10',
          fechaHasta: '2026-12-01',
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('fechaDesde no puede ser mayor que fechaHasta'),
          ),
        ),
      );
    },
  );
}

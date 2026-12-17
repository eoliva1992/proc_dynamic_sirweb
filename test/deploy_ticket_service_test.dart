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

  test(
    'DeployTicketOrderItem excluido: resolvedExecutionOrder, activeExecutionOrder y roundtrip index.txt con prefijo !',
    () {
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
        id: 't-excl-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Matriz',
        numeroSolicitud: '1800',
        usuarioCrea: 'EOLIVA',
        sql: [
          DeployTicketScript(nombre: '01_alter.sql', contenido: 'SELECT 1;'),
          DeployTicketScript(nombre: '02_opcional.sql', contenido: 'SELECT 2;'),
        ],
        reverseSql: [
          DeployTicketScript(nombre: 'datos.yaml', contenido: yamlConSplit),
        ],
        ordenEjecucion: [
          DeployTicketOrderItem(
            categoria: 'SQL',
            nombre: '01_alter.sql',
            nuOrden: 1,
          ),
          DeployTicketOrderItem(
            categoria: 'SQL',
            nombre: '02_opcional.sql',
            nuOrden: 0,
            excluido: true,
          ),
          DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 0,
            splitPart: 1,
            excluido: true,
          ),
          DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 2,
            splitPart: 2,
          ),
        ],
      );

      final resolved = ticket.resolvedExecutionOrder();
      expect(resolved.length, 4);
      expect(resolved[0].identityKey, 'SQL::01_alter');
      expect(resolved[0].excluido, isFalse);
      expect(resolved[0].nuOrden, 1);

      expect(resolved[1].identityKey, 'SQL::02_opcional');
      expect(resolved[1].excluido, isTrue);
      expect(resolved[1].nuOrden, 0);

      expect(resolved[2].identityKey, 'RSQL::datos#P1');
      expect(resolved[2].excluido, isTrue);
      expect(resolved[2].nuOrden, 0);

      expect(resolved[3].identityKey, 'RSQL::datos#P2');
      expect(resolved[3].excluido, isFalse);
      expect(resolved[3].nuOrden, 2);

      final active = ticket.activeExecutionOrder();
      expect(active.map((e) => e.identityKey).toList(), [
        'SQL::01_alter',
        'RSQL::datos#P2',
      ]);
      expect(active.map((e) => e.nuOrden).toList(), [1, 2]);

      final indexTxt = ticket.toIndexTxt();
      expect(
        indexTxt,
        contains(
          'ORDEN:SQL|01_alter,!SQL|02_opcional,!RSQL|datos.yaml#P1,RSQL|datos.yaml#P2',
        ),
      );

      final reparsed = DeployTicket.parseIndexTxt(indexTxt);
      expect(reparsed.ordenEjecucion.length, 4);
      expect(reparsed.ordenEjecucion[0].excluido, isFalse);
      expect(reparsed.ordenEjecucion[0].nuOrden, 1);
      expect(reparsed.ordenEjecucion[1].excluido, isTrue);
      expect(reparsed.ordenEjecucion[1].nuOrden, 0);
      expect(reparsed.ordenEjecucion[2].excluido, isTrue);
      expect(reparsed.ordenEjecucion[2].splitPart, 1);
      expect(reparsed.ordenEjecucion[2].nuOrden, 0);
      expect(reparsed.ordenEjecucion[3].excluido, isFalse);
      expect(reparsed.ordenEjecucion[3].splitPart, 2);
      expect(reparsed.ordenEjecucion[3].nuOrden, 2);
    },
  );

  test(
    'DeployTicketService persiste exclusiones en SharedPreferences como fallback cuando el backend omite excluido',
    () async {
      SharedPreferences.setMockInitialValues({});
      DeployTicketService.setHttpClientForTesting(
        MockClient((req) async {
          // Simula un backend antiguo que no devuelve la clave `excluido` en ordenEjecucion
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'id': 'tk-excl-fb-1',
                'version': 2,
                'autoriza': 'ARTORRES',
                'tipoSolicitud': 'Normal',
                'numeroSolicitud': '9901',
                'usuarioCrea': 'EOLIVA',
                'sql': [
                  {'nombre': '01_a.sql', 'contenido': 'SELECT 1;'},
                  {'nombre': '02_b.sql', 'contenido': 'SELECT 2;'},
                ],
                'ordenEjecucion': [
                  {'categoria': 'SQL', 'nombre': '01_a.sql', 'nuOrden': 1},
                  {'categoria': 'SQL', 'nombre': '02_b.sql', 'nuOrden': 0},
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      const toUpdate = DeployTicket(
        id: 'tk-excl-fb-1',
        version: 1,
        autoriza: 'ARTORRES',
        tipoSolicitud: 'Normal',
        numeroSolicitud: '9901',
        usuarioCrea: 'EOLIVA',
        sql: [
          DeployTicketScript(nombre: '01_a.sql', contenido: 'SELECT 1;'),
          DeployTicketScript(nombre: '02_b.sql', contenido: 'SELECT 2;'),
        ],
        ordenEjecucion: [
          DeployTicketOrderItem(
            categoria: 'SQL',
            nombre: '01_a.sql',
            nuOrden: 1,
          ),
          DeployTicketOrderItem(
            categoria: 'SQL',
            nombre: '02_b.sql',
            nuOrden: 0,
            excluido: true,
          ),
        ],
      );

      final updated = await DeployTicketService.instance.update(toUpdate);
      expect(updated.ordenEjecucion[0].excluido, isFalse);
      expect(updated.ordenEjecucion[1].excluido, isTrue);
      expect(updated.ordenEjecucion[1].nuOrden, 0);

      final fetched = await DeployTicketService.instance.getById(
        'tk-excl-fb-1',
      );
      expect(fetched.ordenEjecucion[0].excluido, isFalse);
      expect(fetched.ordenEjecucion[1].excluido, isTrue);
      expect(fetched.ordenEjecucion[1].nuOrden, 0);
    },
  );
}

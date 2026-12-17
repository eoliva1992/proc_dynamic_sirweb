import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/app_notification.dart';
import 'package:proc_dynamic_sirweb/services/notification_service.dart';

void main() {
  tearDown(() {
    NotificationService.resetForTesting();
  });

  group('NotificationService & AppNotification tests', () {
    test('AppNotification.fromJson parses standard json payload', () {
      final json = {
        'id': 'notif-123',
        'title': 'Nota compartida',
        'message': 'Juan compartió la nota "Arquitectura" contigo.',
        'kind': 'Info',
        'source': 'CompartirNota',
        'timestamp': '2026-04-14T10:00:00Z',
        'data': {
          'noteId': 'note-abc-999',
          'ownerUser': 'JUAN',
          'permission': 'Edit',
        },
      };

      final notif = AppNotification.fromJson(json);
      expect(notif.id, equals('notif-123'));
      expect(notif.title, equals('Nota compartida'));
      expect(notif.message, contains('Juan compartió'));
      expect(notif.kind, equals(AppNotificationKind.info));
      expect(notif.data?['noteId'], equals('note-abc-999'));
      expect(notif.read, isFalse);
    });

    test('AppNotification.fromJson parses REST API payload format', () {
      final json = {
        'id': 'notif-rest-456',
        'group': 'EOLIVA',
        'kind': 1,
        'source': 'ProcesoBatch',
        'message': 'Cálculo de póliza finalizado con éxito',
        'operationId': 'op-999',
        'percent': 100.0,
        'dataJson': '{"poliza": 12345}',
        'createdAt': '2026-10-11T03:55:17.679Z',
        'readAt': null,
      };

      final notif = AppNotification.fromJson(json);
      expect(notif.id, equals('notif-rest-456'));
      expect(notif.group, equals('EOLIVA'));
      expect(notif.kind, equals(AppNotificationKind.info));
      expect(notif.source, equals('ProcesoBatch'));
      expect(notif.message, equals('Cálculo de póliza finalizado con éxito'));
      expect(notif.operationId, equals('op-999'));
      expect(notif.percent, equals(100.0));
      expect(notif.data?['poliza'], equals(12345));
      expect(notif.read, isFalse);
      expect(notif.readAt, isNull);

      final readJson = Map<String, dynamic>.from(json);
      readJson['readAt'] = '2026-10-11T04:00:00.000Z';
      final readNotif = AppNotification.fromJson(readJson);
      expect(readNotif.read, isTrue);
      expect(readNotif.readAt, isNotNull);
    });

    test('NotificationPageResponse parses paginated items correctly', () {
      final pageJson = {
        'items': [
          {
            'id': 'item-1',
            'group': 'DEV',
            'kind': 2,
            'source': 'Sistema',
            'message': 'Operación completada',
            'operationId': null,
            'percent': null,
            'dataJson': null,
            'createdAt': '2026-10-11T03:55:17.679Z',
            'readAt': null,
          },
        ],
        'pagina': 1,
        'top': 50,
        'tieneSiguiente': true,
        'tienePrevio': false,
      };

      final page = NotificationPageResponse.fromJson(pageJson);
      expect(page.items.length, equals(1));
      expect(page.items.first.kind, equals(AppNotificationKind.success));
      expect(page.pagina, equals(1));
      expect(page.top, equals(50));
      expect(page.tieneSiguiente, isTrue);
      expect(page.tienePrevio, isFalse);
    });

    test(
      'NotificationService manages unread counts, markAsRead, and deleteNotification',
      () {
        final service = NotificationService.instance;
        service.clearAll();
        expect(service.unreadCount.value, equals(0));

        final n1 = AppNotification(
          id: '1',
          title: 'Aviso 1',
          message: 'Mensaje 1',
          timestamp: DateTime.now(),
        );
        final n2 = AppNotification(
          id: '2',
          title: 'Aviso 2',
          message: 'Mensaje 2',
          timestamp: DateTime.now(),
        );

        service.addNotification(n1, showToast: false);
        service.addNotification(n2, showToast: false);

        expect(service.notifications.value.length, equals(2));
        expect(service.unreadCount.value, equals(2));

        service.markAsRead('2');
        expect(service.unreadCount.value, equals(1));

        // Eliminar n1
        service.deleteNotification('1');
        expect(service.notifications.value.length, equals(1));
        expect(service.unreadCount.value, equals(0));

        service.clearAll();
        expect(service.notifications.value.isEmpty, isTrue);
      },
    );

    test(
      'eliminarTodasNotificaciones envía DELETE para usuario actual y devops-pases y actualiza estado',
      () async {
        final requests = <http.Request>[];
        final mockClient = MockClient((request) async {
          requests.add(request);
          final grupo = request.url.queryParameters['grupo'];
          final count = grupo == 'eoliva' ? 2 : 1;
          return http.Response(
            jsonEncode({
              'success': true,
              'message': '$count notificación(es) eliminada(s).',
              'data': {'cantidad': count},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        NotificationService.configureForTesting(
          httpClient: mockClient,
          baseUrlProvider: () async => 'http://localhost:5000',
          currentUser: 'EOLIVA',
        );

        final service = NotificationService.instance;
        service.addNotification(
          AppNotification(
            id: 'n1',
            group: 'EOLIVA',
            title: 'T1',
            message: 'M1',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );
        service.addNotification(
          AppNotification(
            id: 'n2',
            group: 'EOLIVA',
            title: 'T2',
            message: 'M2',
            timestamp: DateTime.now(),
            read: true,
            readAt: DateTime.now(),
          ),
          showToast: false,
        );
        service.addNotification(
          AppNotification(
            id: 'n3',
            group: NotificationService.devOpsPasesGroup,
            title: 'T3',
            message: 'M3',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );

        final result = await service.eliminarTodasNotificaciones();

        expect(result.success, isTrue);
        expect(result.cantidad, equals(3));
        expect(result.message, equals('3 notificación(es) eliminada(s).'));
        expect(service.notifications.value, isEmpty);
        expect(service.unreadCount.value, equals(0));

        expect(requests.length, equals(2));
        for (final req in requests) {
          expect(req.method, equals('DELETE'));
          expect(req.url.path, equals('/tools/notificaciones'));
          expect(req.url.queryParameters['soloLeidas'], equals('false'));
        }
        expect(
          requests.map((r) => r.url.queryParameters['grupo']).toList(),
          equals(['eoliva', NotificationService.devOpsPasesGroup]),
        );
      },
    );

    test(
      'eliminarTodasNotificaciones con soloLeidas=true conserva las no leídas',
      () async {
        final requests = <http.Request>[];
        final mockClient = MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'success': true,
              'message': '1 notificación(es) eliminada(s).',
              'data': {'cantidad': 1},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        NotificationService.configureForTesting(
          httpClient: mockClient,
          baseUrlProvider: () async => 'http://localhost:5000',
          currentUser: 'EOLIVA',
        );

        final service = NotificationService.instance;
        service.addNotification(
          AppNotification(
            id: 'unread-1',
            group: 'EOLIVA',
            title: 'No leída',
            message: 'Pendiente',
            timestamp: DateTime.now(),
            read: false,
          ),
          showToast: false,
        );
        service.addNotification(
          AppNotification(
            id: 'read-1',
            group: 'EOLIVA',
            title: 'Leída',
            message: 'Ya vista',
            timestamp: DateTime.now(),
            read: true,
            readAt: DateTime.now(),
          ),
          showToast: false,
        );

        final result = await service.eliminarTodasNotificaciones(
          grupo: 'EOLIVA',
          soloLeidas: true,
        );

        expect(result.success, isTrue);
        expect(result.cantidad, equals(1));
        expect(result.message, equals('1 notificación(es) eliminada(s).'));
        expect(
          service.notifications.value.map((n) => n.id),
          equals(['unread-1']),
        );
        expect(service.unreadCount.value, equals(1));
        expect(requests.length, equals(1));
        expect(
          requests.first.url.queryParameters['soloLeidas'],
          equals('true'),
        );
      },
    );

    test(
      'eliminarNotificacionesPorIds envía POST /tools/notificaciones/eliminar-lote agrupado por grupo',
      () async {
        final requests = <http.Request>[];
        final mockClient = MockClient((request) async {
          requests.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final ids = (body['ids'] as List).cast<String>();
          return http.Response(
            jsonEncode({
              'success': true,
              'message': '${ids.length} notificación(es) eliminada(s).',
              'data': {'cantidad': ids.length, 'solicitadas': ids.length},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        NotificationService.configureForTesting(
          httpClient: mockClient,
          baseUrlProvider: () async => 'http://localhost:5000',
          currentUser: 'EOLIVA',
        );

        final service = NotificationService.instance;
        service.addNotification(
          AppNotification(
            id: 'id-1',
            group: 'EOLIVA',
            title: 'N1',
            message: 'M1',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );
        service.addNotification(
          AppNotification(
            id: 'id-2',
            group: NotificationService.devOpsPasesGroup,
            title: 'N2',
            message: 'M2',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );
        service.addNotification(
          AppNotification(
            id: 'id-3',
            group: 'EOLIVA',
            title: 'N3',
            message: 'M3',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );

        final result = await service.eliminarNotificacionesPorIds(
          ids: ['id-1', 'id-2'],
        );

        expect(result.success, isTrue);
        expect(result.cantidad, equals(2));
        expect(result.solicitadas, equals(2));
        expect(service.notifications.value.map((n) => n.id), equals(['id-3']));
        expect(service.unreadCount.value, equals(1));

        expect(requests.length, equals(2));
        for (final req in requests) {
          expect(req.method, equals('POST'));
          expect(req.url.path, equals('/tools/notificaciones/eliminar-lote'));
          expect(req.headers['content-type'], contains('application/json'));
        }
        final bodies = requests
            .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
            .toList();
        expect(
          bodies,
          containsAll([
            {
              'grupo': 'EOLIVA',
              'ids': ['id-1'],
            },
            {
              'grupo': NotificationService.devOpsPasesGroup,
              'ids': ['id-2'],
            },
          ]),
        );
      },
    );

    test(
      'eliminarNotificacionesPorIds retorna error cuando el backend responde success=false',
      () async {
        final mockClient = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'success': false,
              'error': 'Debe proporcionar al menos un id de notificación.',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        NotificationService.configureForTesting(
          httpClient: mockClient,
          baseUrlProvider: () async => 'http://localhost:5000',
          currentUser: 'EOLIVA',
        );

        final service = NotificationService.instance;
        service.addNotification(
          AppNotification(
            id: 'id-1',
            group: 'EOLIVA',
            title: 'N1',
            message: 'M1',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );

        final result = await service.eliminarNotificacionesPorIds(
          grupo: 'EOLIVA',
          ids: ['id-1'],
        );

        expect(result.success, isFalse);
        expect(
          result.error,
          equals('Debe proporcionar al menos un id de notificación.'),
        );
        // No se eliminó localmente al fallar
        expect(service.notifications.value.length, equals(1));
      },
    );

    test(
      'fetchAllRelevantNotifications no reinyecta notificaciones eliminadas en servidor',
      () async {
        final mockClient = MockClient((request) async {
          if (request.method == 'DELETE') {
            return http.Response(
              jsonEncode({
                'success': true,
                'message': '1 notificación(es) eliminada(s).',
                'data': {'cantidad': 1},
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          // GET devuelve lista vacía desde el servidor
          return http.Response(
            jsonEncode({
              'success': true,
              'data': {
                'items': <dynamic>[],
                'pagina': 1,
                'top': 50,
                'tieneSiguiente': false,
                'tienePrevio': false,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        NotificationService.configureForTesting(
          httpClient: mockClient,
          baseUrlProvider: () async => 'http://localhost:5000',
          currentUser: 'EOLIVA',
        );

        final service = NotificationService.instance;
        service.addNotification(
          AppNotification(
            id: 'old-1',
            group: 'EOLIVA',
            title: 'Vieja',
            message: 'Mensaje',
            timestamp: DateTime.now(),
          ),
          showToast: false,
        );

        // Incluso sin borrar localmente, si el servidor ya no la tiene, al recargar desaparece
        await service.fetchAllRelevantNotifications();
        expect(service.notifications.value, isEmpty);
        expect(service.unreadCount.value, equals(0));
      },
    );
  });
}

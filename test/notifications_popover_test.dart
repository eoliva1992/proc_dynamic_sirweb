import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:proc_dynamic_sirweb/models/app_notification.dart';
import 'package:proc_dynamic_sirweb/services/notification_service.dart';
import 'package:proc_dynamic_sirweb/widgets/notifications/notifications_popover.dart';

void main() {
  tearDown(() {
    NotificationService.resetForTesting();
  });

  Widget buildTestApp() {
    return const MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: Padding(
            padding: EdgeInsets.all(16),
            child: NotificationsMenuButton(),
          ),
        ),
      ),
    );
  }

  void seedNotifications() {
    final service = NotificationService.instance;
    service.addNotification(
      AppNotification(
        id: 'n-unread',
        group: 'EOLIVA',
        title: 'Aviso pendiente',
        message: 'Mensaje no leído',
        timestamp: DateTime.now(),
        read: false,
      ),
      showToast: false,
    );
    service.addNotification(
      AppNotification(
        id: 'n-read',
        group: 'EOLIVA',
        title: 'Aviso leído',
        message: 'Mensaje ya leído',
        timestamp: DateTime.now().subtract(const Duration(minutes: 5)),
        read: true,
        readAt: DateTime.now(),
      ),
      showToast: false,
    );
  }

  testWidgets(
    'Eliminar todas solicita confirmación, invoca DELETE y vacía lista y badge',
    (tester) async {
      final requests = <http.Request>[];
      NotificationService.configureForTesting(
        currentUser: 'EOLIVA',
        baseUrlProvider: () async => 'http://localhost:5000',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'success': true,
              'message': '2 notificación(es) eliminada(s).',
              'data': {'cantidad': 1},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      seedNotifications();

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      // Abrir popover
      await tester.tap(find.byIcon(Icons.notifications_active_rounded));
      await tester.pumpAndSettle();

      expect(find.text('Aviso pendiente'), findsOneWidget);
      expect(find.text('Aviso leído'), findsOneWidget);

      // Abrir menú de eliminación masiva
      await tester.tap(find.byIcon(Icons.delete_sweep_outlined));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Eliminar todas'));
      await tester.pumpAndSettle();

      // Confirmar diálogo
      expect(find.text('Eliminar todas las notificaciones'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Eliminar todas'));
      await tester.pumpAndSettle();

      expect(requests.where((r) => r.method == 'DELETE').length, equals(2));
      expect(NotificationService.instance.notifications.value, isEmpty);
      expect(NotificationService.instance.unreadCount.value, equals(0));
      expect(find.text('No hay notificaciones'), findsOneWidget);
    },
  );

  testWidgets(
    'Eliminar solo leídas elimina únicamente las leídas tras confirmar',
    (tester) async {
      final requests = <http.Request>[];
      NotificationService.configureForTesting(
        currentUser: 'EOLIVA',
        baseUrlProvider: () async => 'http://localhost:5000',
        httpClient: MockClient((request) async {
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
        }),
      );
      seedNotifications();

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.notifications_active_rounded));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.delete_sweep_outlined));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Eliminar solo leídas'));
      await tester.pumpAndSettle();

      expect(find.text('Eliminar notificaciones leídas'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Eliminar leídas'));
      await tester.pumpAndSettle();

      expect(
        requests.every((r) => r.url.queryParameters['soloLeidas'] == 'true'),
        isTrue,
      );
      expect(
        NotificationService.instance.notifications.value.map((n) => n.id),
        equals(['n-unread']),
      );
      expect(NotificationService.instance.unreadCount.value, equals(1));
    },
  );

  testWidgets(
    'Modo selección deshabilita Eliminar seleccionadas sin ítems y envía POST al confirmar',
    (tester) async {
      final requests = <http.Request>[];
      NotificationService.configureForTesting(
        currentUser: 'EOLIVA',
        baseUrlProvider: () async => 'http://localhost:5000',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'success': true,
              'message': '1 notificación(es) eliminada(s).',
              'data': {'cantidad': 1, 'solicitadas': 1},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      seedNotifications();

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.notifications_active_rounded));
      await tester.pumpAndSettle();

      // Activar modo selección
      await tester.tap(find.byIcon(Icons.checklist_rounded));
      await tester.pumpAndSettle();

      // Botón deshabilitado cuando no hay selección
      final deleteSelectedBtnFinder = find.widgetWithText(
        TextButton,
        'Eliminar seleccionadas',
      );
      expect(deleteSelectedBtnFinder, findsOneWidget);
      final initialBtn = tester.widget<TextButton>(deleteSelectedBtnFinder);
      expect(initialBtn.onPressed, isNull);

      // Seleccionar un ítem
      await tester.tap(find.text('Aviso pendiente'));
      await tester.pumpAndSettle();

      expect(find.text('1 seleccionada(s)'), findsOneWidget);
      final enabledBtn = tester.widget<TextButton>(deleteSelectedBtnFinder);
      expect(enabledBtn.onPressed, isNotNull);

      // Pulsar Eliminar seleccionadas y confirmar
      await tester.tap(deleteSelectedBtnFinder);
      await tester.pumpAndSettle();

      expect(
        find.text('Eliminar notificaciones seleccionadas'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Eliminar (1)'));
      await tester.pumpAndSettle();

      expect(requests.length, equals(1));
      expect(requests.first.method, equals('POST'));
      expect(
        requests.first.url.path,
        equals('/tools/notificaciones/eliminar-lote'),
      );
      final body = jsonDecode(requests.first.body) as Map<String, dynamic>;
      expect(body['grupo'], equals('EOLIVA'));
      expect(body['ids'], equals(['n-unread']));

      // Lista actualizada y selección limpia
      expect(
        NotificationService.instance.notifications.value.map((n) => n.id),
        equals(['n-read']),
      );
      expect(NotificationService.instance.unreadCount.value, equals(0));
      expect(find.text('Eliminar seleccionadas'), findsNothing);
    },
  );
}

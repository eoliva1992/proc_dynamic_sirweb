import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/app_notification.dart';
import 'package:proc_dynamic_sirweb/services/notification_service.dart';

void main() {
  group('AppNotification AzureDevOps & Auth parsing', () {
    test('parsea kind AzureDevOps y extrae workItemId/ticketDespliegueId', () {
      final notif = AppNotification.fromJson({
        'id': 'n-1',
        'group': 'devops-pases',
        'title': 'Work Item actualizado',
        'message': 'El Work Item #339737 cambió a Hecho',
        'kind': 'AzureDevOps',
        'data': {'workItemId': 339737, 'ticketDespliegueId': 'tk-99'},
        'createdAt': '2026-12-05T10:00:00Z',
      });

      expect(notif.kind, AppNotificationKind.azureDevOps);
      expect(notif.group, 'devops-pases');
      expect(NotificationService.extractWorkItemId(notif), 339737);
      expect(NotificationService.extractTicketId(notif), 'tk-99');
    });

    test('parsea kind Auth correctamente', () {
      final notif = AppNotification.fromJson({
        'id': 'n-2',
        'group': 'eoliva',
        'title': 'Credencial expirada',
        'message': 'Renueva tu PAT o token Entra ID de Azure DevOps',
        'kind': 'Auth',
      });

      expect(notif.kind, AppNotificationKind.auth);
      expect(notif.group, 'eoliva');
      expect(
        NotificationService.isAuthConfigurationNotification(notif),
        isTrue,
      );
    });

    test(
      'detecta notificación de configuración/credencial DevOps aunque kind sea warning',
      () {
        final notif = AppNotification.fromJson({
          'id': 'n-3',
          'group': 'eoliva',
          'title': 'Azure DevOps',
          'message': 'Credencial no configurada o token expirado (401)',
          'kind': 'Warning',
        });

        expect(notif.kind, AppNotificationKind.warning);
        expect(
          NotificationService.isAuthConfigurationNotification(notif),
          isTrue,
        );
      },
    );
  });
}

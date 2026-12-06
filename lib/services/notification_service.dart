import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:signalr_netcore/signalr_client.dart';
import '../models/app_notification.dart';
import '../widgets/app_toast.dart';
import 'app_log.dart';
import 'azure_devops_auth_service.dart';
import 'server_config_service.dart';

/// Servicio centralizado de notificaciones.
///
/// Gestiona la persistencia e historial vía endpoints REST (`/tools/notificaciones`),
/// y mantiene la recepción en tiempo real vía SignalR (`/hubs/notifications`).
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  static const String hubPath = '/hubs/notifications';
  static const String apiBasePath = '/tools/notificaciones';
  static const String devOpsPasesGroup = 'devops-pases';

  // Shared http client
  static final http.Client _httpClient = http.Client();

  HubConnection? _hub;
  String? _currentUser;
  bool _started = false;

  /// Lista observable de notificaciones recibidas (más recientes primero).
  final ValueNotifier<List<AppNotification>> notifications =
      ValueNotifier<List<AppNotification>>([]);

  /// Conteo de notificaciones no leídas.
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);

  /// Estado de carga para sincronización REST
  final ValueNotifier<bool> isLoading = ValueNotifier<bool>(false);

  /// Información de la última página obtenida
  NotificationPageResponse? lastPage;

  /// Stream broadcast de eventos en tiempo real `kind === "AzureDevOps"`
  /// para refrescar automáticamente vistas de pases y Work Items.
  final StreamController<AppNotification> azureDevOpsEventsController =
      StreamController<AppNotification>.broadcast();

  /// Callback opcional para abrir notas desde un toast o popover
  void Function(String noteId)? onOpenNoteRequested;

  /// Callback opcional cuando llega una notificación `kind === "Auth"` solicitando
  /// renovar sesión o PAT de Azure DevOps.
  void Function(AppNotification notif)? onAuthRenewalRequested;

  /// Callback opcional para abrir/enfocar un Work Item de Azure DevOps.
  void Function(int workItemId, String? ticketDespliegueId)?
  onOpenAzureDevOpsWorkItemRequested;

  String? get currentUser => _currentUser;

  static String _normalizeGroupUser(String user) =>
      AzureDevOpsAuthService.normalizeUser(user);

  /// Inicia el servicio y conecta al hub con el usuario dado.
  Future<void> start({required String user}) async {
    final normalized = _normalizeGroupUser(user);
    if (normalized.isEmpty) return;
    _currentUser = normalized;

    // Cargar historial persistido del usuario y del grupo general devops-pases
    unawaited(fetchAllRelevantNotifications());

    if (_started && _hub?.state == HubConnectionState.Connected) {
      // Re-suscribir si cambió el usuario
      unawaited(_subscribeGroups());
      return;
    }
    _started = true;
    await _connectHub();
  }

  /// Actualiza el usuario activo (por ejemplo si cambia en el diálogo de usuario).
  void updateUser(String user) {
    final normalized = _normalizeGroupUser(user);
    if (normalized.isEmpty || normalized == _currentUser) return;
    _currentUser = normalized;
    notifications.value = [];
    _updateUnreadCount();
    unawaited(fetchAllRelevantNotifications());
    if (_hub?.state == HubConnectionState.Connected) {
      unawaited(_subscribeGroups());
    }
  }

  Future<void> _connectHub() async {
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final hub = HubConnectionBuilder()
          .withUrl('$baseUrl$hubPath')
          .withAutomaticReconnect()
          .build();

      hub.onclose(({Exception? error}) {
        AppLog.instance.warning(
          'SignalR Notificaciones cerrado: ${error?.toString() ?? "normal"}',
        );
      });

      hub.onreconnected(({String? connectionId}) {
        AppLog.instance.info(
          'SignalR Notificaciones reconectado ($connectionId)',
        );
        unawaited(_subscribeGroups());
      });

      // Escuchar eventos entrantes
      hub.on('notify', _handleIncomingNotification);
      hub.on('notification', _handleIncomingNotification);
      hub.on('Notify', _handleIncomingNotification);

      await hub.start();
      _hub = hub;
      AppLog.instance.info('SignalR Notificaciones conectado con éxito');
      await _subscribeGroups();
    } catch (e) {
      AppLog.instance.warning(
        'No se pudo conectar a SignalR Notificaciones ($hubPath): $e',
      );
    }
  }

  Future<void> _subscribeGroups() async {
    if (_hub == null || _hub!.state != HubConnectionState.Connected) return;

    final groups = <String>[
      if (_currentUser != null && _currentUser!.isNotEmpty) _currentUser!,
      devOpsPasesGroup,
    ];

    for (final group in groups) {
      try {
        await _hub!.invoke('Subscribe', args: <Object>[group]);
        AppLog.instance.info('Suscrito a notificaciones para grupo: $group');
      } catch (e) {
        // Si el hub no tiene método Subscribe explícito, ignora silenciosamente
        AppLog.instance.info(
          'Invocación Subscribe omitida o fallida para $group: $e',
        );
      }
    }
  }

  void _handleIncomingNotification(List<dynamic>? arguments) {
    if (arguments == null || arguments.isEmpty) return;
    final first = arguments.first;

    AppNotification? notification;
    if (first is Map<String, dynamic>) {
      notification = AppNotification.fromJson(first);
    } else if (first is Map) {
      notification = AppNotification.fromJson(Map<String, dynamic>.from(first));
    } else if (first is String) {
      try {
        final decoded = jsonDecode(first);
        if (decoded is Map<String, dynamic>) {
          notification = AppNotification.fromJson(decoded);
        } else if (decoded is Map) {
          notification = AppNotification.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      } catch (_) {
        notification = AppNotification(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          title: 'Notificación',
          message: first,
          timestamp: DateTime.now(),
        );
      }
    }

    if (notification != null) {
      addNotification(notification);
    }
  }

  /// Añade una notificación al listado y muestra el toast interactivo.
  void addNotification(AppNotification notif, {bool showToast = true}) {
    final current = List<AppNotification>.from(notifications.value);
    final idx = current.indexWhere((n) => n.id == notif.id);
    if (idx >= 0) {
      current[idx] = notif;
    } else {
      current.insert(0, notif);
    }
    notifications.value = current;
    _updateUnreadCount();

    if (notif.kind == AppNotificationKind.azureDevOps) {
      azureDevOpsEventsController.add(notif);
    }

    if (isAuthConfigurationNotification(notif)) {
      AzureDevOpsAuthService.instance.markAuthExpired(
        notif.message.isNotEmpty ? notif.message : notif.title,
      );
      onAuthRenewalRequested?.call(notif);
    }

    if (showToast) {
      _showInteractiveToast(notif);
    }
  }

  /// Determina si la notificación requiere configurar o renovar credenciales
  /// de Azure DevOps (ya sea por `kind == Auth` o por contenido/source/data).
  static bool isAuthConfigurationNotification(AppNotification notif) {
    if (notif.kind == AppNotificationKind.auth) return true;

    final data = notif.data;
    if (data != null) {
      final rawKind = data['kind']?.toString().toLowerCase() ?? '';
      final rawAction = data['action']?.toString().toLowerCase() ?? '';
      final rawType = data['type']?.toString().toLowerCase() ?? '';
      if (rawKind == 'auth' ||
          rawAction.contains('auth') ||
          rawAction.contains('renew') ||
          rawType.contains('auth') ||
          data['requiresAuth'] == true ||
          data['requiereAutenticacion'] == true) {
        return true;
      }
    }

    final text = '${notif.title} ${notif.message} ${notif.source ?? ''}'
        .toLowerCase();
    // Un 404 / TF401232 significa que el Work Item no existe, no un fallo de auth.
    if (text.contains('http 404') ||
        text.contains('tf401232') ||
        text.contains('does not exist')) {
      return false;
    }
    final mentionsDevOps =
        notif.kind == AppNotificationKind.azureDevOps ||
        text.contains('azure devops') ||
        text.contains('devops') ||
        text.contains('x-azdo-') ||
        text.contains('pat');
    final mentionsAuthIssue =
        text.contains('credencial') ||
        text.contains('token') ||
        text.contains('expir') ||
        text.contains('vencid') ||
        RegExp(r'\b(401|403)\b').hasMatch(text) ||
        text.contains('no configurad') ||
        text.contains('autenticaci');
    return mentionsDevOps && mentionsAuthIssue;
  }

  static int? extractWorkItemId(AppNotification notif) {
    final data = notif.data;
    if (data == null) return null;
    for (final key in const ['workItemId', 'WorkItemId', 'id']) {
      final raw = data[key];
      if (raw is int) return raw;
      if (raw is num) return raw.toInt();
      if (raw is String) {
        final parsed = int.tryParse(raw.trim());
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  static String? extractTicketId(AppNotification notif) {
    final data = notif.data;
    if (data == null) return null;
    for (final key in const [
      'ticketDespliegueId',
      'TicketDespliegueId',
      'ticketId',
    ]) {
      final raw = data[key]?.toString().trim();
      if (raw != null && raw.isNotEmpty) return raw;
    }
    return null;
  }

  void _showInteractiveToast(AppNotification notif) {
    final noteId = notif.data?['noteId']?.toString();
    final hasNoteAction =
        noteId != null && noteId.isNotEmpty && onOpenNoteRequested != null;
    final body = notif.message.isNotEmpty ? notif.message : notif.title;

    if (isAuthConfigurationNotification(notif)) {
      AppToast.warningWithAction(
        body,
        actionLabel: 'Configurar credencial',
        onAction: () {
          markAsRead(notif.id, grupo: notif.group);
          onAuthRenewalRequested?.call(notif);
        },
      );
      return;
    }

    if (notif.kind == AppNotificationKind.azureDevOps) {
      final wiId = extractWorkItemId(notif);
      final ticketId = extractTicketId(notif);
      if (wiId != null && onOpenAzureDevOpsWorkItemRequested != null) {
        AppToast.infoWithAction(
          body,
          actionLabel: 'Ver #$wiId →',
          onAction: () {
            markAsRead(notif.id, grupo: notif.group);
            onOpenAzureDevOpsWorkItemRequested?.call(wiId, ticketId);
          },
        );
      } else {
        AppToast.info(body);
      }
      return;
    }

    if (hasNoteAction) {
      AppToast.infoWithAction(
        body,
        actionLabel: 'Ver Nota →',
        onAction: () {
          markAsRead(notif.id, grupo: notif.group);
          onOpenNoteRequested?.call(noteId);
        },
      );
    } else {
      switch (notif.kind) {
        case AppNotificationKind.success:
          AppToast.success(body);
          break;
        case AppNotificationKind.warning:
          AppToast.warning(body);
          break;
        case AppNotificationKind.error:
          AppToast.error(body);
          break;
        case AppNotificationKind.info:
        case AppNotificationKind.azureDevOps:
        case AppNotificationKind.auth:
          AppToast.info(body);
          break;
      }
    }
  }

  // ==========================================
  // Métodos REST para persistencia y sincronización
  // ==========================================

  /// Consulta y fusiona el historial de notificaciones del usuario actual
  /// y del grupo general `devops-pases`.
  Future<void> fetchAllRelevantNotifications({
    int top = 50,
    bool soloNoLeidas = false,
  }) async {
    final groups = <String>[
      if (_currentUser != null && _currentUser!.isNotEmpty) _currentUser!,
      devOpsPasesGroup,
    ];
    if (groups.isEmpty) return;

    isLoading.value = true;
    try {
      final results = await Future.wait(
        groups.map(
          (g) => _fetchNotificationsRaw(
            grupo: g,
            top: top,
            pagina: 1,
            soloNoLeidas: soloNoLeidas,
          ),
        ),
      );

      final byId = <String, AppNotification>{};
      for (final page in results) {
        if (page == null) continue;
        lastPage = page;
        for (final item in page.items) {
          byId[item.id] = item;
        }
      }

      // Conservar posibles notificaciones en vivo recientes no presentes aún
      for (final existing in notifications.value) {
        byId.putIfAbsent(existing.id, () => existing);
      }

      final merged = byId.values.toList()
        ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
      notifications.value = merged;
      _updateUnreadCount();
    } finally {
      isLoading.value = false;
    }
  }

  Future<NotificationPageResponse?> _fetchNotificationsRaw({
    required String grupo,
    int top = 50,
    int pagina = 1,
    bool soloNoLeidas = false,
  }) async {
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final uri = Uri.parse('$baseUrl$apiBasePath').replace(
        queryParameters: {
          'grupo': grupo,
          'soloNoLeidas': soloNoLeidas.toString(),
          'top': top.toString(),
          'pagina': pagina.toString(),
        },
      );

      final response = await _httpClient.get(uri);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic> &&
            decoded['data'] is Map<String, dynamic>) {
          return NotificationPageResponse.fromJson(
            decoded['data'] as Map<String, dynamic>,
          );
        }
      } else {
        AppLog.instance.warning(
          'Error HTTP ${response.statusCode} al consultar notificaciones ($grupo): ${response.body}',
        );
      }
    } catch (e) {
      AppLog.instance.warning(
        'Excepción al consultar notificaciones REST ($grupo): $e',
      );
    }
    return null;
  }

  /// Consulta el listado paginado de notificaciones desde el backend REST.
  /// Si [append] es true, añade los items al final sin resetear los existentes.
  Future<NotificationPageResponse?> fetchNotifications({
    int top = 50,
    int pagina = 1,
    bool soloNoLeidas = false,
    String? grupo,
    bool append = false,
  }) async {
    final effectiveGrupo = grupo ?? _currentUser ?? '';
    isLoading.value = true;
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final uri = Uri.parse('$baseUrl$apiBasePath').replace(
        queryParameters: {
          'grupo': effectiveGrupo,
          'soloNoLeidas': soloNoLeidas.toString(),
          'top': top.toString(),
          'pagina': pagina.toString(),
        },
      );

      final response = await _httpClient.get(uri);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic> &&
            decoded['data'] is Map<String, dynamic>) {
          final page = NotificationPageResponse.fromJson(
            decoded['data'] as Map<String, dynamic>,
          );
          lastPage = page;

          if (append) {
            // Unir sin duplicar IDs
            final existingIds = notifications.value.map((e) => e.id).toSet();
            final merged = List<AppNotification>.from(notifications.value);
            for (final item in page.items) {
              if (!existingIds.contains(item.id)) {
                merged.add(item);
                existingIds.add(item.id);
              }
            }
            notifications.value = merged;
          } else {
            // Reemplazo o merge conservando posibles notificaciones en vivo que no están en el backend aún
            final serverIds = page.items.map((e) => e.id).toSet();
            final localOnly = notifications.value
                .where((n) => !serverIds.contains(n.id))
                .toList();
            notifications.value = [...localOnly, ...page.items];
          }
          _updateUnreadCount();
          return page;
        }
      } else {
        AppLog.instance.warning(
          'Error HTTP ${response.statusCode} al consultar notificaciones: ${response.body}',
        );
      }
    } catch (e) {
      AppLog.instance.warning('Excepción al consultar notificaciones REST: $e');
    } finally {
      isLoading.value = false;
    }
    return null;
  }

  /// Consulta el detalle de una notificación por ID vía REST.
  Future<AppNotification?> fetchNotificationById(
    String id, {
    String? grupo,
  }) async {
    final effectiveGrupo = grupo ?? _currentUser ?? '';
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final uri = Uri.parse(
        '$baseUrl$apiBasePath/$id',
      ).replace(queryParameters: {'grupo': effectiveGrupo});

      final response = await _httpClient.get(uri);
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic> &&
            decoded['data'] is Map<String, dynamic>) {
          return AppNotification.fromJson(
            decoded['data'] as Map<String, dynamic>,
          );
        }
      }
    } catch (e) {
      AppLog.instance.warning('Error al consultar notificación $id: $e');
    }
    return null;
  }

  /// Marca una notificación como leída tanto localmente como en el backend.
  Future<void> markAsRead(String id, {String? grupo}) async {
    // Actualización optimista local
    final current = notifications.value;
    final updated = current.map((n) {
      if (n.id == id) {
        return n.copyWith(read: true, readAt: DateTime.now());
      }
      return n;
    }).toList();
    notifications.value = updated;
    _updateUnreadCount();

    // Sincronización REST
    final effectiveGrupo = grupo ?? _currentUser ?? '';
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final uri = Uri.parse(
        '$baseUrl$apiBasePath/$id/marcar-leida',
      ).replace(queryParameters: {'grupo': effectiveGrupo});
      final response = await _httpClient.post(uri);
      if (response.statusCode != 200) {
        AppLog.instance.warning(
          'Respuesta no exitosa al marcar como leída $id: ${response.statusCode}',
        );
      }
    } catch (e) {
      AppLog.instance.warning(
        'Fallo al marcar notificación como leída en backend: $e',
      );
    }
  }

  /// Marca todas las notificaciones como leídas tanto localmente como en el backend.
  Future<void> markAllAsRead({String? grupo}) async {
    // Actualización optimista local
    final current = notifications.value;
    final now = DateTime.now();
    final updated = current.map((n) {
      if (grupo != null &&
          grupo.isNotEmpty &&
          n.group != null &&
          n.group != grupo) {
        return n;
      }
      return n.copyWith(read: true, readAt: now);
    }).toList();
    notifications.value = updated;
    _updateUnreadCount();

    // Sincronización REST
    final groupsToMark = (grupo != null && grupo.trim().isNotEmpty)
        ? <String>[grupo.trim()]
        : <String>[
            if (_currentUser != null && _currentUser!.isNotEmpty) _currentUser!,
            devOpsPasesGroup,
          ];
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      for (final g in groupsToMark) {
        final uri = Uri.parse(
          '$baseUrl$apiBasePath/marcar-todas-leidas',
        ).replace(queryParameters: {'grupo': g});
        final response = await _httpClient.post(uri);
        if (response.statusCode != 200) {
          AppLog.instance.warning(
            'Respuesta no exitosa al marcar todas leídas ($g): ${response.statusCode}',
          );
        }
      }
    } catch (e) {
      AppLog.instance.warning(
        'Fallo al marcar todas como leídas en backend: $e',
      );
    }
  }

  /// Elimina una notificación por ID tanto localmente como en el backend.
  Future<bool> deleteNotification(String id, {String? grupo}) async {
    // Actualización optimista local
    final previous = notifications.value;
    notifications.value = previous.where((n) => n.id != id).toList();
    _updateUnreadCount();

    // Sincronización REST
    final effectiveGrupo = grupo ?? _currentUser ?? '';
    try {
      final baseUrl = await ServerConfigService().getBaseUrl();
      final uri = Uri.parse(
        '$baseUrl$apiBasePath/$id',
      ).replace(queryParameters: {'grupo': effectiveGrupo});
      final response = await _httpClient.delete(uri);
      if (response.statusCode == 200) {
        return true;
      } else {
        AppLog.instance.warning(
          'Respuesta no exitosa al eliminar notificación $id: ${response.statusCode}',
        );
        // Rollback opcional si fuera necesario
        return false;
      }
    } catch (e) {
      AppLog.instance.warning('Fallo al eliminar notificación en backend: $e');
      return false;
    }
  }

  /// Limpia todo el historial de notificaciones en memoria.
  void clearAll() {
    notifications.value = [];
    _updateUnreadCount();
  }

  void _updateUnreadCount() {
    unreadCount.value = notifications.value.where((n) => !n.read).length;
  }
}

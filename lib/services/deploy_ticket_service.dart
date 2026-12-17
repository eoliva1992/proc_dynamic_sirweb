import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/deploy_ticket.dart';
import 'app_log.dart';
import 'server_config_service.dart';
import 'sirweb_service.dart';

/// Respuesta paginada de tickets de despliegue.
typedef DeployTicketPage = ({
  List<DeployTicket> items,
  int pagina,
  int top,
  bool tieneSiguiente,
  bool tienePrevio,
});

/// Servicio cliente para el CRUD de Tickets de Despliegue / Fichas de Pase.
///
/// Endpoints:
///  - GET    /tools/ticket-despliegue?...
///  - GET    /tools/ticket-despliegue/{id}
///  - POST   /tools/ticket-despliegue
///  - PUT    /tools/ticket-despliegue/{id}
///  - DELETE /tools/ticket-despliegue/{id}
class DeployTicketService {
  DeployTicketService._();

  static final instance = DeployTicketService._();

  static final http.Client _defaultClient = http.Client();
  static http.Client? _overrideClient;
  static http.Client get _client => _overrideClient ?? _defaultClient;
  static Duration requestTimeout = const Duration(seconds: 20);

  /// Permite inyectar un cliente HTTP en pruebas unitarias / de widgets.
  static void setHttpClientForTesting(http.Client? client) {
    _overrideClient = client;
  }

  /// Usuario del sistema (fallback Windows)
  static String currentUser = (Platform.environment['USERNAME'] ?? '')
      .toUpperCase();

  static const String _prefKeyExcludedOrderPrefix =
      'deploy_ticket_excluded_order_keys_';

  static bool _rawOrderHasExcludedField(dynamic rawOrder) {
    if (rawOrder is! List) return false;
    for (final entry in rawOrder) {
      if (entry is Map &&
          (entry.containsKey('excluido') ||
              entry.containsKey('excluded') ||
              entry.containsKey('isExcluded') ||
              entry.containsKey('is_excluded'))) {
        return true;
      }
    }
    return false;
  }

  static Future<void> _saveExcludedFallback(
    String ticketId,
    List<DeployTicketOrderItem> orden,
  ) async {
    final cleanId = ticketId.trim();
    if (cleanId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final key = '$_prefKeyExcludedOrderPrefix$cleanId';
      final excludedKeys = orden
          .where((e) => e.excluido)
          .map((e) => e.identityKey)
          .toSet()
          .toList();
      if (excludedKeys.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setStringList(key, excludedKeys);
      }
    } catch (_) {}
  }

  static Future<DeployTicket> _hydrateExcludedFallback(
    DeployTicket ticket,
    Map<String, dynamic> rawData,
  ) async {
    final cleanId = ticket.id.trim();
    if (cleanId.isEmpty) return ticket;
    final rawOrder = rawData['ordenEjecucion'] ?? rawData['orden_ejecucion'];
    if (_rawOrderHasExcludedField(rawOrder)) {
      // El backend persiste explícitamente `excluido`: sincronizar cache local.
      await _saveExcludedFallback(cleanId, ticket.ordenEjecucion);
      return ticket;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final excludedList = prefs.getStringList(
        '$_prefKeyExcludedOrderPrefix$cleanId',
      );
      if (excludedList == null || excludedList.isEmpty) return ticket;
      final excludedSet = excludedList.toSet();
      final baseOrder = ticket.resolvedExecutionOrder();
      var changed = false;
      var nextOrder = 1;
      final merged = <DeployTicketOrderItem>[];
      for (final item in baseOrder) {
        final isExcluded = excludedSet.contains(item.identityKey);
        if (isExcluded) changed = true;
        merged.add(
          item.copyWith(
            excluido: isExcluded,
            nuOrden: isExcluded ? 0 : nextOrder++,
          ),
        );
      }
      if (!changed) return ticket;
      return ticket.copyWith(ordenEjecucion: merged);
    } catch (_) {
      return ticket;
    }
  }

  static Future<void> _clearExcludedFallback(String ticketId) async {
    final cleanId = ticketId.trim();
    if (cleanId.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_prefKeyExcludedOrderPrefix$cleanId');
    } catch (_) {}
  }

  /// Obtiene la URL base para tickets de despliegue
  static Future<String> getBaseUrl() async {
    final base = await ServerConfigService().getBaseUrl();
    return '$base/tools/ticket-despliegue';
  }

  /// Consulta paginada con filtros opcionales
  Future<DeployTicketPage> search({
    String? tipoSolicitud,
    String? numeroSolicitud,
    String? autoriza,
    String? usuarioCrea,
    String? database,
    String? databaseDestino,
    String? fechaDesde,
    String? fechaHasta,
    int top = 50,
    int pagina = 1,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{
        'top': top.toString(),
        'pagina': pagina.toString(),
      };

      if (tipoSolicitud != null && tipoSolicitud.trim().isNotEmpty) {
        params['tipoSolicitud'] = tipoSolicitud.trim();
      }
      if (numeroSolicitud != null && numeroSolicitud.trim().isNotEmpty) {
        params['numeroSolicitud'] = numeroSolicitud.trim();
      }
      if (autoriza != null && autoriza.trim().isNotEmpty) {
        params['autoriza'] = autoriza.trim();
      }
      if (usuarioCrea != null && usuarioCrea.trim().isNotEmpty) {
        params['usuarioCrea'] = usuarioCrea.trim();
      }
      if (database != null && database.trim().isNotEmpty) {
        params['database'] = database.trim();
      }
      if (databaseDestino != null && databaseDestino.trim().isNotEmpty) {
        params['databaseDestino'] = databaseDestino.trim();
      }
      if (fechaDesde != null && fechaDesde.trim().isNotEmpty) {
        params['fechaDesde'] = fechaDesde.trim();
      }
      if (fechaHasta != null && fechaHasta.trim().isNotEmpty) {
        params['fechaHasta'] = fechaHasta.trim();
      }

      final uri = Uri.parse(base).replace(queryParameters: params);
      final response = await _client
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(requestTimeout);

      if (response.statusCode != 200) {
        throw Exception(
          'Error al consultar tickets (${response.statusCode}): ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false) {
        throw Exception(
          (decoded['error'] ??
                  decoded['message'] ??
                  'Error al consultar tickets')
              .toString(),
        );
      }
      final data = decoded['data'] as Map<String, dynamic>? ?? {};
      final rawItems = data['items'] as List<dynamic>? ?? [];

      final items = <DeployTicket>[];
      for (final raw in rawItems.whereType<Map<String, dynamic>>()) {
        final parsed = DeployTicket.fromJson(raw);
        items.add(await _hydrateExcludedFallback(parsed, raw));
      }

      final page = data['pagina'] is int ? data['pagina'] as int : pagina;
      final topVal = data['top'] is int ? data['top'] as int : top;
      final hasNext = data['tieneSiguiente'] == true;
      final hasPrev = data['tienePrevio'] == true;

      return (
        items: items,
        pagina: page,
        top: topVal,
        tieneSiguiente: hasNext,
        tienePrevio: hasPrev,
      );
    }, contexto: 'consulta de tickets de despliegue');
  }

  /// Obtiene un ticket específico por su ID
  Future<DeployTicket> getById(String id) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/$id');
      final response = await _client
          .get(uri, headers: {'Accept': 'application/json'})
          .timeout(requestTimeout);

      if (response.statusCode != 200) {
        throw Exception(
          'Error al obtener ticket ($id): ${response.statusCode} ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false || decoded['error'] != null) {
        final err =
            decoded['error'] ?? decoded['message'] ?? 'Error al obtener ticket';
        throw Exception(err.toString());
      }

      final data = decoded['data'] as Map<String, dynamic>?;
      if (data == null) {
        throw Exception('No se encontraron datos para el ticket $id');
      }

      final parsed = DeployTicket.fromJson(data);
      return _hydrateExcludedFallback(parsed, data);
    }, contexto: 'obtener ticket $id');
  }

  /// Registra un nuevo ticket de despliegue
  Future<DeployTicket> create(DeployTicket ticket) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse(base);
      final bodyJson = jsonEncode(ticket.toJsonForCreate());

      final response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: bodyJson,
          )
          .timeout(requestTimeout);

      if (response.statusCode != 200 && response.statusCode != 201) {
        throw Exception(
          'Error al crear ticket (${response.statusCode}): ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false || decoded['error'] != null) {
        final err =
            decoded['error'] ?? decoded['message'] ?? 'Error al crear ticket';
        throw Exception(err.toString());
      }

      final data = decoded['data'] as Map<String, dynamic>?;
      if (data == null) {
        throw Exception('La respuesta del servidor no incluyó datos creados');
      }

      final created = DeployTicket.fromJson(data);
      await _saveExcludedFallback(created.id, ticket.resolvedExecutionOrder());
      final hydrated = await _hydrateExcludedFallback(created, data);
      AppLog.instance.info(
        'Ticket creado: ${hydrated.numeroSolicitud} (${hydrated.id})',
        source: 'DeployTicket',
      );
      return hydrated;
    }, contexto: 'crear ticket de despliegue');
  }

  /// Modifica un ticket de despliegue existente
  Future<DeployTicket> update(DeployTicket ticket) async {
    if (ticket.id.isEmpty) {
      throw ArgumentError('No se puede actualizar un ticket sin ID');
    }

    final effectiveUser = (ticket.usuarioActualiza?.trim().isNotEmpty ?? false)
        ? ticket.usuarioActualiza!.trim()
        : currentUser;
    final payloadTicket = ticket.copyWith(usuarioActualiza: effectiveUser);

    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/${payloadTicket.id}');
      final bodyJson = jsonEncode(payloadTicket.toJsonForUpdate());

      final response = await _client
          .put(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
            },
            body: bodyJson,
          )
          .timeout(requestTimeout);

      if (response.statusCode != 200) {
        throw Exception(
          'Error al actualizar ticket (${response.statusCode}): ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false || decoded['error'] != null) {
        final err =
            decoded['error'] ??
            decoded['message'] ??
            'Error al actualizar ticket';
        throw Exception(err.toString());
      }

      final data = decoded['data'] as Map<String, dynamic>?;
      if (data == null) {
        throw Exception(
          'La respuesta del servidor no incluyó datos actualizados',
        );
      }

      final updated = DeployTicket.fromJson(data);
      await _saveExcludedFallback(
        updated.id,
        payloadTicket.resolvedExecutionOrder(),
      );
      final hydrated = await _hydrateExcludedFallback(updated, data);
      AppLog.instance.info(
        'Ticket actualizado: ${hydrated.numeroSolicitud} (${hydrated.id})',
        source: 'DeployTicket',
      );
      return hydrated;
    }, contexto: 'actualizar ticket de despliegue');
  }

  /// Guarda un ticket (decide automáticamente entre create y update)
  Future<DeployTicket> save(DeployTicket ticket) async {
    if (ticket.isPersisted) {
      return update(ticket);
    } else {
      return create(ticket);
    }
  }

  /// Elimina un ticket por ID
  Future<bool> delete(String id) async {
    if (id.isEmpty) return false;

    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/$id');

      final response = await _client
          .delete(uri, headers: {'Accept': 'application/json'})
          .timeout(requestTimeout);

      if (response.statusCode != 200 && response.statusCode != 204) {
        throw Exception(
          'Error al eliminar ticket ($id): ${response.statusCode} ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>?;
      if (decoded != null && decoded['success'] == false) {
        final err =
            decoded['error'] ??
            decoded['message'] ??
            'Error al eliminar ticket';
        throw Exception(err.toString());
      }

      await _clearExcludedFallback(id);
      AppLog.instance.info('Ticket eliminado: $id', source: 'DeployTicket');
      return true;
    }, contexto: 'eliminar ticket de despliegue');
  }

  /// Asocia una nota existente al ticket de despliegue
  Future<DeployTicket> asociarNota(
    String ticketId,
    String noteId, {
    String? usuarioActualiza,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final user = (usuarioActualiza?.trim().isNotEmpty ?? false)
          ? usuarioActualiza!.trim()
          : currentUser;
      final uri = Uri.parse(
        '$base/$ticketId/notas/$noteId',
      ).replace(queryParameters: {'usuarioActualiza': user});

      final response = await _client
          .post(uri, headers: {'Accept': 'application/json'})
          .timeout(requestTimeout);

      if (response.statusCode != 200) {
        throw Exception(
          'Error al asociar nota ($noteId) al ticket ($ticketId): ${response.statusCode} ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false || decoded['error'] != null) {
        final err =
            decoded['error'] ?? decoded['message'] ?? 'Error al asociar nota';
        throw Exception(err.toString());
      }

      final data = decoded['data'] as Map<String, dynamic>? ?? {};
      return DeployTicket.fromJson(data);
    }, contexto: 'asociar nota a ticket de despliegue');
  }

  /// Desasocia una nota del ticket de despliegue
  Future<DeployTicket> desasociarNota(
    String ticketId,
    String noteId, {
    String? usuarioActualiza,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final user = (usuarioActualiza?.trim().isNotEmpty ?? false)
          ? usuarioActualiza!.trim()
          : currentUser;
      final uri = Uri.parse(
        '$base/$ticketId/notas/$noteId',
      ).replace(queryParameters: {'usuarioActualiza': user});

      final response = await _client
          .delete(uri, headers: {'Accept': 'application/json'})
          .timeout(requestTimeout);

      if (response.statusCode != 200) {
        throw Exception(
          'Error al desasociar nota ($noteId) del ticket ($ticketId): ${response.statusCode} ${response.body}',
        );
      }

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['success'] == false || decoded['error'] != null) {
        final err =
            decoded['error'] ??
            decoded['message'] ??
            'Error al desasociar nota';
        throw Exception(err.toString());
      }

      final data = decoded['data'] as Map<String, dynamic>? ?? {};
      return DeployTicket.fromJson(data);
    }, contexto: 'desasociar nota de ticket de despliegue');
  }
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/azure_devops_models.dart';
import 'azure_devops_auth_service.dart';
import 'server_config_service.dart';
import 'sirweb_service.dart';

/// Compatibility accessor for identity rows returned by [AzureDevOpsService.searchIdentities].
extension AzureDevOpsIdentityRow on Map<String, String?> {
  String get id => this['id'] ?? '';
}

/// Cliente REST para la integración de Azure DevOps vía MCPSirweb.
///
/// Todos los endpoints retornan el contrato universal `ToolResult`:
/// `{ "success": true, "message": "...", "data": { ... } }`
/// o `{ "success": false, "error": "..." }`.
class AzureDevOpsService {
  AzureDevOpsService._();

  static final AzureDevOpsService instance = AzureDevOpsService._();

  static const String apiBasePath = '/tools/azure-devops';

  static final http.Client _defaultClient = http.Client();
  static http.Client? _overrideClient;
  static http.Client get _client => _overrideClient ?? _defaultClient;

  /// Caché en memoria de metadatos por `workItemType` (normalizado en minúsculas).
  final Map<String, AzureDevOpsWorkItemTypeMetadata> _metadataByTypeCache = {};

  /// Caché en memoria de metadatos segmentada por `(project, workItemType)`.
  final Map<String, AzureDevOpsWorkItemTypeMetadata>
  _metadataByProjectAndTypeCache = {};
  final Set<String> _inFlightTypePrefetches = {};
  final Map<String, Future<AzureDevOpsWorkItemTypeMetadata>>
  _inFlightMetadataRequests = {};

  /// Caché en memoria del listado real de estados por combinación normalizada de `workItemTypes`.
  final Map<String, List<AzureDevOpsWorkItemStateOption>> _statesByTypesCache =
      {};
  final Map<String, Future<List<AzureDevOpsWorkItemStateOption>>>
  _inFlightStatesRequests = {};

  /// Caché en memoria de los tipos de Work Item configurados en Azure DevOps,
  /// segmentada por `(project, incluirDeshabilitados)`.
  final Map<String, List<AzureDevOpsWorkItemTypeOption>>
  _workItemTypesByProjectCache = {};
  final Map<String, Future<List<AzureDevOpsWorkItemTypeOption>>>
  _inFlightTypesRequests = {};

  /// Caché en memoria con TTL corto de búsquedas de identidades (`@menciones`).
  static const Duration _identitiesCacheTtl = Duration(minutes: 3);
  final Map<String, ({DateTime fetchedAt, List<AzureDevOpsIdentity> items})>
  _identitiesSearchCache = {};
  final Map<String, Future<List<AzureDevOpsIdentity>>>
  _inFlightIdentityRequests = {};
  bool _identitiesEndpointUnavailable = false;
  final Map<String, List<Map<String, String?>>> _identitiesCache = {};

  /// Permite inyectar un cliente HTTP en pruebas unitarias.
  static void setHttpClientForTesting(http.Client? client) {
    _overrideClient = client;
  }

  /// Limpia la caché de metadatos por tipo (útil en pruebas unitarias).
  void clearMetadataCacheForTesting() {
    _metadataByTypeCache.clear();
    _metadataByProjectAndTypeCache.clear();
    _inFlightTypePrefetches.clear();
    _inFlightMetadataRequests.clear();
    _statesByTypesCache.clear();
    _inFlightStatesRequests.clear();
    _workItemTypesByProjectCache.clear();
    _inFlightTypesRequests.clear();
    _identitiesSearchCache.clear();
    _inFlightIdentityRequests.clear();
    _identitiesEndpointUnavailable = false;
    _identitiesCache.clear();
  }

  static String _normalizeWorkItemTypeKey(String? workItemType) =>
      (workItemType ?? '').trim().toLowerCase();

  static String _projectAndTypeCacheKey(String? project, String workItemType) =>
      '${(project ?? '').trim().toLowerCase()}::${_normalizeWorkItemTypeKey(workItemType)}';

  /// Retorna los metadatos cacheados para un `workItemType` (y opcionalmente
  /// para un `project` específico), o `null` si aún no se han consultado.
  ///
  /// Cuando se especifica [project], busca exclusivamente en la caché segmentada
  /// por `(project, workItemType)` para evitar devolver estados/campos de otro
  /// proyecto con el mismo nombre de tipo (p. ej. `Bug` o `Task` con distinto
  /// flujo de estados entre proyectos).
  AzureDevOpsWorkItemTypeMetadata? getCachedMetadataForType(
    String? workItemType, {
    String? project,
  }) {
    final key = _normalizeWorkItemTypeKey(workItemType);
    if (key.isEmpty) return null;
    final cleanProject = (project ?? '').trim();
    if (cleanProject.isNotEmpty) {
      return _metadataByProjectAndTypeCache[_projectAndTypeCacheKey(
        cleanProject,
        key,
      )];
    }
    return _metadataByTypeCache[key];
  }

  /// Retorna los metadatos cacheados estrictamente para la pareja
  /// `(project, workItemType)`, sin cruzar proyectos distintos.
  AzureDevOpsWorkItemTypeMetadata? getCachedMetadataForProjectAndType({
    required String? project,
    required String? workItemType,
  }) {
    final cleanProject = project?.trim() ?? '';
    final cleanType = workItemType?.trim() ?? '';
    if (cleanProject.isEmpty || cleanType.isEmpty) return null;
    return _metadataByProjectAndTypeCache[_projectAndTypeCacheKey(
      cleanProject,
      cleanType,
    )];
  }

  /// Busca de forma síncrona la metadata cacheada ([AzureDevOpsWorkItemStateOption])
  /// de un estado [state] (priorizando entradas con color hexadecimal definido).
  ///
  /// Recorre en orden de especificidad:
  /// 1. `_metadataByProjectAndTypeCache` para `(project, workItemType)`
  /// 2. `_workItemTypesByProjectCache` para el proyecto / tipo indicados
  /// 3. `_statesByTypesCache` para el proyecto indicado
  /// 4. `_metadataByTypeCache` para `workItemType`
  /// 5. Cualquier entrada cacheada restante como último recurso.
  AzureDevOpsWorkItemStateOption? resolveCachedStateOption(
    String state, {
    String? project,
    String? workItemType,
  }) {
    final target = state.trim().toLowerCase();
    if (target.isEmpty) return null;

    final cleanProject = (project ?? '').trim().toLowerCase();
    final cleanType = _normalizeWorkItemTypeKey(workItemType);

    AzureDevOpsWorkItemStateOption? fallbackWithoutColor;

    AzureDevOpsWorkItemStateOption? scanList(
      Iterable<AzureDevOpsWorkItemStateOption> list,
    ) {
      for (final opt in list) {
        if (opt.name.trim().toLowerCase() != target) continue;
        if ((opt.color ?? '').trim().isNotEmpty) {
          return opt;
        }
        fallbackWithoutColor ??= opt;
      }
      return null;
    }

    // 1. Metadata exacta por (project, workItemType)
    if (cleanProject.isNotEmpty && cleanType.isNotEmpty) {
      final exact =
          _metadataByProjectAndTypeCache[_projectAndTypeCacheKey(
            cleanProject,
            cleanType,
          )];
      if (exact != null) {
        final hit = scanList(exact.states);
        if (hit != null) return hit;
      }
    }

    // 2. Tipos de Work Item cacheados por proyecto (incluyen states embebidos)
    if (cleanProject.isNotEmpty) {
      for (final entry in _workItemTypesByProjectCache.entries) {
        if (!entry.key.startsWith('$cleanProject::')) continue;
        if (cleanType.isNotEmpty) {
          for (final t in entry.value) {
            if (_normalizeWorkItemTypeKey(t.name) == cleanType) {
              final hit = scanList(t.states);
              if (hit != null) return hit;
            }
          }
        }
        for (final t in entry.value) {
          final hit = scanList(t.states);
          if (hit != null) return hit;
        }
      }
    }

    // 3. Listado de estados cacheado por proyecto
    if (cleanProject.isNotEmpty) {
      for (final entry in _statesByTypesCache.entries) {
        if (!entry.key.startsWith('$cleanProject::')) continue;
        final hit = scanList(entry.value);
        if (hit != null) return hit;
      }
    }

    // 4. Metadata cacheada por tipo de Work Item
    if (cleanType.isNotEmpty) {
      final byType = _metadataByTypeCache[cleanType];
      if (byType != null) {
        final hit = scanList(byType.states);
        if (hit != null) return hit;
      }
    }

    // 5. Fallback general sobre las cachés disponibles
    for (final meta in _metadataByProjectAndTypeCache.values) {
      final hit = scanList(meta.states);
      if (hit != null) return hit;
    }
    for (final states in _statesByTypesCache.values) {
      final hit = scanList(states);
      if (hit != null) return hit;
    }
    for (final types in _workItemTypesByProjectCache.values) {
      for (final t in types) {
        final hit = scanList(t.states);
        if (hit != null) return hit;
      }
    }
    for (final meta in _metadataByTypeCache.values) {
      final hit = scanList(meta.states);
      if (hit != null) return hit;
    }

    return fallbackWithoutColor;
  }

  /// Precarga en paralelo los metadatos de cada `workItemType` distinto que
  /// aún no esté cacheado, realizando como máximo una solicitud por tipo.
  ///
  /// Retorna `true` si se pobló al menos una nueva entrada en la caché.
  Future<bool> prefetchMetadataForTypes(
    Map<String, int> sampleWorkItemIdByType,
  ) async {
    final pending = <String, int>{};
    for (final entry in sampleWorkItemIdByType.entries) {
      final key = _normalizeWorkItemTypeKey(entry.key);
      if (key.isEmpty || entry.value <= 0) continue;
      if (_metadataByTypeCache.containsKey(key)) continue;
      if (_inFlightTypePrefetches.contains(key)) continue;
      pending[key] = entry.value;
    }
    if (pending.isEmpty) return false;

    bool updated = false;
    await Future.wait(
      pending.entries.map((entry) async {
        final key = entry.key;
        _inFlightTypePrefetches.add(key);
        try {
          final meta = await getWorkItemMetadata(entry.value);
          final resolvedKey = _normalizeWorkItemTypeKey(meta.workItemType);
          _metadataByTypeCache[key] = meta;
          if (resolvedKey.isNotEmpty) {
            _metadataByTypeCache[resolvedKey] = meta;
          }
          updated = true;
        } catch (_) {
          // Silencioso: no bloquear la consulta si un tipo falla al obtener metadatos.
        } finally {
          _inFlightTypePrefetches.remove(key);
        }
      }),
    );
    return updated;
  }

  static Future<String> getBaseUrl() async {
    final base = await ServerConfigService().getBaseUrl();
    final trimmed = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    return '$trimmed$apiBasePath';
  }

  /// Usuario actual normalizado en minúsculas sin dominio (ej. `eoliva`).
  static String resolveUsuarioEjecuta([String? explicitUser]) {
    if (explicitUser != null && explicitUser.trim().isNotEmpty) {
      return AzureDevOpsAuthService.normalizeUser(explicitUser);
    }
    return AzureDevOpsAuthService.resolveCurrentUser();
  }

  Future<Map<String, String>> _buildHeaders({
    bool includeJsonContentType = false,
    AzureDevOpsCredentials? overrideCredentials,
  }) async {
    final authHeaders = await AzureDevOpsAuthService.instance.buildAuthHeaders(
      overrideCredentials: overrideCredentials,
    );
    return <String, String>{
      'Accept': 'application/json',
      if (includeJsonContentType) 'Content-Type': 'application/json',
      ...authHeaders,
    };
  }

  dynamic _parseToolResult(
    http.Response response, {
    required bool markAuthOnFailure,
  }) {
    Map<String, dynamic>? decoded;
    try {
      final raw = jsonDecode(response.body);
      if (raw is Map<String, dynamic>) {
        decoded = raw;
      } else if (raw is Map) {
        decoded = Map<String, dynamic>.from(raw);
      }
    } catch (_) {
      decoded = null;
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      final msg =
          decoded?['error']?.toString() ??
          decoded?['message']?.toString() ??
          'Credencial de Azure DevOps rechazada (${response.statusCode}).';
      if (markAuthOnFailure) {
        AzureDevOpsAuthService.instance.markAuthExpired(msg);
      }
      throw AzureDevOpsApiException(
        msg,
        isAuthError: true,
        statusCode: response.statusCode,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final msg =
          decoded?['error']?.toString() ??
          decoded?['message']?.toString() ??
          'Error HTTP ${response.statusCode}: ${response.body}';
      final isNotFound = AzureDevOpsApiException.looksLikeNotFound(
        msg,
        statusCode: response.statusCode,
      );
      final isAuth =
          !isNotFound && AzureDevOpsApiException.looksLikeAuthError(msg);
      final isRev = AzureDevOpsApiException.looksLikeRevisionConflict(msg);
      if (isAuth && markAuthOnFailure) {
        AzureDevOpsAuthService.instance.markAuthExpired(msg);
      }
      throw AzureDevOpsApiException(
        msg,
        isAuthError: isAuth,
        isRevisionConflict: isRev,
        isNotFound: isNotFound,
        statusCode: response.statusCode,
      );
    }

    if (decoded == null) {
      throw AzureDevOpsApiException(
        'Respuesta inválida del servidor Azure DevOps.',
        statusCode: response.statusCode,
      );
    }

    final success = decoded['success'];
    if (success == false || decoded['error'] != null) {
      final errMsg =
          decoded['error']?.toString() ??
          decoded['message']?.toString() ??
          'Operación de Azure DevOps rechazada.';
      final isNotFound = AzureDevOpsApiException.looksLikeNotFound(
        errMsg,
        statusCode: response.statusCode,
      );
      final isAuth =
          !isNotFound && AzureDevOpsApiException.looksLikeAuthError(errMsg);
      final isRev = AzureDevOpsApiException.looksLikeRevisionConflict(errMsg);
      if (isAuth && markAuthOnFailure) {
        AzureDevOpsAuthService.instance.markAuthExpired(errMsg);
      }
      throw AzureDevOpsApiException(
        errMsg,
        isAuthError: isAuth,
        isRevisionConflict: isRev,
        isNotFound: isNotFound,
        statusCode: response.statusCode,
      );
    }

    return decoded['data'];
  }

  // ── 3.1. Verificar conexión / identidad ──────────────────────────────────

  /// `GET /tools/azure-devops/auth-status`
  ///
  /// Si se pasa [overrideCredentials], valida esas credenciales sin alterar el
  /// estado persistido hasta que el usuario confirme guardarlas.
  Future<AzureDevOpsAuthContext> getAuthStatus({
    AzureDevOpsCredentials? overrideCredentials,
    bool updateSharedState = true,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/auth-status');
      final headers = await _buildHeaders(
        overrideCredentials: overrideCredentials,
      );

      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(
        response,
        markAuthOnFailure: updateSharedState && overrideCredentials == null,
      );

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      final ctx = AzureDevOpsAuthContext.fromJson(map);
      if (updateSharedState && overrideCredentials == null) {
        AzureDevOpsAuthService.instance.setAuthenticatedContext(ctx);
      }
      return ctx;
    }, contexto: 'verificar conexión Azure DevOps');
  }

  // ── 3.2. Pases registrados consolidados ──────────────────────────────────

  /// `GET /tools/azure-devops/pases-registrados`
  Future<PasesConsolidadosResult> getPasesRegistrados({
    String? project,
    String? projects,
    String? tipoSolicitud,
    String? databaseDestino,
    String? notificarUsuario,
    String? estados,
    String? excluirEstados,
    String? workItemTypes,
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
      final cleanProjects = projects?.trim() ?? '';
      final cleanProject = project?.trim() ?? '';
      if (cleanProjects.isNotEmpty) {
        params['projects'] = cleanProjects;
      } else if (cleanProject.isNotEmpty) {
        params['project'] = cleanProject;
      }
      if (tipoSolicitud != null && tipoSolicitud.trim().isNotEmpty) {
        params['tipoSolicitud'] = tipoSolicitud.trim();
      }
      if (databaseDestino != null && databaseDestino.trim().isNotEmpty) {
        params['databaseDestino'] = databaseDestino.trim();
      }
      if (notificarUsuario != null && notificarUsuario.trim().isNotEmpty) {
        params['notificarUsuario'] = AzureDevOpsAuthService.normalizeUser(
          notificarUsuario,
        );
      }
      if (estados != null && estados.trim().isNotEmpty) {
        params['estados'] = estados.trim();
      }
      if (excluirEstados != null && excluirEstados.trim().isNotEmpty) {
        params['excluirEstados'] = excluirEstados.trim();
      }
      if (workItemTypes != null && workItemTypes.trim().isNotEmpty) {
        params['workItemTypes'] = workItemTypes.trim();
      }
      if (fechaDesde != null && fechaDesde.trim().isNotEmpty) {
        params['fechaDesde'] = fechaDesde.trim();
      }
      if (fechaHasta != null && fechaHasta.trim().isNotEmpty) {
        params['fechaHasta'] = fechaHasta.trim();
      }

      final uri = Uri.parse(
        '$base/pases-registrados',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return PasesConsolidadosResult.fromJson(
        map,
        fallbackPage: pagina,
        fallbackTop: top,
      );
    }, contexto: 'consultar pases registrados consolidados');
  }

  // ── 3.3. Detalle completo de un Work Item ────────────────────────────────

  /// `GET /tools/azure-devops/workitems/{workItemId}?incluirComentarios=true`
  Future<AzureDevOpsWorkItemDetail> getWorkItemDetail(
    int workItemId, {
    bool incluirComentarios = true,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems/$workItemId').replace(
        queryParameters: {'incluirComentarios': incluirComentarios.toString()},
      );
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsWorkItemDetail.fromJson(map);
    }, contexto: 'obtener detalle Work Item #$workItemId');
  }

  /// `GET /tools/azure-devops/workitems/{workItemId}/historial?top=100`
  Future<AzureDevOpsWorkItemHistoryResult> getWorkItemHistory(
    int workItemId, {
    int top = 100,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse(
        '$base/workitems/$workItemId/historial',
      ).replace(queryParameters: {'top': top.toString()});
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      return AzureDevOpsWorkItemHistoryResult.fromJson(
        data,
        workItemId: workItemId,
      );
    }, contexto: 'obtener historial Work Item #$workItemId');
  }

  // ── 3.4. Listar Work Items candidatos a pase (WIQL) ──────────────────────

  /// `GET /tools/azure-devops/workitems-pase`
  Future<List<AzureDevOpsWorkItemSummary>> getWorkItemsPase({
    String? project,
    String? projects,
    String? estados,
    String? excluirEstados,
    String? workItemTypes,
    String? assignedTo,
    String? tag,
    String? iterationPath,
    String? areaPath,
    int top = 50,
    String? notificarUsuario,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{'top': top.toString()};
      final cleanProjects = projects?.trim() ?? '';
      final cleanProject = project?.trim() ?? '';
      if (cleanProjects.isNotEmpty) {
        params['projects'] = cleanProjects;
      } else if (cleanProject.isNotEmpty) {
        params['project'] = cleanProject;
      }
      if (estados != null && estados.trim().isNotEmpty) {
        params['estados'] = estados.trim();
      }
      if (excluirEstados != null && excluirEstados.trim().isNotEmpty) {
        params['excluirEstados'] = excluirEstados.trim();
      }
      if (workItemTypes != null && workItemTypes.trim().isNotEmpty) {
        params['workItemTypes'] = workItemTypes.trim();
      }
      if (assignedTo != null && assignedTo.trim().isNotEmpty) {
        params['assignedTo'] = assignedTo.trim();
      }
      if (tag != null && tag.trim().isNotEmpty) {
        params['tag'] = tag.trim();
      }
      if (iterationPath != null && iterationPath.trim().isNotEmpty) {
        params['iterationPath'] = iterationPath.trim();
      }
      if (areaPath != null && areaPath.trim().isNotEmpty) {
        params['areaPath'] = areaPath.trim();
      }
      if (notificarUsuario != null && notificarUsuario.trim().isNotEmpty) {
        params['notificarUsuario'] = AzureDevOpsAuthService.normalizeUser(
          notificarUsuario,
        );
      }

      final uri = Uri.parse(
        '$base/workitems-pase',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      if (data is List) {
        return data
            .whereType<Map>()
            .map(
              (e) => AzureDevOpsWorkItemSummary.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList();
      }
      return const [];
    }, contexto: 'consultar work items candidatos a pase');
  }

  // ── 3.5. Consultar Builds / Pipelines y Classic Releases (solo lectura) ──

  /// `GET /tools/azure-devops/pipelines-pase`
  Future<AzureDevOpsPipelinesPaseResult> getPipelinesPase({
    int? workItemId,
    String? branch,
    int top = 20,
    bool incluirReleases = true,
    String? notificarUsuario,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{
        'top': top.toString(),
        'incluirReleases': incluirReleases.toString(),
      };
      if (workItemId != null) {
        params['workItemId'] = workItemId.toString();
      }
      if (branch != null && branch.trim().isNotEmpty) {
        params['branch'] = branch.trim();
      }
      if (notificarUsuario != null && notificarUsuario.trim().isNotEmpty) {
        params['notificarUsuario'] = AzureDevOpsAuthService.normalizeUser(
          notificarUsuario,
        );
      }

      final uri = Uri.parse(
        '$base/pipelines-pase',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsPipelinesPaseResult.fromJson(map);
    }, contexto: 'consultar builds y releases de pase');
  }

  // ── 3.6. Sincronizar una ficha local con DevOps ──────────────────────────

  /// `POST /tools/azure-devops/tickets/{ticketId}/sincronizar?notificarInvolucrados=false`
  Future<TicketPaseConsolidado> sincronizarTicket(
    String ticketId, {
    bool notificarInvolucrados = false,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/tickets/$ticketId/sincronizar').replace(
        queryParameters: {
          'notificarInvolucrados': notificarInvolucrados.toString(),
        },
      );
      final headers = await _buildHeaders(includeJsonContentType: true);
      final response = await _client.post(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return TicketPaseConsolidado.fromJson(map);
    }, contexto: 'sincronizar ticket $ticketId con DevOps');
  }

  // ── 3.7. Cambiar estado de un Work Item ──────────────────────────────────

  /// `POST /tools/azure-devops/workitems/{workItemId}/estado`
  /// o alternativa por `ticketDespliegueId`: `POST /tools/azure-devops/workitems/estado`
  Future<AzureDevOpsWorkItemSummary> cambiarEstado({
    int? workItemId,
    String? ticketDespliegueId,
    required String nuevoEstado,
    String? usuarioEjecuta,
    String? motivo,
    String? comentario,
    int? expectedRev,
    bool notificarInvolucrados = true,
  }) async {
    if (workItemId == null &&
        (ticketDespliegueId == null || ticketDespliegueId.trim().isEmpty)) {
      throw ArgumentError(
        'Debe especificar workItemId o ticketDespliegueId para cambiar estado.',
      );
    }

    return SirwebService.guardRequest(
      () async {
        final base = await getBaseUrl();
        final uri = workItemId != null
            ? Uri.parse('$base/workitems/$workItemId/estado')
            : Uri.parse('$base/workitems/estado');

        final body = <String, dynamic>{
          'nuevoEstado': nuevoEstado.trim(),
          'usuarioEjecuta': resolveUsuarioEjecuta(usuarioEjecuta),
          'ticketDespliegueId':
              (ticketDespliegueId != null &&
                  ticketDespliegueId.trim().isNotEmpty)
              ? ticketDespliegueId.trim()
              : null,
          'motivo': (motivo != null && motivo.trim().isNotEmpty)
              ? motivo.trim()
              : null,
          'comentario': (comentario != null && comentario.trim().isNotEmpty)
              ? comentario.trim()
              : null,
          'expectedRev': expectedRev,
          'notificarInvolucrados': notificarInvolucrados,
        };

        final headers = await _buildHeaders(includeJsonContentType: true);
        final response = await _client.post(
          uri,
          headers: headers,
          body: jsonEncode(body),
        );
        final data = _parseToolResult(response, markAuthOnFailure: true);

        final map = data is Map
            ? Map<String, dynamic>.from(data)
            : <String, dynamic>{};
        return AzureDevOpsWorkItemSummary.fromJson(map);
      },
      contexto: 'cambiar estado Work Item ${workItemId ?? ticketDespliegueId}',
    );
  }

  // ── 3.8. Agregar comentario a un Work Item ───────────────────────────────

  /// `POST /tools/azure-devops/workitems/{workItemId}/comentarios`
  Future<AzureDevOpsComment> agregarComentario(
    int workItemId, {
    required String comentario,
    String? usuarioEjecuta,
    String? ticketDespliegueId,
    bool notificarInvolucrados = true,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems/$workItemId/comentarios');

      final body = <String, dynamic>{
        'comentario': comentario.trim(),
        'usuarioEjecuta': resolveUsuarioEjecuta(usuarioEjecuta),
        'ticketDespliegueId':
            (ticketDespliegueId != null && ticketDespliegueId.trim().isNotEmpty)
            ? ticketDespliegueId.trim()
            : null,
        'notificarInvolucrados': notificarInvolucrados,
      };

      final headers = await _buildHeaders(includeJsonContentType: true);
      final response = await _client.post(
        uri,
        headers: headers,
        body: jsonEncode(body),
      );
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsComment.fromJson(map);
    }, contexto: 'agregar comentario Work Item #$workItemId');
  }

  /// `DELETE /tools/azure-devops/workitems/{workItemId}/comentarios/{commentId}`
  Future<void> eliminarComentario(
    int workItemId,
    int commentId, {
    String? usuarioEjecuta,
    String? ticketDespliegueId,
    bool notificarInvolucrados = true,
  }) async {
    if (commentId <= 0) {
      throw const AzureDevOpsApiException(
        'ID de comentario inválido para eliminar.',
      );
    }

    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{
        'usuarioEjecuta': resolveUsuarioEjecuta(usuarioEjecuta),
        'notificarInvolucrados': notificarInvolucrados.toString(),
      };
      if (ticketDespliegueId != null && ticketDespliegueId.trim().isNotEmpty) {
        params['ticketDespliegueId'] = ticketDespliegueId.trim();
      }
      final uri = Uri.parse(
        '$base/workitems/$workItemId/comentarios/$commentId',
      ).replace(queryParameters: params);

      final headers = await _buildHeaders();
      final response = await _client.delete(uri, headers: headers);
      if (response.statusCode == 204 && response.body.trim().isEmpty) {
        return;
      }
      _parseToolResult(response, markAuthOnFailure: true);
    }, contexto: 'eliminar comentario #$commentId del Work Item #$workItemId');
  }

  // ── 3.9. Actualizar campos, reasignar o gestionar tags (PATCH) ───────────

  /// `PATCH /tools/azure-devops/workitems/{workItemId}`
  ///
  /// Solo envía los campos que cambian.
  /// Para desasignar explícitamente, pasar `clearAsignadoA: true` (envía `"asignadoA": ""`).
  Future<AzureDevOpsWorkItemSummary> actualizarWorkItem(
    int workItemId, {
    String? usuarioEjecuta,
    String? ticketDespliegueId,
    String? asignadoA,
    bool clearAsignadoA = false,
    String? agregarTags,
    String? quitarTags,
    String? iterationPath,
    String? areaPath,
    int? prioridad,
    Map<String, dynamic>? camposAdicionalesJson,
    String? comentario,
    int? expectedRev,
    bool notificarInvolucrados = true,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems/$workItemId');

      final body = <String, dynamic>{
        'usuarioEjecuta': resolveUsuarioEjecuta(usuarioEjecuta),
        'notificarInvolucrados': notificarInvolucrados,
      };

      if (ticketDespliegueId != null && ticketDespliegueId.trim().isNotEmpty) {
        body['ticketDespliegueId'] = ticketDespliegueId.trim();
      }
      if (clearAsignadoA) {
        body['asignadoA'] = '';
      } else if (asignadoA != null && asignadoA.trim().isNotEmpty) {
        body['asignadoA'] = asignadoA.trim();
      }
      if (agregarTags != null && agregarTags.trim().isNotEmpty) {
        body['agregarTags'] = agregarTags.trim();
      }
      if (quitarTags != null && quitarTags.trim().isNotEmpty) {
        body['quitarTags'] = quitarTags.trim();
      }
      if (iterationPath != null && iterationPath.trim().isNotEmpty) {
        body['iterationPath'] = iterationPath.trim();
      }
      if (areaPath != null && areaPath.trim().isNotEmpty) {
        body['areaPath'] = areaPath.trim();
      }
      if (prioridad != null) {
        body['prioridad'] = prioridad;
      }
      if (camposAdicionalesJson != null && camposAdicionalesJson.isNotEmpty) {
        body['camposAdicionalesJson'] = camposAdicionalesJson;
      }
      if (comentario != null && comentario.trim().isNotEmpty) {
        body['comentario'] = comentario.trim();
      }
      if (expectedRev != null) {
        body['expectedRev'] = expectedRev;
      }

      final headers = await _buildHeaders(includeJsonContentType: true);
      final response = await _client.patch(
        uri,
        headers: headers,
        body: jsonEncode(body),
      );
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsWorkItemSummary.fromJson(map);
    }, contexto: 'actualizar Work Item #$workItemId');
  }

  // ── 3.9b. Crear un nuevo Work Item (POST) ────────────────────────────────

  /// `POST /tools/azure-devops/workitems`
  ///
  /// Crea un nuevo Work Item en Azure DevOps y retorna su
  /// [AzureDevOpsWorkItemSummary].
  Future<AzureDevOpsWorkItemSummary> crearWorkItem(
    AzureDevOpsCreateWorkItemRequest request,
  ) async {
    if (request.workItemType.trim().isEmpty) {
      throw ArgumentError('Debe especificar workItemType.');
    }
    if (request.title.trim().isEmpty) {
      throw ArgumentError('Debe especificar el título del Work Item.');
    }

    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems');
      final body = request.toJson(
        resolvedUsuarioEjecuta: resolveUsuarioEjecuta(request.usuarioEjecuta),
      );
      final headers = await _buildHeaders(includeJsonContentType: true);
      final response = await _client.post(
        uri,
        headers: headers,
        body: jsonEncode(body),
      );
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsWorkItemSummary.fromJson(map);
    }, contexto: 'crear Work Item en Azure DevOps');
  }

  // ── 3.10. Metadatos del tipo de Work Item (estados y campos válidos) ─────

  /// `GET /tools/azure-devops/workitems/{workItemId}/metadata`
  Future<AzureDevOpsWorkItemTypeMetadata> getWorkItemMetadata(
    int workItemId, {
    String? fallbackProject,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems/$workItemId/metadata');
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      final metadata = AzureDevOpsWorkItemTypeMetadata.fromJson(map);
      final typeKey = _normalizeWorkItemTypeKey(metadata.workItemType);
      if (typeKey.isNotEmpty) {
        _metadataByTypeCache[typeKey] = metadata;
        final resolvedProject = metadata.project.trim().isNotEmpty
            ? metadata.project
            : (fallbackProject?.trim() ?? '');
        if (resolvedProject.isNotEmpty) {
          _metadataByProjectAndTypeCache[_projectAndTypeCacheKey(
                resolvedProject,
                metadata.workItemType,
              )] =
              metadata;
        }
      }
      return metadata;
    }, contexto: 'obtener metadatos Work Item #$workItemId');
  }

  /// `GET /tools/azure-devops/workitem-types/metadata?workItemType={workItemType}&project={project}`
  ///
  /// Consulta los metadatos (estados y campos válidos) de un tipo de Work Item
  /// antes de crearlo o al editarlo, con caché en memoria segmentada por
  /// `(project, workItemType)`.
  Future<AzureDevOpsWorkItemTypeMetadata> getWorkItemTypeMetadata({
    required String workItemType,
    String? project,
    bool forceRefresh = false,
  }) async {
    final cleanType = workItemType.trim();
    if (cleanType.isEmpty) {
      throw Exception('Debes especificar un tipo de Work Item.');
    }
    final cleanProject = project?.trim() ?? '';
    final cacheKey = _projectAndTypeCacheKey(cleanProject, cleanType);
    if (!forceRefresh && _metadataByProjectAndTypeCache.containsKey(cacheKey)) {
      return _metadataByProjectAndTypeCache[cacheKey]!;
    }
    if (!forceRefresh && _inFlightMetadataRequests.containsKey(cacheKey)) {
      return _inFlightMetadataRequests[cacheKey]!;
    }

    final future = SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{'workItemType': cleanType};
      if (cleanProject.isNotEmpty) {
        params['project'] = cleanProject;
      }
      final uri = Uri.parse(
        '$base/workitem-types/metadata',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      final metadata = AzureDevOpsWorkItemTypeMetadata.fromJson(map);
      _metadataByProjectAndTypeCache[cacheKey] = metadata;
      if (metadata.workItemType.trim().isNotEmpty) {
        final resolvedKey = _projectAndTypeCacheKey(
          metadata.project.trim().isNotEmpty ? metadata.project : cleanProject,
          metadata.workItemType,
        );
        _metadataByProjectAndTypeCache[resolvedKey] = metadata;
        final typeKey = _normalizeWorkItemTypeKey(metadata.workItemType);
        if (typeKey.isNotEmpty) {
          _metadataByTypeCache[typeKey] = metadata;
        }
      }
      return metadata;
    }, contexto: 'obtener metadatos del tipo "$cleanType"');

    _inFlightMetadataRequests[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightMetadataRequests[cacheKey], future)) {
        _inFlightMetadataRequests.remove(cacheKey);
      }
    }
  }

  /// `GET /tools/azure-devops/projects`
  ///
  /// Lista los proyectos de Azure DevOps accesibles para el usuario actual.
  /// No utiliza caché global porque el listado depende de los permisos del
  /// usuario autenticado.
  Future<List<AzureDevOpsProjectOption>> getProjects({
    String stateFilter = 'wellFormed',
    int top = 200,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final clampedTop = top.clamp(1, 500);
      final params = <String, String>{'top': clampedTop.toString()};
      final cleanState = stateFilter.trim();
      if (cleanState.isNotEmpty) {
        params['stateFilter'] = cleanState;
      }

      final uri = Uri.parse('$base/projects').replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final projects = <AzureDevOpsProjectOption>[];
      final seen = <String>{};
      if (data is List) {
        for (final item in data) {
          AzureDevOpsProjectOption? opt;
          if (item is Map) {
            opt = AzureDevOpsProjectOption.fromJson(
              Map<String, dynamic>.from(item),
            );
          } else if (item is String && item.trim().isNotEmpty) {
            opt = AzureDevOpsProjectOption(name: item.trim());
          }
          if (opt != null &&
              opt.name.trim().isNotEmpty &&
              seen.add(opt.name.trim().toLowerCase())) {
            projects.add(opt);
          }
        }
      }
      projects.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      return projects;
    }, contexto: 'obtener proyectos de Azure DevOps');
  }

  /// Deriva la lista única de estados a partir de los tipos de Work Item
  /// retornados por `GET /tools/azure-devops/workitem-types`, filtrando
  /// opcionalmente por [selectedWorkItemTypes] (separados por coma o lista).
  static List<AzureDevOpsWorkItemStateOption> extractStatesFromWorkItemTypes(
    Iterable<AzureDevOpsWorkItemTypeOption> types, {
    Iterable<String>? selectedWorkItemTypes,
  }) {
    final filterSet = (selectedWorkItemTypes ?? const <String>[])
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    final states = <AzureDevOpsWorkItemStateOption>[];
    final seen = <String>{};
    for (final typeOpt in types) {
      if (filterSet.isNotEmpty &&
          !filterSet.contains(typeOpt.name.trim().toLowerCase())) {
        continue;
      }
      for (final st in typeOpt.states) {
        final key = st.name.trim().toLowerCase();
        if (key.isNotEmpty && seen.add(key)) {
          states.add(st);
        }
      }
    }
    return states;
  }

  /// `GET /tools/azure-devops/workitem-states?workItemTypes=...&project=...`
  ///
  /// Devuelve la lista real de estados configurados en Azure DevOps para uno o
  /// más tipos de Work Item del [project] indicado (default `SirWeb` en el
  /// servidor), usando caché en memoria segmentada por `(project, types)`.
  Future<List<AzureDevOpsWorkItemStateOption>> getWorkItemStates({
    String? workItemTypes,
    String? project,
    bool forceRefresh = false,
  }) async {
    final cleanProject = project?.trim() ?? '';
    final normalizedTypes = (workItemTypes ?? '')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final typesKey =
        (normalizedTypes.map((e) => e.toLowerCase()).toList()..sort()).join(
          '|',
        );
    final cacheKey = '${cleanProject.toLowerCase()}::$typesKey';

    if (!forceRefresh && _statesByTypesCache.containsKey(cacheKey)) {
      return _statesByTypesCache[cacheKey]!;
    }
    if (!forceRefresh && _inFlightStatesRequests.containsKey(cacheKey)) {
      return _inFlightStatesRequests[cacheKey]!;
    }

    final future = SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{};
      if (cleanProject.isNotEmpty) {
        params['project'] = cleanProject;
      }
      if (normalizedTypes.isNotEmpty) {
        params['workItemTypes'] = normalizedTypes.join(',');
      }
      final uri = Uri.parse(
        '$base/workitem-states',
      ).replace(queryParameters: params.isEmpty ? null : params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final states = <AzureDevOpsWorkItemStateOption>[];
      if (data is List) {
        for (final item in data) {
          if (item is Map) {
            final opt = AzureDevOpsWorkItemStateOption.fromJson(
              Map<String, dynamic>.from(item),
            );
            if (opt.name.trim().isNotEmpty) {
              states.add(opt);
            }
          }
        }
      }
      _statesByTypesCache[cacheKey] = states;
      return states;
    }, contexto: 'obtener estados de Work Items en Azure DevOps');

    _inFlightStatesRequests[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightStatesRequests[cacheKey], future)) {
        _inFlightStatesRequests.remove(cacheKey);
      }
    }
  }

  /// `GET /tools/azure-devops/workitem-types`
  ///
  /// Devuelve el catálogo de tipos de Work Item (y sus estados válidos)
  /// disponibles en Azure DevOps para el [project] indicado (por defecto
  /// `SirWeb` en el servidor), usando caché en memoria segmentada por
  /// `(project, incluirDeshabilitados)`. Acepta tanto objetos completos como
  /// strings simples en `data`.
  Future<List<AzureDevOpsWorkItemTypeOption>> getWorkItemTypes({
    String? project,
    bool incluirDeshabilitados = false,
    bool forceRefresh = false,
  }) async {
    final cleanProject = project?.trim() ?? '';
    final cacheKey = '${cleanProject.toLowerCase()}|$incluirDeshabilitados';
    if (!forceRefresh && _workItemTypesByProjectCache.containsKey(cacheKey)) {
      return _workItemTypesByProjectCache[cacheKey]!;
    }
    if (!forceRefresh && _inFlightTypesRequests.containsKey(cacheKey)) {
      return _inFlightTypesRequests[cacheKey]!;
    }

    final future = SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final queryParams = <String, String>{};
      if (cleanProject.isNotEmpty) {
        queryParams['project'] = cleanProject;
      }
      if (incluirDeshabilitados) {
        queryParams['incluirDeshabilitados'] = 'true';
      }
      final uri = Uri.parse(
        '$base/workitem-types',
      ).replace(queryParameters: queryParams.isEmpty ? null : queryParams);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final types = <AzureDevOpsWorkItemTypeOption>[];
      final seen = <String>{};
      if (data is List) {
        for (final item in data) {
          AzureDevOpsWorkItemTypeOption? opt;
          if (item is Map) {
            opt = AzureDevOpsWorkItemTypeOption.fromJson(
              Map<String, dynamic>.from(item),
            );
          } else if (item is String && item.trim().isNotEmpty) {
            opt = AzureDevOpsWorkItemTypeOption(name: item.trim());
          }
          if (opt != null &&
              opt.name.trim().isNotEmpty &&
              (incluirDeshabilitados || !opt.isDisabled) &&
              seen.add(opt.name.trim().toLowerCase())) {
            types.add(opt);
          }
        }
      }
      _workItemTypesByProjectCache[cacheKey] = types;
      return types;
    }, contexto: 'obtener tipos de Work Items en Azure DevOps');

    _inFlightTypesRequests[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightTypesRequests[cacheKey], future)) {
        _inFlightTypesRequests.remove(cacheKey);
      }
    }
  }

  /// Consulta los tipos de Work Item de múltiples proyectos en paralelo y los
  /// fusiona/deduplica por nombre (case-insensitive), combinando también sus
  /// estados embebidos.
  Future<List<AzureDevOpsWorkItemTypeOption>> getWorkItemTypesForProjects(
    List<String> projects, {
    bool incluirDeshabilitados = false,
    bool forceRefresh = false,
  }) async {
    final normalized = <String>[];
    final seenProj = <String>{};
    for (final p in projects) {
      final clean = p.trim();
      if (clean.isNotEmpty &&
          clean != '*' &&
          seenProj.add(clean.toLowerCase())) {
        normalized.add(clean);
      }
    }
    if (normalized.isEmpty) {
      return getWorkItemTypes(
        incluirDeshabilitados: incluirDeshabilitados,
        forceRefresh: forceRefresh,
      );
    }
    if (normalized.length == 1) {
      return getWorkItemTypes(
        project: normalized.first,
        incluirDeshabilitados: incluirDeshabilitados,
        forceRefresh: forceRefresh,
      );
    }

    final lists = await Future.wait(
      normalized.map((proj) async {
        try {
          return await getWorkItemTypes(
            project: proj,
            incluirDeshabilitados: incluirDeshabilitados,
            forceRefresh: forceRefresh,
          );
        } catch (_) {
          return const <AzureDevOpsWorkItemTypeOption>[];
        }
      }),
    );

    final mergedByLower = <String, AzureDevOpsWorkItemTypeOption>{};
    final statesByTypeLower =
        <String, Map<String, AzureDevOpsWorkItemStateOption>>{};

    for (final list in lists) {
      for (final opt in list) {
        final key = opt.name.trim().toLowerCase();
        if (key.isEmpty) continue;
        mergedByLower.putIfAbsent(key, () => opt);
        final stateMap = statesByTypeLower.putIfAbsent(key, () => {});
        for (final st in opt.states) {
          final stKey = st.name.trim().toLowerCase();
          if (stKey.isNotEmpty) {
            stateMap.putIfAbsent(stKey, () => st);
          }
        }
      }
    }

    final result = <AzureDevOpsWorkItemTypeOption>[];
    for (final entry in mergedByLower.entries) {
      final base = entry.value;
      final mergedStates =
          statesByTypeLower[entry.key]?.values.toList() ?? const [];
      result.add(
        AzureDevOpsWorkItemTypeOption(
          name: base.name,
          description: base.description,
          color: base.color,
          iconUrl: base.iconUrl,
          isDisabled: base.isDisabled,
          states: mergedStates,
        ),
      );
    }
    return result;
  }

  /// Consulta estados de Work Items para múltiples proyectos en paralelo y los
  /// fusiona/deduplica por nombre (case-insensitive).
  Future<List<AzureDevOpsWorkItemStateOption>> getWorkItemStatesForProjects(
    List<String> projects, {
    String? workItemTypes,
    bool forceRefresh = false,
  }) async {
    final normalized = <String>[];
    final seenProj = <String>{};
    for (final p in projects) {
      final clean = p.trim();
      if (clean.isNotEmpty &&
          clean != '*' &&
          seenProj.add(clean.toLowerCase())) {
        normalized.add(clean);
      }
    }
    if (normalized.isEmpty) {
      return getWorkItemStates(
        workItemTypes: workItemTypes,
        forceRefresh: forceRefresh,
      );
    }
    if (normalized.length == 1) {
      return getWorkItemStates(
        project: normalized.first,
        workItemTypes: workItemTypes,
        forceRefresh: forceRefresh,
      );
    }

    final lists = await Future.wait(
      normalized.map((proj) async {
        try {
          return await getWorkItemStates(
            project: proj,
            workItemTypes: workItemTypes,
            forceRefresh: forceRefresh,
          );
        } catch (_) {
          return const <AzureDevOpsWorkItemStateOption>[];
        }
      }),
    );

    final merged = <String, AzureDevOpsWorkItemStateOption>{};
    for (final list in lists) {
      for (final st in list) {
        final key = st.name.trim().toLowerCase();
        if (key.isNotEmpty) {
          merged.putIfAbsent(key, () => st);
        }
      }
    }
    return merged.values.toList();
  }

  /// `GET /tools/azure-devops/identidades?query=...&project=...&top=...`
  ///
  /// Busca usuarios/identidades de Azure DevOps devolviendo `id` (GUID),
  /// `displayName` y `email`/`uniqueName` para construir menciones reales
  /// (`data-vss-mention="version:2.0,{id}"`).
  Future<List<Map<String, String?>>> searchIdentities({
    String? query,
    String? project,
    int top = 10,
    bool forceRefresh = false,
  }) async {
    final cleanQuery = query?.trim() ?? '';
    final cleanProject = project?.trim() ?? '';
    final cacheKey =
        '${cleanProject.toLowerCase()}::${cleanQuery.toLowerCase()}::$top';
    if (!forceRefresh && _identitiesCache.containsKey(cacheKey)) {
      return _identitiesCache[cacheKey]!;
    }

    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final params = <String, String>{'top': top.clamp(1, 25).toString()};
      if (cleanQuery.isNotEmpty) {
        params['query'] = cleanQuery;
      }
      if (cleanProject.isNotEmpty) {
        params['project'] = cleanProject;
      }
      final uri = Uri.parse(
        '$base/identidades',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();
      final response = await _client.get(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: false);

      List<dynamic> rawItems = const [];
      if (data is List) {
        rawItems = data;
      } else if (data is Map) {
        final m = Map<String, dynamic>.from(data);
        final nested =
            m['items'] ??
            m['Items'] ??
            m['identidades'] ??
            m['Identidades'] ??
            m['identities'] ??
            m['Identities'] ??
            m['value'] ??
            m['Value'];
        if (nested is List) {
          rawItems = nested;
        }
      }

      String? pick(Map<String, dynamic> map, List<String> keys) {
        for (final k in keys) {
          final v = map[k]?.toString().trim();
          if (v != null && v.isNotEmpty) return v;
        }
        return null;
      }

      final result = <Map<String, String?>>[];
      for (final item in rawItems) {
        if (item is! Map) continue;
        final m = Map<String, dynamic>.from(item);
        final id = pick(m, [
          'id',
          'Id',
          'identityId',
          'IdentityId',
          'guid',
          'Guid',
        ]);
        final displayName = pick(m, [
          'displayName',
          'DisplayName',
          'name',
          'Name',
          'providerDisplayName',
          'ProviderDisplayName',
        ]);
        final email = pick(m, [
          'email',
          'Email',
          'uniqueName',
          'UniqueName',
          'mail',
          'Mail',
          'upn',
          'Upn',
        ]);
        if ((displayName == null || displayName.isEmpty) &&
            (email == null || email.isEmpty)) {
          continue;
        }
        result.add(<String, String?>{
          'id': id,
          'displayName': displayName ?? email,
          'email': email,
        });
      }

      _identitiesCache[cacheKey] = result;
      return result;
    }, contexto: 'buscar identidades de Azure DevOps');
  }

  // ── 3.11. Adjuntar archivo a un Work Item ────────────────────────────────

  /// `POST /tools/azure-devops/adjuntos/subir`
  ///
  /// Sube un archivo/imagen al storage de adjuntos de Azure DevOps y devuelve
  /// su URL sin vincularlo a la pestaña Attachments ni modificar el Work Item
  /// (ideal para imágenes inline en campos HTML como Certificación o Descripción).
  Future<AzureDevOpsAttachmentSummary> uploadInlineAttachment({
    required String fileName,
    required Uint8List bytes,
    String? project,
    int? workItemId,
    String? usuarioEjecuta,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/adjuntos/subir');
      final headers = await _buildHeaders();

      final request = http.MultipartRequest('POST', uri);
      request.headers.addAll(headers);
      request.fields['fileName'] = fileName;
      request.fields['usuarioEjecuta'] = resolveUsuarioEjecuta(usuarioEjecuta);
      if (project != null && project.trim().isNotEmpty) {
        request.fields['project'] = project.trim();
      }
      if (workItemId != null && workItemId > 0) {
        request.fields['workItemId'] = workItemId.toString();
      }
      request.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: fileName),
      );

      final streamed = await _client.send(request);
      final response = await http.Response.fromStream(streamed);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsAttachmentSummary.fromJson(map);
    }, contexto: 'subir imagen inline "$fileName"');
  }

  /// `POST /tools/azure-devops/workitems/{workItemId}/adjuntos`
  Future<AzureDevOpsAttachmentSummary> uploadAttachment(
    int workItemId, {
    required String fileName,
    required Uint8List bytes,
    String? usuarioEjecuta,
    String? comentario,
    int? expectedRev,
    bool notificarInvolucrados = true,
    String? project,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final uri = Uri.parse('$base/workitems/$workItemId/adjuntos');
      final headers = await _buildHeaders();

      final request = http.MultipartRequest('POST', uri);
      request.headers.addAll(headers);
      request.fields['usuarioEjecuta'] = resolveUsuarioEjecuta(usuarioEjecuta);
      request.fields['fileName'] = fileName;
      request.fields['notificarInvolucrados'] = notificarInvolucrados
          .toString();
      if (comentario != null && comentario.trim().isNotEmpty) {
        request.fields['comentario'] = comentario.trim();
      }
      if (expectedRev != null) {
        request.fields['expectedRev'] = expectedRev.toString();
      }
      if (project != null && project.trim().isNotEmpty) {
        request.fields['project'] = project.trim();
      }
      request.files.add(
        http.MultipartFile.fromBytes('file', bytes, filename: fileName),
      );

      final streamed = await _client.send(request);
      final response = await http.Response.fromStream(streamed);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsAttachmentSummary.fromJson(map);
    }, contexto: 'adjuntar archivo a Work Item #$workItemId');
  }

  // ── 3.12. Descargar archivo adjunto ──────────────────────────────────────

  /// `GET /tools/azure-devops/adjuntos/{attachmentId}`
  Future<Uint8List> downloadAttachment(
    String attachmentId, {
    String? fileName,
    String? project,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final encodedId = Uri.encodeComponent(attachmentId.trim());
      final params = <String, String>{};
      if (fileName != null && fileName.trim().isNotEmpty) {
        params['fileName'] = fileName.trim();
      }
      if (project != null && project.trim().isNotEmpty) {
        params['project'] = project.trim();
      }
      final uri = Uri.parse(
        '$base/adjuntos/$encodedId',
      ).replace(queryParameters: params.isEmpty ? null : params);
      final headers = await _buildHeaders();

      final response = await _client.get(uri, headers: headers);
      if (response.statusCode == 401 || response.statusCode == 403) {
        final msg = _extractErrorMessage(
          response.body,
          'Credencial de Azure DevOps rechazada (${response.statusCode}).',
        );
        AzureDevOpsAuthService.instance.markAuthExpired(msg);
        throw AzureDevOpsApiException(
          msg,
          isAuthError: true,
          statusCode: response.statusCode,
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final msg = _extractErrorMessage(
          response.body,
          'Error descargando adjunto (HTTP ${response.statusCode}).',
        );
        throw AzureDevOpsApiException(
          msg,
          isAuthError: AzureDevOpsApiException.looksLikeAuthError(msg),
          statusCode: response.statusCode,
        );
      }
      return response.bodyBytes;
    }, contexto: 'descargar adjunto $attachmentId');
  }

  // ── 3.13. Eliminar archivo adjunto de un Work Item ───────────────────────

  /// `DELETE /tools/azure-devops/workitems/{workItemId}/adjuntos/{attachmentId}`
  Future<AzureDevOpsWorkItemSummary> deleteAttachment(
    int workItemId,
    String attachmentId, {
    String? usuarioEjecuta,
    int? expectedRev,
    bool notificarInvolucrados = true,
  }) async {
    return SirwebService.guardRequest(() async {
      final base = await getBaseUrl();
      final encodedId = Uri.encodeComponent(attachmentId.trim());
      final params = <String, String>{
        'usuarioEjecuta': resolveUsuarioEjecuta(usuarioEjecuta),
        'notificarInvolucrados': notificarInvolucrados.toString(),
      };
      if (expectedRev != null) {
        params['expectedRev'] = expectedRev.toString();
      }
      final uri = Uri.parse(
        '$base/workitems/$workItemId/adjuntos/$encodedId',
      ).replace(queryParameters: params);
      final headers = await _buildHeaders();

      final response = await _client.delete(uri, headers: headers);
      final data = _parseToolResult(response, markAuthOnFailure: true);

      final map = data is Map
          ? Map<String, dynamic>.from(data)
          : <String, dynamic>{};
      return AzureDevOpsWorkItemSummary.fromJson(map);
    }, contexto: 'eliminar adjunto de Work Item #$workItemId');
  }

  // ── 3.14. Buscar identidades / usuarios para menciones `@` ───────────────

  /// `GET /tools/azure-devops/identities?query=...&project=...&top=...`
  ///
  /// Busca usuarios/identidades de Azure DevOps para sugerencias de menciones
  /// con `@`. Si el servidor aún no expone el endpoint (`404` o `501`),
  /// degrada silenciosamente devolviendo lista vacía para que la UI continúe
  /// mostrando los participantes conocidos del Work Item.
  Future<List<AzureDevOpsIdentity>> searchMentionIdentities({
    required String query,
    String? project,
    int top = 10,
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh && _identitiesEndpointUnavailable) {
      return const [];
    }

    final cleanQuery = query.trim();
    final cleanProject = (project ?? '').trim();
    final clampedTop = top.clamp(1, 25);
    final cacheKey =
        '${cleanProject.toLowerCase()}::${cleanQuery.toLowerCase()}::$clampedTop';

    if (!forceRefresh) {
      final cached = _identitiesSearchCache[cacheKey];
      if (cached != null &&
          DateTime.now().difference(cached.fetchedAt) < _identitiesCacheTtl) {
        return cached.items;
      }
      final inFlight = _inFlightIdentityRequests[cacheKey];
      if (inFlight != null) return inFlight;
    }

    final future = _fetchIdentities(
      cleanQuery: cleanQuery,
      cleanProject: cleanProject,
      top: clampedTop,
      cacheKey: cacheKey,
    );
    _inFlightIdentityRequests[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightIdentityRequests[cacheKey], future)) {
        _inFlightIdentityRequests.remove(cacheKey);
      }
    }
  }

  Future<List<AzureDevOpsIdentity>> _fetchIdentities({
    required String cleanQuery,
    required String cleanProject,
    required int top,
    required String cacheKey,
  }) async {
    try {
      return await SirwebService.guardRequest(() async {
        final base = await getBaseUrl();
        final params = <String, String>{'top': top.toString()};
        if (cleanQuery.isNotEmpty) {
          params['query'] = cleanQuery;
        }
        if (cleanProject.isNotEmpty) {
          params['project'] = cleanProject;
        }
        final uri = Uri.parse(
          '$base/identities',
        ).replace(queryParameters: params);
        final headers = await _buildHeaders();
        final response = await _client.get(uri, headers: headers);

        if (response.statusCode == 404 || response.statusCode == 501) {
          _identitiesEndpointUnavailable = true;
          return const <AzureDevOpsIdentity>[];
        }

        final data = _parseToolResult(response, markAuthOnFailure: true);
        final list = <AzureDevOpsIdentity>[];
        final seen = <String>{};
        if (data is List) {
          for (final item in data) {
            if (item is Map) {
              final idObj = AzureDevOpsIdentity.fromJson(
                Map<String, dynamic>.from(item),
              );
              if (idObj.displayName.trim().isNotEmpty &&
                  seen.add(idObj.dedupeKey)) {
                list.add(idObj);
              }
            }
          }
        }
        _identitiesSearchCache[cacheKey] = (
          fetchedAt: DateTime.now(),
          items: list,
        );
        return list;
      }, contexto: 'buscar identidades Azure DevOps');
    } on AzureDevOpsApiException catch (e) {
      if (e.isNotFound || e.statusCode == 404 || e.statusCode == 501) {
        _identitiesEndpointUnavailable = true;
        return const <AzureDevOpsIdentity>[];
      }
      rethrow;
    }
  }

  String _extractErrorMessage(String body, String fallback) {
    try {
      final raw = jsonDecode(body);
      if (raw is Map) {
        final err = raw['error']?.toString() ?? raw['message']?.toString();
        if (err != null && err.trim().isNotEmpty) return err;
      }
    } catch (_) {
      // No era JSON
    }
    return fallback;
  }
}

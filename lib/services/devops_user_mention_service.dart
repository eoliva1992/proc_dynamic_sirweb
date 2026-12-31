import 'package:shared_preferences/shared_preferences.dart';

import '../models/azure_devops_models.dart';
import 'azure_devops_auth_service.dart';
import 'azure_devops_service.dart';

/// Usuario sugerido para menciones `@usuario` dentro de comentarios y editores
/// enriquecidos de Azure DevOps.
class DevOpsUserMention {
  final String displayName;
  final String? email;
  final String? roleHint;

  /// GUID de identidad en Azure DevOps (usado en `data-vss-mention="version:2.0,{identityId}"`).
  final String? identityId;

  const DevOpsUserMention({
    required this.displayName,
    this.email,
    this.roleHint,
    this.identityId,
  });

  /// Clave estable de deduplicación (correo en minúsculas o nombre).
  String get identityKey {
    final mail = email?.trim().toLowerCase() ?? '';
    if (mail.isNotEmpty) return mail;
    return displayName.trim().toLowerCase();
  }

  /// Texto que se inserta al elegir la mención (ej. `@Juan Pérez`).
  String get insertText {
    final cleanName = displayName.trim();
    if (cleanName.isNotEmpty) {
      return cleanName.startsWith('@') ? cleanName : '@$cleanName';
    }
    final cleanEmail = email?.trim() ?? '';
    return cleanEmail.startsWith('@') ? cleanEmail : '@$cleanEmail';
  }
}

/// Catálogo compartido de usuarios conocidos de Azure DevOps para
/// autocompletado `@usuario` en todas las cajas de comentarios de la app.
///
/// Consolida sin llamadas HTTP extra:
/// 1. Participantes prioritarios del Work Item actual (creador, asignado,
///    comentaristas e historial).
/// 2. Usuario autenticado actual (`AzureDevOpsAuthService.authContext`).
/// 3. Usuarios vistos durante la sesión (candidatos / Work Items abiertos).
/// 4. Historial reciente persistido en `SharedPreferences`
///    (`azure_devops_candidates_recent_users_v1`).
class DevOpsUserMentionService {
  DevOpsUserMentionService._();

  static final DevOpsUserMentionService instance = DevOpsUserMentionService._();

  static const String prefKeyRecentUsers =
      'azure_devops_candidates_recent_users_v1';

  final Map<String, DevOpsUserMention> _sessionUsers =
      <String, DevOpsUserMention>{};
  List<String> _recentUsers = const <String>[];
  bool _recentLoaded = false;

  /// Carga el historial reciente persistido si aún no está en memoria.
  Future<void> ensureRecentLoaded() async {
    if (_recentLoaded) return;
    _recentLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(prefKeyRecentUsers);
      if (saved != null) {
        _recentUsers = saved
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .take(15)
            .toList();
      }
    } catch (_) {}
  }

  /// Registra un usuario en la caché de sesión en memoria.
  void registerUser({
    String? displayName,
    String? email,
    String? roleHint,
    String? identityId,
  }) {
    final mention = _normalizeMention(
      displayName: displayName,
      email: email,
      roleHint: roleHint,
      identityId: identityId,
    );
    if (mention == null) return;
    _upsertInto(_sessionUsers, mention);
  }

  /// Registra usuarios a partir de una lista de resúmenes de Work Items.
  void registerFromSummaries(Iterable<AzureDevOpsWorkItemSummary> items) {
    for (final wi in items) {
      registerUser(
        displayName: wi.assignedTo,
        email: wi.assignedToEmail,
        roleHint: 'Asignado',
      );
      registerUser(
        displayName: wi.createdBy,
        email: wi.createdByEmail,
        roleHint: 'Creador',
      );
    }
  }

  /// Registra participantes a partir de un [AzureDevOpsWorkItemDetail] y
  /// opcionalmente de su lista de [participants].
  void registerFromWorkItemDetail(
    AzureDevOpsWorkItemDetail detail, {
    List<AzureDevOpsWorkItemParticipant>? participants,
  }) {
    final s = detail.summary;
    registerUser(
      displayName: s.createdBy,
      email: s.createdByEmail,
      roleHint: 'Creador',
    );
    registerUser(
      displayName: s.assignedTo,
      email: s.assignedToEmail,
      roleHint: 'Asignado',
    );
    for (final c in detail.comments) {
      registerUser(
        displayName: c.createdBy,
        email: c.createdByEmail,
        roleHint: 'Comentó',
      );
    }
    if (participants != null) {
      for (final p in participants) {
        registerUser(
          displayName: p.displayName,
          email: p.email,
          roleHint: p.roles.isNotEmpty ? p.roles.first : null,
        );
      }
    }
  }

  /// Convierte los participantes / metadatos de un Work Item en una lista
  /// prioritaria de [DevOpsUserMention] para pasar a `DevOpsMarkdownEditor`.
  static List<DevOpsUserMention> mentionsFromDetail(
    AzureDevOpsWorkItemDetail detail, {
    List<AzureDevOpsWorkItemParticipant>? participants,
  }) {
    final byKey = <String, DevOpsUserMention>{};
    if (participants != null && participants.isNotEmpty) {
      for (final p in participants) {
        final m = _normalizeMention(
          displayName: p.displayName,
          email: p.email,
          roleHint: p.roles.isNotEmpty ? p.roles.join(' · ') : null,
        );
        if (m != null) _upsertInto(byKey, m);
      }
    } else {
      final derived = AzureDevOpsWorkItemHistoryResult.buildParticipants(
        detail: detail,
      );
      for (final p in derived) {
        final m = _normalizeMention(
          displayName: p.displayName,
          email: p.email,
          roleHint: p.roles.isNotEmpty ? p.roles.join(' · ') : null,
        );
        if (m != null) _upsertInto(byKey, m);
      }
    }
    return byKey.values.toList();
  }

  /// Recuerda un usuario elegido en memoria y en `SharedPreferences`.
  Future<void> rememberMention(DevOpsUserMention mention) async {
    _upsertInto(_sessionUsers, mention);
    final token = (mention.email?.trim().isNotEmpty == true)
        ? mention.email!.trim()
        : mention.displayName.trim();
    if (token.isEmpty || token.toLowerCase() == '@me') return;

    final merged = <String>[];
    final seen = <String>{};
    for (final item in [token, ..._recentUsers]) {
      final key = item.toLowerCase();
      if (seen.add(key)) {
        merged.add(item);
        if (merged.length >= 15) break;
      }
    }
    _recentUsers = merged;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(prefKeyRecentUsers, merged);
    } catch (_) {}
  }

  /// Devuelve sugerencias filtradas por [query] (texto posterior a `@`),
  /// priorizando [priorityUsers] del Work Item actual.
  List<DevOpsUserMention> suggest(
    String query, {
    List<DevOpsUserMention> priorityUsers = const <DevOpsUserMention>[],
    int limit = 10,
  }) {
    final merged = <String, DevOpsUserMention>{};

    // 1. Participantes del Work Item actual
    for (final p in priorityUsers) {
      final m = _normalizeMention(
        displayName: p.displayName,
        email: p.email,
        roleHint: p.roleHint,
      );
      if (m != null) _upsertInto(merged, m);
    }

    // 2. Usuario autenticado
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    if (authCtx != null) {
      final authMention = _normalizeMention(
        displayName: authCtx.displayName,
        email: authCtx.email,
        roleHint: 'Tú',
      );
      if (authMention != null) _upsertInto(merged, authMention);
    }

    // 3. Usuarios vistos en la sesión
    for (final u in _sessionUsers.values) {
      _upsertInto(merged, u);
    }

    // 4. Historial reciente persistido
    for (final recent in _recentUsers) {
      if (recent.toLowerCase() == '@me') continue;
      final isEmail = recent.contains('@');
      final m = _normalizeMention(
        displayName: recent,
        email: isEmail ? recent : null,
        roleHint: 'Reciente',
      );
      if (m != null) _upsertInto(merged, m);
    }

    final q = query.trim().toLowerCase();
    final all = merged.values.toList();
    if (q.isEmpty) {
      return all.take(limit).toList();
    }

    return all
        .where((u) {
          final nameLow = u.displayName.toLowerCase();
          final emailLow = u.email?.toLowerCase() ?? '';
          return nameLow.contains(q) || emailLow.contains(q);
        })
        .take(limit)
        .toList();
  }

  /// Indica si [mention] corresponde al usuario autenticado actualmente.
  static bool isCurrentAuthUser(DevOpsUserMention mention) {
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    if (authCtx == null) return false;
    final authEmail = authCtx.email?.trim().toLowerCase() ?? '';
    final authName = authCtx.displayName?.trim().toLowerCase() ?? '';
    final mEmail = mention.email?.trim().toLowerCase() ?? '';
    final mName = mention.displayName.trim().toLowerCase();
    if (authEmail.isNotEmpty && mEmail.isNotEmpty && authEmail == mEmail) {
      return true;
    }
    if (authName.isNotEmpty && mName == authName) {
      return true;
    }
    return false;
  }

  /// Devuelve los tokens `@Nombre` conocidos (ordenados del más largo al más
  /// corto) para resaltar y renderizar menciones con varios apellidos/palabras
  /// exactamente como referencias de Azure DevOps.
  List<String> knownMentionTokens({
    List<DevOpsUserMention> extraUsers = const <DevOpsUserMention>[],
    Iterable<String> extraTokens = const <String>[],
  }) {
    final tokens = <String>{};
    void addToken(String raw) {
      final clean = raw.trim();
      if (clean.length < 2) return;
      tokens.add(clean.startsWith('@') ? clean : '@$clean');
    }

    for (final t in extraTokens) {
      addToken(t);
    }
    for (final u in extraUsers) {
      addToken(u.insertText);
    }
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    if (authCtx?.displayName?.trim().isNotEmpty == true) {
      addToken(authCtx!.displayName!);
    }
    for (final u in _sessionUsers.values) {
      addToken(u.insertText);
    }
    for (final recent in _recentUsers) {
      if (recent.toLowerCase() != '@me') {
        addToken(recent);
      }
    }

    final sorted = tokens.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    return sorted;
  }

  /// Construye un `RegExp` que detecta menciones `@Nombre` conocidas (incluso
  /// con espacios) y menciones simples `@alias` (evitando correos electrónicos).
  static RegExp buildMentionHighlightRegex(List<String> knownTokens) {
    final escapedKnown = knownTokens
        .where((t) => t.startsWith('@') && t.length > 1)
        .map(RegExp.escape)
        .toList();
    final parts = <String>[
      ...escapedKnown,
      // Menciones simples de una palabra (@eoliva, @jperez) sin coincidir con correos
      r'@[A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9._-]{2,}',
    ];
    return RegExp(
      '(?<![A-Za-z0-9._%+-])(?:${parts.join('|')})(?![A-Za-z0-9._%+-])',
      caseSensitive: false,
    );
  }

  /// Busca un [DevOpsUserMention] (incluyendo `identityId` si está disponible)
  /// a partir de un token `@Nombre` o `@correo`.
  DevOpsUserMention? resolveMention(
    String rawToken, {
    List<DevOpsUserMention> priorityUsers = const <DevOpsUserMention>[],
  }) {
    var clean = rawToken.trim();
    if (clean.startsWith('@')) {
      clean = clean.substring(1).trim();
    }
    if (clean.isEmpty) return null;
    final target = clean.toLowerCase();

    DevOpsUserMention? matchIn(Iterable<DevOpsUserMention> list) {
      for (final u in list) {
        final nameLow = u.displayName.trim().toLowerCase();
        final emailLow = u.email?.trim().toLowerCase() ?? '';
        final aliasLow = emailLow.contains('@')
            ? emailLow.split('@').first
            : '';
        if (nameLow == target ||
            (emailLow.isNotEmpty && emailLow == target) ||
            (aliasLow.isNotEmpty && aliasLow == target)) {
          return u;
        }
      }
      return null;
    }

    // Buscar primero en _sessionUsers (que acumula identityId resueltos)
    final fromSession = matchIn(_sessionUsers.values);
    final fromPriority = matchIn(priorityUsers);
    if (fromSession != null &&
        fromSession.identityId != null &&
        fromSession.identityId!.isNotEmpty) {
      return fromSession;
    }
    if (fromPriority != null &&
        fromPriority.identityId != null &&
        fromPriority.identityId!.isNotEmpty) {
      return fromPriority;
    }
    return fromSession ?? fromPriority;
  }

  /// Consulta identidades en Azure DevOps vía MCPSirweb (`/identidades`) y las
  /// registra en la caché de sesión con su `identityId` (GUID).
  Future<List<DevOpsUserMention>> searchRemoteIdentities({
    String? query,
    String? project,
    int top = 10,
  }) async {
    try {
      final rows = await AzureDevOpsService.instance.searchIdentities(
        query: query,
        project: project,
        top: top,
      );
      final out = <DevOpsUserMention>[];
      for (final row in rows) {
        final m = _normalizeMention(
          displayName: row['displayName'],
          email: row['email'],
          identityId: row['id'],
        );
        if (m != null) {
          _upsertInto(_sessionUsers, m);
          out.add(m);
        }
      }
      return out;
    } catch (_) {
      return const <DevOpsUserMention>[];
    }
  }

  /// Resuelve los GUIDs (`identityId`) de cualquier mención `@usuario` presente
  /// en [text] que aún no tenga `identityId` en caché, consultando
  /// `GET /tools/azure-devops/identidades` de forma silenciosa.
  Future<void> ensureIdentitiesForMentions(
    String text, {
    String? project,
    List<DevOpsUserMention> priorityUsers = const <DevOpsUserMention>[],
  }) async {
    if (!text.contains('@')) return;
    final tokens = knownMentionTokens(extraUsers: priorityUsers);
    final regex = buildMentionHighlightRegex(tokens);
    final matches = regex.allMatches(text);
    final queriesToResolve = <String>{};

    for (final m in matches) {
      final rawToken = text.substring(m.start, m.end);
      final resolved = resolveMention(rawToken, priorityUsers: priorityUsers);
      if (resolved?.identityId != null && resolved!.identityId!.isNotEmpty) {
        continue;
      }
      final lookup = (resolved?.email?.trim().isNotEmpty == true)
          ? resolved!.email!.trim()
          : (resolved?.displayName.trim().isNotEmpty == true
                ? resolved!.displayName.trim()
                : rawToken.substring(1).trim());
      if (lookup.isNotEmpty) {
        queriesToResolve.add(lookup);
      }
    }

    if (queriesToResolve.isEmpty) return;

    await Future.wait(
      queriesToResolve.take(6).map((q) async {
        try {
          await searchRemoteIdentities(
            query: q,
            project: project,
            top: 5,
          ).timeout(const Duration(seconds: 4));
        } catch (_) {
          // Silencioso: si el backend aún no expone /identidades o vence timeout,
          // el comentario igual se envía sin bloquear al usuario.
        }
      }),
    );
  }

  /// Limpia la caché en memoria (solo para pruebas).
  void resetForTesting() {
    _sessionUsers.clear();
    _recentUsers = const <String>[];
    _recentLoaded = false;
  }

  static DevOpsUserMention? _normalizeMention({
    String? displayName,
    String? email,
    String? roleHint,
    String? identityId,
  }) {
    var cleanName = displayName?.trim() ?? '';
    var cleanEmail = email?.trim() ?? '';
    final cleanId = identityId?.trim() ?? '';
    final angleMatch = RegExp(r'^(.+?)\s*<([^>]+)>$').firstMatch(cleanName);
    if (angleMatch != null) {
      cleanName = angleMatch.group(1)!.trim();
      if (cleanEmail.isEmpty) {
        cleanEmail = angleMatch.group(2)!.trim();
      }
    }
    if (cleanName.startsWith('@') && !cleanName.substring(1).contains('@')) {
      cleanName = cleanName.substring(1).trim();
    }
    if (cleanName.isEmpty && cleanEmail.isEmpty) return null;
    if (cleanName.isEmpty) cleanName = cleanEmail;
    return DevOpsUserMention(
      displayName: cleanName,
      email: cleanEmail.isNotEmpty ? cleanEmail : null,
      roleHint: roleHint != null && roleHint.trim().isNotEmpty
          ? roleHint.trim()
          : null,
      identityId: cleanId.isNotEmpty ? cleanId : null,
    );
  }

  static void _upsertInto(
    Map<String, DevOpsUserMention> map,
    DevOpsUserMention incoming,
  ) {
    final mailKey = incoming.email?.trim().toLowerCase();
    final nameKey = incoming.displayName.trim().toLowerCase();

    String? existingKey;
    if (mailKey != null && mailKey.isNotEmpty && map.containsKey(mailKey)) {
      existingKey = mailKey;
    } else if (map.containsKey(nameKey)) {
      existingKey = nameKey;
    } else if (mailKey == null || mailKey.isEmpty) {
      for (final entry in map.entries) {
        if (entry.value.displayName.trim().toLowerCase() == nameKey) {
          existingKey = entry.key;
          break;
        }
      }
    }

    if (existingKey == null) {
      map[incoming.identityKey] = incoming;
      return;
    }

    final prev = map[existingKey]!;
    final mergedName =
        (prev.displayName.contains('@') && !incoming.displayName.contains('@'))
        ? incoming.displayName
        : prev.displayName;
    final mergedEmail = (prev.email != null && prev.email!.isNotEmpty)
        ? prev.email
        : incoming.email;
    final mergedRole = (prev.roleHint != null && prev.roleHint!.isNotEmpty)
        ? prev.roleHint
        : incoming.roleHint;
    final mergedId =
        (incoming.identityId != null && incoming.identityId!.isNotEmpty)
        ? incoming.identityId
        : prev.identityId;

    final updated = DevOpsUserMention(
      displayName: mergedName,
      email: mergedEmail,
      roleHint: mergedRole,
      identityId: mergedId,
    );
    if (existingKey != updated.identityKey) {
      map.remove(existingKey);
    }
    map[updated.identityKey] = updated;
  }
}

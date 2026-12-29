import '../../models/azure_devops_models.dart';

/// Resultado de detectar un trigger activo de mención `@query` alrededor del
/// cursor en un campo de texto Markdown.
class DevOpsMentionTrigger {
  /// Índice del carácter `@` dentro del texto.
  final int startOffset;

  /// Índice actual del cursor (fin del texto a reemplazar).
  final int endOffset;

  /// Texto escrito inmediatamente después de `@` (sin el `@`).
  final String query;

  const DevOpsMentionTrigger({
    required this.startOffset,
    required this.endOffset,
    required this.query,
  });
}

/// Detecta si el cursor actual en [text] (posición [cursorOffset]) se encuentra
/// escribiendo una mención iniciada con `@`.
///
/// Reglas:
/// - Debe haber un `@` antes del cursor sin saltos de línea entre `@` y el cursor.
/// - El carácter inmediato anterior a `@` (si existe) debe ser inicio de texto,
///   espacio en blanco o delimitador de apertura (`(`, `[`, `{`, `:`, `;`, `,`,
///   `/`, `"`, `'`, `*`, `_`, `>`), evitando falsos positivos en correos como
///   `usuario@empresa.com`.
/// - Ignora posiciones dentro de bloques de código Markdown (```` ``` ````) o
///   código inline (`` ` ``).
/// - Limita la longitud del query a 40 caracteres y máximo 2 espacios para no
///   disparar en párrafos completos tras un `@` antiguo.
DevOpsMentionTrigger? detectDevOpsMentionTrigger(
  String text,
  int cursorOffset,
) {
  if (text.isEmpty || cursorOffset <= 0 || cursorOffset > text.length) {
    return null;
  }

  final beforeCursor = text.substring(0, cursorOffset);

  // Ignorar si estamos dentro de un bloque de código fenced (```).
  final fenceCount = RegExp(r'```').allMatches(beforeCursor).length;
  if (fenceCount.isOdd) return null;

  // Buscar el último `@` en la línea actual.
  final lineStart = beforeCursor.lastIndexOf('\n') + 1;
  final currentLine = beforeCursor.substring(lineStart);

  // Ignorar si estamos dentro de código inline (`...`) en la línea actual.
  final inlineTickCount = '`'.allMatches(currentLine).length;
  if (inlineTickCount.isOdd) return null;

  final atInLine = currentLine.lastIndexOf('@');
  if (atInLine < 0) return null;

  final atOffset = lineStart + atInLine;

  // Verificar límite previo a `@` para evitar emails (`foo@bar.com`).
  if (atOffset > 0) {
    final prevChar = text[atOffset - 1];
    final isBoundary = RegExp(r'''[\s\(\[\{:,;/"'*_>\-]''').hasMatch(prevChar);
    if (!isBoundary) return null;
  }

  final query = text.substring(atOffset + 1, cursorOffset);
  if (query.length > 40) return null;
  if (query.contains('\n') || query.contains('\r') || query.contains('@')) {
    return null;
  }
  // Permitir buscar "Nombre Apellido" (máximo 2 espacios), pero no frases largas.
  final spaceCount = ' '.allMatches(query).length;
  if (spaceCount > 2) return null;

  return DevOpsMentionTrigger(
    startOffset: atOffset,
    endOffset: cursorOffset,
    query: query,
  );
}

/// Rastrea las menciones seleccionadas en un compositor de comentarios para
/// mostrar `@Nombre` limpio mientras el usuario escribe y serializar a HTML
/// nativo de Azure DevOps (`<a href="#" data-vss-mention="version:2.0,{id}">@Nombre</a>`)
/// al momento de enviar.
class DevOpsMentionTracker {
  final Map<String, AzureDevOpsIdentity> _byLabelLower = {};

  bool get isEmpty => _byLabelLower.isEmpty;

  /// Registra una identidad seleccionada por el usuario.
  void register(AzureDevOpsIdentity identity) {
    final label = identity.displayName.trim();
    if (label.isEmpty) return;
    final key = label.toLowerCase();
    final existing = _byLabelLower[key];
    // Conservar una entrada con GUID si la nueva no lo tiene.
    if (existing != null && existing.hasIdentityId && !identity.hasIdentityId) {
      return;
    }
    _byLabelLower[key] = identity;
  }

  /// Registra múltiples identidades conocidas (p. ej. participantes del Work Item).
  void registerAll(Iterable<AzureDevOpsIdentity> identities) {
    for (final identity in identities) {
      register(identity);
    }
  }

  /// Limpia las menciones registradas (llamar tras enviar o descartar el borrador).
  void clear() => _byLabelLower.clear();

  /// Reemplaza cada aparición de `@DisplayName` registrada con `id` (GUID)
  /// por `<a href="#" data-vss-mention="version:2.0,{id}">@DisplayName</a>`.
  ///
  /// Las apariciones ya envueltas en `data-vss-mention` o sin `id` se dejan
  /// intactas. Se procesan los nombres más largos primero para evitar
  /// reemplazos parciales cuando un nombre es prefijo de otro.
  String applyToOutgoingText(String rawText) {
    if (rawText.isEmpty || _byLabelLower.isEmpty) return rawText;

    final entries =
        _byLabelLower.values
            .where((id) => id.hasIdentityId && id.displayName.trim().isNotEmpty)
            .toList()
          ..sort(
            (a, b) => b.displayName.trim().length.compareTo(
              a.displayName.trim().length,
            ),
          );

    if (entries.isEmpty) return rawText;

    var result = rawText;
    for (final identity in entries) {
      final label = identity.displayName.trim();
      final escaped = RegExp.escape(label);
      // Coincide `@Nombre` cuando no va precedido por carácter de palabra ni `>`
      // (evitando re-reemplazar `@Nombre` dentro de `<a data-vss-mention=...>@Nombre</a>`)
      // y no seguido por letras/dígitos del mismo identificador.
      final pattern = RegExp(
        '(?<![\\w>])${RegExp.escape('@')}$escaped(?![\\w])',
        caseSensitive: false,
      );
      final htmlMention = identity.toDevOpsMentionHtml();
      result = result.replaceAll(pattern, htmlMention);
    }
    return result;
  }
}

/// Extrae identidades sugeridas localmente desde un [AzureDevOpsWorkItemDetail]
/// (asignado, creador, modificador y autores de comentarios), deduplicadas.
List<AzureDevOpsIdentity> buildLocalMentionsFromWorkItem({
  AzureDevOpsWorkItemSummary? summary,
  List<AzureDevOpsComment> comments = const [],
  Iterable<AzureDevOpsIdentity> extra = const [],
}) {
  final result = <AzureDevOpsIdentity>[];
  final seen = <String>{};

  void addCandidate(String? name, String? email) {
    final cleanName = (name ?? '').trim();
    final cleanEmail = (email ?? '').trim();
    final display = cleanName.isNotEmpty ? cleanName : cleanEmail;
    if (display.isEmpty) return;
    final candidate = AzureDevOpsIdentity(
      displayName: display,
      uniqueName: cleanEmail.isNotEmpty ? cleanEmail : null,
    );
    if (seen.add(candidate.dedupeKey)) {
      result.add(candidate);
    }
  }

  for (final item in extra) {
    if (item.displayName.trim().isNotEmpty && seen.add(item.dedupeKey)) {
      result.add(item);
    }
  }

  if (summary != null) {
    addCandidate(summary.assignedTo, summary.assignedToEmail);
    addCandidate(summary.createdBy, summary.createdByEmail);
  }

  for (final comment in comments) {
    addCandidate(comment.createdBy, comment.createdByEmail);
  }

  return result;
}

/// Combina y deduplica sugerencias locales y remotas para un [query].
/// Las identidades remotas (con `id` GUID) tienen prioridad cuando comparten
/// correo o nombre con una sugerencia local sin `id`.
List<AzureDevOpsIdentity> mergeMentionSuggestions({
  required String query,
  required List<AzureDevOpsIdentity> localSuggestions,
  required List<AzureDevOpsIdentity> remoteSuggestions,
  int maxResults = 8,
}) {
  final merged = <AzureDevOpsIdentity>[];
  final seenIds = <String>{};
  final seenEmails = <String>{};
  final seenNames = <String>{};

  bool tryAdd(AzureDevOpsIdentity item) {
    final nameKey = item.displayName.trim().toLowerCase();
    if (nameKey.isEmpty) return false;
    final idKey = item.id.trim().toLowerCase();
    final mailKey = (item.uniqueName ?? '').trim().toLowerCase();

    if (idKey.isNotEmpty && seenIds.contains(idKey)) return false;
    if (mailKey.isNotEmpty && seenEmails.contains(mailKey)) return false;
    if (seenNames.contains(nameKey)) return false;

    if (idKey.isNotEmpty) seenIds.add(idKey);
    if (mailKey.isNotEmpty) seenEmails.add(mailKey);
    seenNames.add(nameKey);
    merged.add(item);
    return true;
  }

  // Priorizar resultados remotos (traen GUID real para notificación en DevOps).
  for (final item in remoteSuggestions) {
    if (item.matchesQuery(query)) {
      tryAdd(item);
      if (merged.length >= maxResults) return merged;
    }
  }

  for (final item in localSuggestions) {
    if (item.matchesQuery(query)) {
      tryAdd(item);
      if (merged.length >= maxResults) return merged;
    }
  }

  return merged;
}

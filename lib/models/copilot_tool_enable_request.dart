import 'dart:convert';

/// Solicitud estructurada de Copilot (o detectada automáticamente por rechazo
/// `--deny-tool`) para habilitar temporalmente una o más herramientas MCP que
/// están deshabilitadas en la configuración del usuario.
class CopilotToolEnableRequest {
  final String serverKey;
  final List<String> tools;
  final String reason;
  final bool resolved;
  final String? resolutionLabel;

  const CopilotToolEnableRequest({
    required this.serverKey,
    required this.tools,
    this.reason = '',
    this.resolved = false,
    this.resolutionLabel,
  });

  bool get isValid => serverKey.trim().isNotEmpty && tools.isNotEmpty;

  CopilotToolEnableRequest copyWith({
    String? serverKey,
    List<String>? tools,
    String? reason,
    bool? resolved,
    String? resolutionLabel,
  }) {
    return CopilotToolEnableRequest(
      serverKey: serverKey ?? this.serverKey,
      tools: tools ?? this.tools,
      reason: reason ?? this.reason,
      resolved: resolved ?? this.resolved,
      resolutionLabel: resolutionLabel ?? this.resolutionLabel,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'server': serverKey,
    'tools': tools,
    if (reason.trim().isNotEmpty) 'reason': reason.trim(),
    if (resolved) 'resolved': true,
    if (resolutionLabel != null && resolutionLabel!.trim().isNotEmpty)
      'resolutionLabel': resolutionLabel!.trim(),
  };

  factory CopilotToolEnableRequest.fromJson(Map<String, dynamic> json) {
    final server = (json['server'] ?? json['serverKey'] ?? json['mcp'] ?? '')
        .toString()
        .trim();
    final toolsOut = <String>[];
    final rawTools = json['tools'];
    if (rawTools is List) {
      for (final item in rawTools) {
        final name = item.toString().trim();
        if (name.isNotEmpty && !toolsOut.contains(name)) {
          toolsOut.add(name);
        }
      }
    } else if (json['tool'] != null) {
      final single = json['tool'].toString().trim();
      if (single.isNotEmpty) toolsOut.add(single);
    }
    final reason = (json['reason'] ?? json['motivo'] ?? '').toString().trim();
    final resLabel = json['resolutionLabel']?.toString().trim();
    return CopilotToolEnableRequest(
      serverKey: server,
      tools: List<String>.unmodifiable(toolsOut),
      reason: reason,
      resolved: json['resolved'] == true,
      resolutionLabel: (resLabel != null && resLabel.isNotEmpty)
          ? resLabel
          : null,
    );
  }
}

class CopilotToolEnableParseResult {
  final String cleanMarkdown;
  final CopilotToolEnableRequest? request;

  const CopilotToolEnableParseResult({
    required this.cleanMarkdown,
    this.request,
  });

  bool get hasRequest => request != null && request!.isValid;
}

/// Parsea bloques cercados ```` ```copilot-enable-tools ```` emitidos por el
/// asistente y detecta automáticamente herramientas bloqueadas por
/// `--deny-tool` a partir de los pasos de actividad fallidos.
class CopilotToolEnableParser {
  CopilotToolEnableParser._();

  static final RegExp _fencedBlockRegex = RegExp(
    r'```[ \t]*copilot-enable-tools[ \t]*\r?\n([\s\S]*?)```',
    caseSensitive: false,
  );

  static CopilotToolEnableParseResult parse(
    String markdown, {
    String defaultServerKey = 'Sirweb-MCP-Server',
  }) {
    final matches = _fencedBlockRegex.allMatches(markdown).toList();
    if (matches.isEmpty) {
      return CopilotToolEnableParseResult(cleanMarkdown: markdown);
    }

    String? resolvedServer;
    final collectedTools = <String>[];
    final reasons = <String>[];
    final rangesToStrip = <({int start, int end})>[];

    for (final m in matches) {
      final rawJson = (m.group(1) ?? '').trim();
      if (rawJson.isEmpty) continue;
      try {
        final decoded = jsonDecode(rawJson);
        if (decoded is! Map) continue;
        final map = Map<String, dynamic>.from(decoded);
        final parsed = CopilotToolEnableRequest.fromJson(map);
        if (parsed.tools.isEmpty) continue;
        resolvedServer ??= parsed.serverKey.isNotEmpty
            ? parsed.serverKey
            : defaultServerKey;
        for (final t in parsed.tools) {
          if (!collectedTools.contains(t)) {
            collectedTools.add(t);
          }
        }
        if (parsed.reason.isNotEmpty && !reasons.contains(parsed.reason)) {
          reasons.add(parsed.reason);
        }
        rangesToStrip.add((start: m.start, end: m.end));
      } catch (_) {}
    }

    if (collectedTools.isEmpty) {
      return CopilotToolEnableParseResult(cleanMarkdown: markdown);
    }

    final cleanBuf = StringBuffer();
    var cursor = 0;
    for (final r in rangesToStrip) {
      if (r.start > cursor) {
        cleanBuf.write(markdown.substring(cursor, r.start));
      }
      cursor = r.end;
    }
    if (cursor < markdown.length) {
      cleanBuf.write(markdown.substring(cursor));
    }

    final cleaned = cleanBuf
        .toString()
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();

    return CopilotToolEnableParseResult(
      cleanMarkdown: cleaned,
      request: CopilotToolEnableRequest(
        serverKey: resolvedServer ?? defaultServerKey,
        tools: List<String>.unmodifiable(collectedTools),
        reason: reasons.join(' · '),
      ),
    );
  }

  /// Detecta si algún paso fallido corresponde a un tool deshabilitado en
  /// [disabledToolsByServer] (por ejemplo rechazado por `--deny-tool`) y
  /// construye una solicitud de activación temporal automáticamente.
  static CopilotToolEnableRequest? detectFromDeniedSteps({
    required Iterable<
      ({String? serverName, String? toolName, String? detail, bool failed})
    >
    steps,
    required Map<String, Set<String>> disabledToolsByServer,
  }) {
    if (disabledToolsByServer.isEmpty) return null;

    String? matchedServer;
    final matchedTools = <String>[];

    for (final step in steps) {
      if (!step.failed) continue;
      final tool = step.toolName?.trim() ?? '';
      if (tool.isEmpty) continue;
      final detailLower = (step.detail ?? '').toLowerCase();
      final looksDenied =
          detailLower.contains('denied') ||
          detailLower.contains('disabled') ||
          detailLower.contains('not allowed') ||
          detailLower.contains('permission') ||
          detailLower.contains('blocked') ||
          detailLower.contains('denegad');

      for (final entry in disabledToolsByServer.entries) {
        final serverKey = entry.key;
        final disabledSet = entry.value;
        final exactMatch = disabledSet.firstWhere(
          (d) => d.toLowerCase() == tool.toLowerCase(),
          orElse: () => '',
        );
        if (exactMatch.isEmpty) continue;

        final serverHint = step.serverName?.trim().toLowerCase() ?? '';
        final normalizedKey = serverKey.toLowerCase().replaceAll(
          RegExp(r'[\s_-]+'),
          '',
        );
        final normalizedHint = serverHint.replaceAll(RegExp(r'[\s_-]+'), '');
        final serverMatches =
            normalizedHint.isEmpty ||
            normalizedKey.contains(normalizedHint) ||
            normalizedHint.contains(normalizedKey);
        if (!serverMatches && !looksDenied) continue;

        matchedServer ??= serverKey;
        if (matchedServer == serverKey && !matchedTools.contains(exactMatch)) {
          matchedTools.add(exactMatch);
        }
      }
    }

    if (matchedServer == null || matchedTools.isEmpty) return null;
    return CopilotToolEnableRequest(
      serverKey: matchedServer,
      tools: List<String>.unmodifiable(matchedTools),
      reason:
          'Copilot intentó usar herramienta(s) deshabilitada(s) en tu configuración.',
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/copilot_models.dart';
import '../models/operations_project_models.dart';
import 'copilot_config_service.dart';

/// Firma inyectable para pruebas unitarias de descubrimiento en vivo (`tools/list`).
typedef McpLiveToolsDiscoverer =
    Future<List<String>> Function(
      String serverKey,
      Map<String, dynamic> rawConfig, {
      required Duration timeout,
    });

/// Servicio de diagnóstico y control de servidores MCP requeridos
/// (Azure DevOps, Sirweb-MCP-Server y sqlcl-mcp-server).
///
/// Lee la configuración desde:
/// 1. `<projectPath>/.vscode/mcp.json`
/// 2. `%APPDATA%/Code/User/mcp.json` (VS Code del usuario)
/// 3. `%USERPROFILE%/.copilot/mcp-config.json` (GitHub Copilot CLI)
class McpDiagnosticsService {
  McpDiagnosticsService._();

  static final McpDiagnosticsService instance = McpDiagnosticsService._();

  static McpLiveToolsDiscoverer? _liveToolsDiscovererForTesting;

  @visibleForTesting
  static void setLiveToolsDiscovererForTesting(
    McpLiveToolsDiscoverer? discoverer,
  ) {
    _liveToolsDiscovererForTesting = discoverer;
  }

  /// Resuelve las rutas candidatas donde pueden estar declarados los MCPs.
  static List<String> resolveCandidateConfigPaths({
    String? projectPath,
    Map<String, String>? environment,
  }) {
    final env = environment ?? Platform.environment;
    final sep = Platform.pathSeparator;
    final paths = <String>[];

    final trimmedProject = projectPath?.trim() ?? '';
    if (trimmedProject.isNotEmpty) {
      paths.add('$trimmedProject$sep.vscode${sep}mcp.json');
    }

    final appData = env['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      paths.add('$appData${sep}Code${sep}User${sep}mcp.json');
    }

    final home = env['USERPROFILE'] ?? env['HOME'];
    if (home != null && home.isNotEmpty) {
      paths.add('$home$sep.copilot${sep}mcp-config.json');
    }

    return paths;
  }

  /// Elimina comentarios JSONC (`// ...`, `/* ... */`) y comas finales antes
  /// de `}` o `]`, preservando las cadenas de texto intactas.
  static String stripJsoncCommentsAndTrailingCommas(String input) {
    final buf = StringBuffer();
    var inString = false;
    var escaped = false;
    var i = 0;

    while (i < input.length) {
      final ch = input[i];
      if (inString) {
        buf.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        i++;
        continue;
      }

      if (ch == '"') {
        inString = true;
        buf.write(ch);
        i++;
        continue;
      }

      if (ch == '/' && i + 1 < input.length && input[i + 1] == '/') {
        i += 2;
        while (i < input.length && input[i] != '\n') {
          i++;
        }
        continue;
      }

      if (ch == '/' && i + 1 < input.length && input[i + 1] == '*') {
        i += 2;
        while (i + 1 < input.length &&
            !(input[i] == '*' && input[i + 1] == '/')) {
          i++;
        }
        i += 2;
        continue;
      }

      buf.write(ch);
      i++;
    }

    // Quitar comas finales antes de } o ]
    return buf.toString().replaceAllMapped(
      RegExp(r',\s*([}\]])'),
      (m) => m.group(1)!,
    );
  }

  /// Parsea un archivo JSON/JSONC de configuración MCP (`mcpServers` o `servers`)
  /// y devuelve el mapa `serverKey -> configMap`.
  static Map<String, Map<String, dynamic>> parseMcpConfigJson(String raw) {
    final cleaned = stripJsoncCommentsAndTrailingCommas(raw).trim();
    if (cleaned.isEmpty) return const <String, Map<String, dynamic>>{};
    try {
      final decoded = jsonDecode(cleaned);
      if (decoded is! Map) return const <String, Map<String, dynamic>>{};
      final container = decoded['mcpServers'] ?? decoded['servers'];
      if (container is! Map) return const <String, Map<String, dynamic>>{};
      final out = <String, Map<String, dynamic>>{};
      for (final entry in container.entries) {
        final key = entry.key.toString().trim();
        if (key.isEmpty || entry.value is! Map) continue;
        out[key] = Map<String, dynamic>.from(entry.value as Map);
      }
      return out;
    } catch (_) {
      return const <String, Map<String, dynamic>>{};
    }
  }

  /// Inspecciona los archivos de configuración MCP del equipo/proyecto y
  /// devuelve el estado de los 3 MCPs requeridos + cualquier servidor extra.
  ///
  /// Cuando [discoverLiveTools] es `true`, consulta en paralelo `tools/list`
  /// vía JSON-RPC MCP a los servidores HTTP/SSE instalados (como
  /// `Sirweb-MCP-Server`) para listar el 100% de sus herramientas reales y
  /// permitir deshabilitar cualquiera desde la UI.
  Future<McpDiagnosticsSnapshot> inspect({
    String? projectPath,
    CopilotConfig? config,
    OperationsProjectSnapshot? projectSnapshot,
    List<String>? overrideConfigPaths,
    bool updateSharedState = true,
    bool discoverLiveTools = true,
    Duration liveToolsTimeout = const Duration(seconds: 6),
  }) async {
    final effectiveConfig =
        config ?? await CopilotConfigService.instance.loadConfig();
    final effectiveProjectPath =
        (projectPath != null && projectPath.trim().isNotEmpty)
        ? projectPath.trim()
        : effectiveConfig.operationsProjectPath;
    final effectiveSnapshot =
        projectSnapshot ??
        CopilotConfigService.instance.operationsProject.value;

    final candidatePaths =
        overrideConfigPaths ??
        resolveCandidateConfigPaths(projectPath: effectiveProjectPath);

    final checkedFiles = <String>[];
    final detectedRaw = <String, _DetectedMcpEntry>{};

    for (final path in candidatePaths) {
      final file = File(path);
      if (!await file.exists()) continue;
      checkedFiles.add(path);
      try {
        final raw = await file.readAsString();
        final parsed = parseMcpConfigJson(raw);
        for (final entry in parsed.entries) {
          // Prioridad al primer archivo que declara esa clave (proyecto > VS Code > Copilot CLI)
          detectedRaw.putIfAbsent(
            entry.key,
            () => _DetectedMcpEntry(
              serverKey: entry.key,
              sourceFile: path,
              config: entry.value,
            ),
          );
        }
      } catch (_) {}
    }

    // Herramientas adicionales declaradas en los .agent.md del proyecto
    final agentToolsByRequired = _extractAgentToolsByRequiredMcp(
      effectiveSnapshot,
    );

    // Descubrimiento en vivo (`tools/list`) en paralelo para servidores HTTP/SSE
    // instalados (best-effort con timeout corto, sin levantar subprocesos stdio).
    final liveToolsByKey = <String, List<String>>{};
    if (discoverLiveTools && detectedRaw.isNotEmpty) {
      final futures = <Future<void>>[];
      for (final entry in detectedRaw.values) {
        if (!_supportsLiveHttpDiscovery(entry.config)) continue;
        futures.add(() async {
          try {
            final discovered = _liveToolsDiscovererForTesting != null
                ? await _liveToolsDiscovererForTesting!(
                    entry.serverKey,
                    entry.config,
                    timeout: liveToolsTimeout,
                  )
                : await discoverServerTools(
                    entry.config,
                    timeout: liveToolsTimeout,
                  );
            if (discovered.isNotEmpty) {
              liveToolsByKey[entry.serverKey] = discovered;
            }
          } catch (_) {}
        }());
      }
      if (futures.isNotEmpty) {
        await Future.wait(futures);
      }
    }

    // Emparejar los 3 MCPs requeridos
    final matchedRawKeys = <String>{};
    final statuses = <McpServerStatus>[];

    for (final reqId in RequiredMcpId.values) {
      _DetectedMcpEntry? match;
      for (final entry in detectedRaw.values) {
        if (RequiredMcpId.matchServerKey(entry.serverKey) == reqId) {
          match = entry;
          matchedRawKeys.add(entry.serverKey);
          break;
        }
      }

      final serverKey = match?.serverKey ?? reqId.canonicalKey;
      final enabled =
          effectiveConfig.isMcpServerEnabled(serverKey) &&
          effectiveConfig.isMcpServerEnabled(reqId.canonicalKey);
      final disabledTools = <String>{
        ...effectiveConfig.disabledToolsForServer(reqId.canonicalKey),
        ...effectiveConfig.disabledToolsForServer(serverKey),
      };

      final liveTools = match != null
          ? (liveToolsByKey[match.serverKey] ?? const <String>[])
          : const <String>[];
      final toolsSet = <String>{
        ...liveTools,
        ...reqId.defaultTools,
        ...?agentToolsByRequired[reqId],
        if (match != null) ..._extractToolsFromRawConfig(match.config),
      };
      final tools = toolsSet.toList(growable: false)
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

      var status = McpServerStatus(
        requiredId: reqId,
        serverKey: serverKey,
        displayName: reqId.displayName,
        shortLabel: reqId.shortLabel,
        installed: match != null,
        sourceFile: match?.sourceFile,
        transportType: match != null ? _extractTransport(match.config) : null,
        commandOrUrl: match != null ? _extractCommandOrUrl(match.config) : null,
        enabled: enabled,
        availableTools: tools,
        disabledTools: Set<String>.unmodifiable(disabledTools),
        rawConfig: match?.config,
      );

      // Primera vez que descubrimos >12 herramientas reales en
      // `Sirweb-MCP-Server` y el usuario aún no ha personalizado su lista de
      // herramientas deshabilitadas: aplicar automáticamente el preset
      // "Solo recomendadas" (~12 tools de lectura) para evitar que las 70+
      // tools saturen el contexto por defecto.
      if (reqId == RequiredMcpId.sirweb &&
          match != null &&
          liveTools.length > 12 &&
          disabledTools.isEmpty) {
        final alreadyApplied = await CopilotConfigService.instance
            .isMcpRecommendedPresetApplied();
        if (!alreadyApplied) {
          final recommendedDisabled = status.computeRecommendedDisabledTools();
          if (recommendedDisabled.isNotEmpty) {
            status = status.copyWith(
              disabledTools: Set<String>.unmodifiable(recommendedDisabled),
            );
            final updatedDisabledMap = <String, List<String>>{
              for (final e in effectiveConfig.disabledMcpTools.entries)
                e.key: List<String>.from(e.value),
              serverKey: recommendedDisabled.toList()..sort(),
            };
            await CopilotConfigService.instance.saveConfig(
              effectiveConfig.copyWith(disabledMcpTools: updatedDisabledMap),
            );
            await CopilotConfigService.instance
                .markMcpRecommendedPresetApplied();
          }
        }
      }

      statuses.add(status);
    }

    // Agregar servidores MCP adicionales no requeridos detectados en los JSON
    for (final entry in detectedRaw.values) {
      if (matchedRawKeys.contains(entry.serverKey)) continue;
      final toolsSet = <String>{
        ...(liveToolsByKey[entry.serverKey] ?? const <String>[]),
        ..._extractToolsFromRawConfig(entry.config),
      };
      final tools = toolsSet.toList(growable: false)
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      statuses.add(
        McpServerStatus(
          requiredId: null,
          serverKey: entry.serverKey,
          displayName: entry.serverKey,
          shortLabel: entry.serverKey,
          installed: true,
          sourceFile: entry.sourceFile,
          transportType: _extractTransport(entry.config),
          commandOrUrl: _extractCommandOrUrl(entry.config),
          enabled: effectiveConfig.isMcpServerEnabled(entry.serverKey),
          availableTools: tools,
          disabledTools: effectiveConfig.disabledToolsForServer(
            entry.serverKey,
          ),
          rawConfig: entry.config,
        ),
      );
    }

    final snapshot = McpDiagnosticsSnapshot(
      servers: List<McpServerStatus>.unmodifiable(statuses),
      checkedFiles: List<String>.unmodifiable(checkedFiles),
      checkedAt: DateTime.now(),
    );

    if (updateSharedState) {
      CopilotConfigService.instance.setMcpDiagnostics(snapshot);
    }
    return snapshot;
  }

  static Map<RequiredMcpId, Set<String>> _extractAgentToolsByRequiredMcp(
    OperationsProjectSnapshot? snapshot,
  ) {
    final result = <RequiredMcpId, Set<String>>{};
    if (snapshot == null) return result;
    for (final agent in snapshot.allAgents) {
      for (final rawTool in agent.declaredTools) {
        final lower = rawTool.toLowerCase();
        RequiredMcpId? target;
        String cleaned = rawTool;
        if (lower.contains('azure_devops') || lower.contains('azure-devops')) {
          target = RequiredMcpId.azureDevOps;
          cleaned = _stripToolPrefix(rawTool);
        } else if (lower.contains('sirweb')) {
          target = RequiredMcpId.sirweb;
          cleaned = _stripToolPrefix(rawTool);
        } else if (lower.contains('sqlcl')) {
          target = RequiredMcpId.oracleSqlcl;
          cleaned = _stripToolPrefix(rawTool);
        }
        if (target != null && cleaned.isNotEmpty && cleaned != '*') {
          result.putIfAbsent(target, () => <String>{}).add(cleaned);
        }
      }
    }
    return result;
  }

  static String _stripToolPrefix(String raw) {
    if (raw.contains('/')) {
      return raw.substring(raw.lastIndexOf('/') + 1).trim();
    }
    if (raw.contains('__')) {
      return raw.substring(raw.lastIndexOf('__') + 2).trim();
    }
    return raw.trim();
  }

  static List<String> _extractToolsFromRawConfig(Map<String, dynamic> cfg) {
    final out = <String>{};
    for (final key in const <String>['tools', 'allowedTools', 'enabledTools']) {
      final val = cfg[key];
      if (val is List) {
        for (final item in val) {
          final name = item.toString().trim();
          if (name.isNotEmpty && name != '*') out.add(name);
        }
      }
    }
    return out.toList(growable: false);
  }

  static String _extractTransport(Map<String, dynamic> cfg) {
    final explicit = (cfg['type'] ?? cfg['transport'])?.toString().trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    if (cfg.containsKey('url')) return 'http';
    if (cfg.containsKey('command')) return 'stdio';
    return 'desconocido';
  }

  static String? _extractCommandOrUrl(Map<String, dynamic> cfg) {
    final url = cfg['url']?.toString().trim();
    if (url != null && url.isNotEmpty) return url;
    final cmd = cfg['command']?.toString().trim();
    if (cmd != null && cmd.isNotEmpty) {
      final args = cfg['args'];
      if (args is List && args.isNotEmpty) {
        return '$cmd ${args.map((e) => e.toString()).join(' ')}';
      }
      return cmd;
    }
    return null;
  }

  static bool _supportsLiveHttpDiscovery(Map<String, dynamic> cfg) {
    final url = cfg['url']?.toString().trim() ?? '';
    if (url.isEmpty) return false;
    final parsed = Uri.tryParse(url);
    if (parsed == null) return false;
    return parsed.scheme == 'http' || parsed.scheme == 'https';
  }

  static Map<String, String> _extractCustomHeaders(Map<String, dynamic> cfg) {
    final raw = cfg['headers'];
    if (raw is! Map) return const <String, String>{};
    final out = <String, String>{};
    for (final e in raw.entries) {
      final k = e.key.toString().trim();
      final v = e.value?.toString().trim() ?? '';
      if (k.isNotEmpty && v.isNotEmpty) {
        out[k] = v;
      }
    }
    return out;
  }

  /// Extrae los nombres de herramientas de una respuesta JSON-RPC MCP
  /// (`tools/list`), soportando tanto JSON puro como cuerpos `text/event-stream`
  /// con líneas `data: {...}`.
  static List<String> parseToolsListResponseBody(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return const <String>[];

    final candidates = <String>[];
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      candidates.add(trimmed);
    } else {
      for (final rawLine in const LineSplitter().convert(trimmed)) {
        final line = rawLine.trim();
        if (line.startsWith('data:')) {
          final payload = line.substring(5).trim();
          if (payload.isNotEmpty && payload != '[DONE]') {
            candidates.add(payload);
          }
        }
      }
    }

    final names = <String>{};
    for (final candidate in candidates) {
      try {
        final decoded = jsonDecode(candidate);
        _collectToolNamesFromJsonRpc(decoded, names);
      } catch (_) {}
    }
    final list = names.toList(growable: false)
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return list;
  }

  static void _collectToolNamesFromJsonRpc(Object? node, Set<String> out) {
    if (node is List) {
      for (final item in node) {
        _collectToolNamesFromJsonRpc(item, out);
      }
      return;
    }
    if (node is! Map) return;
    final result = node['result'];
    final toolsRaw = result is Map ? result['tools'] : node['tools'];
    if (toolsRaw is List) {
      for (final item in toolsRaw) {
        if (item is Map) {
          final name = item['name']?.toString().trim() ?? '';
          if (name.isNotEmpty) out.add(name);
        } else if (item is String && item.trim().isNotEmpty) {
          out.add(item.trim());
        }
      }
    }
  }

  /// Consulta en vivo el catálogo de herramientas (`initialize` + `tools/list`)
  /// de un servidor MCP HTTP / Streamable-HTTP / SSE.
  static Future<List<String>> discoverServerTools(
    Map<String, dynamic> rawConfig, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final rawUrl = rawConfig['url']?.toString().trim() ?? '';
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return const <String>[];
    }

    final customHeaders = _extractCustomHeaders(rawConfig);
    final transport = _extractTransport(rawConfig).toLowerCase();
    final client = HttpClient()..connectionTimeout = timeout;
    // Permitir certificados internos/autofirmados en servidores corporativos locales.
    client.badCertificateCallback = (_, _, _) => true;

    try {
      // 1) Intentar Streamable HTTP (protocolo MCP actual: POST initialize + POST tools/list).
      final streamableTools = await _discoverViaStreamableHttp(
        client,
        uri,
        customHeaders: customHeaders,
        timeout: timeout,
      );
      if (streamableTools.isNotEmpty) {
        return streamableTools;
      }

      // 2) Fallback para servidores MCP SSE clásicos (GET SSE -> event: endpoint -> POST).
      if (transport == 'sse' || rawUrl.toLowerCase().contains('sse')) {
        return await _discoverViaLegacySse(
          client,
          uri,
          customHeaders: customHeaders,
          timeout: timeout,
        );
      }
      return const <String>[];
    } catch (_) {
      return const <String>[];
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<String>> _discoverViaStreamableHttp(
    HttpClient client,
    Uri uri, {
    required Map<String, String> customHeaders,
    required Duration timeout,
  }) async {
    // 1. initialize
    final initPayload = jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': <String, dynamic>{
        'protocolVersion': '2025-03-26',
        'capabilities': const <String, dynamic>{},
        'clientInfo': const <String, dynamic>{
          'name': 'proc_dynamic_sirweb',
          'version': '1.0',
        },
      },
    });

    final initRes = await _postJsonRpc(
      client,
      uri,
      body: initPayload,
      customHeaders: customHeaders,
      timeout: timeout,
    );
    if (initRes == null) return const <String>[];
    final sessionId = initRes.sessionId;

    // 2. notifications/initialized (best-effort)
    try {
      await _postJsonRpc(
        client,
        uri,
        body: jsonEncode(const <String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
          'params': <String, dynamic>{},
        }),
        customHeaders: customHeaders,
        sessionId: sessionId,
        timeout: const Duration(seconds: 2),
      );
    } catch (_) {}

    // 3. tools/list (con paginación nextCursor si aplica)
    final collected = <String>{};
    String? cursor;
    var reqId = 2;
    for (var page = 0; page < 5; page++) {
      final params = cursor != null && cursor.isNotEmpty
          ? <String, dynamic>{'cursor': cursor}
          : const <String, dynamic>{};
      final listRes = await _postJsonRpc(
        client,
        uri,
        body: jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': reqId++,
          'method': 'tools/list',
          'params': params,
        }),
        customHeaders: customHeaders,
        sessionId: sessionId,
        timeout: timeout,
      );
      if (listRes == null) break;
      collected.addAll(parseToolsListResponseBody(listRes.body));
      cursor = _extractNextCursor(listRes.body);
      if (cursor == null || cursor.isEmpty) break;
    }

    final out = collected.toList(growable: false)
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  static Future<List<String>> _discoverViaLegacySse(
    HttpClient client,
    Uri sseUri, {
    required Map<String, String> customHeaders,
    required Duration timeout,
  }) async {
    final req = await client.getUrl(sseUri).timeout(timeout);
    req.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    customHeaders.forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return const <String>[];
    }

    final endpointCompleter = Completer<Uri?>();
    final toolsCompleter = Completer<List<String>>();
    String? currentEvent;

    final sub = res
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (rawLine) {
            final line = rawLine.trim();
            if (line.startsWith('event:')) {
              currentEvent = line.substring(6).trim();
            } else if (line.startsWith('data:')) {
              final data = line.substring(5).trim();
              if (data.isEmpty) return;
              if ((currentEvent == 'endpoint' || !data.startsWith('{')) &&
                  !endpointCompleter.isCompleted) {
                final resolved = sseUri.resolve(data);
                endpointCompleter.complete(resolved);
              } else if (data.startsWith('{') && !toolsCompleter.isCompleted) {
                final parsed = parseToolsListResponseBody(data);
                if (parsed.isNotEmpty) {
                  toolsCompleter.complete(parsed);
                }
              }
            }
          },
          onError: (_) {
            if (!endpointCompleter.isCompleted) {
              endpointCompleter.complete(null);
            }
            if (!toolsCompleter.isCompleted) {
              toolsCompleter.complete(const <String>[]);
            }
          },
          onDone: () {
            if (!endpointCompleter.isCompleted) {
              endpointCompleter.complete(null);
            }
            if (!toolsCompleter.isCompleted) {
              toolsCompleter.complete(const <String>[]);
            }
          },
        );

    try {
      final postUri = await endpointCompleter.future.timeout(
        timeout,
        onTimeout: () => null,
      );
      if (postUri == null) return const <String>[];

      await _postJsonRpc(
        client,
        postUri,
        body: jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': <String, dynamic>{
            'protocolVersion': '2024-11-05',
            'capabilities': const <String, dynamic>{},
            'clientInfo': const <String, dynamic>{
              'name': 'proc_dynamic_sirweb',
              'version': '1.0',
            },
          },
        }),
        customHeaders: customHeaders,
        timeout: timeout,
      );
      await _postJsonRpc(
        client,
        postUri,
        body: jsonEncode(const <String, dynamic>{
          'jsonrpc': '2.0',
          'method': 'notifications/initialized',
          'params': <String, dynamic>{},
        }),
        customHeaders: customHeaders,
        timeout: const Duration(seconds: 2),
      );
      final direct = await _postJsonRpc(
        client,
        postUri,
        body: jsonEncode(const <String, dynamic>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/list',
          'params': <String, dynamic>{},
        }),
        customHeaders: customHeaders,
        timeout: timeout,
      );
      if (direct != null) {
        final immediate = parseToolsListResponseBody(direct.body);
        if (immediate.isNotEmpty) return immediate;
      }

      return await toolsCompleter.future.timeout(
        timeout,
        onTimeout: () => const <String>[],
      );
    } finally {
      await sub.cancel();
    }
  }

  static Future<_McpHttpJsonRpcResponse?> _postJsonRpc(
    HttpClient client,
    Uri uri, {
    required String body,
    required Map<String, String> customHeaders,
    String? sessionId,
    required Duration timeout,
  }) async {
    final req = await client.postUrl(uri).timeout(timeout);
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set(
      HttpHeaders.acceptHeader,
      'application/json, text/event-stream',
    );
    if (sessionId != null && sessionId.isNotEmpty) {
      req.headers.set('Mcp-Session-Id', sessionId);
    }
    customHeaders.forEach(req.headers.set);
    req.add(utf8.encode(body));
    final res = await req.close().timeout(timeout);
    final responseBody = await res
        .transform(utf8.decoder)
        .join()
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return null;
    }
    final sid =
        res.headers.value('mcp-session-id') ??
        res.headers.value('Mcp-Session-Id');
    return _McpHttpJsonRpcResponse(body: responseBody, sessionId: sid);
  }

  static String? _extractNextCursor(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return null;
    final candidates = <String>[];
    if (trimmed.startsWith('{')) {
      candidates.add(trimmed);
    } else {
      for (final rawLine in const LineSplitter().convert(trimmed)) {
        final line = rawLine.trim();
        if (line.startsWith('data:')) {
          final payload = line.substring(5).trim();
          if (payload.startsWith('{')) candidates.add(payload);
        }
      }
    }
    for (final c in candidates) {
      try {
        final decoded = jsonDecode(c);
        if (decoded is Map) {
          final result = decoded['result'];
          if (result is Map) {
            final next = result['nextCursor']?.toString().trim();
            if (next != null && next.isNotEmpty) return next;
          }
        }
      } catch (_) {}
    }
    return null;
  }

  /// Construye un prompt estructurado para que la propia IA (GitHub Copilot CLI)
  /// genere una guía de instalación paso a paso en Windows para los MCPs faltantes.
  static String buildAiInstallGuidePrompt(
    McpDiagnosticsSnapshot snapshot, {
    String? projectPath,
  }) {
    final missing = snapshot.missingRequired;
    final buf = StringBuffer()
      ..writeln(
        'Actúa como un ingeniero de soporte técnico senior en Windows, VS Code y GitHub Copilot CLI.',
      )
      ..writeln(
        'Genera una guía práctica, paso a paso y en español (formato Markdown) para instalar y configurar los servidores MCP faltantes en este equipo Windows.',
      )
      ..writeln()
      ..writeln('## Servidores MCP faltantes por instalar');

    if (missing.isEmpty) {
      buf.writeln(
        '- Todos los MCPs requeridos ya están detectados. Genera una guía breve de verificación y solución de problemas.',
      );
    } else {
      for (final m in missing) {
        final req = m.requiredId!;
        buf.writeln(
          '- **${req.displayName}** (clave sugerida: `${req.canonicalKey}`): ${req.description}',
        );
      }
    }

    buf
      ..writeln()
      ..writeln('## Archivos de configuración revisados en este equipo');
    if (snapshot.checkedFiles.isEmpty) {
      buf.writeln(
        '- Ninguno de los archivos estándar existía todavía (`%USERPROFILE%\\.copilot\\mcp-config.json` ni `.vscode\\mcp.json`).',
      );
    } else {
      for (final f in snapshot.checkedFiles) {
        buf.writeln('- `$f`');
      }
    }

    if (projectPath != null && projectPath.trim().isNotEmpty) {
      buf
        ..writeln()
        ..writeln('## Carpeta del proyecto de operaciones')
        ..writeln('- `${projectPath.trim()}`');
    }

    buf
      ..writeln()
      ..writeln('## Requisitos de la guía')
      ..writeln(
        '1. Prerrequisitos en Windows (Node.js / npx, Oracle SQLcl, acceso a Sirweb-MCP-Server).',
      )
      ..writeln('2. Pasos numerados claros para cada MCP faltante.')
      ..writeln(
        '3. Bloques JSON listos para copiar y pegar tanto para `%USERPROFILE%\\.copilot\\mcp-config.json` (`mcpServers`) como para `.vscode\\mcp.json` (`servers`).',
      )
      ..writeln(
        '4. Variables de entorno o credenciales necesarias (sin exponer secretos reales, usar placeholders claros).',
      )
      ..writeln(
        '5. Cómo comprobar que cada MCP quedó operativo y visible en la app.',
      );

    return buf.toString();
  }

  /// Guía rápida estática en Markdown cuando el usuario aún no puede consultar
  /// a la IA (por ejemplo si falta autenticar Copilot CLI).
  static String buildStaticInstallFallbackGuide(List<McpServerStatus> missing) {
    final targets = missing.isEmpty
        ? RequiredMcpId.values
        : missing.map((m) => m.requiredId!).toList();

    final buf = StringBuffer()
      ..writeln('### Guía rápida de instalación de MCPs (Windows)')
      ..writeln()
      ..writeln(
        'Configura los servidores faltantes en `%USERPROFILE%\\.copilot\\mcp-config.json` (Copilot CLI) y/o en `<proyecto>\\.vscode\\mcp.json` (VS Code):',
      )
      ..writeln();

    for (final req in targets) {
      switch (req) {
        case RequiredMcpId.azureDevOps:
          buf
            ..writeln('#### 1. Azure DevOps MCP (`azure-devops`)')
            ..writeln('- Requiere Node.js 18+ y `npx` en el `PATH`.')
            ..writeln('- Snippet para `mcp-config.json` (`mcpServers`):')
            ..writeln('```json')
            ..writeln('"azure-devops": {')
            ..writeln('  "command": "npx",')
            ..writeln('  "args": ["-y", "@azure-devops/mcp", "<TU_ORG_ADO>"]')
            ..writeln('}')
            ..writeln('```')
            ..writeln();
        case RequiredMcpId.sirweb:
          buf
            ..writeln('#### 2. Sirweb-MCP-Server (`Sirweb-MCP-Server`)')
            ..writeln(
              '- Apunta al endpoint MCP HTTP/SSE interno del servidor SirWeb configurado por tu equipo.',
            )
            ..writeln('- Snippet para `mcp-config.json` (`mcpServers`):')
            ..writeln('```json')
            ..writeln('"Sirweb-MCP-Server": {')
            ..writeln('  "type": "http",')
            ..writeln('  "url": "http://<SERVIDOR_SIRWEB>:<PUERTO>/mcp"')
            ..writeln('}')
            ..writeln('```')
            ..writeln();
        case RequiredMcpId.oracleSqlcl:
          buf
            ..writeln('#### 3. Oracle SQLcl MCP (`sqlcl-mcp-server`)')
            ..writeln(
              '- Descarga Oracle SQLcl (25.2+) y asegúrate de tener `sql.exe` en tu `PATH` o usa su ruta completa.',
            )
            ..writeln('- Snippet para `mcp-config.json` (`mcpServers`):')
            ..writeln('```json')
            ..writeln('"sqlcl-mcp-server": {')
            ..writeln('  "command": "sql",')
            ..writeln('  "args": ["-mcp"]')
            ..writeln('}')
            ..writeln('```')
            ..writeln();
      }
    }

    buf.writeln(
      'Al guardar el archivo JSON, pulsa **Re-validar MCPs** para confirmar que el indicador cambie a verde.',
    );
    return buf.toString();
  }
}

class _DetectedMcpEntry {
  final String serverKey;
  final String sourceFile;
  final Map<String, dynamic> config;

  const _DetectedMcpEntry({
    required this.serverKey,
    required this.sourceFile,
    required this.config,
  });
}

class _McpHttpJsonRpcResponse {
  final String body;
  final String? sessionId;

  const _McpHttpJsonRpcResponse({required this.body, this.sessionId});
}

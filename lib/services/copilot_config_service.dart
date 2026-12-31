import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/copilot_models.dart';
import '../models/operations_project_models.dart';
import 'azure_devops_auth_service.dart';
import 'copilot_acp_session.dart';
import 'copilot_checkpoint_service.dart';
import 'copilot_cli_service.dart';
import 'mcp_diagnostics_service.dart';
import 'operations_project_service.dart';

/// Persiste y comparte la configuración local de GitHub Copilot CLI por usuario.
class CopilotConfigService {
  CopilotConfigService._();

  static final CopilotConfigService instance = CopilotConfigService._();

  static const String _cliPathPrefix = 'copilot_cli_path_';
  static const String _modelPrefix = 'copilot_model_';
  static const String _timeoutPrefix = 'copilot_timeout_sec_';
  static const String _includeCommentsPrefix = 'copilot_include_comments_';
  static const String _includeRelationsPrefix = 'copilot_include_relations_';
  static const String _includePipelinesPrefix = 'copilot_include_pipelines_';
  static const String _extraInstructionsPrefix = 'copilot_extra_instructions_';
  static const String _operationsProjectPathPrefix =
      'copilot_operations_project_path_';
  static const String _selectedAgentIdPrefix = 'copilot_selected_agent_id_';
  static const String _enableMcpServersPrefix = 'copilot_enable_mcp_servers_';
  static const String _mcpServerEnabledPrefix = 'copilot_mcp_server_enabled_';
  static const String _disabledMcpToolsPrefix = 'copilot_disabled_mcp_tools_';
  static const String _chatModePrefix = 'copilot_chat_mode_';
  static const String _reasoningEffortPrefix = 'copilot_reasoning_effort_';
  static const String _permissionLevelPrefix = 'copilot_permission_level_';
  static const String _defaultDatabaseEnvPrefix = 'copilot_default_db_env_';
  static const String _prioritizeSirwebMcpPrefix = 'copilot_prioritize_sirweb_';
  static const String _mcpRecommendedPresetPrefix =
      'copilot_mcp_recommended_preset_v1_';
  static const String _ttsAutoReadPrefix = 'copilot_tts_auto_read_';
  static const String _ttsVoicePrefix = 'copilot_tts_voice_';
  static const String _ttsRatePrefix = 'copilot_tts_rate_';
  static const String _ttsAiSpokenSummaryPrefix =
      'copilot_tts_ai_spoken_summary_';

  /// Configuración actualmente cargada para el usuario activo.
  final ValueNotifier<CopilotConfig> config = ValueNotifier<CopilotConfig>(
    const CopilotConfig(),
  );

  /// Último estado conocido de detección/autenticación del CLI.
  final ValueNotifier<CopilotCliStatus?> status =
      ValueNotifier<CopilotCliStatus?>(null);

  /// Última instantánea cargada del proyecto de operaciones (`.github/`).
  final ValueNotifier<OperationsProjectSnapshot?> operationsProject =
      ValueNotifier<OperationsProjectSnapshot?>(null);

  /// Último diagnóstico conocido de servidores MCP.
  final ValueNotifier<McpDiagnosticsSnapshot?> mcpDiagnostics =
      ValueNotifier<McpDiagnosticsSnapshot?>(null);

  /// Lista de modelos disponibles en la cuenta autenticada de GitHub Copilot.
  final ValueNotifier<List<CopilotModelInfo>> availableModels =
      ValueNotifier<List<CopilotModelInfo>>(const <CopilotModelInfo>[]);

  /// Indica si el proceso de precarga (warm-up) de Copilot está en curso.
  final ValueNotifier<bool> isWarmingUp = ValueNotifier<bool>(false);

  String? _loadedUserKey;
  Future<void>? _inFlightWarmUp;
  String? _cachedMcpProjectPath;

  /// Si hay un `warmUp()` en ejecución (iniciado al arrancar la app), expone
  /// su [Future] para que el chat pueda esperarlo en lugar de lanzar una
  /// segunda comprobación en paralelo.
  Future<void>? get inFlightWarmUp => _inFlightWarmUp;

  /// Retorna `true` si la instantánea en memoria de proyecto/MCPs corresponde
  /// a [cfg].
  ///
  /// Por defecto la caché es **de sesión completa** (no expira mientras la app
  /// siga abierta ni al abrir nuevos chats), evitando releer skills, agentes y
  /// archivos MCP en cada conversación. Solo se invalida si cambia
  /// `operationsProjectPath`, si el usuario solicita recarga manual (`force`) o
  /// si se pasa un [ttl] explícito.
  bool isProjectAndMcpCacheValid(CopilotConfig cfg, {Duration? ttl}) {
    final diag = mcpDiagnostics.value;
    if (diag == null) return false;
    final currentPath = cfg.operationsProjectPath.trim();
    if (_cachedMcpProjectPath != currentPath) return false;
    if (cfg.hasOperationsProject && operationsProject.value == null) {
      return false;
    }
    if (ttl != null) {
      return DateTime.now().difference(diag.checkedAt) < ttl;
    }
    return true;
  }

  /// Precarga en segundo plano la configuración, estado del CLI de Copilot,
  /// modelos disponibles de la cuenta, diagnóstico de proyecto/MCPs y el
  /// daemon global `copilot --acp` (una sola vez para toda la sesión).
  ///
  /// Diseñado para invocarse una sola vez al iniciar la aplicación sin
  /// bloquear la UI. Deduplica llamadas concurrentes y captura errores
  /// internamente para que nunca interrumpa el arranque.
  Future<void> warmUp({bool force = false}) {
    final existing = _inFlightWarmUp;
    if (existing != null && !force) {
      return existing;
    }

    final future = _runWarmUp(force: force);
    _inFlightWarmUp = future;
    future.whenComplete(() {
      if (identical(_inFlightWarmUp, future)) {
        _inFlightWarmUp = null;
      }
    });
    return future;
  }

  Future<void> _runWarmUp({required bool force}) async {
    isWarmingUp.value = true;
    try {
      final cfg = await loadConfig(forceReload: force);
      unawaited(
        CopilotCliService.instance
            .cleanupOrphanedTempPromptFiles(
              extraWorkingDirectory: cfg.hasOperationsProject
                  ? cfg.operationsProjectPath
                  : null,
            )
            .catchError((_) => 0),
      );
      unawaited(
        CopilotCheckpointService.instance
            .cleanupOrphanedTempIndexFiles()
            .catchError((_) => 0),
      );
      await Future.wait(<Future<void>>[
        CopilotCliService.instance
            .detectAndVerifyStatus(
              overrideCliPath: cfg.effectiveCliPath,
              testPrompt: false,
              updateSharedState: true,
              forceRefresh: force,
            )
            .then<void>((_) {})
            .catchError((_) {}),
        CopilotCliService.instance
            .fetchAvailableModels(
              overrideCliPath: cfg.effectiveCliPath,
              updateSharedState: true,
              forceRefresh: force,
            )
            .then<void>((_) {})
            .catchError((_) {}),
        _warmUpProjectAndMcps(cfg, force: force).catchError((_) {}),
      ]);

      // Si `fetchAvailableModels` obtuvo modelos válidos vía `copilot --acp`,
      // la sesión está autenticada incluso si `detectAndVerifyStatus(testPrompt: false)`
      // terminó antes y dejó `authenticated: false`.
      final stAfterChecks = status.value;
      if (availableModels.value.isNotEmpty &&
          stAfterChecks != null &&
          stAfterChecks.installed &&
          !stAfterChecks.authenticated) {
        setStatus(
          CopilotCliStatus(
            installed: true,
            authenticated: true,
            cliPath: stAfterChecks.cliPath,
            cliVersion: stAfterChecks.cliVersion,
            accountLogin: stAfterChecks.accountLogin,
            latencyMs: stAfterChecks.latencyMs,
            checkedAt: DateTime.now(),
          ),
        );
      }

      // Pre-calentar el daemon ACP global una sola vez en segundo plano para
      // que al abrir cualquier chat Copilot CLI, MCP tools y skills ya estén
      // iniciados y listos sin demoras de inicio de sesión.
      await _warmUpGlobalAcpDaemon(cfg).catchError((_) {});
    } catch (_) {
      // El warm-up es best-effort y nunca debe propagar errores al arranque.
    } finally {
      isWarmingUp.value = false;
    }
  }

  Future<void> _warmUpGlobalAcpDaemon(CopilotConfig cfg) async {
    if (CopilotCliService.instance.hasCustomTestRunner) return;
    final st = status.value;
    // Solo iniciar el daemon ACP si Copilot CLI está instalado Y autenticado.
    if (st == null || !st.installed || !st.authenticated) return;

    final projectSnap = operationsProject.value;
    final diag = mcpDiagnostics.value;

    String cwd = Directory.current.path;
    if (cfg.hasOperationsProject) {
      final candidate = Directory(cfg.operationsProjectPath.trim());
      if (candidate.existsSync()) {
        cwd = candidate.path;
      }
    }

    final activeAgent = projectSnap?.findAgentById(cfg.selectedAgentId);
    final agentName = _resolveDefaultCliAgentName(activeAgent);
    final extraDisabled = _resolveDefaultExtraDisabledMcps(cfg, diag);

    final spec = CopilotAcpLaunchSpec(
      cliPath: cfg.effectiveCliPath,
      workingDirectory: cwd,
      config: cfg,
      useOperationsContext: true,
      mcpDiagnostics: diag,
      agentName: agentName,
      extraDisabledMcpServers: extraDisabled,
      assetsSignature: projectSnap?.assetsSignature ?? '',
    );
    await CopilotAcpSession.instance.ensureProcessReady(spec);
    final current = status.value;
    if (current != null && current.installed && !current.authenticated) {
      setStatus(
        CopilotCliStatus(
          installed: true,
          authenticated: true,
          cliPath: current.cliPath,
          cliVersion: current.cliVersion,
          accountLogin: current.accountLogin,
          latencyMs: current.latencyMs,
          checkedAt: DateTime.now(),
        ),
      );
    }
  }

  static String? _resolveDefaultCliAgentName(OperationsAsset? activeAgent) {
    if (activeAgent == null) return null;
    final trimmedName = activeAgent.name.trim();
    if (trimmedName.isNotEmpty) return trimmedName;
    final fileName = activeAgent.relativePath.split(RegExp(r'[\\/]')).last;
    if (fileName.toLowerCase().endsWith('.agent.md')) {
      final stem = fileName
          .substring(0, fileName.length - '.agent.md'.length)
          .trim();
      if (stem.isNotEmpty) return stem;
    }
    return null;
  }

  static List<String> _resolveDefaultExtraDisabledMcps(
    CopilotConfig cfg,
    McpDiagnosticsSnapshot? diag,
  ) {
    if (!cfg.prioritizeSirwebMcp) return const <String>[];
    if (diag != null) {
      McpServerStatus? sirweb;
      McpServerStatus? sqlcl;
      for (final srv in diag.servers) {
        if (srv.requiredId == RequiredMcpId.sirweb) sirweb = srv;
        if (srv.requiredId == RequiredMcpId.oracleSqlcl) sqlcl = srv;
      }
      if (sirweb != null && !sirweb.isActive) {
        return const <String>[];
      }
      final keys = <String>{
        RequiredMcpId.oracleSqlcl.canonicalKey,
        if (sqlcl != null && sqlcl.serverKey.trim().isNotEmpty)
          sqlcl.serverKey.trim(),
      };
      return keys.toList(growable: false);
    }
    return <String>[RequiredMcpId.oracleSqlcl.canonicalKey];
  }

  Future<void> _warmUpProjectAndMcps(
    CopilotConfig cfg, {
    required bool force,
  }) async {
    if (!force && isProjectAndMcpCacheValid(cfg)) return;
    OperationsProjectSnapshot? projectSnap;
    if (cfg.hasOperationsProject) {
      projectSnap = await OperationsProjectService.instance.loadProject(
        cfg.operationsProjectPath,
        updateSharedState: true,
      );
    } else {
      setOperationsProject(null);
    }
    await McpDiagnosticsService.instance.inspect(
      projectPath: cfg.operationsProjectPath,
      config: cfg,
      projectSnapshot: projectSnap,
      updateSharedState: true,
    );
    _cachedMcpProjectPath = cfg.operationsProjectPath.trim();
  }

  String _userKey(String? user) => AzureDevOpsAuthService.normalizeUser(
    user ?? AzureDevOpsAuthService.resolveCurrentUser(),
  );

  static Map<String, bool> _decodeBoolMap(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const <String, bool>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, bool>{};
        for (final entry in decoded.entries) {
          final k = entry.key.toString().trim();
          if (k.isNotEmpty && entry.value is bool) {
            out[k] = entry.value as bool;
          }
        }
        return Map<String, bool>.unmodifiable(out);
      }
    } catch (_) {}
    return const <String, bool>{};
  }

  static Map<String, List<String>> _decodeStringListMap(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const <String, List<String>>{};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final out = <String, List<String>>{};
        for (final entry in decoded.entries) {
          final k = entry.key.toString().trim();
          if (k.isNotEmpty && entry.value is List) {
            final list = (entry.value as List)
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toSet()
                .toList(growable: false);
            if (list.isNotEmpty) {
              out[k] = List<String>.unmodifiable(list);
            }
          }
        }
        return Map<String, List<String>>.unmodifiable(out);
      }
    } catch (_) {}
    return const <String, List<String>>{};
  }

  /// Carga la configuración guardada para [user] (o el usuario actual).
  Future<CopilotConfig> loadConfig({
    String? user,
    bool forceReload = false,
  }) async {
    final key = _userKey(user);
    if (!forceReload && _loadedUserKey == key) {
      return config.value;
    }

    final prefs = await SharedPreferences.getInstance();
    final loaded = CopilotConfig(
      cliPath: prefs.getString('$_cliPathPrefix$key') ?? 'copilot',
      model: prefs.getString('$_modelPrefix$key') ?? 'default',
      timeoutSeconds: prefs.getInt('$_timeoutPrefix$key') ?? 120,
      includeComments: prefs.getBool('$_includeCommentsPrefix$key') ?? true,
      includeRelations: prefs.getBool('$_includeRelationsPrefix$key') ?? true,
      includePipelines: prefs.getBool('$_includePipelinesPrefix$key') ?? true,
      extraInstructions: prefs.getString('$_extraInstructionsPrefix$key') ?? '',
      operationsProjectPath:
          prefs.getString('$_operationsProjectPathPrefix$key') ?? '',
      selectedAgentId: prefs.getString('$_selectedAgentIdPrefix$key') ?? '',
      enableMcpServers: prefs.getBool('$_enableMcpServersPrefix$key') ?? true,
      mcpServerEnabled: _decodeBoolMap(
        prefs.getString('$_mcpServerEnabledPrefix$key'),
      ),
      disabledMcpTools: _decodeStringListMap(
        prefs.getString('$_disabledMcpToolsPrefix$key'),
      ),
      chatMode: CopilotChatMode.parseOrDefault(
        prefs.getString('$_chatModePrefix$key'),
      ),
      reasoningEffort: CopilotReasoningEffort.parseOrDefault(
        prefs.getString('$_reasoningEffortPrefix$key'),
      ),
      permissionLevel: CopilotPermissionLevel.parseOrDefault(
        prefs.getString('$_permissionLevelPrefix$key'),
      ),
      defaultDatabaseEnv:
          prefs.getString('$_defaultDatabaseEnvPrefix$key') ?? '',
      prioritizeSirwebMcp:
          prefs.getBool('$_prioritizeSirwebMcpPrefix$key') ?? true,
      ttsAutoRead: prefs.getBool('$_ttsAutoReadPrefix$key') ?? true,
      ttsVoice:
          prefs.getString('$_ttsVoicePrefix$key') ??
          CopilotConfig.defaultTtsVoice,
      ttsRate: (prefs.getDouble('$_ttsRatePrefix$key') ?? 1.0).clamp(0.75, 1.5),
      ttsAiSpokenSummary:
          prefs.getBool('$_ttsAiSpokenSummaryPrefix$key') ?? true,
    );

    _loadedUserKey = key;
    config.value = loaded;
    return loaded;
  }

  /// Guarda la configuración para [user] (o el usuario actual).
  Future<CopilotConfig> saveConfig(CopilotConfig next, {String? user}) async {
    final key = _userKey(user);
    final sanitizedDisabledTools = <String, List<String>>{};
    for (final entry in next.disabledMcpTools.entries) {
      final serverKey = entry.key.trim();
      final cleanedTools = entry.value
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toSet()
          .toList(growable: false);
      if (serverKey.isNotEmpty && cleanedTools.isNotEmpty) {
        sanitizedDisabledTools[serverKey] = cleanedTools;
      }
    }

    final sanitized = next.copyWith(
      cliPath: next.effectiveCliPath,
      model: next.model.trim().isEmpty ? 'default' : next.model.trim(),
      timeoutSeconds: next.effectiveTimeoutSeconds,
      extraInstructions: next.extraInstructions.trim(),
      operationsProjectPath: next.operationsProjectPath.trim(),
      selectedAgentId: next.selectedAgentId.trim(),
      mcpServerEnabled: Map<String, bool>.unmodifiable(next.mcpServerEnabled),
      disabledMcpTools: Map<String, List<String>>.unmodifiable(
        sanitizedDisabledTools,
      ),
      ttsVoice: next.effectiveTtsVoice,
      ttsRate: next.effectiveTtsRate,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_cliPathPrefix$key', sanitized.cliPath);
    await prefs.setString('$_modelPrefix$key', sanitized.model);
    await prefs.setInt('$_timeoutPrefix$key', sanitized.timeoutSeconds);
    await prefs.setBool(
      '$_includeCommentsPrefix$key',
      sanitized.includeComments,
    );
    await prefs.setBool(
      '$_includeRelationsPrefix$key',
      sanitized.includeRelations,
    );
    await prefs.setBool(
      '$_includePipelinesPrefix$key',
      sanitized.includePipelines,
    );
    await prefs.setString(
      '$_extraInstructionsPrefix$key',
      sanitized.extraInstructions,
    );
    await prefs.setString(
      '$_operationsProjectPathPrefix$key',
      sanitized.operationsProjectPath,
    );
    await prefs.setString(
      '$_selectedAgentIdPrefix$key',
      sanitized.selectedAgentId,
    );
    await prefs.setBool(
      '$_enableMcpServersPrefix$key',
      sanitized.enableMcpServers,
    );
    await prefs.setString(
      '$_mcpServerEnabledPrefix$key',
      jsonEncode(sanitized.mcpServerEnabled),
    );
    await prefs.setString(
      '$_disabledMcpToolsPrefix$key',
      jsonEncode(sanitized.disabledMcpTools),
    );
    await prefs.setString('$_chatModePrefix$key', sanitized.chatMode.name);
    await prefs.setString(
      '$_reasoningEffortPrefix$key',
      sanitized.reasoningEffort.name,
    );
    await prefs.setString(
      '$_permissionLevelPrefix$key',
      sanitized.permissionLevel.name,
    );
    await prefs.setString(
      '$_defaultDatabaseEnvPrefix$key',
      sanitized.defaultDatabaseEnv.trim(),
    );
    await prefs.setBool(
      '$_prioritizeSirwebMcpPrefix$key',
      sanitized.prioritizeSirwebMcp,
    );
    await prefs.setBool('$_ttsAutoReadPrefix$key', sanitized.ttsAutoRead);
    await prefs.setString('$_ttsVoicePrefix$key', sanitized.ttsVoice);
    await prefs.setDouble('$_ttsRatePrefix$key', sanitized.ttsRate);
    await prefs.setBool(
      '$_ttsAiSpokenSummaryPrefix$key',
      sanitized.ttsAiSpokenSummary,
    );

    _loadedUserKey = key;
    config.value = sanitized;
    return sanitized;
  }

  /// Restablece los valores predeterminados para [user] (o el usuario actual).
  Future<CopilotConfig> resetConfig({String? user}) async {
    final key = _userKey(user);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_cliPathPrefix$key');
    await prefs.remove('$_modelPrefix$key');
    await prefs.remove('$_timeoutPrefix$key');
    await prefs.remove('$_includeCommentsPrefix$key');
    await prefs.remove('$_includeRelationsPrefix$key');
    await prefs.remove('$_includePipelinesPrefix$key');
    await prefs.remove('$_extraInstructionsPrefix$key');
    await prefs.remove('$_operationsProjectPathPrefix$key');
    await prefs.remove('$_selectedAgentIdPrefix$key');
    await prefs.remove('$_enableMcpServersPrefix$key');
    await prefs.remove('$_mcpServerEnabledPrefix$key');
    await prefs.remove('$_disabledMcpToolsPrefix$key');
    await prefs.remove('$_chatModePrefix$key');
    await prefs.remove('$_reasoningEffortPrefix$key');
    await prefs.remove('$_permissionLevelPrefix$key');
    await prefs.remove('$_defaultDatabaseEnvPrefix$key');
    await prefs.remove('$_prioritizeSirwebMcpPrefix$key');
    await prefs.remove('$_mcpRecommendedPresetPrefix$key');
    await prefs.remove('$_ttsAutoReadPrefix$key');
    await prefs.remove('$_ttsVoicePrefix$key');
    await prefs.remove('$_ttsRatePrefix$key');
    await prefs.remove('$_ttsAiSpokenSummaryPrefix$key');

    const defaults = CopilotConfig();
    _loadedUserKey = key;
    config.value = defaults;
    operationsProject.value = null;
    return defaults;
  }

  /// Indica si ya se aplicó el preset inicial automático de herramientas MCP
  /// recomendadas para [user] (evita sobrescribir cambios manuales posteriores).
  Future<bool> isMcpRecommendedPresetApplied({String? user}) async {
    final key = _userKey(user);
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool('$_mcpRecommendedPresetPrefix$key') ?? false;
  }

  /// Marca como aplicado el preset inicial de herramientas MCP recomendadas.
  Future<void> markMcpRecommendedPresetApplied({String? user}) async {
    final key = _userKey(user);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_mcpRecommendedPresetPrefix$key', true);
  }

  /// Actualiza el estado de conexión/autenticación observado.
  void setStatus(CopilotCliStatus? next) {
    status.value = next;
  }

  /// Actualiza la instantánea del proyecto de operaciones cargado.
  void setOperationsProject(OperationsProjectSnapshot? next) {
    operationsProject.value = next;
  }

  /// Actualiza el diagnóstico de servidores MCP observado.
  void setMcpDiagnostics(McpDiagnosticsSnapshot? next, {String? projectPath}) {
    mcpDiagnostics.value = next;
    if (next == null) {
      _cachedMcpProjectPath = null;
    } else if (projectPath != null) {
      _cachedMcpProjectPath = projectPath.trim();
    } else {
      _cachedMcpProjectPath = config.value.operationsProjectPath.trim();
    }
  }

  /// Actualiza la lista de modelos disponibles en la cuenta de Copilot.
  void setAvailableModels(List<CopilotModelInfo> models) {
    availableModels.value = List<CopilotModelInfo>.unmodifiable(models);
  }

  /// Limpia caché en memoria (útil para pruebas unitarias).
  @visibleForTesting
  void resetInMemoryState() {
    _loadedUserKey = null;
    _inFlightWarmUp = null;
    _cachedMcpProjectPath = null;
    isWarmingUp.value = false;
    config.value = const CopilotConfig();
    status.value = null;
    operationsProject.value = null;
    mcpDiagnostics.value = null;
    availableModels.value = const <CopilotModelInfo>[];
    CopilotCliService.instance.resetRuntimeCaches();
  }
}

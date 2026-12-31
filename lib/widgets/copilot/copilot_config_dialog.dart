import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/copilot_models.dart';
import '../../models/operations_project_models.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/copilot_acp_session.dart';
import '../../services/copilot_cli_service.dart';
import '../../services/copilot_config_service.dart';
import '../../services/copilot_tts_service.dart';
import '../../services/mcp_diagnostics_service.dart';
import '../../services/operations_project_service.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart' show showFloatingDialog;
import 'operations_mcp_panel.dart';

/// Pantalla de configuración para enlazar la cuenta empresarial de GitHub
/// Copilot (Business / Enterprise) mediante GitHub Copilot CLI (`copilot`),
/// configurar el proyecto de operaciones y gestionar los servidores MCP.
class CopilotConfigDialog extends StatefulWidget {
  final void Function([bool? result])? onClose;
  final int initialTabIndex;

  const CopilotConfigDialog({
    super.key,
    this.onClose,
    this.initialTabIndex = 0,
  });

  static bool _isOpen = false;

  static Future<bool> show(
    BuildContext context, {
    int initialTabIndex = 0,
  }) async {
    if (_isOpen) return false;
    _isOpen = true;
    try {
      final result = await showFloatingDialog<bool>(
        context,
        (ctx, close) => CopilotConfigDialog(
          onClose: close,
          initialTabIndex: initialTabIndex,
        ),
        barrierDismissible: true,
      );
      return result == true;
    } finally {
      _isOpen = false;
    }
  }

  @override
  State<CopilotConfigDialog> createState() => _CopilotConfigDialogState();
}

class _CopilotConfigDialogState extends State<CopilotConfigDialog>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  final TextEditingController _cliPathCtrl = TextEditingController();
  final TextEditingController _customModelCtrl = TextEditingController();
  final TextEditingController _timeoutCtrl = TextEditingController();
  final TextEditingController _extraInstructionsCtrl = TextEditingController();
  final TextEditingController _operationsProjectPathCtrl =
      TextEditingController();

  String _selectedModel = 'default';
  bool _useCustomModel = false;
  CopilotChatMode _chatMode = CopilotChatMode.agent;
  CopilotReasoningEffort _reasoningEffort = CopilotReasoningEffort.auto;
  CopilotPermissionLevel _permissionLevel = CopilotPermissionLevel.allowTools;
  bool _includeComments = true;
  bool _includeRelations = true;
  bool _includePipelines = true;
  bool _ttsAutoRead = true;
  String _ttsVoice = CopilotConfig.defaultTtsVoice;
  double _ttsRate = 1.0;

  String _selectedAgentId = '';
  bool _enableMcpServers = true;
  Map<String, bool> _mcpServerEnabled = <String, bool>{};
  Map<String, List<String>> _disabledMcpTools = <String, List<String>>{};

  bool _loading = true;
  bool _checking = false;
  bool _saving = false;
  bool _showInstallGuide = false;

  bool _loadingProject = false;
  bool _loadingMcp = false;
  bool _loadingModels = false;
  List<CopilotModelInfo> _availableModels = const <CopilotModelInfo>[];
  OperationsProjectSnapshot? _projectSnapshot;
  McpDiagnosticsSnapshot? _mcpSnapshot;

  bool _generatingInstallGuide = false;
  String? _mcpInstallGuideMarkdown;
  String? _mcpInstallGuideError;
  String? _timeoutError;
  CopilotCancelToken? _guideCancelToken;

  CopilotCliStatus? _status;
  CopilotCancelToken? _activeCheckToken;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 1),
    );
    _tabController.addListener(_onTabChanged);
    _timeoutCtrl.addListener(_validateTimeout);
    _init();
  }

  void _onTabChanged() {
    if (!mounted) return;
    if (_mcpInstallGuideError != null) {
      setState(() => _mcpInstallGuideError = null);
    }
  }

  void _validateTimeout() {
    final raw = _timeoutCtrl.text.trim();
    String? nextError;
    if (raw.isEmpty) {
      nextError = 'Requerido (15–600)';
    } else {
      final parsed = int.tryParse(raw);
      if (parsed == null || parsed < 15 || parsed > 600) {
        nextError = 'Entre 15 y 600 seg';
      }
    }
    if (nextError != _timeoutError && mounted) {
      setState(() => _timeoutError = nextError);
    }
  }

  Future<void> _init() async {
    final cfg = await CopilotConfigService.instance.loadConfig();
    if (!mounted) return;
    _availableModels = CopilotConfigService.instance.availableModels.value;
    _applyConfigToForm(cfg);
    final cachedMcp = CopilotConfigService.instance.mcpDiagnostics.value;
    setState(() {
      _status = CopilotConfigService.instance.status.value;
      _projectSnapshot = CopilotConfigService.instance.operationsProject.value;
      _mcpSnapshot = cachedMcp == null
          ? null
          : _applyDisabledMapToSnapshot(cachedMcp, _disabledMcpTools);
      _loading = false;
    });
    // Reutilizar estado precargado; solo disparar checks faltantes o expirados.
    final pending = <Future<void>>[];
    if (_status == null) {
      pending.add(_runStatusCheck(testPrompt: false, forceRefresh: false));
    }
    if (!CopilotConfigService.instance.isProjectAndMcpCacheValid(cfg)) {
      pending.add(_reloadOperationsProjectAndMcps());
    }
    if (_availableModels.isEmpty) {
      pending.add(_loadAvailableModels());
    }
    if (pending.isNotEmpty) {
      await Future.wait(pending);
    }
  }

  Future<void> _loadAvailableModels({bool force = false}) async {
    if (_loadingModels) return;
    if (!force && _availableModels.isNotEmpty) return;
    if (mounted) setState(() => _loadingModels = true);
    try {
      final cliPath = _cliPathCtrl.text.trim().isEmpty
          ? null
          : _cliPathCtrl.text.trim();
      final models = await CopilotCliService.instance.fetchAvailableModels(
        overrideCliPath: cliPath,
        updateSharedState: true,
        forceRefresh: force,
      );
      if (!mounted) return;
      setState(() {
        if (models.isNotEmpty) {
          _availableModels = models;
          if (_useCustomModel) {
            final typed = _customModelCtrl.text.trim();
            if (models.any((m) => m.id == typed)) {
              _selectedModel = typed;
              _useCustomModel = false;
              _customModelCtrl.clear();
            }
          }
        }
      });
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  bool _isKnownModel(String modelId) {
    if (modelId == 'default') return true;
    if (_availableModels.any((m) => m.id == modelId)) return true;
    return _availableModels.isEmpty &&
        CopilotConfig.suggestedModels.contains(modelId);
  }

  void _applyConfigToForm(CopilotConfig cfg) {
    _cliPathCtrl.text = cfg.cliPath;
    _timeoutCtrl.text = cfg.timeoutSeconds.toString();
    _chatMode = cfg.chatMode;
    _reasoningEffort = cfg.reasoningEffort;
    _permissionLevel = cfg.permissionLevel;
    _includeComments = cfg.includeComments;
    _includeRelations = cfg.includeRelations;
    _includePipelines = cfg.includePipelines;
    _ttsAutoRead = cfg.ttsAutoRead;
    _ttsVoice = cfg.effectiveTtsVoice;
    _ttsRate = cfg.effectiveTtsRate;
    _extraInstructionsCtrl.text = cfg.extraInstructions;
    _operationsProjectPathCtrl.text = cfg.operationsProjectPath;
    _selectedAgentId = cfg.selectedAgentId;
    _enableMcpServers = cfg.enableMcpServers;
    _mcpServerEnabled = Map<String, bool>.from(cfg.mcpServerEnabled);
    _disabledMcpTools = <String, List<String>>{
      for (final e in cfg.disabledMcpTools.entries)
        e.key: List<String>.from(e.value),
    };

    if (_isKnownModel(cfg.model)) {
      _selectedModel = cfg.model;
      _useCustomModel = false;
      _customModelCtrl.clear();
    } else {
      _selectedModel = 'default';
      _useCustomModel = true;
      _customModelCtrl.text = cfg.model;
    }
  }

  @override
  void dispose() {
    CopilotTtsService.instance.stop();
    _tabController.removeListener(_onTabChanged);
    _timeoutCtrl.removeListener(_validateTimeout);
    _tabController.dispose();
    _activeCheckToken?.cancel();
    _guideCancelToken?.cancel();
    _cliPathCtrl.dispose();
    _customModelCtrl.dispose();
    _timeoutCtrl.dispose();
    _extraInstructionsCtrl.dispose();
    _operationsProjectPathCtrl.dispose();
    super.dispose();
  }

  void _close([bool result = false]) {
    if (widget.onClose != null) {
      widget.onClose!(result);
    } else {
      Navigator.of(context).maybePop(result);
    }
  }

  CopilotConfig _buildConfigFromForm() {
    final timeout = int.tryParse(_timeoutCtrl.text.trim()) ?? 120;
    final effectiveModel = _useCustomModel
        ? (_customModelCtrl.text.trim().isEmpty
              ? 'default'
              : _customModelCtrl.text.trim())
        : _selectedModel;
    return CopilotConfig(
      cliPath: _cliPathCtrl.text.trim().isEmpty
          ? 'copilot'
          : _cliPathCtrl.text.trim(),
      model: effectiveModel,
      chatMode: _chatMode,
      reasoningEffort: _reasoningEffort,
      permissionLevel: _permissionLevel,
      timeoutSeconds: timeout.clamp(15, 600),
      includeComments: _includeComments,
      includeRelations: _includeRelations,
      includePipelines: _includePipelines,
      ttsAutoRead: _ttsAutoRead,
      ttsVoice: _ttsVoice,
      ttsRate: _ttsRate,
      ttsAiSpokenSummary: true,
      extraInstructions: _extraInstructionsCtrl.text.trim(),
      operationsProjectPath: _operationsProjectPathCtrl.text.trim(),
      selectedAgentId: _selectedAgentId,
      enableMcpServers: _enableMcpServers,
      mcpServerEnabled: Map<String, bool>.from(_mcpServerEnabled),
      disabledMcpTools: <String, List<String>>{
        for (final e in _disabledMcpTools.entries)
          if (e.value.isNotEmpty) e.key: List<String>.from(e.value),
      },
    );
  }

  Future<void> _pickOperationsProjectFolder() async {
    final selected = await FilePicker.getDirectoryPath(
      dialogTitle: 'Seleccionar carpeta del proyecto de operaciones',
      initialDirectory: _operationsProjectPathCtrl.text.trim().isEmpty
          ? null
          : _operationsProjectPathCtrl.text.trim(),
    );
    if (selected == null || selected.trim().isEmpty || !mounted) return;
    _operationsProjectPathCtrl.text = selected.trim();
    await _reloadOperationsProjectAndMcps();
  }

  Future<void> _reloadOperationsProjectAndMcps({
    bool publishSharedState = true,
    bool notifyUser = false,
  }) async {
    setState(() {
      _loadingProject = true;
      _loadingMcp = true;
    });
    final projectPath = _operationsProjectPathCtrl.text.trim();
    try {
      final projectSnap = await OperationsProjectService.instance.loadProject(
        projectPath,
        updateSharedState: publishSharedState,
      );
      final draft = _buildConfigFromForm();
      final mcpSnap = await McpDiagnosticsService.instance.inspect(
        projectPath: projectPath,
        config: draft,
        projectSnapshot: projectSnap,
        updateSharedState: publishSharedState,
      );
      if (!mounted) return;
      setState(() {
        _projectSnapshot = projectSnap;
        _mcpSnapshot = mcpSnap;
        if (_selectedAgentId.isNotEmpty &&
            !projectSnap.allAgents.any((a) => a.id == _selectedAgentId)) {
          _selectedAgentId = '';
        }
      });
      if (notifyUser) {
        await CopilotAcpSession.instance.reset();
        if (projectSnap.exists) {
          AppToast.success(
            'Proyecto recargado y sesión Copilot reiniciada: '
            '${projectSnap.allAgents.length} agente(s), '
            '${projectSnap.instructions.length} instrucción(es), '
            '${projectSnap.skills.length} skill(s).',
          );
        } else if (projectPath.isNotEmpty) {
          AppToast.warning(
            'No se encontró la carpeta del proyecto: $projectPath',
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _loadingProject = false;
          _loadingMcp = false;
        });
      }
    }
  }

  Future<void> _revalidateMcpsOnly() async {
    setState(() => _loadingMcp = true);
    try {
      final draft = _buildConfigFromForm();
      final mcpSnap = await McpDiagnosticsService.instance.inspect(
        projectPath: _operationsProjectPathCtrl.text.trim(),
        config: draft,
        projectSnapshot: _projectSnapshot,
        updateSharedState: false,
      );
      if (!mounted) return;
      setState(() => _mcpSnapshot = mcpSnap);
    } finally {
      if (mounted) {
        setState(() => _loadingMcp = false);
      }
    }
  }

  void _toggleMcpServer(String serverKey, bool enabled) {
    setState(() {
      _mcpServerEnabled[serverKey] = enabled;
      if (_mcpSnapshot != null) {
        _mcpSnapshot = McpDiagnosticsSnapshot(
          checkedAt: _mcpSnapshot!.checkedAt,
          checkedFiles: _mcpSnapshot!.checkedFiles,
          servers: _mcpSnapshot!.servers
              .map(
                (s) =>
                    s.serverKey == serverKey ? s.copyWith(enabled: enabled) : s,
              )
              .toList(growable: false),
        );
      }
    });
  }

  void _toggleMcpTool(String serverKey, String toolName, bool enabled) {
    setState(() {
      final list = List<String>.from(
        _disabledMcpTools[serverKey] ?? const <String>[],
      );
      if (enabled) {
        list.remove(toolName);
      } else if (!list.contains(toolName)) {
        list.add(toolName);
      }
      if (list.isEmpty) {
        _disabledMcpTools.remove(serverKey);
      } else {
        _disabledMcpTools[serverKey] = list;
      }
      _syncDisabledToolsIntoSnapshot(serverKey, list);
    });
  }

  void _toggleAllMcpTools(
    String serverKey,
    List<String> allTools,
    bool enableAll,
  ) {
    setState(() {
      if (enableAll) {
        _disabledMcpTools.remove(serverKey);
        _syncDisabledToolsIntoSnapshot(serverKey, const <String>[]);
      } else {
        final copy = List<String>.from(allTools);
        _disabledMcpTools[serverKey] = copy;
        _syncDisabledToolsIntoSnapshot(serverKey, copy);
      }
    });
  }

  void _applyRecommendedMcpTools(McpServerStatus server) {
    final disabled = server.computeRecommendedDisabledTools().toList()..sort();
    setState(() {
      if (disabled.isEmpty) {
        _disabledMcpTools.remove(server.serverKey);
      } else {
        _disabledMcpTools[server.serverKey] = disabled;
      }
      _syncDisabledToolsIntoSnapshot(server.serverKey, disabled);
    });
  }

  void _syncDisabledToolsIntoSnapshot(
    String serverKey,
    List<String> disabledTools,
  ) {
    final snap = _mcpSnapshot;
    if (snap == null) return;
    _mcpSnapshot = McpDiagnosticsSnapshot(
      checkedAt: snap.checkedAt,
      checkedFiles: snap.checkedFiles,
      servers: snap.servers
          .map(
            (s) => s.serverKey == serverKey
                ? s.copyWith(disabledTools: Set<String>.from(disabledTools))
                : s,
          )
          .toList(growable: false),
    );
  }

  McpDiagnosticsSnapshot _applyDisabledMapToSnapshot(
    McpDiagnosticsSnapshot snap,
    Map<String, List<String>> disabledMap,
  ) {
    return McpDiagnosticsSnapshot(
      checkedAt: snap.checkedAt,
      checkedFiles: snap.checkedFiles,
      servers: snap.servers
          .map((s) {
            final fromConfig =
                disabledMap[s.serverKey] ??
                (s.requiredId != null
                    ? disabledMap[s.requiredId!.canonicalKey]
                    : null);
            return s.copyWith(
              disabledTools: fromConfig == null
                  ? const <String>{}
                  : Set<String>.from(fromConfig),
            );
          })
          .toList(growable: false),
    );
  }

  Future<void> _generateAiMcpInstallGuide() async {
    final snap = _mcpSnapshot;
    if (snap == null || snap.missingRequired.isEmpty) return;

    _guideCancelToken?.cancel();
    final token = CopilotCancelToken();
    _guideCancelToken = token;

    setState(() {
      _generatingInstallGuide = true;
      _mcpInstallGuideError = null;
    });

    final prompt = McpDiagnosticsService.buildAiInstallGuidePrompt(
      snap,
      projectPath: _operationsProjectPathCtrl.text.trim(),
    );

    try {
      final res = await CopilotCliService.instance.runPrompt(
        prompt: prompt,
        config: _buildConfigFromForm(),
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _mcpInstallGuideMarkdown = res.text;
        _generatingInstallGuide = false;
      });
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      // Si Copilot CLI no está listo, mostramos la guía estática con aviso.
      final fallback = McpDiagnosticsService.buildStaticInstallFallbackGuide(
        snap.missingRequired,
      );
      setState(() {
        _generatingInstallGuide = false;
        _mcpInstallGuideMarkdown =
            '> _No se pudo consultar a Copilot CLI ($e). Se muestra la guía rápida local:_\n\n$fallback';
      });
    }
  }

  void _showQuickMcpInstallGuide() {
    final snap = _mcpSnapshot;
    if (snap == null || snap.missingRequired.isEmpty) return;
    setState(() {
      _mcpInstallGuideError = null;
      _mcpInstallGuideMarkdown =
          McpDiagnosticsService.buildStaticInstallFallbackGuide(
            snap.missingRequired,
          );
    });
  }

  Future<void> _runStatusCheck({
    required bool testPrompt,
    bool forceRefresh = true,
  }) async {
    _activeCheckToken?.cancel();
    final token = CopilotCancelToken();
    _activeCheckToken = token;

    setState(() {
      _checking = true;
    });

    final draft = _buildConfigFromForm();
    try {
      final st = await CopilotCliService.instance.detectAndVerifyStatus(
        overrideCliPath: draft.effectiveCliPath,
        overrideModel: draft.model,
        testPrompt: testPrompt,
        updateSharedState: true,
        forceRefresh: forceRefresh,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _status = st;
        if (!st.installed) {
          _showInstallGuide = true;
        }
      });
      if (testPrompt) {
        if (st.isReady) {
          AppToast.success(
            'GitHub Copilot enlazado correctamente'
            '${st.latencyMs != null ? ' (${st.latencyMs} ms)' : ''}.',
          );
        } else if (st.errorMessage != null) {
          AppToast.warning('No se pudo validar la sesión de Copilot.');
        }
      }
    } finally {
      if (mounted && _activeCheckToken == token) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _launchLogin() async {
    final draft = _buildConfigFromForm();
    try {
      await CopilotCliService.instance.launchInteractiveLogin(
        overrideCliPath: draft.effectiveCliPath,
      );
      AppToast.info(
        'Se abrió la ventana de inicio de sesión de GitHub Copilot. '
        'Al terminar el login, pulsa "Probar conexión".',
      );
    } catch (e) {
      AppToast.error(e.toString());
    }
  }

  Future<void> _save({bool verify = false}) async {
    setState(() => _saving = true);
    try {
      final draft = _buildConfigFromForm();
      await CopilotConfigService.instance.saveConfig(draft);
      if (_projectSnapshot != null) {
        CopilotConfigService.instance.setOperationsProject(_projectSnapshot);
      }
      if (_mcpSnapshot != null) {
        CopilotConfigService.instance.setMcpDiagnostics(_mcpSnapshot);
      }
      if (verify) {
        await _runStatusCheck(testPrompt: true);
        if (!mounted) return;
        if (_status?.isReady == true) {
          _close(true);
        }
      } else {
        if (!mounted) return;
        AppToast.success('Configuración de GitHub Copilot guardada.');
        _close(true);
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _resetDefaults() async {
    final defaults = await CopilotConfigService.instance.resetConfig();
    if (!mounted) return;
    setState(() {
      _applyConfigToForm(defaults);
      _projectSnapshot = null;
      _mcpInstallGuideMarkdown = null;
      _mcpInstallGuideError = null;
    });
    await _reloadOperationsProjectAndMcps();
    if (!mounted) return;
    AppToast.info('Configuración de Copilot restablecida.');
  }

  Future<void> _copyCommand(String cmd) async {
    await Clipboard.setData(ClipboardData(text: cmd));
    AppToast.info('Comando copiado: $cmd');
  }

  Future<void> _openDocs() async {
    final uri = Uri.parse(
      'https://docs.github.com/en/copilot/how-tos/use-copilot-agents/use-copilot-cli',
    );
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final currentUser = AzureDevOpsAuthService.resolveCurrentUser();

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      child: Container(
        width: 760,
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.9,
        ),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.65)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.55 : 0.22),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabecera
            SizedBox(
              height: 68,
              child: ConstellationHeader(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.22),
                          ),
                        ),
                        child: const Icon(
                          Icons.auto_awesome_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'GitHub Copilot Empresarial',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'Enlace local vía Copilot CLI · Usuario: ${currentUser.isEmpty ? "default" : currentUser}',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 11.5,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Documentación oficial de Copilot CLI',
                        onPressed: _openDocs,
                        icon: const Icon(
                          Icons.help_outline_rounded,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cerrar',
                        onPressed: () => _close(false),
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Barra de pestañas + indicadores rápidos de MCP
            if (!_loading)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  border: Border(
                    bottom: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: TabBar(
                        controller: _tabController,
                        isScrollable: true,
                        tabAlignment: TabAlignment.start,
                        dividerColor: Colors.transparent,
                        labelStyle: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                        tabs: [
                          const Tab(
                            key: ValueKey('copilot_config_tab_connection'),
                            icon: Icon(Icons.terminal_rounded, size: 15),
                            iconMargin: EdgeInsets.only(bottom: 2),
                            text: 'Conexión y Modelo',
                          ),
                          Tab(
                            key: const ValueKey('copilot_config_tab_ops_mcp'),
                            icon: const Icon(Icons.hub_rounded, size: 15),
                            iconMargin: const EdgeInsets.only(bottom: 2),
                            text:
                                'Proyecto y MCPs (${_mcpSnapshot?.installedRequiredCount ?? 0}/${RequiredMcpId.values.length})',
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    McpStatusIndicatorsRow(
                      snapshot: _mcpSnapshot,
                      loading: _loadingMcp,
                      onTapConfigure: () => _tabController.animateTo(1),
                    ),
                  ],
                ),
              ),

            // Contenido por pestañas
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              )
            else
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildStatusCard(cs, isDark),
                          if (_showInstallGuide ||
                              _status?.installed == false) ...[
                            const SizedBox(height: 12),
                            _buildInstallGuide(cs, isDark),
                          ],
                          const SizedBox(height: 16),
                          _buildSectionTitle(
                            cs,
                            Icons.terminal_rounded,
                            'Ejecutable y Modelo',
                          ),
                          const SizedBox(height: 10),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 3,
                                child: TextField(
                                  controller: _cliPathCtrl,
                                  decoration: const InputDecoration(
                                    labelText: 'Ejecutable de Copilot CLI',
                                    hintText: 'copilot',
                                    helperText:
                                        'Usa "copilot" si está en PATH o la ruta completa al .exe/.cmd',
                                    isDense: true,
                                    border: OutlineInputBorder(),
                                    prefixIcon: Icon(
                                      Icons.code_rounded,
                                      size: 18,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              SizedBox(
                                width: 150,
                                child: TextField(
                                  key: const ValueKey(
                                    'copilot_config_timeout_field',
                                  ),
                                  controller: _timeoutCtrl,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  decoration: InputDecoration(
                                    labelText: 'Timeout (seg)',
                                    hintText: '120',
                                    errorText: _timeoutError,
                                    isDense: true,
                                    border: const OutlineInputBorder(),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: _useCustomModel
                                    ? TextField(
                                        controller: _customModelCtrl,
                                        decoration: const InputDecoration(
                                          labelText: 'Modelo personalizado',
                                          hintText: 'ej. claude-sonnet-4.5',
                                          isDense: true,
                                          border: OutlineInputBorder(),
                                          prefixIcon: Icon(
                                            Icons.psychology_outlined,
                                            size: 18,
                                          ),
                                        ),
                                      )
                                    : _buildModelPicker(cs),
                              ),
                              const SizedBox(width: 8),
                              IconButton(
                                key: const ValueKey(
                                  'copilot_config_refresh_models_btn',
                                ),
                                tooltip:
                                    'Actualizar modelos disponibles de tu cuenta',
                                onPressed: _loadingModels
                                    ? null
                                    : () => _loadAvailableModels(force: true),
                                icon: _loadingModels
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.refresh_rounded,
                                        size: 18,
                                      ),
                              ),
                              const SizedBox(width: 4),
                              FilterChip(
                                label: const Text('Otro modelo'),
                                selected: _useCustomModel,
                                onSelected: (v) =>
                                    setState(() => _useCustomModel = v),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          _buildSectionTitle(
                            cs,
                            Icons.tune_rounded,
                            'Modo, razonamiento y permisos',
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(child: _buildChatModePicker(cs)),
                              const SizedBox(width: 10),
                              Expanded(child: _buildReasoningEffortPicker(cs)),
                            ],
                          ),
                          const SizedBox(height: 10),
                          _buildPermissionLevelPicker(cs),
                          const SizedBox(height: 18),
                          _buildSectionTitle(
                            cs,
                            Icons.fact_check_outlined,
                            'Contexto de Work Items enviado a Copilot',
                          ),
                          const SizedBox(height: 6),
                          Material(
                            color: cs.surfaceContainerLow,
                            clipBehavior: Clip.antiAlias,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.5),
                              ),
                            ),
                            child: Column(
                              children: [
                                SwitchListTile.adaptive(
                                  dense: true,
                                  title: const Text('Incluir comentarios'),
                                  subtitle: const Text(
                                    'Envía los comentarios recientes (normalizados a Markdown)',
                                  ),
                                  value: _includeComments,
                                  onChanged: (v) =>
                                      setState(() => _includeComments = v),
                                ),
                                Divider(
                                  height: 1,
                                  color: cs.outlineVariant.withValues(
                                    alpha: 0.4,
                                  ),
                                ),
                                SwitchListTile.adaptive(
                                  dense: true,
                                  title: const Text('Incluir relaciones'),
                                  subtitle: const Text(
                                    'Padres, hijos, PRs y commits vinculados al Work Item',
                                  ),
                                  value: _includeRelations,
                                  onChanged: (v) =>
                                      setState(() => _includeRelations = v),
                                ),
                                Divider(
                                  height: 1,
                                  color: cs.outlineVariant.withValues(
                                    alpha: 0.4,
                                  ),
                                ),
                                SwitchListTile.adaptive(
                                  dense: true,
                                  title: const Text(
                                    'Incluir Builds y Releases',
                                  ),
                                  subtitle: const Text(
                                    'Estado de pipelines asociados para el checklist de QA/Prod',
                                  ),
                                  value: _includePipelines,
                                  onChanged: (v) =>
                                      setState(() => _includePipelines = v),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          _buildTtsSection(cs),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _extraInstructionsCtrl,
                            minLines: 2,
                            maxLines: 4,
                            decoration: const InputDecoration(
                              labelText:
                                  'Instrucciones adicionales del equipo (opcional)',
                              hintText:
                                  'Ej.: Validar que todo pase a QA tenga evidencia de pruebas y ticket de despliegue vinculado...',
                              border: OutlineInputBorder(),
                              alignLabelWithHint: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                      child: OperationsProjectAndMcpPanel(
                        projectPathCtrl: _operationsProjectPathCtrl,
                        projectSnapshot: _projectSnapshot,
                        loadingProject: _loadingProject,
                        selectedAgentId: _selectedAgentId,
                        onSelectedAgentChanged: (id) =>
                            setState(() => _selectedAgentId = id),
                        onPickProjectFolder: _pickOperationsProjectFolder,
                        onReloadProject: () => _reloadOperationsProjectAndMcps(
                          publishSharedState: true,
                          notifyUser: true,
                        ),
                        enableMcpServers: _enableMcpServers,
                        onEnableMcpServersChanged: (v) =>
                            setState(() => _enableMcpServers = v),
                        mcpSnapshot: _mcpSnapshot,
                        loadingMcp: _loadingMcp,
                        onRevalidateMcps: _revalidateMcpsOnly,
                        onToggleMcpServer: _toggleMcpServer,
                        onToggleMcpTool: _toggleMcpTool,
                        onToggleAllMcpTools: _toggleAllMcpTools,
                        onApplyRecommendedMcpTools: _applyRecommendedMcpTools,
                        generatingGuide: _generatingInstallGuide,
                        installGuideMarkdown: _mcpInstallGuideMarkdown,
                        installGuideError: _mcpInstallGuideError,
                        onGenerateAiInstallGuide: _generateAiMcpInstallGuide,
                        onShowQuickInstallGuide: _showQuickMcpInstallGuide,
                        onDismissInstallGuide: () => setState(() {
                          _mcpInstallGuideMarkdown = null;
                          _mcpInstallGuideError = null;
                        }),
                      ),
                    ),
                  ],
                ),
              ),

            // Footer
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              decoration: BoxDecoration(
                color: cs.surfaceContainerLow,
                border: Border(
                  top: BorderSide(
                    color: cs.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: _saving || _checking ? null : _resetDefaults,
                    icon: const Icon(Icons.restart_alt_rounded, size: 17),
                    label: const Text('Restablecer'),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      OutlinedButton(
                        onPressed: _saving ? null : () => _close(false),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('copilot_config_save_btn'),
                        onPressed: _saving || _checking || _timeoutError != null
                            ? null
                            : () => _save(verify: false),
                        icon: const Icon(Icons.save_outlined, size: 17),
                        label: const Text('Guardar'),
                      ),
                      FilledButton.icon(
                        key: const ValueKey('copilot_config_save_verify_btn'),
                        onPressed: _saving || _checking || _timeoutError != null
                            ? null
                            : () => _save(verify: true),
                        icon: _saving
                            ? const SizedBox(
                                width: 15,
                                height: 15,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.verified_rounded, size: 17),
                        label: const Text('Guardar y verificar'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTtsSection(ColorScheme cs) {
    final knownIds = CopilotConfig.ttsVoiceOptions.map((o) => o.id).toSet();
    final selectedVoice = knownIds.contains(_ttsVoice)
        ? _ttsVoice
        : CopilotConfig.defaultTtsVoice;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Lectura por voz (IA)',
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 6),
        Material(
          color: cs.surfaceContainerLow,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5)),
          ),
          child: Column(
            children: [
              SwitchListTile.adaptive(
                key: const ValueKey('copilot_config_tts_auto_read'),
                dense: true,
                title: const Text(
                  'Leer respuestas automáticamente (Resumen IA)',
                ),
                subtitle: const Text(
                  'Al finalizar /find o cualquier respuesta, Copilot genera un resumen hablado natural en español y lo reproduce con voz neuronal. También puedes activarlo o apagarlo desde el icono de bocina en el chat.',
                ),
                value: _ttsAutoRead,
                onChanged: (v) => setState(() => _ttsAutoRead = v),
              ),
              Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: 0.4),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText:
                                  'Voz neuronal en español (Microsoft Edge TTS)',
                              isDense: true,
                              border: OutlineInputBorder(),
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                key: const ValueKey('copilot_config_tts_voice'),
                                value: selectedVoice,
                                isExpanded: true,
                                isDense: true,
                                style: TextStyle(
                                  fontSize: 12.8,
                                  color: cs.onSurface,
                                ),
                                items: [
                                  for (final opt
                                      in CopilotConfig.ttsVoiceOptions)
                                    DropdownMenuItem<String>(
                                      value: opt.id,
                                      child: Text(
                                        opt.label,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                ],
                                onChanged: (value) {
                                  if (value == null) return;
                                  setState(() => _ttsVoice = value);
                                },
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        ValueListenableBuilder<CopilotTtsState>(
                          valueListenable: CopilotTtsService.instance.state,
                          builder: (_, ttsState, _) {
                            final isPreviewing = ttsState.isActiveFor(
                              '__tts_preview__',
                            );
                            final isLoading =
                                isPreviewing &&
                                ttsState.status == CopilotTtsStatus.loading;
                            return OutlinedButton.icon(
                              key: const ValueKey('copilot_config_tts_preview'),
                              onPressed: () async {
                                if (isPreviewing) {
                                  await CopilotTtsService.instance.stop();
                                  return;
                                }
                                await CopilotTtsService.instance.previewVoice(
                                  voice: selectedVoice,
                                  rate: _ttsRate,
                                );
                                final err = CopilotTtsService
                                    .instance
                                    .state
                                    .value
                                    .error;
                                if (err != null && err.isNotEmpty && mounted) {
                                  AppToast.error(err);
                                }
                              },
                              icon: isLoading
                                  ? SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: cs.primary,
                                      ),
                                    )
                                  : Icon(
                                      isPreviewing
                                          ? Icons.stop_circle_outlined
                                          : Icons.volume_up_rounded,
                                      size: 16,
                                    ),
                              label: Text(
                                isPreviewing ? 'Detener' : 'Probar voz',
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Icon(
                          Icons.speed_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Velocidad: ${_ttsRate.toStringAsFixed(2)}x',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            key: const ValueKey('copilot_config_tts_rate'),
                            value: _ttsRate.clamp(0.75, 1.5),
                            min: 0.75,
                            max: 1.5,
                            divisions: 15,
                            label: '${_ttsRate.toStringAsFixed(2)}x',
                            onChanged: (v) => setState(
                              () =>
                                  _ttsRate = double.parse(v.toStringAsFixed(2)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildModelPicker(ColorScheme cs) {
    final models = _availableModels;
    String labelFor(String id) {
      if (id == 'default') {
        return 'Predeterminado de tu cuenta empresarial';
      }
      for (final m in models) {
        if (m.id == id) return m.displayLabel;
      }
      return id;
    }

    final menuItems = <Widget>[
      MenuItemButton(
        leadingIcon: Icon(
          _selectedModel == 'default'
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded,
          size: 16,
          color: _selectedModel == 'default' ? cs.primary : cs.onSurfaceVariant,
        ),
        onPressed: () => setState(() => _selectedModel = 'default'),
        child: const Text(
          'Predeterminado de tu cuenta empresarial',
          style: TextStyle(fontSize: 13),
        ),
      ),
      if (models.isNotEmpty)
        for (final m in models)
          MenuItemButton(
            leadingIcon: Icon(
              _selectedModel == m.id
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: _selectedModel == m.id ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _selectedModel = m.id),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m.displayLabel,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (m.subtitle.isNotEmpty)
                  Text(
                    m.subtitle,
                    style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                  ),
              ],
            ),
          )
      else
        for (final m in CopilotConfig.suggestedModels.where(
          (e) => e != 'default',
        ))
          MenuItemButton(
            leadingIcon: Icon(
              _selectedModel == m
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: _selectedModel == m ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _selectedModel = m),
            child: Text(m, style: const TextStyle(fontSize: 13)),
          ),
    ];

    return MenuAnchor(
      style: MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(const Size(440, 360)),
      ),
      menuChildren: menuItems,
      builder: (context, controller, child) {
        return InkWell(
          key: const ValueKey('copilot_config_model_picker'),
          onTap: () {
            if (controller.isOpen) {
              controller.close();
            } else {
              controller.open();
            }
          },
          borderRadius: BorderRadius.circular(4),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: models.isNotEmpty
                  ? 'Modelo de Copilot (${models.length} en tu cuenta)'
                  : 'Modelo de Copilot',
              isDense: true,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.psychology_outlined, size: 18),
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
              ),
            ),
            child: Text(
              labelFor(_selectedModel),
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        );
      },
    );
  }

  Widget _buildChatModePicker(ColorScheme cs) {
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(340, 260)),
      ),
      menuChildren: [
        for (final mode in CopilotChatMode.values)
          MenuItemButton(
            leadingIcon: Icon(
              _chatMode == mode
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: _chatMode == mode ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _chatMode = mode),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  mode.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  mode.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return InkWell(
          key: const ValueKey('copilot_config_mode_picker'),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          borderRadius: BorderRadius.circular(4),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Modo',
              isDense: true,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.smart_toy_outlined, size: 18),
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
              ),
            ),
            child: Text(
              _chatMode.label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        );
      },
    );
  }

  Widget _buildReasoningEffortPicker(ColorScheme cs) {
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(340, 300)),
      ),
      menuChildren: [
        for (final effort in CopilotReasoningEffort.values)
          MenuItemButton(
            leadingIcon: Icon(
              _reasoningEffort == effort
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: _reasoningEffort == effort
                  ? cs.primary
                  : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _reasoningEffort = effort),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  effort.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  effort.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return InkWell(
          key: const ValueKey('copilot_config_reasoning_picker'),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          borderRadius: BorderRadius.circular(4),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Razonamiento',
              isDense: true,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.psychology_alt_outlined, size: 18),
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
              ),
            ),
            child: Text(
              _reasoningEffort.label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPermissionLevelPicker(ColorScheme cs) {
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(460, 260)),
      ),
      menuChildren: [
        for (final level in CopilotPermissionLevel.values)
          MenuItemButton(
            leadingIcon: Icon(
              _permissionLevel == level
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 16,
              color: _permissionLevel == level
                  ? cs.primary
                  : cs.onSurfaceVariant,
            ),
            onPressed: () => setState(() => _permissionLevel = level),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  level.label,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  level.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return InkWell(
          key: const ValueKey('copilot_config_permission_picker'),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          borderRadius: BorderRadius.circular(4),
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Permisos de ejecución (sesión no interactiva)',
              helperText:
                  'Los servidores o herramientas deshabilitados en la pestaña Proyecto y MCPs siempre se mantienen bloqueados (--deny-tool).',
              helperMaxLines: 2,
              isDense: true,
              border: const OutlineInputBorder(),
              prefixIcon: Icon(
                _permissionLevel == CopilotPermissionLevel.allowAll
                    ? Icons.warning_amber_rounded
                    : _permissionLevel == CopilotPermissionLevel.allowTools
                    ? Icons.verified_user_outlined
                    : Icons.lock_outline_rounded,
                size: 18,
              ),
              suffixIcon: Icon(
                controller.isOpen
                    ? Icons.arrow_drop_up_rounded
                    : Icons.arrow_drop_down_rounded,
                size: 20,
              ),
            ),
            child: Text(
              _permissionLevel.label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatusCard(ColorScheme cs, bool isDark) {
    final st = _status;
    final Color accent;
    final IconData icon;
    final String title;
    final String subtitle;

    if (_checking) {
      accent = cs.primary;
      icon = Icons.sync_rounded;
      title = 'Verificando GitHub Copilot CLI...';
      subtitle = 'Comprobando instalación y sesión empresarial activa.';
    } else if (st == null) {
      accent = cs.outline;
      icon = Icons.info_outline_rounded;
      title = 'Sin verificar aún';
      subtitle = 'Pulsa "Probar conexión" para validar tu cuenta empresarial.';
    } else if (st.isReady) {
      accent = const Color(0xFF16A34A);
      icon = Icons.check_circle_rounded;
      title = st.accountLogin != null
          ? 'Enlazado como ${st.accountLogin}'
          : 'GitHub Copilot enlazado y listo';
      final details = <String>[
        if (st.cliVersion != null) st.cliVersion!,
        if (st.latencyMs != null) 'latencia ${st.latencyMs} ms',
      ];
      subtitle = details.isEmpty
          ? 'Sesión empresarial activa.'
          : details.join(' · ');
    } else if (st.installed) {
      accent = const Color(0xFFD97706);
      icon = Icons.lock_clock_rounded;
      title = 'Copilot CLI detectado · Falta iniciar sesión';
      subtitle = st.cliVersion != null
          ? '${st.cliVersion} · Inicia sesión con tu cuenta empresarial y prueba la conexión.'
          : 'Inicia sesión con tu cuenta empresarial y prueba la conexión.';
    } else {
      accent = cs.error;
      icon = Icons.error_outline_rounded;
      title = 'GitHub Copilot CLI no encontrado';
      subtitle =
          'Instala GitHub Copilot CLI en Windows o indica la ruta del ejecutable.';
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _checking
                  ? SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: accent,
                      ),
                    )
                  : Icon(icon, color: accent, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                onPressed: () =>
                    setState(() => _showInstallGuide = !_showInstallGuide),
                child: Text(_showInstallGuide ? 'Ocultar guía' : 'Guía CLI'),
              ),
            ],
          ),
          if (st?.errorMessage != null && st!.errorMessage!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: cs.surface.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                st.errorMessage!,
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.error,
                  fontFamily: 'Consolas',
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _checking ? null : _launchLogin,
                icon: const Icon(Icons.login_rounded, size: 16),
                label: const Text('Iniciar sesión con GitHub Copilot'),
              ),
              OutlinedButton.icon(
                onPressed: _checking
                    ? null
                    : () => _runStatusCheck(testPrompt: true),
                icon: const Icon(Icons.wifi_tethering_rounded, size: 16),
                label: const Text('Probar conexión'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildInstallGuide(ColorScheme cs, bool isDark) {
    const wingetCmd = 'winget install GitHub.Copilot';
    const npmCmd = 'npm install -g @github/copilot';

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(
          alpha: isDark ? 0.35 : 0.55,
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.lightbulb_outline_rounded,
                size: 16,
                color: cs.primary,
              ),
              const SizedBox(width: 6),
              Text(
                'Cómo enlazar tu cuenta GitHub Copilot Business / Enterprise',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '1. Instala GitHub Copilot CLI en Windows (una sola vez):',
            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          _buildCopyableCommandRow(cs, wingetCmd),
          const SizedBox(height: 4),
          _buildCopyableCommandRow(cs, npmCmd),
          const SizedBox(height: 8),
          Text(
            '2. Pulsa "Iniciar sesión con GitHub Copilot" (ejecuta `copilot login` y abre el flujo oficial OAuth de GitHub).\n'
            '3. Al completar el login, pulsa "Probar conexión". La app nunca guarda tus contraseñas ni tokens de GitHub.',
            style: TextStyle(fontSize: 11.8, color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget _buildCopyableCommandRow(ColorScheme cs, String cmd) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Expanded(
            child: SelectableText(
              cmd,
              style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
            ),
          ),
          IconButton(
            tooltip: 'Copiar comando',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            onPressed: () => _copyCommand(cmd),
            icon: const Icon(Icons.copy_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(ColorScheme cs, IconData icon, String title) {
    return Row(
      children: [
        Icon(icon, size: 16, color: cs.primary),
        const SizedBox(width: 6),
        Text(
          title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: cs.onSurface,
          ),
        ),
      ],
    );
  }
}

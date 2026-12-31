import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/azure_devops_models.dart';
import '../../models/copilot_models.dart';
import '../../models/operations_project_models.dart';
import '../../services/azure_devops_service.dart';
import '../../services/copilot_acp_session.dart';
import '../../services/copilot_checkpoint_service.dart';
import '../../services/copilot_cli_service.dart';
import '../../services/copilot_config_service.dart';
import '../../services/copilot_conversation_store.dart';
import '../../services/copilot_memory_service.dart';
import '../../services/copilot_quota_service.dart';
import '../../services/copilot_tts_service.dart';
import '../../services/mcp_diagnostics_service.dart';
import '../../services/operations_project_service.dart';
import '../../services/tour_service.dart';
import '../../services/windows_notification_service.dart';
import '../../services/work_item_copilot_context_builder.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../deploy_ticket/azure_devops_attachment_preview_dialog.dart';
import '../deploy_ticket/devops_markdown_view.dart';
import '../floating_window.dart';
import '../guided_tour/tour_catalog.dart';
import '../guided_tour/tour_host.dart';
import '../guided_tour/tour_tooltip_card.dart';
import 'copilot_activity_panel.dart';
import 'copilot_ask_question_card.dart';
import 'copilot_config_dialog.dart';
import 'copilot_quota_indicator.dart';
import 'copilot_tool_enable_card.dart';
import 'operations_mcp_panel.dart';

/// Ventana flotante para analizar un Work Item de Azure DevOps con GitHub
/// Copilot Business / Enterprise (inicio automático `/find -az:wi <id>`,
/// presets rápidos, chat interactivo y persistencia por Work Item).
class WorkItemCopilotDialog extends StatefulWidget {
  final int workItemId;
  final AzureDevOpsWorkItemDetail? detail;
  final AzureDevOpsPipelinesPaseResult? pipelines;
  final String? ticketDespliegueId;
  final String? initialTitle;
  final String? initialWorkItemType;
  final bool autoStartIfEmpty;
  final VoidCallback onClose;

  WorkItemCopilotDialog({
    super.key,
    int? workItemId,
    this.detail,
    this.pipelines,
    this.ticketDespliegueId,
    this.initialTitle,
    this.initialWorkItemType,
    this.autoStartIfEmpty = true,
    required this.onClose,
  }) : assert(
         workItemId != null || detail != null,
         'Se requiere workItemId o detail',
       ),
       workItemId = workItemId ?? detail!.summary.id;

  static VoidCallback show(
    BuildContext context, {
    required AzureDevOpsWorkItemDetail detail,
    AzureDevOpsPipelinesPaseResult? pipelines,
    String? ticketDespliegueId,
    bool autoStartIfEmpty = true,
  }) {
    return showFloatingWindow(
      context,
      (close) => WorkItemCopilotDialog(
        workItemId: detail.summary.id,
        detail: detail,
        pipelines: pipelines,
        ticketDespliegueId: ticketDespliegueId,
        initialTitle: detail.summary.title,
        initialWorkItemType: detail.summary.workItemType,
        autoStartIfEmpty: autoStartIfEmpty,
        onClose: close,
      ),
    );
  }

  static VoidCallback showForWorkItemId(
    BuildContext context, {
    required int workItemId,
    String? initialTitle,
    String? initialWorkItemType,
    String? ticketDespliegueId,
    bool autoStartIfEmpty = true,
  }) {
    return showFloatingWindow(
      context,
      (close) => WorkItemCopilotDialog(
        workItemId: workItemId,
        initialTitle: initialTitle,
        initialWorkItemType: initialWorkItemType,
        ticketDespliegueId: ticketDespliegueId,
        autoStartIfEmpty: autoStartIfEmpty,
        onClose: close,
      ),
    );
  }

  @override
  State<WorkItemCopilotDialog> createState() => _WorkItemCopilotDialogState();
}

class _WorkItemCopilotDialogState extends State<WorkItemCopilotDialog> {
  static const double _minW = 560;
  static const double _minH = 440;

  bool _minimized = false;
  bool _maximized = false;
  int? _slot;
  Offset _position = Offset.zero;
  double? _winW;
  double? _winH;
  double _restoreW = 900;
  double _restoreH = 680;
  Offset _restorePos = Offset.zero;
  Duration _anim = Duration.zero;
  bool _initialized = false;

  final TextEditingController _inputCtrl = TextEditingController();
  late final FocusNode _inputFocusNode = FocusNode(
    onKeyEvent: _handleInputKeyEvent,
  );
  bool _inputFocused = false;
  final ScrollController _scrollCtrl = ScrollController();
  bool _showScrollToBottom = false;
  bool _scrollScheduled = false;
  String? _copiedMessageId;
  Timer? _copiedResetTimer;

  final List<CopilotChatMessage> _messages = <CopilotChatMessage>[];
  AzureDevOpsWorkItemDetail? _detail;
  AzureDevOpsPipelinesPaseResult? _pipelines;
  bool _loadingDetail = false;
  bool _loadingConversation = true;
  bool _autoStartTriggered = false;
  CopilotConfig _config = const CopilotConfig();
  CopilotCliStatus? _status;
  OperationsProjectSnapshot? _projectSnapshot;
  DateTime? _lastProjectLoadedAt;
  McpDiagnosticsSnapshot? _mcpDiagnostics;

  // Claves del recorrido guiado (TourHost)
  final GlobalKey _tourHeaderControlsKey = GlobalKey();
  final GlobalKey _tourContextBarKey = GlobalKey();
  final GlobalKey _tourQuickActionsKey = GlobalKey();
  final GlobalKey _tourConversationKey = GlobalKey();
  final GlobalKey _tourDbAndMcpKey = GlobalKey();
  final GlobalKey _tourInputBarKey = GlobalKey();
  VoidCallback? _startWindowTour;

  List<GlobalKey> _buildTourKeys() => <GlobalKey>[
    _tourHeaderControlsKey,
    _tourContextBarKey,
    _tourQuickActionsKey,
    _tourConversationKey,
    _tourDbAndMcpKey,
    _tourInputBarKey,
  ];

  void _handleTourBeforeStart() {
    if (_minimized) {
      _toggleMinimize();
    }
  }

  List<CopilotModelInfo> _availableModels = const <CopilotModelInfo>[];
  bool _loadingModels = false;
  String _selectedAgentId = '';
  bool _loadingMcp = false;
  CopilotAccountQuota? _accountQuota;
  bool _loadingQuota = false;
  CopilotTurnUsage _sessionUsage = CopilotTurnUsage.empty;
  String? _cliSessionId;
  String? _savedLearningMessageId;
  String? _savingLearningMessageId;
  final Set<String> _dismissedLearningFeedbackIds = <String>{};
  bool _editingRewoundPrompt = false;
  List<CopilotWorkedFile> _workedFiles = const <CopilotWorkedFile>[];
  bool _workedFilesExpanded = false;
  bool _loadingWorkedFiles = false;
  bool _fastNoMcpMode = false;
  bool _running = false;
  String? _runningLabel;
  CopilotCancelToken? _cancelToken;
  int _msgSeq = 0;

  /// Herramientas MCP habilitadas temporalmente solo para este chat
  /// (`serverKey -> Set<toolName>`). No modifica la configuración persistida y
  /// se descarta automáticamente al cerrar la ventana.
  final Map<String, Set<String>> _sessionTempEnabledTools =
      <String, Set<String>>{};

  // Estado en vivo de la ejecución actual (pasos + respuesta en streaming).
  final List<CopilotActivityStep> _liveSteps = <CopilotActivityStep>[];
  final StringBuffer _liveResponseBuffer = StringBuffer();
  String _liveResponseText = '';
  final ValueNotifier<int> _liveRevision = ValueNotifier<int>(0);
  final ValueNotifier<Duration> _elapsedNotifier = ValueNotifier<Duration>(
    Duration.zero,
  );
  Timer? _streamFlushTimer;
  DateTime? _runStartedAt;
  Timer? _elapsedTimer;

  static const List<String> _suggestedQuestions = <String>[
    '¿Qué falta exactamente para cerrar este Work Item?',
    'Resume los acuerdos y decisiones de los comentarios.',
    '¿Hay algún riesgo técnico o dependencia bloqueante?',
    'Redacta un resumen breve de estado para compartir con el equipo.',
  ];

  int get _workItemId => widget.workItemId;

  String get _displayTitle {
    final fromDetail = _detail?.summary.title.trim();
    if (fromDetail != null && fromDetail.isNotEmpty) return fromDetail;
    final fromInitial = widget.initialTitle?.trim();
    if (fromInitial != null && fromInitial.isNotEmpty) return fromInitial;
    return 'Work Item #$_workItemId';
  }

  String get _displayType {
    final fromDetail = _detail?.summary.workItemType.trim();
    if (fromDetail != null && fromDetail.isNotEmpty) return fromDetail;
    final fromInitial = widget.initialWorkItemType?.trim();
    if (fromInitial != null && fromInitial.isNotEmpty) return fromInitial;
    return 'Work Item';
  }

  @override
  void initState() {
    super.initState();
    _detail = widget.detail;
    _pipelines = widget.pipelines;
    _inputFocusNode.addListener(_onInputFocusChanged);
    _scrollCtrl.addListener(_onScrollChanged);
    final svc = CopilotConfigService.instance;
    svc.config.addListener(_onSharedCopilotStateChanged);
    svc.status.addListener(_onSharedCopilotStateChanged);
    svc.availableModels.addListener(_onSharedCopilotStateChanged);
    svc.operationsProject.addListener(_onSharedCopilotStateChanged);
    svc.mcpDiagnostics.addListener(_onSharedCopilotStateChanged);
    _loadConfigAndStatus();
  }

  void _onScrollChanged() {
    if (!mounted || !_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final awayFromBottom = (pos.maxScrollExtent - pos.pixels) > 120;
    if (_showScrollToBottom != awayFromBottom) {
      setState(() => _showScrollToBottom = awayFromBottom);
    }
  }

  void _onInputFocusChanged() {
    if (!mounted) return;
    if (_inputFocused != _inputFocusNode.hasFocus) {
      setState(() => _inputFocused = _inputFocusNode.hasFocus);
    }
  }

  /// `Enter` (o `Ctrl+Enter`) envía el mensaje; `Shift+Enter` inserta nueva línea.
  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }
    // Respetar composición IME activa.
    final composing = _inputCtrl.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    // Shift+Enter inserta salto de línea de forma nativa en el TextField.
    if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent &&
        !_running &&
        _inputCtrl.text.trim().isNotEmpty) {
      _runAnalysis(
        preset: WorkItemAnalysisPreset.customQuestion,
        customQuestion: _inputCtrl.text,
      );
    }
    return KeyEventResult.handled;
  }

  void _onSharedCopilotStateChanged() {
    if (!mounted) return;
    final svc = CopilotConfigService.instance;
    final nextProject = svc.operationsProject.value;
    final nextLoadedAt = nextProject?.loadedAt;
    final projectChanged =
        _lastProjectLoadedAt != null &&
        nextLoadedAt != null &&
        nextLoadedAt != _lastProjectLoadedAt;

    setState(() {
      _config = svc.config.value;
      _status = svc.status.value;
      _availableModels = svc.availableModels.value;
      _projectSnapshot = nextProject;
      if (nextLoadedAt != null) {
        _lastProjectLoadedAt = nextLoadedAt;
      }
      _mcpDiagnostics = svc.mcpDiagnostics.value;
      if (_selectedAgentId.isNotEmpty &&
          (_projectSnapshot == null ||
              !_projectSnapshot!.allAgents.any(
                (a) => a.id == _selectedAgentId,
              ))) {
        _selectedAgentId = '';
      }
      if (projectChanged && !_running) {
        _cliSessionId = null;
      }
    });

    // Si los archivos de skills/agentes/orquestadores cambiaron en disco o se
    // refrescaron desde Configuración, cerramos la sesión ACP ociosa para que
    // el próximo turno en Copilot CLI cargue la definición actualizada.
    if (projectChanged && !_running) {
      unawaited(
        CopilotAcpSession.instance.closeConversation(_acpConversationKey),
      );
    }
  }

  Future<void> _loadConfigAndStatus() async {
    final cfg = await CopilotConfigService.instance.loadConfig();
    final savedMessages = await CopilotConversationStore.instance.loadMessages(
      _workItemId,
    );
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _selectedAgentId = cfg.selectedAgentId;
      _status = CopilotConfigService.instance.status.value;
      _projectSnapshot = CopilotConfigService.instance.operationsProject.value;
      _lastProjectLoadedAt = _projectSnapshot?.loadedAt;
      _mcpDiagnostics = CopilotConfigService.instance.mcpDiagnostics.value;
      _availableModels = CopilotConfigService.instance.availableModels.value;
      _messages
        ..clear()
        ..addAll(savedMessages);
      _msgSeq = _messages.length;
      _loadingConversation = false;
    });

    if (_messages.isNotEmpty) {
      _scrollToBottom();
      unawaited(_refreshWorkedFiles());
    }

    // Si abrimos solo con workItemId, cargamos el detalle en segundo plano
    // sin bloquear el inicio automático de `/find -az:wi <id>`.
    if (_detail == null) {
      _loadWorkItemDetailInBackground();
    }

    // Cargar modelos disponibles solo si aún no fueron precargados (deduplicado
    // y con cooldown en CopilotCliService, sin bloquear la apertura del chat).
    if (_availableModels.isEmpty) {
      _loadAvailableModels();
    }

    // Consultar cuota de la cuenta en segundo plano (con caché de 60s).
    _accountQuota ??= CopilotQuotaService.instance.lastKnownQuota;
    unawaited(_loadAccountQuota());

    // Sincronizar memorias compartidas del equipo en segundo plano (con cooldown de 5 min).
    if (cfg.hasOperationsProject) {
      unawaited(
        CopilotMemoryService.instance.pullMemoryFromGit(
          operationsProjectPath: cfg.operationsProjectPath,
        ),
      );
    }

    // Si el warmUp global lanzado al iniciar la app todavía está terminando
    // (autenticación Copilot, diagnóstico MCP o arranque del daemon ACP),
    // esperar brevemente a que concluya para no duplicar comprobaciones ni
    // iniciar dos procesos ACP en paralelo.
    final inFlightWarmUp = CopilotConfigService.instance.inFlightWarmUp;
    if (inFlightWarmUp != null) {
      try {
        await inFlightWarmUp.timeout(const Duration(seconds: 25));
      } catch (_) {}
      if (!mounted) return;
      final svc = CopilotConfigService.instance;
      setState(() {
        _status = svc.status.value;
        _projectSnapshot = svc.operationsProject.value;
        _mcpDiagnostics = svc.mcpDiagnostics.value;
        _availableModels = svc.availableModels.value;
      });
    }

    // Reutilizar el estado CLI y proyecto/MCPs ya precargados al inicio de la app.
    // Verificar también de forma liviana (`mtime`) si cambiaron skills/agentes en disco.
    final pendingChecks = <Future<void>>[];
    if (_status == null) {
      pendingChecks.add(_ensureCliStatus());
    }
    if (!CopilotConfigService.instance.isProjectAndMcpCacheValid(cfg)) {
      pendingChecks.add(_refreshOperationsAndMcps(cfg));
    } else if (cfg.hasOperationsProject) {
      pendingChecks.add(_ensureFreshProjectSnapshot(cfg).then<void>((_) {}));
    }
    if (pendingChecks.isNotEmpty) {
      await Future.wait(pendingChecks);
    }
    if (!mounted) return;

    final bool cliReadyForChat =
        _status == null || (_status!.installed && _status!.authenticated);

    if (widget.autoStartIfEmpty &&
        !_autoStartTriggered &&
        _messages.isEmpty &&
        !_running &&
        cliReadyForChat) {
      _autoStartTriggered = true;
      await _runAnalysis(preset: WorkItemAnalysisPreset.initialFind);
    } else if (cliReadyForChat) {
      // Pre-calentar la sesión ACP persistente en segundo plano para que el
      // próximo mensaje del usuario responda sin cold-start de CLI ni MCPs.
      unawaited(_warmUpAcpSessionInBackground());
    }
  }

  /// Devuelve las herramientas habilitadas temporalmente en este chat para
  /// [serverKey] (comparación insensible a mayúsculas, espacios y guiones).
  Set<String> _sessionTempToolsForServer(String serverKey) {
    final normalizedKey = serverKey.trim().toLowerCase().replaceAll(
      RegExp(r'[\s_-]+'),
      '',
    );
    final matched = <String>{};
    for (final entry in _sessionTempEnabledTools.entries) {
      final entryNorm = entry.key.trim().toLowerCase().replaceAll(
        RegExp(r'[\s_-]+'),
        '',
      );
      if (entryNorm == normalizedKey) {
        matched.addAll(entry.value.map((t) => t.trim().toLowerCase()));
      }
    }
    return matched;
  }

  /// Cantidad total de herramientas MCP habilitadas temporalmente en este chat.
  int get _sessionTempEnabledToolCount {
    var total = 0;
    for (final tools in _sessionTempEnabledTools.values) {
      total += tools.length;
    }
    return total;
  }

  /// Retorna una copia de [base] removiendo de `disabledMcpTools` las
  /// herramientas habilitadas temporalmente en este chat.
  CopilotConfig _applySessionTempToolsToConfig(CopilotConfig base) {
    if (_sessionTempEnabledTools.isEmpty || base.disabledMcpTools.isEmpty) {
      return base;
    }
    final nextDisabled = <String, List<String>>{};
    for (final entry in base.disabledMcpTools.entries) {
      final tempForServer = _sessionTempToolsForServer(entry.key);
      if (tempForServer.isEmpty) {
        nextDisabled[entry.key] = List<String>.from(entry.value);
        continue;
      }
      final remaining = entry.value
          .where((t) => !tempForServer.contains(t.trim().toLowerCase()))
          .toList(growable: false);
      if (remaining.isNotEmpty) {
        nextDisabled[entry.key] = remaining;
      }
    }
    return base.copyWith(disabledMcpTools: nextDisabled);
  }

  /// Retorna una copia de [diag] removiendo de cada servidor las herramientas
  /// habilitadas temporalmente en este chat (para que `--deny-tool` y el prompt
  /// reflejen la activación temporal).
  McpDiagnosticsSnapshot? _applySessionTempToolsToDiagnostics(
    McpDiagnosticsSnapshot? diag,
  ) {
    if (diag == null || _sessionTempEnabledTools.isEmpty) {
      return diag;
    }
    final updatedServers = diag.servers
        .map((srv) {
          if (srv.disabledTools.isEmpty) return srv;
          final tempTools = <String>{
            ..._sessionTempToolsForServer(srv.serverKey),
            if (srv.requiredId != null)
              ..._sessionTempToolsForServer(srv.requiredId!.canonicalKey),
          };
          if (tempTools.isEmpty) return srv;
          final remaining = srv.disabledTools
              .where((t) => !tempTools.contains(t.trim().toLowerCase()))
              .toSet();
          return srv.copyWith(disabledTools: remaining);
        })
        .toList(growable: false);
    return McpDiagnosticsSnapshot(
      servers: updatedServers,
      checkedFiles: diag.checkedFiles,
      checkedAt: diag.checkedAt,
    );
  }

  /// Construye el mapa efectivo `serverKey -> List<tool>` de herramientas MCP
  /// actualmente deshabilitadas (unión de `effectiveConfig.disabledMcpTools` y
  /// `effectiveDiagnostics.servers[i].disabledTools`, ya filtradas por
  /// `_sessionTempEnabledTools`).
  Map<String, List<String>> _collectEffectiveDisabledToolsMap(
    CopilotConfig effectiveConfig,
    McpDiagnosticsSnapshot? effectiveDiagnostics,
  ) {
    final byServer = <String, Set<String>>{};
    for (final entry in effectiveConfig.disabledMcpTools.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      final set = byServer.putIfAbsent(key, () => <String>{});
      for (final tool in entry.value) {
        final t = tool.trim();
        if (t.isNotEmpty) set.add(t);
      }
    }
    if (effectiveDiagnostics != null) {
      for (final srv in effectiveDiagnostics.servers) {
        if (!srv.installed || !srv.enabled || srv.disabledTools.isEmpty) {
          continue;
        }
        final set = byServer.putIfAbsent(srv.serverKey, () => <String>{});
        for (final tool in srv.disabledTools) {
          final t = tool.trim();
          if (t.isNotEmpty) set.add(t);
        }
      }
    }
    return <String, List<String>>{
      for (final entry in byServer.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value.toList()..sort(),
    };
  }

  /// Construye la especificación de lanzamiento para la sesión ACP persistente.
  CopilotAcpLaunchSpec _buildAcpLaunchSpec({
    required CopilotConfig effectiveConfig,
    required bool useFastNoMcp,
    required String? cliAgentName,
    required List<String> extraDisabledMcps,
    McpDiagnosticsSnapshot? effectiveMcpDiagnostics,
    OperationsProjectSnapshot? projectSnapshot,
  }) {
    String cwd = Directory.current.path;
    if (!useFastNoMcp && effectiveConfig.hasOperationsProject) {
      final candidate = Directory(effectiveConfig.operationsProjectPath.trim());
      if (candidate.existsSync()) {
        cwd = candidate.path;
      }
    }
    final effectiveProjectSnap = projectSnapshot ?? _projectSnapshot;
    return CopilotAcpLaunchSpec(
      cliPath: effectiveConfig.effectiveCliPath,
      workingDirectory: cwd,
      config: effectiveConfig,
      useOperationsContext: !useFastNoMcp,
      mcpDiagnostics: useFastNoMcp
          ? null
          : (effectiveMcpDiagnostics ??
                _applySessionTempToolsToDiagnostics(_mcpDiagnostics)),
      agentName: useFastNoMcp ? null : cliAgentName,
      extraDisabledMcpServers: extraDisabledMcps,
      assetsSignature: useFastNoMcp
          ? ''
          : (effectiveProjectSnap?.assetsSignature ?? ''),
    );
  }

  /// Resuelve el directorio de trabajo efectivo para checkpoints Git y CLI.
  String _resolveCheckpointWorkingDirectory() {
    if (_config.hasOperationsProject) {
      final candidate = Directory(_config.operationsProjectPath.trim());
      if (candidate.existsSync()) {
        return candidate.path;
      }
    }
    return Directory.current.path;
  }

  /// Clave de conversación única de este Work Item dentro del daemon ACP
  /// global (`CopilotAcpSession.instance`).
  String get _acpConversationKey => 'wi_$_workItemId';

  Future<void> _warmUpAcpSessionInBackground() async {
    if (!mounted) return;
    // No pre-calentar si hay un runner inyectado en tests unitarios.
    if (CopilotCliService.instance.hasCustomTestRunner) return;
    try {
      final activeAgent = _projectSnapshot?.findAgentById(_selectedAgentId);
      final cliAgentName = _resolveCliAgentName(activeAgent);
      final extraDisabledMcps = _resolveExtraDisabledMcpServers(
        useFastNoMcp: false,
      );
      final spec = _buildAcpLaunchSpec(
        effectiveConfig: _config,
        useFastNoMcp: false,
        cliAgentName: cliAgentName,
        extraDisabledMcps: extraDisabledMcps,
      );
      // Si el daemon global ya está caliente con esta misma huella (arrancado
      // en CopilotConfigService.warmUp), no re-iniciar nada.
      if (!CopilotAcpSession.instance.matchesProcessFingerprint(spec)) {
        await CopilotAcpSession.instance.ensureProcessReady(spec);
      }
    } catch (_) {
      // Silencioso: si falla el pre-calentamiento, el turno hará fallback a `-p`.
    }
  }

  Future<void> _loadWorkItemDetailInBackground() async {
    if (_loadingDetail) return;
    if (mounted) setState(() => _loadingDetail = true);
    try {
      final results = await Future.wait<Object?>(<Future<Object?>>[
        AzureDevOpsService.instance
            .getWorkItemDetail(_workItemId)
            .then<Object?>((v) => v)
            .catchError((_) => null),
        AzureDevOpsService.instance
            .getPipelinesPase(workItemId: _workItemId)
            .then<Object?>((v) => v)
            .catchError((_) => null),
      ]);
      if (!mounted) return;
      final fetchedDetail = results[0] as AzureDevOpsWorkItemDetail?;
      final fetchedPipelines = results[1] as AzureDevOpsPipelinesPaseResult?;
      setState(() {
        if (fetchedDetail != null) _detail = fetchedDetail;
        if (fetchedPipelines != null) _pipelines = fetchedPipelines;
      });
    } finally {
      if (mounted) setState(() => _loadingDetail = false);
    }
  }

  Future<void> _loadAccountQuota({bool forceRefresh = false}) async {
    if (_loadingQuota && !forceRefresh) return;
    if (mounted) setState(() => _loadingQuota = true);
    try {
      final quota = await CopilotQuotaService.instance.fetchQuota(
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() => _accountQuota = quota);
    } catch (_) {
      // Silencioso: no debe interrumpir el flujo del chat.
    } finally {
      if (mounted) setState(() => _loadingQuota = false);
    }
  }

  Future<void> _persistConversation() async {
    await CopilotConversationStore.instance.saveMessages(
      _workItemId,
      _messages,
    );
  }

  Future<void> _loadAvailableModels({bool force = false}) async {
    if (_loadingModels) return;
    if (!force && _availableModels.isNotEmpty) return;
    if (mounted) setState(() => _loadingModels = true);
    try {
      final models = await CopilotCliService.instance.fetchAvailableModels(
        overrideCliPath: _config.effectiveCliPath,
        updateSharedState: true,
        forceRefresh: force,
      );
      if (!mounted) return;
      if (models.isNotEmpty) {
        setState(() => _availableModels = models);
      }
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _selectModel(String modelId) async {
    if (_running || modelId == _config.model) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(model: modelId),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  Future<void> _selectChatMode(CopilotChatMode mode) async {
    if (_running || mode == _config.chatMode) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(chatMode: mode),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  Future<void> _selectReasoningEffort(CopilotReasoningEffort effort) async {
    if (_running || effort == _config.reasoningEffort) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(reasoningEffort: effort),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  Future<void> _selectPermissionLevel(CopilotPermissionLevel level) async {
    if (_running || level == _config.permissionLevel) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(permissionLevel: level),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  Future<void> _selectDatabaseEnv(String env) async {
    if (_running || env == _config.defaultDatabaseEnv) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(defaultDatabaseEnv: env),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  Future<void> _togglePrioritizeSirwebMcp() async {
    if (_running) return;
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(prioritizeSirwebMcp: !_config.prioritizeSirwebMcp),
    );
    if (!mounted) return;
    setState(() => _config = updated);
  }

  /// Determina el nombre de agente a pasar en `--agent` a Copilot CLI a partir
  /// del activo seleccionado (orquestador o agente en `.github/agents/`).
  String? _resolveCliAgentName(OperationsAsset? asset) {
    if (asset == null) return null;
    final name = asset.name.trim();
    if (name.isNotEmpty) return name;
    final rel = asset.relativePath.replaceAll('\\', '/');
    final file = rel.split('/').last;
    if (file.toLowerCase().endsWith('.agent.md')) {
      return file.substring(0, file.length - '.agent.md'.length);
    }
    if (file.toLowerCase().endsWith('.md')) {
      return file.substring(0, file.length - 3);
    }
    return null;
  }

  /// Si `prioritizeSirwebMcp` está activo y `Sirweb-MCP-Server` está disponible
  /// y habilitado, devuelve las claves de `sqlcl-mcp-server` a deshabilitar en
  /// este turno para impedir que el modelo se salte el motor prioritario.
  List<String> _resolveExtraDisabledMcpServers({required bool useFastNoMcp}) {
    if (useFastNoMcp || !_config.prioritizeSirwebMcp) {
      return const <String>[];
    }
    final diag = _mcpDiagnostics;
    if (diag != null) {
      McpServerStatus? findRequired(RequiredMcpId id) {
        for (final srv in diag.servers) {
          if (srv.requiredId == id) return srv;
        }
        return null;
      }

      final sirweb = findRequired(RequiredMcpId.sirweb);
      if (sirweb == null || !sirweb.installed || !sirweb.enabled) {
        // Si Sirweb MCP no está disponible, no bloqueamos el fallback SQLcl.
        return const <String>[];
      }
      final sqlcl = findRequired(RequiredMcpId.oracleSqlcl);
      final keys = <String>{
        RequiredMcpId.oracleSqlcl.canonicalKey,
        if (sqlcl != null && sqlcl.serverKey.trim().isNotEmpty)
          sqlcl.serverKey.trim(),
      };
      return keys.toList(growable: false);
    }
    return <String>[RequiredMcpId.oracleSqlcl.canonicalKey];
  }

  Future<void> _ensureCliStatus({bool force = false}) async {
    if (!force && _status != null) return;
    final st = await CopilotCliService.instance.detectAndVerifyStatus(
      testPrompt: false,
      updateSharedState: true,
      forceRefresh: force,
    );
    if (!mounted) return;
    setState(() => _status = st);
  }

  /// Verifica rápidamente por `mtime` si algún skill, agente o instrucción del
  /// proyecto cambió en disco respecto a la instantánea actual. Solo re-escanea
  /// el proyecto (y reinicia el daemon ACP en el siguiente turno vía
  /// `assetsSignature`) si realmente hubo cambios.
  Future<OperationsProjectSnapshot?> _ensureFreshProjectSnapshot(
    CopilotConfig cfg,
  ) async {
    var snap =
        _projectSnapshot ??
        CopilotConfigService.instance.operationsProject.value;
    if (!cfg.hasOperationsProject) return snap;

    var needsReload = snap == null;
    if (!needsReload) {
      try {
        final diskSig = await OperationsProjectService.instance
            .computeAssetsSignature(cfg.operationsProjectPath);
        if (diskSig != snap.assetsSignature) {
          needsReload = true;
        }
      } catch (_) {}
    }

    if (needsReload) {
      snap = await OperationsProjectService.instance.loadProject(
        cfg.operationsProjectPath,
        updateSharedState: true,
      );
      if (mounted) {
        setState(() {
          _projectSnapshot = snap;
          if (_selectedAgentId.isNotEmpty &&
              !snap!.allAgents.any((a) => a.id == _selectedAgentId)) {
            _selectedAgentId = '';
          }
        });
      }
    }
    return snap;
  }

  Future<void> _refreshOperationsAndMcps(
    CopilotConfig cfg, {
    bool force = false,
    bool resetAcpOnForce = false,
  }) async {
    if (!force &&
        CopilotConfigService.instance.isProjectAndMcpCacheValid(cfg)) {
      final cachedSnap = CopilotConfigService.instance.operationsProject.value;
      var diskChanged = false;
      if (cfg.hasOperationsProject && cachedSnap != null) {
        try {
          final diskSig = await OperationsProjectService.instance
              .computeAssetsSignature(cfg.operationsProjectPath);
          diskChanged = diskSig != cachedSnap.assetsSignature;
        } catch (_) {}
      }
      if (!diskChanged) {
        if (!mounted) return;
        setState(() {
          _projectSnapshot = cachedSnap;
          _mcpDiagnostics = CopilotConfigService.instance.mcpDiagnostics.value;
        });
        return;
      }
    }
    if (mounted) setState(() => _loadingMcp = true);
    try {
      OperationsProjectSnapshot? projectSnap;
      if (cfg.hasOperationsProject) {
        projectSnap = await OperationsProjectService.instance.loadProject(
          cfg.operationsProjectPath,
          updateSharedState: true,
        );
      } else {
        CopilotConfigService.instance.setOperationsProject(null);
      }
      final mcpSnap = await McpDiagnosticsService.instance.inspect(
        projectPath: cfg.operationsProjectPath,
        config: cfg,
        projectSnapshot: projectSnap,
        updateSharedState: true,
      );
      if (force && resetAcpOnForce) {
        await CopilotAcpSession.instance.reset();
        _cliSessionId = null;
      }
      if (!mounted) return;
      setState(() {
        _projectSnapshot = projectSnap;
        _mcpDiagnostics = mcpSnap;
        if (_selectedAgentId.isNotEmpty &&
            (projectSnap == null ||
                !projectSnap.allAgents.any((a) => a.id == _selectedAgentId))) {
          _selectedAgentId = '';
        }
      });
    } finally {
      if (mounted) setState(() => _loadingMcp = false);
    }
  }

  @override
  void dispose() {
    unawaited(CopilotTtsService.instance.stop());
    final svc = CopilotConfigService.instance;
    svc.config.removeListener(_onSharedCopilotStateChanged);
    svc.status.removeListener(_onSharedCopilotStateChanged);
    svc.availableModels.removeListener(_onSharedCopilotStateChanged);
    svc.operationsProject.removeListener(_onSharedCopilotStateChanged);
    svc.mcpDiagnostics.removeListener(_onSharedCopilotStateChanged);
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _copiedResetTimer?.cancel();
    _copiedResetTimer = null;
    _cancelToken?.cancel();
    // El daemon ACP (`CopilotAcpSession.instance`) es compartido para toda la
    // aplicación y permanece vivo al cerrar un chat para no reiniciar Copilot
    // ni los servidores MCP en cada conversación.
    FloatingWindowSlots.release(_slot);
    _inputFocusNode.removeListener(_onInputFocusChanged);
    _scrollCtrl.removeListener(_onScrollChanged);
    _liveRevision.dispose();
    _elapsedNotifier.dispose();
    _inputCtrl.dispose();
    _inputFocusNode.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _ensureInitialGeometry(Size screen) {
    if (_initialized) return;
    _initialized = true;
    final maxW = (screen.width - 24).clamp(_minW, double.infinity);
    final maxH = (screen.height - 24).clamp(_minH, double.infinity);
    final w = (screen.width * 0.72).clamp(_minW, maxW.clamp(_minW, 960.0));
    final h = (screen.height * 0.80).clamp(_minH, maxH.clamp(_minH, 740.0));
    _winW = w;
    _winH = h;
    _restoreW = w;
    _restoreH = h;
    _position = Offset(
      ((screen.width - w) / 2).clamp(12.0, screen.width - 120),
      ((screen.height - h) / 2).clamp(12.0, screen.height - 120),
    );
    _restorePos = _position;
  }

  void _toggleMinimize() {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      } else {
        _slot ??= FloatingWindowSlots.take();
        _minimized = true;
      }
    });
  }

  void _toggleMaximize(Size screen) {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      }
      if (_maximized) {
        _maximized = false;
        _winW = _restoreW;
        _winH = _restoreH;
        _position = _restorePos;
      } else {
        _restoreW = _winW ?? 900;
        _restoreH = _winH ?? 680;
        _restorePos = _position;
        _maximized = true;
        _winW = screen.width - 16;
        _winH = screen.height - 16;
        _position = const Offset(8, 8);
      }
    });
  }

  Future<void> _openConfig({int initialTabIndex = 0}) async {
    await CopilotConfigDialog.show(context, initialTabIndex: initialTabIndex);
    if (!mounted) return;
    final cfg = await CopilotConfigService.instance.loadConfig(
      forceReload: true,
    );
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _selectedAgentId = cfg.selectedAgentId;
      _status = CopilotConfigService.instance.status.value;
      _availableModels = CopilotConfigService.instance.availableModels.value;
    });
    await _refreshOperationsAndMcps(cfg, force: true);
  }

  void _cancelActiveRun() {
    final token = _cancelToken;
    if (token == null || token.isCancelled) return;
    if (mounted) {
      _runningLabel = 'Cancelando ejecución...';
      _liveRevision.value++;
    }
    token.cancel();
  }

  Future<void> _confirmAndDeleteConversation() async {
    if (_running || _messages.isEmpty) return;
    final confirmed = await showFloatingDialog<bool>(context, (
      dialogCtx,
      close,
    ) {
      final cs = Theme.of(dialogCtx).colorScheme;
      return AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.delete_outline_rounded, size: 20),
            SizedBox(width: 8),
            Text('Eliminar conversación'),
          ],
        ),
        content: Text(
          '¿Deseas eliminar la conversación guardada del Work Item #$_workItemId?\n\n'
          'Se borrará el historial local para este Work Item y podrás iniciar un nuevo análisis cuando quieras.',
        ),
        actions: [
          TextButton(
            onPressed: () => close(false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            key: const ValueKey('work_item_copilot_confirm_delete_btn'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => close(true),
            icon: const Icon(Icons.delete_forever_rounded, size: 16),
            label: const Text('Eliminar'),
          ),
        ],
      );
    });
    if (confirmed != true || !mounted) return;
    final hadCheckpoints = _messages.any((m) => m.checkpoint != null);
    final checkpointRepoPath = _messages
        .map((m) => m.checkpoint?.gitRepoPath)
        .firstWhere((p) => p != null && p.isNotEmpty, orElse: () => null);
    await CopilotConversationStore.instance.deleteConversation(_workItemId);
    if (hadCheckpoints) {
      unawaited(
        CopilotCheckpointService.instance.cleanupCheckpoints(
          workingDirectory:
              checkpointRepoPath ?? _resolveCheckpointWorkingDirectory(),
          workItemId: _workItemId,
        ),
      );
    }
    // Cierra únicamente la sesión ACP de este Work Item (`session/close`),
    // dejando vivo el proceso Copilot + servidores MCP para el resto de chats.
    unawaited(
      CopilotAcpSession.instance.closeConversation(_acpConversationKey),
    );
    if (!mounted) return;
    setState(() {
      _messages.clear();
      _msgSeq = 0;
      _cliSessionId = null;
      _dismissedLearningFeedbackIds.clear();
      _savedLearningMessageId = null;
      _editingRewoundPrompt = false;
      _workedFiles = const <CopilotWorkedFile>[];
      _workedFilesExpanded = false;
    });
    AppToast.info('Conversación del Work Item #$_workItemId eliminada.');
  }

  /// Recalcula la lista de todos los archivos y scripts trabajados durante esta
  /// conversación (cambios reales en Git + rutas/scripts mencionados).
  Future<void> _refreshWorkedFiles() async {
    if (!mounted) return;
    if (_messages.isEmpty) {
      if (_workedFiles.isNotEmpty || _workedFilesExpanded) {
        setState(() {
          _workedFiles = const <CopilotWorkedFile>[];
          _workedFilesExpanded = false;
        });
      }
      return;
    }

    if (mounted) {
      setState(() => _loadingWorkedFiles = true);
    }
    try {
      final files = await CopilotCheckpointService.instance.collectWorkedFiles(
        messages: List<CopilotChatMessage>.from(_messages),
        workingDirectory: _resolveCheckpointWorkingDirectory(),
      );
      if (!mounted) return;
      setState(() {
        _workedFiles = files;
        if (files.isEmpty) {
          _workedFilesExpanded = false;
        }
      });
    } catch (_) {
      // No bloquear la UI si falla la inspección de archivos.
    } finally {
      if (mounted) {
        setState(() => _loadingWorkedFiles = false);
      }
    }
  }

  /// Abre un archivo o script trabajado en el visor integrado de la aplicación
  /// (con soporte de comparación lado a lado contra el checkpoint inicial).
  Future<void> _openWorkedFileViewer(CopilotWorkedFile file) async {
    if (!mounted) return;

    if (file.existsOnDisk) {
      final f = File(file.absolutePath);
      final statSize = f.existsSync() ? f.lengthSync() : null;
      final cp = file.checkpoint;
      final bool supportsDiff =
          cp != null &&
          (file.kind == CopilotWorkedFileKind.modified ||
              file.kind == CopilotWorkedFileKind.created);

      await showLocalFilePreviewDialog(
        context,
        filePath: file.absolutePath,
        fileName: file.fileName,
        byteSize: statSize,
        subtitle: file.relativePath,
        diffLabel: file.kind == CopilotWorkedFileKind.created
            ? 'Ver como archivo nuevo'
            : 'Ver cambios del chat',
        diffLoader: supportsDiff
            ? () async {
                final origText = file.kind == CopilotWorkedFileKind.created
                    ? ''
                    : await CopilotCheckpointService.instance
                          .readFileAtCheckpoint(
                            checkpoint: cp,
                            relativePath: file.relativePath,
                          );
                final modText = f.existsSync() ? await f.readAsString() : '';
                return LocalFileDiffData(
                  origText: origText,
                  modText: modText,
                  origLabel: 'Antes del chat',
                  modLabel: 'Actual en disco',
                  isNewInTarget: file.kind == CopilotWorkedFileKind.created,
                );
              }
            : null,
      );
      return;
    }

    // Archivo eliminado: recuperar versión original del checkpoint en un
    // temporal de solo lectura para poder inspeccionarlo en el visor.
    final cp = file.checkpoint;
    if (cp == null) {
      AppToast.info('El archivo ya no existe en disco: ${file.relativePath}');
      return;
    }
    final previousContent = await CopilotCheckpointService.instance
        .readFileAtCheckpoint(checkpoint: cp, relativePath: file.relativePath);
    if (!mounted) return;
    final tempFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}copilot_preview_${DateTime.now().microsecondsSinceEpoch}_${file.fileName}',
    );
    await tempFile.writeAsString(previousContent);
    if (!mounted) return;
    try {
      await showLocalFilePreviewDialog(
        context,
        filePath: tempFile.path,
        fileName: file.fileName,
        byteSize: tempFile.lengthSync(),
        subtitle: '${file.relativePath} (eliminado — versión previa al chat)',
      );
    } finally {
      if (tempFile.existsSync()) {
        try {
          tempFile.deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<void> _revealWorkedFileInExplorer(CopilotWorkedFile file) async {
    try {
      if (Platform.isWindows) {
        if (file.existsOnDisk) {
          await Process.start('explorer.exe', <String>[
            '/select,${file.absolutePath}',
          ]);
        } else {
          final parent = File(file.absolutePath).parent;
          if (parent.existsSync()) {
            await Process.start('explorer.exe', <String>[parent.path]);
          }
        }
      }
    } catch (e) {
      AppToast.error('No se pudo abrir la ubicación: $e');
    }
  }

  /// Busca el checkpoint Git más adecuado para restaurar el estado del
  /// repositorio correspondiente al punto en que se conservan los primeros
  /// [keepCount] mensajes.
  ///
  /// El estado del repositorio justo después del mensaje `keepCount - 1`
  /// equivale al checkpoint capturado justo antes del primer mensaje de usuario
  /// que se va a descartar (índice >= `keepCount`).
  CopilotTurnCheckpoint? _findCheckpointForRewind(int keepCount) {
    for (var i = keepCount; i < _messages.length; i++) {
      final cp = _messages[i].checkpoint;
      if (cp != null && cp.isValid) {
        return cp;
      }
    }
    return null;
  }

  /// Solicita confirmación y revierte la conversación hasta un punto específico.
  ///
  /// - Cuando [loadPromptIntoComposer] es `true` (acción "Sobreescribir / Editar"
  ///   en un mensaje del usuario), se descarta ese mensaje y todos los posteriores,
  ///   y su texto se carga en `_inputCtrl` para ajustarlo y reenviarlo.
  /// - Cuando [loadPromptIntoComposer] es `false`:
  ///   - En un mensaje del usuario: descarta ese mensaje y los posteriores.
  ///   - En un mensaje del asistente: conserva ese mensaje y descarta únicamente
  ///     los mensajes posteriores.
  Future<void> _confirmAndRewindTo(
    CopilotChatMessage targetMsg, {
    required bool loadPromptIntoComposer,
  }) async {
    if (_running) return;
    final targetIdx = _messages.indexWhere((m) => m.id == targetMsg.id);
    if (targetIdx < 0) return;

    final isUserMsg = targetMsg.role == CopilotChatRole.user;
    final keepCount = isUserMsg ? targetIdx : targetIdx + 1;
    final discarded = _messages.sublist(keepCount);
    if (discarded.isEmpty && !loadPromptIntoComposer) return;

    final checkpoint = _findCheckpointForRewind(keepCount);
    CopilotCheckpointDiffPreview? diffPreview;
    if (checkpoint != null) {
      diffPreview = await CopilotCheckpointService.instance.previewRestoreDiff(
        checkpoint: checkpoint,
      );
      if (!mounted) return;
    }

    final dbMutationSteps = CopilotCheckpointService.detectDbMutationSteps(
      discarded,
    );
    final canRestoreFiles =
        checkpoint != null &&
        diffPreview != null &&
        diffPreview.available &&
        diffPreview.hasChanges;

    var restoreFilesChecked = canRestoreFiles;

    final confirmed = await showFloatingDialog<bool>(context, (
      dialogCtx,
      close,
    ) {
      return StatefulBuilder(
        builder: (ctx, setDialogState) {
          final cs = Theme.of(ctx).colorScheme;
          final isDark = Theme.of(ctx).brightness == Brightness.dark;
          final discardedCount = discarded.length;
          final titleText = loadPromptIntoComposer
              ? 'Sobreescribir petición anterior'
              : 'Volver a este punto del chat';
          final summaryText = loadPromptIntoComposer
              ? 'Se descartarán $discardedCount mensaje${discardedCount == 1 ? '' : 's'} (incluyendo esta petición y sus respuestas posteriores) y el texto se cargará en el compositor inferior para que puedas editarlo y reenviarlo.'
              : 'Se conservará el historial hasta este punto y se descartarán $discardedCount mensaje${discardedCount == 1 ? '' : 's'} posterior${discardedCount == 1 ? '' : 'es'}. La sesión de Copilot se reiniciará usando únicamente el historial restante.';

          return AlertDialog(
            title: Row(
              children: [
                Icon(
                  loadPromptIntoComposer
                      ? Icons.edit_note_rounded
                      : Icons.history_rounded,
                  size: 21,
                  color: cs.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    titleText,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      summaryText,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: cs.onSurface,
                      ),
                    ),
                    if (canRestoreFiles) ...[
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest.withValues(
                            alpha: isDark ? 0.35 : 0.65,
                          ),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CheckboxListTile(
                              key: const ValueKey(
                                'work_item_copilot_rewind_restore_files_chk',
                              ),
                              dense: true,
                              controlAffinity: ListTileControlAffinity.leading,
                              value: restoreFilesChecked,
                              onChanged: (v) => setDialogState(
                                () => restoreFilesChecked = v ?? false,
                              ),
                              title: Text(
                                'Revertir también ${diffPreview!.changes.length} archivo${diffPreview.changes.length == 1 ? '' : 's'} en el proyecto',
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              subtitle: Text(
                                'Restaura el repositorio al snapshot guardado antes de ese turno.',
                                style: TextStyle(
                                  fontSize: 11.2,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxHeight: 130,
                                ),
                                child: ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: diffPreview.changes.length,
                                  itemBuilder: (_, idx) {
                                    final ch = diffPreview!.changes[idx];
                                    final isDelete = ch.action == 'delete';
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 2,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            isDelete
                                                ? Icons
                                                      .remove_circle_outline_rounded
                                                : Icons.restore_rounded,
                                            size: 13.5,
                                            color: isDelete
                                                ? cs.error
                                                : cs.primary,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              ch.relativePath,
                                              style: const TextStyle(
                                                fontSize: 11.5,
                                                fontFamily: 'Consolas',
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            isDelete ? 'Eliminar' : 'Restaurar',
                                            style: TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w600,
                                              color: isDelete
                                                  ? cs.error
                                                  : cs.primary,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ] else if (checkpoint != null &&
                        diffPreview != null &&
                        !diffPreview.available &&
                        diffPreview.warning != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        'Nota de archivos: ${diffPreview.warning}',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (dbMutationSteps.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(
                            0xFFF59E0B,
                          ).withValues(alpha: isDark ? 0.16 : 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: const Color(
                              0xFFF59E0B,
                            ).withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.warning_amber_rounded,
                              size: 18,
                              color: Color(0xFFD97706),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'Operaciones externas / BD detectadas',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFFB45309),
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    'Los turnos descartados ejecutaron: ${dbMutationSteps.take(4).join(', ')}${dbMutationSteps.length > 4 ? '…' : ''}. '
                                    'Los cambios ya confirmados en Oracle/BD o Azure DevOps no se revierten automáticamente.',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      height: 1.35,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => close(false),
                child: const Text('Cancelar'),
              ),
              FilledButton.icon(
                key: const ValueKey('work_item_copilot_confirm_rewind_btn'),
                onPressed: () => close(true),
                icon: Icon(
                  loadPromptIntoComposer
                      ? Icons.edit_rounded
                      : Icons.history_rounded,
                  size: 16,
                ),
                label: Text(
                  loadPromptIntoComposer
                      ? 'Cargar para editar'
                      : 'Volver a este punto',
                ),
              ),
            ],
          );
        },
      );
    });

    if (confirmed != true || !mounted) return;

    await _executeRewind(
      keepCount: keepCount,
      checkpoint: restoreFilesChecked ? checkpoint : null,
      promptToLoadInComposer: loadPromptIntoComposer ? targetMsg.content : null,
    );
  }

  Future<void> _executeRewind({
    required int keepCount,
    CopilotTurnCheckpoint? checkpoint,
    String? promptToLoadInComposer,
  }) async {
    unawaited(CopilotTtsService.instance.stop());

    CopilotCheckpointRestoreResult? restoreResult;
    if (checkpoint != null) {
      restoreResult = await CopilotCheckpointService.instance.restoreCheckpoint(
        checkpoint: checkpoint,
      );
      if (!mounted) return;
      if (!restoreResult.success) {
        AppToast.error(
          restoreResult.error ?? 'No se pudieron restaurar los archivos.',
        );
      }
    }

    final safeKeep = keepCount.clamp(0, _messages.length);
    final discardedHadCheckpoints = _messages
        .sublist(safeKeep)
        .any((m) => m.checkpoint != null);
    final keptMessages = _messages.sublist(0, safeKeep);

    setState(() {
      _messages
        ..clear()
        ..addAll(keptMessages);
      _cliSessionId = null;
      if (_savedLearningMessageId != null &&
          !_messages.any((m) => m.id == _savedLearningMessageId)) {
        _savedLearningMessageId = null;
        final keptIds = _messages.map((m) => m.id).toSet();
        _dismissedLearningFeedbackIds.removeWhere(
          (id) => !keptIds.contains(id),
        );
      }
      if (promptToLoadInComposer != null) {
        _inputCtrl.text = promptToLoadInComposer;
        _inputCtrl.selection = TextSelection.collapsed(
          offset: _inputCtrl.text.length,
        );
        _editingRewoundPrompt = true;
      } else {
        _editingRewoundPrompt = false;
      }
    });

    await _persistConversation();

    // Cerrar únicamente la sesión ACP de este Work Item para que el próximo
    // turno reconstruya el contexto exclusivamente desde `_messages`.
    unawaited(
      CopilotAcpSession.instance.closeConversation(_acpConversationKey),
    );

    // Limpiar referencias Git de los checkpoints descartados (solo si había checkpoints).
    final hadAnyCheckpoint = checkpoint != null || discardedHadCheckpoints;
    if (hadAnyCheckpoint) {
      unawaited(
        CopilotCheckpointService.instance.cleanupCheckpoints(
          workingDirectory:
              checkpoint?.gitRepoPath ?? _resolveCheckpointWorkingDirectory(),
          workItemId: _workItemId,
          keepMessageIds: _messages
              .where((m) => m.checkpoint != null)
              .map((m) => m.id),
        ),
      );
    }

    if (promptToLoadInComposer != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _inputFocusNode.requestFocus();
        }
      });
    }

    unawaited(_refreshWorkedFiles());

    final filesNote =
        restoreResult != null &&
            restoreResult.success &&
            restoreResult.totalChanged > 0
        ? ' (${restoreResult.totalChanged} archivo${restoreResult.totalChanged == 1 ? '' : 's'} restaurado${restoreResult.totalChanged == 1 ? '' : 's'})'
        : '';
    AppToast.info(
      promptToLoadInComposer != null
          ? 'Petición cargada en el compositor$filesNote. Edítala y envíala cuando estés listo.'
          : 'Conversación revertida al punto indicado$filesNote.',
    );
  }

  void _scrollToBottom({bool animated = true}) {
    if (!animated && _showScrollToBottom) {
      return;
    }
    if (!animated && _scrollScheduled) {
      return;
    }
    if (!animated) {
      _scrollScheduled = true;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (!mounted || !_scrollCtrl.hasClients) return;
      final maxExtent = _scrollCtrl.position.maxScrollExtent;
      if (!animated) {
        if (!_showScrollToBottom) {
          _scrollCtrl.jumpTo(maxExtent);
        }
        return;
      }
      _scrollCtrl.animateTo(
        maxExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  String _buildFallbackPrompt({
    required WorkItemAnalysisPreset preset,
    required String? question,
    required List<CopilotChatMessage> history,
    OperationsProjectSnapshot? projectSnapshot,
    OperationsAsset? selectedAgent,
  }) {
    if (preset == WorkItemAnalysisPreset.initialFind) {
      return '/find -az:wi $_workItemId';
    }
    final buf = StringBuffer();
    if (_config.extraInstructions.trim().isNotEmpty) {
      buf.writeln('## Instrucciones específicas del equipo');
      buf.writeln(_config.extraInstructions.trim());
      buf.writeln();
    }
    final activeAgent =
        selectedAgent ??
        projectSnapshot?.findAgentById(_config.selectedAgentId);
    if (activeAgent != null && activeAgent.content.trim().isNotEmpty) {
      buf.writeln(
        '## ${activeAgent.kind.label} activo: ${activeAgent.name} (${activeAgent.relativePath})',
      );
      buf.writeln(activeAgent.content.trim());
      buf.writeln();
    }
    if (projectSnapshot != null && projectSnapshot.instructions.isNotEmpty) {
      buf.writeln('## Instrucciones del proyecto de operaciones');
      for (final inst in projectSnapshot.instructions) {
        final text = inst.content.trim();
        if (text.isEmpty) continue;
        buf.writeln('### ${inst.name} (${inst.relativePath})');
        buf.writeln(text);
        buf.writeln();
      }
    }
    buf.writeln('Work Item #$_workItemId ($_displayType): $_displayTitle');
    buf.writeln();
    buf.writeln(WorkItemCopilotContextBuilder.askQuestionProtocolInstructions);
    final relevantHistory = history
        .where((m) => !m.isError && m.role != CopilotChatRole.system)
        .toList();
    if (relevantHistory.isNotEmpty) {
      final slice = relevantHistory.length > 6
          ? relevantHistory.sublist(relevantHistory.length - 6)
          : relevantHistory;
      buf.writeln();
      buf.writeln('## Conversación previa');
      for (final msg in slice) {
        final speaker = msg.role == CopilotChatRole.user
            ? 'Usuario'
            : 'Copilot';
        final msgText = StringBuffer(msg.content);
        if (msg.askQuestion != null && msg.askQuestion!.questions.isNotEmpty) {
          if (msgText.isNotEmpty) msgText.write('\n');
          msgText.write(msg.askQuestion!.toHistorySummary());
        }
        buf.writeln('**$speaker:** $msgText');
      }
    }
    buf.writeln();
    switch (preset) {
      case WorkItemAnalysisPreset.initialFind:
        return '/find -az:wi $_workItemId';
      case WorkItemAnalysisPreset.summaryAndRisks:
        buf.writeln(
          'Usando las herramientas MCP de Azure DevOps, consulta el Work Item #$_workItemId y entrega un resumen ejecutivo, estado real vs declarado, riesgos/bloqueos y próximos pasos.',
        );
      case WorkItemAnalysisPreset.qaProdChecklist:
        buf.writeln(
          'Usando las herramientas MCP de Azure DevOps, evalúa si el Work Item #$_workItemId está listo para pase a QA/Producción con una tabla Markdown de verificación y veredicto final.',
        );
      case WorkItemAnalysisPreset.customQuestion:
        buf.writeln('Pregunta del usuario sobre el Work Item #$_workItemId:');
        buf.writeln(question ?? '');
    }
    return buf.toString();
  }

  void _flushLiveStreamUi({bool scroll = true}) {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    if (!mounted) return;
    _liveResponseText = _liveResponseBuffer.toString();
    _liveRevision.value++;
    if (scroll) {
      _scrollToBottom(animated: false);
    }
  }

  void _resetLiveStreamBuffers() {
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    _liveSteps.clear();
    _liveResponseBuffer.clear();
    _liveResponseText = '';
    _liveRevision.value++;
  }

  void _handleStreamEvent(CopilotStreamEvent event) {
    if (!mounted) return;
    switch (event.type) {
      case CopilotStreamEventType.stepStarted:
      case CopilotStreamEventType.stepUpdated:
      case CopilotStreamEventType.stepFinished:
        final step = event.step;
        if (step != null) {
          final idx = _liveSteps.indexWhere((s) => s.id == step.id);
          if (idx >= 0) {
            _liveSteps[idx] = step;
          } else {
            _liveSteps.add(step);
          }
          _flushLiveStreamUi(scroll: true);
        }
        break;
      case CopilotStreamEventType.textDelta:
        final chunk = event.text;
        if (chunk != null && chunk.isNotEmpty) {
          _liveResponseBuffer.write(chunk);
          _streamFlushTimer ??= Timer(
            const Duration(milliseconds: 60),
            () => _flushLiveStreamUi(scroll: true),
          );
        }
        break;
      case CopilotStreamEventType.textReplaced:
        if (event.text != null) {
          _liveResponseBuffer
            ..clear()
            ..write(event.text!);
          _flushLiveStreamUi(scroll: true);
        }
        break;
      case CopilotStreamEventType.statusMessage:
        if (event.text != null && event.text!.trim().isNotEmpty) {
          _runningLabel = event.text!.trim();
          _flushLiveStreamUi(scroll: false);
        }
        break;
    }
  }

  Future<void> _runAnalysis({
    required WorkItemAnalysisPreset preset,
    String? customQuestion,
  }) async {
    if (_running) return;
    final question = customQuestion?.trim();
    if (preset == WorkItemAnalysisPreset.customQuestion &&
        (question == null || question.isEmpty)) {
      return;
    }

    unawaited(CopilotTtsService.instance.stop());

    final isDirectCommand =
        preset == WorkItemAnalysisPreset.initialFind ||
        (preset == WorkItemAnalysisPreset.customQuestion &&
            question != null &&
            question.startsWith('/'));

    final displayPrompt = switch (preset) {
      WorkItemAnalysisPreset.initialFind => '/find -az:wi $_workItemId',
      WorkItemAnalysisPreset.customQuestion => question!,
      _ => preset.label,
    };

    final historySnapshot = List<CopilotChatMessage>.from(_messages);
    final userMsgId = 'msg_${++_msgSeq}';

    final userMsg = CopilotChatMessage(
      id: userMsgId,
      role: CopilotChatRole.user,
      content: displayPrompt,
      timestamp: DateTime.now(),
      preset: preset,
    );

    final token = CopilotCancelToken();
    _elapsedTimer?.cancel();
    _streamFlushTimer?.cancel();
    _streamFlushTimer = null;
    final runStart = DateTime.now();

    // Feedback inmediato (0 ms): limpiar input, mostrar burbuja del usuario y
    // estado activo ANTES de cualquier I/O (Git checkpoint, disco, memoria).
    _liveSteps.clear();
    _liveResponseBuffer.clear();
    _liveResponseText = '';
    _runningLabel = switch (preset) {
      WorkItemAnalysisPreset.initialFind =>
        'Ejecutando /find -az:wi $_workItemId...',
      WorkItemAnalysisPreset.customQuestion =>
        'Consultando a GitHub Copilot...',
      _ => 'Generando "${preset.shortLabel}"...',
    };
    _elapsedNotifier.value = Duration.zero;
    _liveRevision.value++;

    setState(() {
      _messages.add(userMsg);
      _running = true;
      _editingRewoundPrompt = false;
      _runStartedAt = runStart;
      _cancelToken = token;
      if (preset == WorkItemAnalysisPreset.customQuestion) {
        _inputCtrl.clear();
      }
    });
    _elapsedTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || !_running || _runStartedAt == null) {
        _elapsedTimer?.cancel();
        _elapsedTimer = null;
        return;
      }
      _elapsedNotifier.value = DateTime.now().difference(_runStartedAt!);
    });
    _scrollToBottom(animated: true);
    unawaited(_persistConversation());

    // Capturar snapshot Git no invasivo en paralelo con la preparación del
    // contexto, garantizando que concluya ANTES de despachar el prompt a Copilot.
    final Future<CopilotTurnCheckpoint?>? checkpointFuture =
        _config.hasOperationsProject
        ? CopilotCheckpointService.instance
              .captureCheckpoint(
                workingDirectory: _resolveCheckpointWorkingDirectory(),
                workItemId: _workItemId,
                messageId: userMsgId,
              )
              .timeout(const Duration(seconds: 4), onTimeout: () => null)
        : null;
    var checkpointSettled = false;
    Future<void> ensureCheckpointCaptured() async {
      if (checkpointSettled) return;
      checkpointSettled = true;
      if (checkpointFuture == null) return;
      final cp = await checkpointFuture;
      if (!mounted || cp == null) return;
      final idx = _messages.indexWhere((m) => m.id == userMsgId);
      if (idx >= 0) {
        _messages[idx] = _messages[idx].copyWith(checkpoint: cp);
        unawaited(_persistConversation());
      }
    }

    try {
      // Comprobar por `mtime` si algún skill, agente o instrucción cambió en
      // disco. Si cambió, recarga la instantánea y su nueva `assetsSignature`
      // provocará el reinicio automático del daemon ACP para asumir los cambios.
      final freshSnapshot = await _ensureFreshProjectSnapshot(_config);

      final activeAgent = freshSnapshot?.findAgentById(_selectedAgentId);
      final cliAgentName = _resolveCliAgentName(activeAgent);
      final bool useFastNoMcp =
          _fastNoMcpMode && preset != WorkItemAnalysisPreset.initialFind;
      final extraDisabledMcps = _resolveExtraDisabledMcpServers(
        useFastNoMcp: useFastNoMcp,
      );
      final effectiveMcpDiagnostics = _applySessionTempToolsToDiagnostics(
        _mcpDiagnostics,
      );
      final CopilotConfig configWithTempTools = _applySessionTempToolsToConfig(
        _config,
      );
      final CopilotConfig effectiveConfig = useFastNoMcp
          ? configWithTempTools.copyWith(
              enableMcpServers: false,
              reasoningEffort:
                  configWithTempTools.reasoningEffort ==
                      CopilotReasoningEffort.auto
                  ? CopilotReasoningEffort.low
                  : configWithTempTools.reasoningEffort,
            )
          : configWithTempTools;
      final bool canResumeSession =
          _cliSessionId != null &&
          _cliSessionId!.isNotEmpty &&
          preset == WorkItemAnalysisPreset.customQuestion &&
          !isDirectCommand;

      Future<String> buildFullPrompt() async {
        CopilotMemoryRetrieval retrieval = const CopilotMemoryRetrieval();
        if (!isDirectCommand || preset == WorkItemAnalysisPreset.initialFind) {
          retrieval = await CopilotMemoryService.instance.retrieveRelevantContext(
            currentWorkItemId: _workItemId,
            queryText:
                '$_displayTitle ${_detail?.description ?? ''} ${question ?? ''}',
            areaPath: _detail?.summary.areaPath,
            tags: _detail?.summary.tags ?? const <String>[],
            operationsProjectPath: _config.operationsProjectPath,
          );
        }

        final effectiveDisabledToolsMap = _collectEffectiveDisabledToolsMap(
          effectiveConfig,
          effectiveMcpDiagnostics,
        );

        if (preset == WorkItemAnalysisPreset.initialFind) {
          final compactMemory = retrieval.isEmpty
              ? null
              : retrieval.toCompactSlashHint();
          return WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
            '/find -az:wi $_workItemId',
            memorySection: compactMemory,
            databaseEnv: _config.defaultDatabaseEnv,
            prioritizeSirwebMcp: _config.prioritizeSirwebMcp,
            disabledMcpTools: effectiveDisabledToolsMap,
          );
        }
        if (isDirectCommand) {
          return WorkItemCopilotContextBuilder.buildSlashCommandPrompt(
            question!,
            databaseEnv: _config.defaultDatabaseEnv,
            prioritizeSirwebMcp: _config.prioritizeSirwebMcp,
            disabledMcpTools: effectiveDisabledToolsMap,
          );
        }
        final memorySection = retrieval.isEmpty
            ? null
            : retrieval.toPromptSection();
        if (_detail != null) {
          return WorkItemCopilotContextBuilder.buildPrompt(
            preset: preset,
            detail: _detail!,
            pipelines: _pipelines,
            ticketDespliegueId: widget.ticketDespliegueId,
            config: effectiveConfig,
            userQuestion: question,
            history: historySnapshot,
            projectSnapshot: freshSnapshot,
            selectedAgent: activeAgent,
            mcpDiagnostics: useFastNoMcp ? null : effectiveMcpDiagnostics,
            memorySection: memorySection,
          );
        }
        final fallback = _buildFallbackPrompt(
          preset: preset,
          question: question,
          history: historySnapshot,
          projectSnapshot: freshSnapshot,
          selectedAgent: activeAgent,
        );
        return (memorySection != null && memorySection.isNotEmpty)
            ? '$fallback\n\n$memorySection'
            : fallback;
      }

      CopilotPromptResult? result;

      // 1) Intentar primero la sesión persistente ACP (`copilot --acp`) para
      //    evitar el cold-start de autenticación y arranque de servidores MCP
      //    en cada mensaje. En modo "Rápido (sin MCP)" se usa `-p` ligero sin
      //    matar la sesión ACP con MCPs ya calentada.
      final bool tryPersistentAcp =
          !useFastNoMcp && !CopilotCliService.instance.hasCustomTestRunner;

      if (tryPersistentAcp) {
        final acpSpec = _buildAcpLaunchSpec(
          effectiveConfig: effectiveConfig,
          useFastNoMcp: false,
          cliAgentName: cliAgentName,
          extraDisabledMcps: extraDisabledMcps,
          effectiveMcpDiagnostics: effectiveMcpDiagnostics,
          projectSnapshot: freshSnapshot,
        );
        // Si la conversación ACP de este Work Item ya completó al menos un
        // turno en el daemon global con la misma huella y es una pregunta de
        // seguimiento normal, solo enviamos la pregunta porque la sesión viva
        // ya conserva todo el contexto en memoria.
        final acpDaemon = CopilotAcpSession.instance;
        final bool acpHasContext =
            acpDaemon.matchesFingerprint(
              acpSpec,
              conversationKey: _acpConversationKey,
            ) &&
            acpDaemon.completedTurnsFor(_acpConversationKey) > 0 &&
            preset == WorkItemAnalysisPreset.customQuestion &&
            !isDirectCommand;
        final String acpPrompt;
        if (acpHasContext) {
          await ensureCheckpointCaptured();
          acpPrompt = (question ?? '').trim();
        } else {
          final promptFuture = buildFullPrompt();
          await Future.wait<void>([
            promptFuture.then((_) {}),
            ensureCheckpointCaptured(),
          ]);
          acpPrompt = await promptFuture;
        }
        if (token.isCancelled || !mounted) {
          throw const CopilotCliException(
            'Ejecución cancelada por el usuario.',
            isCancelled: true,
          );
        }
        try {
          result = await acpDaemon.sendPrompt(
            prompt: acpPrompt,
            spec: acpSpec,
            conversationKey: _acpConversationKey,
            cancelToken: token,
            onEvent: _handleStreamEvent,
          );
        } on CopilotCliException catch (e) {
          if (e.isCancelled || token.isCancelled) {
            rethrow;
          }
          // Fallback transparente a `copilot -p`: si el daemon sigue vivo solo
          // cerramos esta conversación; si se cayó, el daemon ya limpió su estado.
          await acpDaemon.closeConversation(_acpConversationKey);
          if (mounted) {
            _resetLiveStreamBuffers();
          }
          result = null;
        }
      }

      // 2) Fallback clásico por proceso (`copilot -p`) cuando ACP no aplica
      //    (modo Rápido sin MCP, tests unitarios o error de transporte ACP).
      if (result == null) {
        if (canResumeSession) {
          await ensureCheckpointCaptured();
          if (token.isCancelled || !mounted) {
            throw const CopilotCliException(
              'Ejecución cancelada por el usuario.',
              isCancelled: true,
            );
          }
          try {
            result = await CopilotCliService.instance.runPrompt(
              prompt: (question ?? '').trim(),
              config: effectiveConfig,
              cancelToken: token,
              useOperationsContext: !useFastNoMcp,
              mcpDiagnostics: useFastNoMcp ? null : effectiveMcpDiagnostics,
              resumeSessionId: _cliSessionId,
              agentName: useFastNoMcp ? null : cliAgentName,
              extraDisabledMcpServers: extraDisabledMcps,
              onEvent: _handleStreamEvent,
            );
          } on CopilotCliException catch (e) {
            if ((!e.isSessionError && !e.isTimeout) ||
                e.isCancelled ||
                token.isCancelled) {
              rethrow;
            }
            // La sesión anterior sigue bloqueada (`SessionInUseError`), no pudo
            // cargarse o se quedó colgada en `--resume`: descartamos
            // `_cliSessionId` y reintentamos en una sesión nueva con el contexto
            // completo e historial del diálogo.
            _cliSessionId = null;
            if (mounted) {
              _resetLiveStreamBuffers();
            }
            final fullPrompt = await buildFullPrompt();
            result = await CopilotCliService.instance.runPrompt(
              prompt: fullPrompt,
              config: effectiveConfig,
              cancelToken: token,
              useOperationsContext: !useFastNoMcp,
              mcpDiagnostics: useFastNoMcp ? null : effectiveMcpDiagnostics,
              agentName: useFastNoMcp ? null : cliAgentName,
              extraDisabledMcpServers: extraDisabledMcps,
              onEvent: _handleStreamEvent,
            );
          }
        } else {
          final promptFuture = buildFullPrompt();
          await Future.wait<void>([
            promptFuture.then((_) {}),
            ensureCheckpointCaptured(),
          ]);
          if (token.isCancelled || !mounted) {
            throw const CopilotCliException(
              'Ejecución cancelada por el usuario.',
              isCancelled: true,
            );
          }
          final fullPrompt = await promptFuture;
          result = await CopilotCliService.instance.runPrompt(
            prompt: fullPrompt,
            config: effectiveConfig,
            cancelToken: token,
            useOperationsContext: !useFastNoMcp,
            mcpDiagnostics: useFastNoMcp ? null : effectiveMcpDiagnostics,
            agentName: useFastNoMcp ? null : cliAgentName,
            extraDisabledMcpServers: extraDisabledMcps,
            onEvent: _handleStreamEvent,
          );
        }
      }

      final finalResult = result;
      if (!mounted) return;
      // Si respondió con éxito, marcamos el estado como listo.
      final prevStatus = CopilotConfigService.instance.status.value;
      final readyStatus = CopilotCliStatus(
        installed: true,
        authenticated: true,
        cliPath: _config.effectiveCliPath,
        cliVersion: _status?.cliVersion ?? prevStatus?.cliVersion,
        accountLogin: _status?.accountLogin ?? prevStatus?.accountLogin,
        checkedAt: DateTime.now(),
      );
      CopilotConfigService.instance.setStatus(readyStatus);

      final finalSteps = finalResult.activitySteps.isNotEmpty
          ? finalResult.activitySteps
          : List<CopilotActivityStep>.unmodifiable(_liveSteps);

      final parsedAsk = CopilotAskQuestionParser.parse(finalResult.text);
      final parsedToolEnable = CopilotToolEnableParser.parse(
        parsedAsk.cleanMarkdown,
      );
      final effectiveAskBundle = parsedAsk.bundle ?? finalResult.askQuestion;
      final effectiveDisabledForDetection = _collectEffectiveDisabledToolsMap(
        effectiveConfig,
        effectiveMcpDiagnostics,
      ).map((k, v) => MapEntry(k, v.toSet()));
      final effectiveToolEnableRequest =
          parsedToolEnable.request ??
          CopilotToolEnableParser.detectFromDeniedSteps(
            steps: finalSteps.map(
              (s) => (
                serverName: s.serverName,
                toolName: s.toolName,
                detail: s.detail,
                failed: s.status == CopilotActivityStatus.failed,
              ),
            ),
            disabledToolsByServer: effectiveDisabledForDetection,
          );

      setState(() {
        _status = readyStatus;
        if (finalResult.sessionId != null &&
            finalResult.sessionId!.isNotEmpty) {
          _cliSessionId = finalResult.sessionId;
        }
        if (finalResult.usage != null && finalResult.usage!.hasData) {
          _sessionUsage = _sessionUsage + finalResult.usage!;
        }
        final assistantMsg = CopilotChatMessage(
          id: 'msg_${++_msgSeq}',
          role: CopilotChatRole.assistant,
          content: parsedToolEnable.cleanMarkdown,
          timestamp: DateTime.now(),
          preset: preset,
          durationMs: finalResult.durationMs,
          activitySteps: finalSteps,
          askQuestion: effectiveAskBundle,
          toolEnableRequest: effectiveToolEnableRequest,
        );
        _messages.add(assistantMsg);
        unawaited(
          WindowsNotificationService.instance.show(
            title: 'Copilot finalizó · WI #$_workItemId',
            body: WindowsNotificationService.buildSummaryBody(
              assistantMsg.content,
            ),
          ),
        );
        if (_config.ttsAutoRead && assistantMsg.content.trim().isNotEmpty) {
          unawaited(_speakAssistantAuto(assistantMsg));
        }
      });
      await _persistConversation();
      unawaited(_loadAccountQuota(forceRefresh: true));
    } on CopilotCliException catch (e) {
      if (!mounted) return;
      if (!e.isCancelled && (e.isNotInstalled || e.isAuthError)) {
        final failedStatus = CopilotCliStatus(
          installed: !e.isNotInstalled,
          authenticated: false,
          cliPath: _config.effectiveCliPath,
          cliVersion: _status?.cliVersion,
          accountLogin: _status?.accountLogin,
          errorMessage: e.message,
          checkedAt: DateTime.now(),
        );
        CopilotConfigService.instance.setStatus(failedStatus);
        _status = failedStatus;
      }
      final failedSteps = List<CopilotActivityStep>.unmodifiable(
        _liveSteps.map(
          (s) => s.status == CopilotActivityStatus.running
              ? s.copyWith(status: CopilotActivityStatus.failed)
              : s,
        ),
      );
      setState(() {
        _messages.add(
          CopilotChatMessage(
            id: 'msg_${++_msgSeq}',
            role: CopilotChatRole.assistant,
            content: e.isCancelled
                ? 'Ejecución cancelada por el usuario.'
                : e.message,
            timestamp: DateTime.now(),
            preset: preset,
            durationMs: _runStartedAt != null
                ? DateTime.now().difference(_runStartedAt!).inMilliseconds
                : null,
            isError: !e.isCancelled,
            activitySteps: failedSteps,
          ),
        );
      });
      if (!e.isCancelled) {
        unawaited(
          WindowsNotificationService.instance.show(
            title: 'Copilot finalizó con error · WI #$_workItemId',
            body: WindowsNotificationService.buildSummaryBody(e.message),
          ),
        );
      }
      await _persistConversation();
    } catch (e) {
      if (!mounted) return;
      final failedSteps = List<CopilotActivityStep>.unmodifiable(
        _liveSteps.map(
          (s) => s.status == CopilotActivityStatus.running
              ? s.copyWith(status: CopilotActivityStatus.failed)
              : s,
        ),
      );
      unawaited(
        WindowsNotificationService.instance.show(
          title: 'Copilot finalizó con error · WI #$_workItemId',
          body: WindowsNotificationService.buildSummaryBody(e.toString()),
        ),
      );
      setState(() {
        _messages.add(
          CopilotChatMessage(
            id: 'msg_${++_msgSeq}',
            role: CopilotChatRole.assistant,
            content: 'Error inesperado al consultar GitHub Copilot: $e',
            timestamp: DateTime.now(),
            preset: preset,
            durationMs: _runStartedAt != null
                ? DateTime.now().difference(_runStartedAt!).inMilliseconds
                : null,
            isError: true,
            activitySteps: failedSteps,
          ),
        );
      });
      await _persistConversation();
    } finally {
      _elapsedTimer?.cancel();
      _elapsedTimer = null;
      _streamFlushTimer?.cancel();
      _streamFlushTimer = null;
      if (mounted) {
        _liveSteps.clear();
        _liveResponseBuffer.clear();
        _liveResponseText = '';
        _elapsedNotifier.value = Duration.zero;
        setState(() {
          _running = false;
          _runningLabel = null;
          _runStartedAt = null;
          if (_cancelToken == token) {
            _cancelToken = null;
          }
        });
        _scrollToBottom(animated: true);
        unawaited(_refreshWorkedFiles());
      }
    }
  }

  Future<void> _toggleTtsAutoRead() async {
    final nextValue = !_config.ttsAutoRead;
    if (!nextValue) {
      unawaited(CopilotTtsService.instance.stop());
    }
    final updated = await CopilotConfigService.instance.saveConfig(
      _config.copyWith(ttsAutoRead: nextValue),
    );
    if (!mounted) return;
    setState(() => _config = updated);
    AppToast.info(
      nextValue
          ? 'Voz automática (Resumen IA) activada.'
          : 'Voz automática desactivada.',
    );
  }

  Future<void> _speakAssistantAuto(CopilotChatMessage msg) async {
    await CopilotTtsService.instance.speak(
      messageId: msg.id,
      markdown: msg.content,
      voice: _config.effectiveTtsVoice,
      rate: _config.effectiveTtsRate,
      useAiSummary: true,
      copilotConfig: _config,
    );
    final err = CopilotTtsService.instance.state.value.error;
    if (err != null && err.isNotEmpty && mounted) {
      AppToast.error(err);
    }
  }

  Future<void> _toggleSpeakMessage(CopilotChatMessage msg) async {
    if (msg.content.trim().isEmpty) return;
    await CopilotTtsService.instance.toggleMessage(
      messageId: msg.id,
      markdown: msg.content,
      voice: _config.effectiveTtsVoice,
      rate: _config.effectiveTtsRate,
      useAiSummary: true,
      copilotConfig: _config,
    );
    final err = CopilotTtsService.instance.state.value.error;
    if (err != null && err.isNotEmpty && mounted) {
      AppToast.error(err);
    }
  }

  Future<void> _copyMarkdown(String content, {String? messageId}) async {
    await Clipboard.setData(ClipboardData(text: content));
    if (messageId != null && mounted) {
      _copiedResetTimer?.cancel();
      setState(() => _copiedMessageId = messageId);
      _copiedResetTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && _copiedMessageId == messageId) {
          setState(() => _copiedMessageId = null);
        }
      });
    }
    AppToast.info('Respuesta copiada en formato Markdown.');
  }

  Future<void> _saveLearnedCase(CopilotChatMessage msg) async {
    final text = msg.content.trim();
    if (text.isEmpty || _savingLearningMessageId != null) return;
    setState(() => _savingLearningMessageId = msg.id);
    try {
      final saved = await CopilotMemoryService.instance.saveCase(
        workItemId: _workItemId,
        title: _displayTitle,
        workItemType: _displayType,
        areaPath: _detail?.summary.areaPath,
        tags: _detail?.summary.tags ?? const <String>[],
        summary: text,
        savedBy: _status?.accountLogin,
        operationsProjectPath: _config.operationsProjectPath,
      );

      CopilotMemoryGitSyncResult? gitSync;
      if (_config.hasOperationsProject) {
        gitSync = await CopilotMemoryService.instance.syncMemoryToGit(
          operationsProjectPath: _config.operationsProjectPath,
          workItemId: _workItemId,
          title: _displayTitle,
        );
      }

      if (!mounted) return;
      setState(() {
        _savingLearningMessageId = null;
        _savedLearningMessageId = msg.id;
      });

      if (gitSync != null && gitSync.attempted) {
        if (gitSync.isError) {
          AppToast.warning(gitSync.message);
        } else {
          AppToast.info(gitSync.message);
        }
      } else {
        AppToast.info(
          'Aprendizaje guardado para WI #$_workItemId (${saved.relativePath ?? '.copilot-memory'}).',
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingLearningMessageId = null);
      AppToast.error('No se pudo guardar el aprendizaje: $e');
    }
  }

  Future<void> _enableToolsTemporarily(CopilotChatMessage message) async {
    final req = message.toolEnableRequest;
    if (req == null || !req.isValid || _running) return;

    final updatedReq = req.copyWith(
      resolved: true,
      resolutionLabel:
          'Habilitadas temporalmente en este chat (${req.serverKey}): ${req.tools.join(', ')}',
    );
    final idx = _messages.indexWhere((m) => m.id == message.id);
    setState(() {
      final bucket = _sessionTempEnabledTools.putIfAbsent(
        req.serverKey,
        () => <String>{},
      );
      bucket.addAll(req.tools);
      if (idx >= 0) {
        _messages[idx] = _messages[idx].copyWith(toolEnableRequest: updatedReq);
      }
    });
    await _persistConversation();
    AppToast.info(
      'Herramienta(s) habilitada(s) solo para este chat: ${req.tools.join(', ')}.',
    );
    await _runAnalysis(
      preset: WorkItemAnalysisPreset.customQuestion,
      customQuestion:
          'Ya habilité temporalmente para este chat en ${req.serverKey}: '
          '${req.tools.join(', ')}. Continúa con el paso pendiente.',
    );
  }

  Future<void> _enableToolsPermanently(CopilotChatMessage message) async {
    final req = message.toolEnableRequest;
    if (req == null || !req.isValid || _running) return;

    String normKey(String raw) =>
        raw.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');

    final toolsLower = req.tools.map((t) => t.trim().toLowerCase()).toSet();
    final serverNorm = normKey(req.serverKey);
    final matchingServer = _mcpDiagnostics?.servers.where(
      (s) =>
          normKey(s.serverKey) == serverNorm ||
          (s.requiredId != null &&
              normKey(s.requiredId!.canonicalKey) == serverNorm),
    );
    final keysToClean = <String>{
      serverNorm,
      if (matchingServer != null && matchingServer.isNotEmpty) ...{
        normKey(matchingServer.first.serverKey),
        if (matchingServer.first.requiredId != null)
          normKey(matchingServer.first.requiredId!.canonicalKey),
      },
    };

    final nextDisabled = <String, List<String>>{};
    for (final entry in _config.disabledMcpTools.entries) {
      if (!keysToClean.contains(normKey(entry.key))) {
        nextDisabled[entry.key] = List<String>.from(entry.value);
        continue;
      }
      final remaining = entry.value
          .where((t) => !toolsLower.contains(t.trim().toLowerCase()))
          .toList(growable: false);
      if (remaining.isNotEmpty) {
        nextDisabled[entry.key] = remaining;
      }
    }

    final updatedConfig = _config.copyWith(disabledMcpTools: nextDisabled);
    await CopilotConfigService.instance.saveConfig(updatedConfig);
    if (!mounted) return;

    final updatedDiag = _mcpDiagnostics == null
        ? null
        : McpDiagnosticsSnapshot(
            servers: _mcpDiagnostics!.servers
                .map((srv) {
                  final srvKeys = <String>{
                    normKey(srv.serverKey),
                    if (srv.requiredId != null)
                      normKey(srv.requiredId!.canonicalKey),
                  };
                  if (srvKeys.intersection(keysToClean).isEmpty ||
                      srv.disabledTools.isEmpty) {
                    return srv;
                  }
                  return srv.copyWith(
                    disabledTools: srv.disabledTools
                        .where(
                          (t) => !toolsLower.contains(t.trim().toLowerCase()),
                        )
                        .toSet(),
                  );
                })
                .toList(growable: false),
            checkedFiles: _mcpDiagnostics!.checkedFiles,
            checkedAt: _mcpDiagnostics!.checkedAt,
          );
    if (updatedDiag != null) {
      CopilotConfigService.instance.setMcpDiagnostics(
        updatedDiag,
        projectPath: updatedConfig.operationsProjectPath,
      );
    }

    final updatedReq = req.copyWith(
      resolved: true,
      resolutionLabel:
          'Habilitadas permanentemente (${req.serverKey}): ${req.tools.join(', ')}',
    );
    final idx = _messages.indexWhere((m) => m.id == message.id);
    setState(() {
      _config = updatedConfig;
      _mcpDiagnostics = updatedDiag;
      if (idx >= 0) {
        _messages[idx] = _messages[idx].copyWith(toolEnableRequest: updatedReq);
      }
    });
    await _persistConversation();
    AppToast.info(
      'Herramienta(s) habilitada(s) permanentemente: ${req.tools.join(', ')}.',
    );
    await _runAnalysis(
      preset: WorkItemAnalysisPreset.customQuestion,
      customQuestion:
          'Ya habilité permanentemente en ${req.serverKey}: '
          '${req.tools.join(', ')}. Continúa con el paso pendiente.',
    );
  }

  Future<void> _dismissToolEnableRequest(CopilotChatMessage message) async {
    final req = message.toolEnableRequest;
    if (req == null || _running) return;
    final updatedReq = req.copyWith(
      resolved: true,
      resolutionLabel: 'Se mantuvieron deshabilitadas: ${req.tools.join(', ')}',
    );
    final idx = _messages.indexWhere((m) => m.id == message.id);
    if (idx >= 0) {
      setState(() {
        _messages[idx] = _messages[idx].copyWith(toolEnableRequest: updatedReq);
      });
    }
    await _persistConversation();
  }

  Future<void> _submitAskQuestionAnswers(
    CopilotChatMessage message,
    Map<String, CopilotAskQuestionAnswer> answers,
  ) async {
    final bundle = message.askQuestion;
    if (bundle == null || _running) return;
    final updatedBundle = bundle.copyWith(
      answers: Map<String, CopilotAskQuestionAnswer>.unmodifiable(answers),
      isAnswered: true,
      isSkipped: false,
      answeredAt: DateTime.now(),
    );
    final idx = _messages.indexWhere((m) => m.id == message.id);
    if (idx >= 0) {
      setState(() {
        _messages[idx] = _messages[idx].copyWith(askQuestion: updatedBundle);
      });
      await _persistConversation();
    }
    final formattedReply = updatedBundle.formatUserReply(answers);
    if (formattedReply.trim().isNotEmpty) {
      await _runAnalysis(
        preset: WorkItemAnalysisPreset.customQuestion,
        customQuestion: formattedReply,
      );
    }
  }

  Future<void> _skipAskQuestion(CopilotChatMessage message) async {
    final bundle = message.askQuestion;
    if (bundle == null || _running) return;
    final idx = _messages.indexWhere((m) => m.id == message.id);
    if (idx >= 0) {
      setState(() {
        _messages[idx] = _messages[idx].copyWith(
          askQuestion: bundle.copyWith(
            isSkipped: true,
            answeredAt: DateTime.now(),
          ),
        );
      });
      await _persistConversation();
      _inputFocusNode.requestFocus();
    }
  }

  void _retryPreviousUserMessage(CopilotChatMessage errorMsg) {
    if (_running) return;
    final idx = _messages.indexWhere((m) => m.id == errorMsg.id);
    if (idx <= 0) return;
    for (var i = idx - 1; i >= 0; i--) {
      final candidate = _messages[i];
      if (candidate.role == CopilotChatRole.user) {
        final preset =
            candidate.preset ?? WorkItemAnalysisPreset.customQuestion;
        _runAnalysis(
          preset: preset,
          customQuestion: preset == WorkItemAnalysisPreset.customQuestion
              ? candidate.content
              : null,
        );
        return;
      }
    }
  }

  static String _formatMessageTime(DateTime dt) {
    final local = dt.toLocal();
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    _ensureInitialGeometry(screen);

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final double width = _minimized ? FloatingWindowSlots.barW : (_winW ?? 900);
    final double height = _minimized
        ? FloatingWindowSlots.barH
        : (_winH ?? 680);
    final (double left, double top) = _minimized
        ? FloatingWindowSlots.offsetFor(_slot ?? 0, screen)
        : (_position.dx, _position.dy);

    if (_minimized) {
      return Stack(
        children: [
          AnimatedPositioned(
            duration: _anim,
            curve: Curves.easeOutCubic,
            left: left,
            top: top,
            width: width,
            height: height,
            child: Material(
              color: Colors.transparent,
              child: MinimizedWindowCard(
                title: 'Copilot · #$_workItemId $_displayTitle',
                icon: Icons.auto_awesome_rounded,
                accentColor: cs.primary,
                badge: 'Copilot',
                onRestore: _toggleMinimize,
                onClose: widget.onClose,
              ),
            ),
          ),
        ],
      );
    }

    return TourHost(
      scope: TourScope.copilotWorkItem,
      welcomeStep: TourCatalog.welcomeCopilotWorkItem,
      onBeforeStart: _handleTourBeforeStart,
      keysProvider: _buildTourKeys,
      builder: (showcaseCtx, startTour) {
        _startWindowTour = startTour;
        return Stack(
          children: [
            AnimatedPositioned(
              duration: _anim,
              curve: Curves.easeOutCubic,
              left: left,
              top: top,
              width: width,
              height: height,
              child: Material(
                color: Colors.transparent,
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: cs.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(
                        alpha: isDark ? 0.65 : 0.8,
                      ),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.55 : 0.22,
                        ),
                        blurRadius: 26,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Stack(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildTitleBar(screen),
                          if (!_minimized) ...[
                            GuidedShowcase(
                              showcaseKey: _tourContextBarKey,
                              step: TourCatalog.copilotContextBar,
                              child: _buildContextBar(cs, isDark),
                            ),
                            GuidedShowcase(
                              showcaseKey: _tourQuickActionsKey,
                              step: TourCatalog.copilotQuickActions,
                              child: _buildQuickActionsBar(cs, isDark),
                            ),
                            Expanded(
                              child: GuidedShowcase(
                                showcaseKey: _tourConversationKey,
                                step: TourCatalog.copilotConversation,
                                child: _buildConversationArea(cs, isDark),
                              ),
                            ),
                            _buildWorkedFilesTray(cs, isDark),
                            _buildActiveTtsBanner(cs, isDark),
                            GuidedShowcase(
                              showcaseKey: _tourInputBarKey,
                              step: TourCatalog.copilotInputBar,
                              child: _buildInputBar(cs, isDark),
                            ),
                          ],
                        ],
                      ),
                      if (!_minimized && !_maximized)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.resizeDownRight,
                            child: GestureDetector(
                              onPanUpdate: (d) {
                                setState(() {
                                  _anim = Duration.zero;
                                  _winW = ((_winW ?? 900) + d.delta.dx).clamp(
                                    _minW,
                                    screen.width - _position.dx - 8,
                                  );
                                  _winH = ((_winH ?? 680) + d.delta.dy).clamp(
                                    _minH,
                                    screen.height - _position.dy - 8,
                                  );
                                });
                              },
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: Icon(
                                  Icons.drag_handle_rounded,
                                  size: 14,
                                  color: cs.outlineVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTitleBar(Size screen) {
    return GestureDetector(
      onPanUpdate: _minimized || _maximized
          ? null
          : (d) {
              setState(() {
                _anim = Duration.zero;
                _position = Offset(
                  (_position.dx + d.delta.dx).clamp(0.0, screen.width - 140),
                  (_position.dy + d.delta.dy).clamp(0.0, screen.height - 60),
                );
              });
            },
      onDoubleTap: () => _toggleMaximize(screen),
      child: SizedBox(
        height: 44,
        child: ConstellationHeader(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Icon(
                  Icons.auto_awesome_rounded,
                  color: Colors.white,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Copilot · $_displayType #$_workItemId — $_displayTitle',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                GuidedShowcase(
                  showcaseKey: _tourHeaderControlsKey,
                  step: TourCatalog.copilotHeaderControls,
                  targetPadding: const EdgeInsets.all(2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildHeaderTtsToggle(),
                      TourHelpButton(
                        onPressed: () => _startWindowTour?.call(),
                        style: TourHelpButtonStyle.headerAdaptive,
                        tooltip: 'Ayuda guiada del Chat de Copilot',
                      ),
                      IconButton(
                        tooltip: 'Configurar GitHub Copilot',
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        onPressed: _openConfig,
                        icon: const Icon(
                          Icons.settings_outlined,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: _minimized ? 'Restaurar' : 'Minimizar',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  onPressed: _toggleMinimize,
                  icon: Icon(
                    _minimized
                        ? Icons.open_in_full_rounded
                        : Icons.minimize_rounded,
                    color: Colors.white,
                  ),
                ),
                IconButton(
                  tooltip: _maximized ? 'Restaurar tamaño' : 'Maximizar',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _toggleMaximize(screen),
                  icon: Icon(
                    _maximized
                        ? Icons.filter_none_rounded
                        : Icons.crop_square_rounded,
                    color: Colors.white,
                  ),
                ),
                IconButton(
                  tooltip: 'Cerrar',
                  iconSize: 17,
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close_rounded, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderTtsToggle() {
    return ValueListenableBuilder<CopilotTtsState>(
      valueListenable: CopilotTtsService.instance.state,
      builder: (_, ttsState, _) {
        final isOn = _config.ttsAutoRead;
        final isBusy = ttsState.isBusy;
        final isPreparing =
            ttsState.status == CopilotTtsStatus.summarizing ||
            ttsState.status == CopilotTtsStatus.loading;
        final isSpeaking = ttsState.status == CopilotTtsStatus.speaking;

        final tooltip = isSpeaking
            ? 'Leyendo resumen IA · Clic para apagar voz automática'
            : isPreparing
            ? 'Preparando resumen hablado IA · Clic para apagar voz automática'
            : isOn
            ? 'Voz automática (Resumen IA): ACTIVADA · Clic para apagar'
            : 'Voz automática (Resumen IA): APAGADA · Clic para activar';

        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Tooltip(
            message: tooltip,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: const ValueKey('work_item_copilot_tts_auto_toggle'),
                onTap: _toggleTtsAutoRead,
                borderRadius: BorderRadius.circular(999),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isBusy
                        ? Colors.white.withValues(alpha: 0.24)
                        : isOn
                        ? Colors.white.withValues(alpha: 0.16)
                        : Colors.white.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: isBusy
                          ? const Color(0xFF4ADE80).withValues(alpha: 0.9)
                          : isOn
                          ? Colors.white.withValues(alpha: 0.34)
                          : Colors.white.withValues(alpha: 0.16),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isPreparing)
                        const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Colors.white,
                          ),
                        )
                      else
                        Icon(
                          isSpeaking
                              ? Icons.graphic_eq_rounded
                              : isOn
                              ? Icons.volume_up_rounded
                              : Icons.volume_off_rounded,
                          size: 14.5,
                          color: isOn || isBusy
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.62),
                        ),
                      const SizedBox(width: 5),
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isBusy
                              ? const Color(0xFF4ADE80)
                              : isOn
                              ? const Color(0xFF86EFAC)
                              : Colors.white.withValues(alpha: 0.30),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildWorkedFilesTray(ColorScheme cs, bool isDark) {
    if (_workedFiles.isEmpty) return const SizedBox.shrink();

    final createdCount = _workedFiles
        .where((f) => f.kind == CopilotWorkedFileKind.created)
        .length;
    final modifiedCount = _workedFiles
        .where((f) => f.kind == CopilotWorkedFileKind.modified)
        .length;
    final deletedCount = _workedFiles
        .where((f) => f.kind == CopilotWorkedFileKind.deleted)
        .length;

    Color badgeColor(CopilotWorkedFileKind kind) => switch (kind) {
      CopilotWorkedFileKind.created => const Color(0xFF16A34A),
      CopilotWorkedFileKind.modified => cs.primary,
      CopilotWorkedFileKind.deleted => cs.error,
      CopilotWorkedFileKind.referenced => cs.onSurfaceVariant,
    };

    String badgeLabel(CopilotWorkedFileKind kind) => switch (kind) {
      CopilotWorkedFileKind.created => 'Nuevo',
      CopilotWorkedFileKind.modified => 'Modificado',
      CopilotWorkedFileKind.deleted => 'Eliminado',
      CopilotWorkedFileKind.referenced => 'Referenciado',
    };

    IconData fileIcon(CopilotWorkedFile file) {
      final lower = file.fileName.toLowerCase();
      if (lower.endsWith('.sql') ||
          lower.endsWith('.pls') ||
          lower.endsWith('.pkb') ||
          lower.endsWith('.pks')) {
        return Icons.storage_rounded;
      }
      if (file.isScript) return Icons.code_rounded;
      if (lower.endsWith('.md') || lower.endsWith('.markdown')) {
        return Icons.article_outlined;
      }
      return Icons.insert_drive_file_outlined;
    }

    return Container(
      key: const ValueKey('work_item_copilot_worked_files_tray'),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHigh.withValues(alpha: 0.72)
            : cs.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.45)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('work_item_copilot_worked_files_header'),
            onTap: () =>
                setState(() => _workedFilesExpanded = !_workedFilesExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_copy_outlined,
                    size: 14.5,
                    color: cs.primary,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    'Archivos trabajados (${_workedFiles.length})',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (createdCount > 0)
                    _buildWorkedCountPill(
                      '+$createdCount nuevo${createdCount == 1 ? '' : 's'}',
                      const Color(0xFF16A34A),
                      isDark,
                    ),
                  if (modifiedCount > 0) ...[
                    const SizedBox(width: 5),
                    _buildWorkedCountPill(
                      '~$modifiedCount mod.',
                      cs.primary,
                      isDark,
                    ),
                  ],
                  if (deletedCount > 0) ...[
                    const SizedBox(width: 5),
                    _buildWorkedCountPill(
                      '-$deletedCount elim.',
                      cs.error,
                      isDark,
                    ),
                  ],
                  const Spacer(),
                  if (_loadingWorkedFiles)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: cs.primary,
                        ),
                      ),
                    )
                  else
                    Tooltip(
                      message: 'Actualizar lista de archivos trabajados',
                      child: InkWell(
                        onTap: _refreshWorkedFiles,
                        borderRadius: BorderRadius.circular(999),
                        child: Padding(
                          padding: const EdgeInsets.all(3),
                          child: Icon(
                            Icons.refresh_rounded,
                            size: 14,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  const SizedBox(width: 4),
                  Icon(
                    _workedFilesExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_up_rounded,
                    size: 17,
                    color: cs.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_workedFilesExpanded) ...[
            Divider(
              height: 1,
              color: cs.outlineVariant.withValues(alpha: 0.35),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 165),
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: _workedFiles.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  indent: 36,
                  endIndent: 12,
                  color: cs.outlineVariant.withValues(alpha: 0.22),
                ),
                itemBuilder: (_, idx) {
                  final file = _workedFiles[idx];
                  final color = badgeColor(file.kind);
                  return InkWell(
                    key: ValueKey('work_item_copilot_worked_file_$idx'),
                    onTap: file.canPreview
                        ? () => _openWorkedFileViewer(file)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      child: Row(
                        children: [
                          Icon(fileIcon(file), size: 15, color: color),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        file.fileName,
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurface,
                                          decoration:
                                              file.kind ==
                                                  CopilotWorkedFileKind.deleted
                                              ? TextDecoration.lineThrough
                                              : null,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5.5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: color.withValues(
                                          alpha: isDark ? 0.20 : 0.12,
                                        ),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        badgeLabel(file.kind),
                                        style: TextStyle(
                                          fontSize: 9.8,
                                          fontWeight: FontWeight.w700,
                                          color: color,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (file.relativePath != file.fileName)
                                  Text(
                                    file.relativePath,
                                    style: TextStyle(
                                      fontSize: 10.4,
                                      fontFamily: 'Consolas',
                                      color: cs.onSurfaceVariant.withValues(
                                        alpha: 0.85,
                                      ),
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (file.canPreview)
                            Tooltip(
                              message: 'Abrir en visor integrado',
                              child: InkWell(
                                key: ValueKey(
                                  'work_item_copilot_worked_file_view_$idx',
                                ),
                                onTap: () => _openWorkedFileViewer(file),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.visibility_outlined,
                                        size: 13.5,
                                        color: cs.primary,
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        'Ver',
                                        style: TextStyle(
                                          fontSize: 10.8,
                                          fontWeight: FontWeight.w600,
                                          color: cs.primary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          Tooltip(
                            message: 'Mostrar en el Explorador',
                            child: InkWell(
                              onTap: () => _revealWorkedFileInExplorer(file),
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.folder_open_rounded,
                                  size: 14,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                          Tooltip(
                            message: 'Copiar ruta del archivo',
                            child: InkWell(
                              onTap: () async {
                                await Clipboard.setData(
                                  ClipboardData(text: file.absolutePath),
                                );
                                AppToast.info('Ruta copiada al portapapeles.');
                              },
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.copy_rounded,
                                  size: 13.5,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildWorkedCountPill(String text, Color color, bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.22 : 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildActiveTtsBanner(ColorScheme cs, bool isDark) {
    return ValueListenableBuilder<CopilotTtsState>(
      valueListenable: CopilotTtsService.instance.state,
      builder: (_, ttsState, _) {
        if (!ttsState.isBusy) return const SizedBox.shrink();

        final isSummarizing = ttsState.status == CopilotTtsStatus.summarizing;
        final isLoading = ttsState.status == CopilotTtsStatus.loading;
        final isPreparing = isSummarizing || isLoading;
        final statusLabel = isSummarizing
            ? 'Generando resumen hablado IA…'
            : isLoading
            ? 'Sintetizando voz neuronal…'
            : 'Leyendo resumen IA…';

        return Container(
          key: const ValueKey('work_item_copilot_tts_live_banner'),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: cs.primaryContainer.withValues(alpha: isDark ? 0.35 : 0.45),
            border: Border(
              top: BorderSide(
                color: cs.primary.withValues(alpha: isDark ? 0.30 : 0.22),
              ),
            ),
          ),
          child: Row(
            children: [
              if (isPreparing)
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: cs.primary,
                  ),
                )
              else
                Icon(Icons.graphic_eq_rounded, size: 15, color: cs.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  statusLabel,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                key: const ValueKey('work_item_copilot_tts_live_stop'),
                onPressed: () => unawaited(CopilotTtsService.instance.stop()),
                style: TextButton.styleFrom(
                  foregroundColor: cs.primary,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                icon: const Icon(Icons.stop_circle_outlined, size: 14),
                label: const Text('Detener'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildContextBar(ColorScheme cs, bool isDark) {
    final badge = _detail != null
        ? WorkItemCopilotContextBuilder.buildContextSummaryBadge(
            detail: _detail!,
            pipelines: _pipelines,
            config: _config,
          )
        : (_loadingDetail
              ? 'Cargando WI #$_workItemId…'
              : 'WI #$_workItemId · MCP');
    final statusReady = _status?.isReady == true;
    final statusColor = statusReady
        ? const Color(0xFF16A34A)
        : (_status?.installed == false ? cs.error : const Color(0xFFD97706));
    final allAgents = _projectSnapshot?.allAgents ?? const <OperationsAsset>[];
    final effectiveAgentValue = allAgents.any((a) => a.id == _selectedAgentId)
        ? _selectedAgentId
        : '';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerLow
            : cs.surfaceContainerLowest.withValues(alpha: 0.96),
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Tooltip(
            message: badge,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: statusColor.withValues(alpha: 0.35),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6.5,
                    height: 6.5,
                    decoration: BoxDecoration(
                      color: statusColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _status?.shortLabel ?? 'Sin verificar',
                    style: TextStyle(
                      fontSize: 10.6,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.8,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Container(
                      width: 1,
                      height: 13,
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                  McpStatusIndicatorsRow(
                    snapshot: _mcpDiagnostics,
                    loading: _loadingMcp,
                    onTapConfigure: () => _openConfig(initialTabIndex: 1),
                  ),
                  const SizedBox(width: 8),
                  if (allAgents.isNotEmpty) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerHighest.withValues(
                          alpha: isDark ? 0.45 : 0.65,
                        ),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.hub_rounded,
                            size: 12.5,
                            color: cs.primary,
                          ),
                          const SizedBox(width: 4),
                          DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              key: const ValueKey(
                                'work_item_copilot_agent_dropdown',
                              ),
                              value: effectiveAgentValue,
                              isDense: true,
                              style: TextStyle(
                                fontSize: 10.8,
                                fontWeight: FontWeight.w600,
                                color: cs.onSurface,
                              ),
                              items: [
                                DropdownMenuItem<String>(
                                  value: '',
                                  child: Text(
                                    _projectSnapshot?.orchestrator != null
                                        ? 'Orquestador: ${_projectSnapshot!.orchestrator!.name}'
                                        : 'Sin agente',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                for (final a in allAgents)
                                  DropdownMenuItem<String>(
                                    value: a.id,
                                    child: Text(
                                      '${a.kind.label}: ${a.name}',
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: _running
                                  ? null
                                  : (v) {
                                      if (v != null) {
                                        setState(() => _selectedAgentId = v);
                                      }
                                    },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 3),
                    Tooltip(
                      message:
                          'Recargar agentes, instrucciones y skills desde disco',
                      child: InkWell(
                        key: const ValueKey(
                          'work_item_copilot_reload_project_btn',
                        ),
                        onTap: (_running || _loadingMcp)
                            ? null
                            : () async {
                                await _refreshOperationsAndMcps(
                                  _config,
                                  force: true,
                                  resetAcpOnForce: true,
                                );
                                if (mounted) {
                                  unawaited(_warmUpAcpSessionInBackground());
                                  final snap = _projectSnapshot;
                                  AppToast.info(
                                    snap != null && snap.exists
                                        ? 'Proyecto recargado y sesión Copilot reiniciada (${snap.allAgents.length} agente(s), ${snap.skills.length} skill(s)).'
                                        : 'Contexto de proyecto, MCPs y sesión Copilot actualizados.',
                                  );
                                }
                              },
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            Icons.refresh_rounded,
                            size: 14,
                            color: (_running || _loadingMcp)
                                ? cs.onSurfaceVariant.withValues(alpha: 0.4)
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ] else
                    InkWell(
                      onTap: () => _openConfig(initialTabIndex: 1),
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        child: Text(
                          _config.hasOperationsProject
                              ? 'Sin agentes .agent.md'
                              : 'Configurar MCPs / Agentes',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.6,
                            color: cs.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          if (_workedFiles.isNotEmpty) ...[
            Tooltip(
              message: _workedFilesExpanded
                  ? 'Ocultar lista de archivos trabajados'
                  : 'Ver lista de archivos y scripts trabajados (${_workedFiles.length})',
              child: InkWell(
                key: const ValueKey('work_item_copilot_worked_files_chip'),
                onTap: () => setState(
                  () => _workedFilesExpanded = !_workedFilesExpanded,
                ),
                borderRadius: BorderRadius.circular(999),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _workedFilesExpanded
                        ? cs.primary.withValues(alpha: isDark ? 0.22 : 0.14)
                        : cs.surfaceContainerHighest.withValues(
                            alpha: isDark ? 0.55 : 0.85,
                          ),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: _workedFilesExpanded
                          ? cs.primary.withValues(alpha: 0.5)
                          : cs.outlineVariant.withValues(alpha: 0.55),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.description_outlined,
                        size: 12.5,
                        color: _workedFilesExpanded
                            ? cs.primary
                            : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${_workedFiles.length} archivo${_workedFiles.length == 1 ? '' : 's'}',
                        style: TextStyle(
                          fontSize: 10.6,
                          fontWeight: FontWeight.w600,
                          color: _workedFilesExpanded
                              ? cs.primary
                              : cs.onSurface,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          CopilotQuotaIndicator(
            quota: _accountQuota,
            sessionUsage: _sessionUsage,
            loading: _loadingQuota,
            onRefresh: () => _loadAccountQuota(forceRefresh: true),
          ),
          if (_messages.isNotEmpty) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: 'Eliminar conversación',
              child: TextButton.icon(
                key: const ValueKey('work_item_copilot_delete_conv_btn'),
                onPressed: _running ? null : _confirmAndDeleteConversation,
                style: TextButton.styleFrom(
                  foregroundColor: cs.error,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 3,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.delete_outline_rounded, size: 14),
                label: const Text(
                  'Limpiar',
                  style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildModelChipPicker(ColorScheme cs, bool isDark, String modelLabel) {
    final currentId = _config.model.trim().isEmpty ? 'default' : _config.model;
    final models = _availableModels;

    String chipLabel() {
      if (currentId == 'default') return 'predeterminado';
      for (final m in models) {
        if (m.id == currentId) return m.displayLabel;
      }
      return modelLabel;
    }

    final menuItems = <Widget>[
      MenuItemButton(
        leadingIcon: Icon(
          currentId == 'default'
              ? Icons.radio_button_checked_rounded
              : Icons.radio_button_unchecked_rounded,
          size: 15,
          color: currentId == 'default' ? cs.primary : cs.onSurfaceVariant,
        ),
        onPressed: _running ? null : () => _selectModel('default'),
        child: const Text(
          'Predeterminado de la cuenta',
          style: TextStyle(fontSize: 12.5),
        ),
      ),
      if (models.isNotEmpty)
        for (final m in models)
          MenuItemButton(
            leadingIcon: Icon(
              currentId == m.id
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 15,
              color: currentId == m.id ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: _running ? null : () => _selectModel(m.id),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  m.displayLabel,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (m.subtitle.isNotEmpty)
                  Text(
                    m.subtitle,
                    style: TextStyle(
                      fontSize: 10.8,
                      color: cs.onSurfaceVariant,
                    ),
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
              currentId == m
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 15,
              color: currentId == m ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: _running ? null : () => _selectModel(m),
            child: Text(m, style: const TextStyle(fontSize: 12.5)),
          ),
      const Divider(height: 1),
      MenuItemButton(
        leadingIcon: _loadingModels
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              )
            : const Icon(Icons.refresh_rounded, size: 15),
        onPressed: _loadingModels
            ? null
            : () => _loadAvailableModels(force: true),
        child: Text(
          _loadingModels
              ? 'Consultando modelos de tu cuenta...'
              : 'Actualizar modelos de mi cuenta',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    ];

    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(380, 340)),
      ),
      menuChildren: menuItems,
      builder: (context, controller, child) {
        return Tooltip(
          message: 'Cambiar modelo de GitHub Copilot',
          child: InkWell(
            key: const ValueKey('work_item_copilot_model_picker'),
            onTap: _running
                ? null
                : () {
                    if (controller.isOpen) {
                      controller.close();
                    } else {
                      if (_availableModels.isEmpty && !_loadingModels) {
                        _loadAvailableModels();
                      }
                      controller.open();
                    }
                  },
            borderRadius: BorderRadius.circular(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: cs.primaryContainer.withValues(
                  alpha: isDark ? 0.45 : 0.7,
                ),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Modelo: ${chipLabel()}',
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: cs.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 2),
                  if (_loadingModels)
                    SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: cs.onPrimaryContainer,
                      ),
                    )
                  else
                    Icon(
                      controller.isOpen
                          ? Icons.arrow_drop_up_rounded
                          : Icons.arrow_drop_down_rounded,
                      size: 14,
                      color: cs.onPrimaryContainer,
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildQuickActionsBar(ColorScheme cs, bool isDark) {
    // En estado vacío las acciones se presentan como tarjetas profesionales
    // en el centro de bienvenida, evitando duplicar controles arriba.
    if (_messages.isEmpty && !_running) {
      return const SizedBox.shrink();
    }

    final pillStyle = OutlinedButton.styleFrom(
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 11.2, fontWeight: FontWeight.w600),
      side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.55)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(
          bottom: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.28)),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            AnimatedOpacity(
              duration: const Duration(milliseconds: 180),
              opacity: _running ? 0.5 : 1.0,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton.icon(
                    key: const ValueKey('work_item_copilot_find_btn'),
                    style: pillStyle,
                    onPressed: _running
                        ? null
                        : () => _runAnalysis(
                            preset: WorkItemAnalysisPreset.initialFind,
                          ),
                    icon: Icon(
                      Icons.search_rounded,
                      size: 13.5,
                      color: cs.primary,
                    ),
                    label: Text('/find -az:wi $_workItemId'),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    style: pillStyle,
                    onPressed: _running
                        ? null
                        : () => _runAnalysis(
                            preset: WorkItemAnalysisPreset.summaryAndRisks,
                          ),
                    icon: Icon(
                      Icons.summarize_outlined,
                      size: 13.5,
                      color: cs.primary,
                    ),
                    label: const Text('Resumen y riesgos'),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton.icon(
                    style: pillStyle,
                    onPressed: _running
                        ? null
                        : () => _runAnalysis(
                            preset: WorkItemAnalysisPreset.qaProdChecklist,
                          ),
                    icon: Icon(
                      Icons.fact_check_outlined,
                      size: 13.5,
                      color: cs.primary,
                    ),
                    label: const Text('Checklist QA/Prod'),
                  ),
                ],
              ),
            ),
            if (_running) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _cancelActiveRun,
                style: OutlinedButton.styleFrom(
                  foregroundColor: cs.error,
                  side: BorderSide(color: cs.error.withValues(alpha: 0.5)),
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  textStyle: const TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w600,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                icon: const Icon(Icons.stop_circle_outlined, size: 13.5),
                label: const Text('Cancelar'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildWelcomeActionCard({
    Key? key,
    required ColorScheme cs,
    required bool isDark,
    required IconData icon,
    required Color accent,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.65),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: isDark ? 0.2 : 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 17, color: accent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.32,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildConversationArea(ColorScheme cs, bool isDark) {
    if (_loadingConversation) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2.2),
            ),
            const SizedBox(height: 10),
            Text(
              'Cargando historial de conversación…',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      );
    }

    if (_status != null && !_status!.installed && _messages.isEmpty) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: cs.errorContainer.withValues(
                      alpha: isDark ? 0.35 : 0.65,
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.link_off_rounded,
                    size: 28,
                    color: cs.error,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Enlaza tu cuenta de GitHub Copilot Empresarial',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Aún no se detecta GitHub Copilot CLI en este equipo. '
                  'Abre la configuración para instalarlo, iniciar sesión con tu cuenta empresarial y probar la conexión.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 18),
                FilledButton.icon(
                  onPressed: _openConfig,
                  icon: const Icon(Icons.settings_rounded, size: 17),
                  label: const Text('Configurar GitHub Copilot'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_messages.isEmpty && !_running) {
      final activeAgent = _projectSnapshot?.findAgentById(_selectedAgentId);
      return LayoutBuilder(
        builder: (context, constraints) {
          final twoCols = constraints.maxWidth >= 540;
          final cardWidth = twoCols
              ? ((constraints.maxWidth.clamp(0, 680) - 48 - 10) / 2)
              : (constraints.maxWidth - 48).clamp(220.0, 680.0);

          return SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const SizedBox(height: 6),
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            cs.primary.withValues(alpha: isDark ? 0.30 : 0.16),
                            cs.tertiary.withValues(alpha: isDark ? 0.25 : 0.14),
                          ],
                        ),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: cs.primary.withValues(alpha: 0.28),
                        ),
                      ),
                      child: Icon(
                        Icons.auto_awesome_rounded,
                        size: 25,
                        color: cs.primary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      alignment: WrapAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest.withValues(
                              alpha: isDark ? 0.55 : 0.85,
                            ),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '$_displayType · #$_workItemId',
                            style: TextStyle(
                              fontSize: 10.6,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (activeAgent != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer.withValues(
                                alpha: isDark ? 0.4 : 0.65,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.hub_rounded,
                                  size: 11.5,
                                  color: cs.primary,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  activeAgent.name,
                                  style: TextStyle(
                                    fontSize: 10.6,
                                    fontWeight: FontWeight.w600,
                                    color: cs.onPrimaryContainer,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _displayTitle != 'Work Item #$_workItemId'
                          ? _displayTitle
                          : 'Listo para analizar el Work Item #$_workItemId',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: cs.onSurface,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Elige una acción rápida o escribe tu consulta abajo. Copilot puede hacerte preguntas interactivas si necesita confirmación.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Wrap(
                      key: const ValueKey('work_item_copilot_welcome_cards'),
                      spacing: 10,
                      runSpacing: 10,
                      alignment: WrapAlignment.center,
                      children: [
                        SizedBox(
                          width: cardWidth,
                          child: _buildWelcomeActionCard(
                            key: const ValueKey('work_item_copilot_find_btn'),
                            cs: cs,
                            isDark: isDark,
                            icon: Icons.search_rounded,
                            accent: cs.primary,
                            title: '/find -az:wi $_workItemId',
                            subtitle:
                                'Análisis inicial completo con el orquestador y MCPs.',
                            onTap: () => _runAnalysis(
                              preset: WorkItemAnalysisPreset.initialFind,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: cardWidth,
                          child: _buildWelcomeActionCard(
                            cs: cs,
                            isDark: isDark,
                            icon: Icons.summarize_outlined,
                            accent: const Color(0xFF0EA5E9),
                            title: 'Resumen y riesgos',
                            subtitle:
                                'Estado real vs. declarado, bloqueos y próximos pasos.',
                            onTap: () => _runAnalysis(
                              preset: WorkItemAnalysisPreset.summaryAndRisks,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: cardWidth,
                          child: _buildWelcomeActionCard(
                            cs: cs,
                            isDark: isDark,
                            icon: Icons.fact_check_outlined,
                            accent: const Color(0xFF16A34A),
                            title: 'Checklist pase QA/Prod',
                            subtitle:
                                'Tabla con semáforo de criterios, evidencias y veredicto.',
                            onTap: () => _runAnalysis(
                              preset: WorkItemAnalysisPreset.qaProdChecklist,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: cardWidth,
                          child: _buildWelcomeActionCard(
                            cs: cs,
                            isDark: isDark,
                            icon: Icons.quiz_outlined,
                            accent: const Color(0xFF7C3AED),
                            title: 'Plan guiado con preguntas',
                            subtitle:
                                'Pide a Copilot que aclare alcance con preguntas interactivas.',
                            onTap: () => _runAnalysis(
                              preset: WorkItemAnalysisPreset.customQuestion,
                              customQuestion:
                                  'Antes de proponer un plan de acción para este Work Item, hazme las preguntas clave de aclaración necesarias usando copilot-ask-question.',
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: Divider(
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            'SUGERENCIAS',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Divider(
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: _suggestedQuestions
                          .map(
                            (q) => ActionChip(
                              avatar: Icon(
                                Icons.chat_bubble_outline_rounded,
                                size: 13.5,
                                color: cs.primary,
                              ),
                              backgroundColor: cs.surfaceContainerLow,
                              side: BorderSide(
                                color: cs.outlineVariant.withValues(alpha: 0.5),
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              label: Text(
                                q,
                                style: const TextStyle(fontSize: 11.8),
                              ),
                              onPressed: () => _runAnalysis(
                                preset: WorkItemAnalysisPreset.customQuestion,
                                customQuestion: q,
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxAssistantWidth = (constraints.maxWidth * 0.88).clamp(
          360.0,
          860.0,
        );
        final maxUserWidth = (constraints.maxWidth * 0.74).clamp(280.0, 680.0);

        return Stack(
          children: [
            ListView.separated(
              controller: _scrollCtrl,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 22),
              itemCount: _messages.length + (_running ? 1 : 0),
              separatorBuilder: (_, _) => const SizedBox(height: 14),
              itemBuilder: (context, index) {
                if (index == _messages.length) {
                  return _buildLoadingBubble(
                    cs,
                    isDark,
                    maxWidth: maxAssistantWidth,
                  );
                }
                return _buildMessageBubble(
                  _messages[index],
                  cs,
                  isDark,
                  maxUserWidth: maxUserWidth,
                  maxAssistantWidth: maxAssistantWidth,
                );
              },
            ),
            Positioned(
              right: 16,
              bottom: 12,
              child: IgnorePointer(
                ignoring: !_showScrollToBottom,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  opacity: _showScrollToBottom ? 1.0 : 0.0,
                  child: AnimatedScale(
                    duration: const Duration(milliseconds: 180),
                    scale: _showScrollToBottom ? 1.0 : 0.82,
                    child: Tooltip(
                      message: 'Ir al último mensaje',
                      child: Material(
                        key: const ValueKey(
                          'work_item_copilot_scroll_bottom_btn',
                        ),
                        elevation: 3,
                        color: cs.surfaceContainerHigh,
                        shape: CircleBorder(
                          side: BorderSide(
                            color: cs.outlineVariant.withValues(alpha: 0.7),
                          ),
                        ),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: _scrollToBottom,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Icons.arrow_downward_rounded,
                              size: 18,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildAssistantAvatar(
    ColorScheme cs,
    bool isDark, {
    bool isError = false,
  }) {
    final bg = isError
        ? cs.errorContainer.withValues(alpha: isDark ? 0.5 : 0.85)
        : cs.primaryContainer.withValues(alpha: isDark ? 0.55 : 0.85);
    final fg = isError ? cs.error : cs.primary;
    return Container(
      width: 26,
      height: 26,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(color: fg.withValues(alpha: 0.25)),
      ),
      child: Icon(
        isError ? Icons.error_outline_rounded : Icons.auto_awesome_rounded,
        size: 14,
        color: fg,
      ),
    );
  }

  Widget _buildLoadingBubble(
    ColorScheme cs,
    bool isDark, {
    double maxWidth = 860,
  }) {
    return ValueListenableBuilder<int>(
      valueListenable: _liveRevision,
      builder: (context, _, _) {
        final previewText = CopilotAskQuestionParser.stripForStreamingPreview(
          _liveResponseText,
        );
        final preparingQuestion = CopilotAskQuestionParser.hasAskQuestionFence(
          _liveResponseText,
        );
        final hasStreamingText = previewText.trim().isNotEmpty;
        final stepsToShow = _liveSteps.isNotEmpty
            ? List<CopilotActivityStep>.unmodifiable(_liveSteps)
            : <CopilotActivityStep>[
                CopilotActivityStep(
                  id: 'pending_init',
                  kind: CopilotActivityKind.phase,
                  title: _runningLabel ?? 'Consultando a GitHub Copilot...',
                  status: CopilotActivityStatus.running,
                  startedAt: _runStartedAt ?? DateTime.now(),
                ),
              ];

        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: _buildAssistantAvatar(cs, isDark),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(4),
                        topRight: Radius.circular(14),
                        bottomLeft: Radius.circular(14),
                        bottomRight: Radius.circular(14),
                      ),
                      border: Border.all(
                        color: cs.primary.withValues(
                          alpha: isDark ? 0.42 : 0.34,
                        ),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              'GitHub Copilot',
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w700,
                                color: cs.onSurface,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.18 : 0.10,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                preparingQuestion
                                    ? 'Preparando pregunta…'
                                    : (hasStreamingText
                                          ? 'Escribiendo respuesta…'
                                          : 'Trabajando…'),
                                style: TextStyle(
                                  fontSize: 10.4,
                                  fontWeight: FontWeight.w600,
                                  color: cs.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        ValueListenableBuilder<Duration>(
                          valueListenable: _elapsedNotifier,
                          builder: (context, elapsed, _) {
                            return CopilotActivityPanel(
                              key: const ValueKey(
                                'copilot_live_activity_panel',
                              ),
                              steps: stepsToShow,
                              isLive: true,
                              elapsed: elapsed,
                              initiallyExpanded: false,
                              onCancel: _cancelActiveRun,
                            );
                          },
                        ),
                        AnimatedSize(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: hasStreamingText
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: DevOpsMarkdownView(
                                    data: previewText,
                                    fontSize: 12.8,
                                    lineHeight: 1.48,
                                    normalizeHtml: false,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMessageBubble(
    CopilotChatMessage msg,
    ColorScheme cs,
    bool isDark, {
    double maxUserWidth = 680,
    double maxAssistantWidth = 860,
  }) {
    final isUser = msg.role == CopilotChatRole.user;

    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxUserWidth),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: cs.primaryContainer.withValues(
                          alpha: isDark ? 0.58 : 0.85,
                        ),
                        borderRadius: const BorderRadius.only(
                          topLeft: Radius.circular(14),
                          topRight: Radius.circular(14),
                          bottomLeft: Radius.circular(14),
                          bottomRight: Radius.circular(4),
                        ),
                        border: Border.all(
                          color: cs.primary.withValues(
                            alpha: isDark ? 0.3 : 0.2,
                          ),
                        ),
                      ),
                      child: DevOpsMarkdownView(
                        data: msg.content,
                        fontSize: 13,
                        lineHeight: 1.42,
                        textColor: cs.onPrimaryContainer,
                        shrinkWrapWidth: true,
                        normalizeHtml: false,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!_running) ...[
                            Tooltip(
                              message: 'Editar y sobreescribir esta petición',
                              child: InkWell(
                                key: ValueKey(
                                  'work_item_copilot_edit_${msg.id}',
                                ),
                                onTap: () => _confirmAndRewindTo(
                                  msg,
                                  loadPromptIntoComposer: true,
                                ),
                                borderRadius: BorderRadius.circular(5),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.edit_outlined,
                                        size: 12,
                                        color: cs.onSurfaceVariant.withValues(
                                          alpha: 0.85,
                                        ),
                                      ),
                                      const SizedBox(width: 3),
                                      Text(
                                        'Sobreescribir',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurfaceVariant.withValues(
                                            alpha: 0.85,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Tooltip(
                              message:
                                  'Revertir el chat al punto anterior a esta petición',
                              child: InkWell(
                                key: ValueKey(
                                  'work_item_copilot_rewind_${msg.id}',
                                ),
                                onTap: () => _confirmAndRewindTo(
                                  msg,
                                  loadPromptIntoComposer: false,
                                ),
                                borderRadius: BorderRadius.circular(5),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 2,
                                  ),
                                  child: Icon(
                                    Icons.history_rounded,
                                    size: 13,
                                    color: cs.onSurfaceVariant.withValues(
                                      alpha: 0.8,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            _formatMessageTime(msg.timestamp),
                            style: TextStyle(
                              fontSize: 10,
                              color: cs.onSurfaceVariant.withValues(
                                alpha: 0.72,
                              ),
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: cs.secondaryContainer.withValues(
                      alpha: isDark ? 0.65 : 0.9,
                    ),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.person_rounded,
                    size: 14,
                    color: cs.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final borderColor = msg.isError
        ? cs.error.withValues(alpha: 0.5)
        : cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.6);
    final bgColor = msg.isError
        ? cs.errorContainer.withValues(alpha: isDark ? 0.22 : 0.32)
        : cs.surfaceContainerLow;
    final isCopied = _copiedMessageId == msg.id;
    final hasMarkdown = msg.content.trim().isNotEmpty;
    final hasAskQuestion =
        msg.askQuestion != null && msg.askQuestion!.questions.isNotEmpty;

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxAssistantWidth),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _buildAssistantAvatar(cs, isDark, isError: msg.isError),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Container(
                padding: const EdgeInsets.fromLTRB(14, 11, 14, 13),
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(4),
                    topRight: Radius.circular(14),
                    bottomLeft: Radius.circular(14),
                    bottomRight: Radius.circular(14),
                  ),
                  border: Border.all(color: borderColor),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          msg.isError ? 'Error de Copilot' : 'GitHub Copilot',
                          style: TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w700,
                            color: msg.isError ? cs.error : cs.onSurface,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Text(
                          _formatMessageTime(msg.timestamp),
                          style: TextStyle(
                            fontSize: 10.2,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        if (msg.durationMs != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest.withValues(
                                alpha: isDark ? 0.55 : 0.8,
                              ),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              '${(msg.durationMs! / 1000).toStringAsFixed(1)}s',
                              style: TextStyle(
                                fontSize: 10.2,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                                fontWeight: FontWeight.w600,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (msg.isError) ...[
                          TextButton.icon(
                            key: ValueKey('work_item_copilot_retry_${msg.id}'),
                            onPressed: _running
                                ? null
                                : () => _retryPreviousUserMessage(msg),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                            ),
                            icon: const Icon(Icons.refresh_rounded, size: 14),
                            label: const Text(
                              'Reintentar',
                              style: TextStyle(fontSize: 11.2),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _openConfig,
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                            ),
                            icon: const Icon(Icons.settings_outlined, size: 14),
                            label: const Text(
                              'Configurar',
                              style: TextStyle(fontSize: 11.2),
                            ),
                          ),
                        ],
                        if (hasMarkdown && !msg.isError)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: ValueListenableBuilder<CopilotTtsState>(
                              valueListenable: CopilotTtsService.instance.state,
                              builder: (_, ttsState, _) {
                                final isThisMsg = ttsState.isActiveFor(msg.id);
                                final isSummarizing =
                                    isThisMsg &&
                                    ttsState.status ==
                                        CopilotTtsStatus.summarizing;
                                final isLoading =
                                    isThisMsg &&
                                    ttsState.status == CopilotTtsStatus.loading;
                                final isPreparing = isSummarizing || isLoading;
                                final tooltipMsg = isSummarizing
                                    ? 'Resumiendo respuesta con Copilot… (clic para detener)'
                                    : isLoading
                                    ? 'Preparando voz neuronal… (clic para detener)'
                                    : isThisMsg
                                    ? 'Detener lectura por voz'
                                    : 'Escuchar resumen IA en español';
                                return Tooltip(
                                  message: tooltipMsg,
                                  child: InkWell(
                                    key: ValueKey(
                                      'work_item_copilot_speak_${msg.id}',
                                    ),
                                    onTap: () => _toggleSpeakMessage(msg),
                                    borderRadius: BorderRadius.circular(999),
                                    child: AnimatedContainer(
                                      duration: const Duration(
                                        milliseconds: 160,
                                      ),
                                      padding: const EdgeInsets.all(5),
                                      decoration: BoxDecoration(
                                        color: isThisMsg
                                            ? cs.primary.withValues(alpha: 0.14)
                                            : Colors.transparent,
                                        shape: BoxShape.circle,
                                      ),
                                      child: isPreparing
                                          ? SizedBox(
                                              width: 13.5,
                                              height: 13.5,
                                              child: CircularProgressIndicator(
                                                strokeWidth: 1.7,
                                                color: cs.primary,
                                              ),
                                            )
                                          : Icon(
                                              isThisMsg
                                                  ? Icons.stop_circle_rounded
                                                  : Icons.volume_up_outlined,
                                              size: 14.5,
                                              color: isThisMsg
                                                  ? cs.primary
                                                  : cs.onSurfaceVariant,
                                            ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                        if (hasMarkdown && !msg.isError)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Tooltip(
                              message: _savingLearningMessageId == msg.id
                                  ? 'Guardando y sincronizando .copilot-memory con Git…'
                                  : _savedLearningMessageId == msg.id
                                  ? 'Aprendizaje guardado en .copilot-memory'
                                  : 'Guardar aprendizaje en .copilot-memory y hacer commit + push',
                              child: InkWell(
                                key: ValueKey(
                                  'work_item_copilot_learn_${msg.id}',
                                ),
                                onTap: _savingLearningMessageId != null
                                    ? null
                                    : () => _saveLearnedCase(msg),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (_savingLearningMessageId == msg.id)
                                        SizedBox(
                                          width: 12,
                                          height: 12,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.6,
                                            color: cs.primary,
                                          ),
                                        )
                                      else
                                        Icon(
                                          _savedLearningMessageId == msg.id
                                              ? Icons.bookmark_added_rounded
                                              : Icons.psychology_alt_outlined,
                                          size: 13.5,
                                          color:
                                              _savedLearningMessageId == msg.id
                                              ? const Color(0xFF16A34A)
                                              : cs.onSurfaceVariant,
                                        ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _savingLearningMessageId == msg.id
                                            ? 'Guardando…'
                                            : _savedLearningMessageId == msg.id
                                            ? 'Guardado'
                                            : 'Aprender',
                                        style: TextStyle(
                                          fontSize: 10.6,
                                          fontWeight: FontWeight.w600,
                                          color:
                                              _savingLearningMessageId == msg.id
                                              ? cs.primary
                                              : _savedLearningMessageId ==
                                                    msg.id
                                              ? const Color(0xFF16A34A)
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (!_running &&
                            _messages.isNotEmpty &&
                            _messages.last.id != msg.id)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Tooltip(
                              message:
                                  'Volver a este punto (descartar mensajes posteriores)',
                              child: InkWell(
                                key: ValueKey(
                                  'work_item_copilot_rewind_${msg.id}',
                                ),
                                onTap: () => _confirmAndRewindTo(
                                  msg,
                                  loadPromptIntoComposer: false,
                                ),
                                borderRadius: BorderRadius.circular(6),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.history_rounded,
                                        size: 13.5,
                                        color: cs.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Volver aquí',
                                        style: TextStyle(
                                          fontSize: 10.6,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (hasMarkdown)
                          Tooltip(
                            message: isCopied ? 'Copiado' : 'Copiar Markdown',
                            child: InkWell(
                              key: ValueKey('work_item_copilot_copy_${msg.id}'),
                              onTap: () =>
                                  _copyMarkdown(msg.content, messageId: msg.id),
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 3,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isCopied
                                          ? Icons.check_rounded
                                          : Icons.copy_rounded,
                                      size: 13.5,
                                      color: isCopied
                                          ? const Color(0xFF16A34A)
                                          : cs.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      isCopied ? 'Copiado' : 'Copiar',
                                      style: TextStyle(
                                        fontSize: 10.6,
                                        fontWeight: FontWeight.w600,
                                        color: isCopied
                                            ? const Color(0xFF16A34A)
                                            : cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (msg.activitySteps.isNotEmpty) ...[
                      CopilotActivityPanel(
                        key: ValueKey('copilot_activity_panel_${msg.id}'),
                        steps: msg.activitySteps,
                        isLive: false,
                        elapsed: msg.durationMs != null
                            ? Duration(milliseconds: msg.durationMs!)
                            : null,
                        initiallyExpanded: false,
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (msg.isError)
                      SelectableText(
                        msg.content,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: cs.onSurface,
                          height: 1.45,
                        ),
                      )
                    else if (hasMarkdown)
                      DevOpsMarkdownView(
                        data: msg.content,
                        fontSize: 12.8,
                        lineHeight: 1.5,
                        normalizeHtml: false,
                      ),
                    if (hasAskQuestion) ...[
                      if (hasMarkdown) const SizedBox(height: 10),
                      CopilotAskQuestionCard(
                        key: ValueKey('copilot_ask_card_${msg.id}'),
                        bundle: msg.askQuestion!,
                        disabled: _running,
                        onSubmit: (answers) =>
                            _submitAskQuestionAnswers(msg, answers),
                        onSkip: () => _skipAskQuestion(msg),
                      ),
                    ],
                    if (msg.toolEnableRequest != null &&
                        msg.toolEnableRequest!.isValid) ...[
                      if (hasMarkdown || hasAskQuestion)
                        const SizedBox(height: 10),
                      CopilotToolEnableCard(
                        key: ValueKey('copilot_tool_enable_card_${msg.id}'),
                        request: msg.toolEnableRequest!,
                        disabled: _running,
                        onEnableTemporarily: () => _enableToolsTemporarily(msg),
                        onEnablePermanently: () => _enableToolsPermanently(msg),
                        onDismiss: () => _dismissToolEnableRequest(msg),
                      ),
                    ],
                    if (!_running &&
                        hasMarkdown &&
                        !msg.isError &&
                        _isLatestAssistantMessage(msg) &&
                        !_dismissedLearningFeedbackIds.contains(msg.id)) ...[
                      const SizedBox(height: 10),
                      _buildLearningFeedbackBar(msg, cs, isDark),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool _isLatestAssistantMessage(CopilotChatMessage msg) {
    for (var i = _messages.length - 1; i >= 0; i--) {
      final candidate = _messages[i];
      if (candidate.role == CopilotChatRole.assistant) {
        return candidate.id == msg.id;
      }
    }
    return false;
  }

  Widget _buildLearningFeedbackBar(
    CopilotChatMessage msg,
    ColorScheme cs,
    bool isDark,
  ) {
    final isSaving = _savingLearningMessageId == msg.id;
    final isSaved = _savedLearningMessageId == msg.id;
    const approvedColor = Color(0xFF16A34A);

    return Container(
      key: ValueKey('work_item_copilot_learning_feedback_${msg.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: isSaved
            ? approvedColor.withValues(alpha: isDark ? 0.14 : 0.08)
            : cs.primaryContainer.withValues(alpha: isDark ? 0.18 : 0.25),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isSaved
              ? approvedColor.withValues(alpha: 0.45)
              : cs.primary.withValues(alpha: isDark ? 0.35 : 0.25),
        ),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(
            isSaved ? Icons.verified_rounded : Icons.psychology_alt_rounded,
            size: 15,
            color: isSaved ? approvedColor : cs.primary,
          ),
          if (isSaving) ...[
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: cs.primary,
              ),
            ),
            Text(
              'Guardando aprendizaje en .copilot-memory…',
              style: TextStyle(
                fontSize: 11.4,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
          ] else if (isSaved) ...[
            Text(
              'Aprendizaje aprobado y guardado en .copilot-memory',
              style: TextStyle(
                fontSize: 11.4,
                fontWeight: FontWeight.w600,
                color: approvedColor,
              ),
            ),
          ] else ...[
            Text(
              '¿Te fue de ayuda esta respuesta?',
              style: TextStyle(
                fontSize: 11.4,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            FilledButton.tonalIcon(
              key: ValueKey('work_item_copilot_approve_learning_${msg.id}'),
              onPressed: _savingLearningMessageId != null
                  ? null
                  : () => _saveLearnedCase(msg),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                minimumSize: const Size(0, 26),
                backgroundColor: approvedColor.withValues(
                  alpha: isDark ? 0.24 : 0.14,
                ),
                foregroundColor: isDark
                    ? const Color(0xFF4ADE80)
                    : const Color(0xFF15803D),
              ),
              icon: const Icon(Icons.thumb_up_alt_outlined, size: 13),
              label: const Text(
                'Sí, aprobar aprendizaje',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
              ),
            ),
            TextButton.icon(
              key: ValueKey('work_item_copilot_dismiss_learning_${msg.id}'),
              onPressed: () {
                setState(() => _dismissedLearningFeedbackIds.add(msg.id));
                AppToast.info(
                  'Entendido, no se guardará esta respuesta como aprendizaje.',
                );
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: const Size(0, 26),
                foregroundColor: cs.onSurfaceVariant,
              ),
              icon: const Icon(Icons.thumb_down_alt_outlined, size: 13),
              label: const Text(
                'No',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInputBar(ColorScheme cs, bool isDark) {
    final modelLabel = _config.effectiveModelArg ?? 'predeterminado';
    final composerBorder = _inputFocused && !_running
        ? cs.primary.withValues(alpha: 0.75)
        : cs.outlineVariant.withValues(alpha: isDark ? 0.55 : 0.75);

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerLow
            : cs.surfaceContainerLowest.withValues(alpha: 0.96),
        border: Border(
          top: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: composerBorder,
            width: _inputFocused && !_running ? 1.4 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_editingRewoundPrompt && !_running)
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Container(
                  key: const ValueKey('work_item_copilot_editing_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer.withValues(
                      alpha: isDark ? 0.36 : 0.55,
                    ),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: cs.primary.withValues(alpha: 0.32),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.edit_note_rounded,
                        size: 15,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'Editando petición anterior — modifica el texto y envía para continuar desde este punto.',
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      InkWell(
                        onTap: () {
                          setState(() {
                            _editingRewoundPrompt = false;
                            _inputCtrl.clear();
                          });
                        },
                        borderRadius: BorderRadius.circular(999),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.close_rounded,
                            size: 14,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            TextField(
              controller: _inputCtrl,
              focusNode: _inputFocusNode,
              enabled: !_running,
              keyboardType: TextInputType.multiline,
              minLines: 3,
              maxLines: 10,
              style: const TextStyle(fontSize: 13, height: 1.42),
              textInputAction: TextInputAction.newline,
              decoration: InputDecoration(
                hintText:
                    'Escribe tu consulta en Markdown sobre este Work Item… (Enter para enviar · Shift+Enter nueva línea)',
                hintStyle: TextStyle(
                  fontSize: 12.6,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.78),
                ),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 2,
                  vertical: 4,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
              ),
            ),
            const SizedBox(height: 6),
            Divider(height: 1, color: cs.outlineVariant.withValues(alpha: 0.3)),
            const SizedBox(height: 6),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: GuidedShowcase(
                    showcaseKey: _tourDbAndMcpKey,
                    step: TourCatalog.copilotDbAndMcpControls,
                    targetPadding: const EdgeInsets.all(2),
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 180),
                      opacity: _running ? 0.52 : 1.0,
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _buildModeChipPicker(cs, isDark),
                          _buildModelChipPicker(cs, isDark, modelLabel),
                          _buildReasoningChipPicker(cs, isDark),
                          _buildPermissionChipPicker(cs, isDark),
                          _buildDatabaseEnvChipPicker(cs, isDark),
                          _buildSirwebPriorityChip(cs, isDark),
                          _buildFastModeChip(cs, isDark),
                          if (_sessionTempEnabledToolCount > 0)
                            _buildTempEnabledToolsChip(cs, isDark),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                if (_running)
                  FilledButton.tonalIcon(
                    key: const ValueKey('work_item_copilot_stop_btn'),
                    onPressed: _cancelActiveRun,
                    style: FilledButton.styleFrom(
                      foregroundColor: cs.error,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(9),
                      ),
                    ),
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('Cancelar'),
                  )
                else
                  Tooltip(
                    key: const ValueKey('work_item_copilot_send_wrap'),
                    message: 'Enviar (Enter)',
                    child: FilledButton.icon(
                      onPressed: () => _runAnalysis(
                        preset: WorkItemAnalysisPreset.customQuestion,
                        customQuestion: _inputCtrl.text,
                      ),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 8,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                      ),
                      icon: const Icon(Icons.send_rounded, size: 15),
                      label: const Text('Enviar'),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  IconData _modeIcon(CopilotChatMode mode) {
    switch (mode) {
      case CopilotChatMode.agent:
        return Icons.smart_toy_outlined;
      case CopilotChatMode.plan:
        return Icons.architecture_rounded;
      case CopilotChatMode.autopilot:
        return Icons.rocket_launch_outlined;
    }
  }

  Widget _buildModeChipPicker(ColorScheme cs, bool isDark) {
    final current = _config.chatMode;
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(300, 260)),
      ),
      menuChildren: [
        for (final mode in CopilotChatMode.values)
          MenuItemButton(
            leadingIcon: Icon(
              current == mode ? Icons.check_rounded : _modeIcon(mode),
              size: 16,
              color: current == mode ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => _selectChatMode(mode),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  mode.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: current == mode
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                Text(
                  mode.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: 'Modo de Copilot: ${current.label}\n${current.description}',
          child: InkWell(
            key: const ValueKey('work_item_copilot_mode_picker'),
            onTap: _running
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
            borderRadius: BorderRadius.circular(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: cs.secondaryContainer.withValues(
                  alpha: isDark ? 0.45 : 0.7,
                ),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _modeIcon(current),
                    size: 12.5,
                    color: cs.onSecondaryContainer,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    current.shortLabel,
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: cs.onSecondaryContainer,
                    ),
                  ),
                  Icon(
                    controller.isOpen
                        ? Icons.arrow_drop_up_rounded
                        : Icons.arrow_drop_down_rounded,
                    size: 14,
                    color: cs.onSecondaryContainer,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildReasoningChipPicker(ColorScheme cs, bool isDark) {
    final current = _config.reasoningEffort;
    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(300, 300)),
      ),
      menuChildren: [
        for (final effort in CopilotReasoningEffort.values)
          MenuItemButton(
            leadingIcon: Icon(
              current == effort
                  ? Icons.check_rounded
                  : Icons.psychology_outlined,
              size: 16,
              color: current == effort ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => _selectReasoningEffort(effort),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  effort.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: current == effort
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                Text(
                  effort.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message:
              'Esfuerzo de razonamiento: ${current.label}\n${current.description}',
          child: InkWell(
            key: const ValueKey('work_item_copilot_reasoning_picker'),
            onTap: _running
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
            borderRadius: BorderRadius.circular(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: cs.tertiaryContainer.withValues(
                  alpha: isDark ? 0.42 : 0.65,
                ),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.psychology_outlined,
                    size: 12.5,
                    color: cs.onTertiaryContainer,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Razonamiento: ${current.shortLabel}',
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: cs.onTertiaryContainer,
                    ),
                  ),
                  Icon(
                    controller.isOpen
                        ? Icons.arrow_drop_up_rounded
                        : Icons.arrow_drop_down_rounded,
                    size: 14,
                    color: cs.onTertiaryContainer,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPermissionChipPicker(ColorScheme cs, bool isDark) {
    final current = _config.permissionLevel;
    final Color chipBg;
    final Color chipFg;
    final IconData chipIcon;
    switch (current) {
      case CopilotPermissionLevel.allowTools:
        chipBg = const Color(
          0xFF16A34A,
        ).withValues(alpha: isDark ? 0.22 : 0.14);
        chipFg = isDark ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
        chipIcon = Icons.verified_user_outlined;
        break;
      case CopilotPermissionLevel.allowAll:
        chipBg = const Color(
          0xFFD97706,
        ).withValues(alpha: isDark ? 0.25 : 0.16);
        chipFg = isDark ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
        chipIcon = Icons.warning_amber_rounded;
        break;
      case CopilotPermissionLevel.restricted:
        chipBg = cs.surfaceContainerHighest.withValues(
          alpha: isDark ? 0.6 : 0.9,
        );
        chipFg = cs.onSurfaceVariant;
        chipIcon = Icons.lock_outline_rounded;
        break;
    }

    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(340, 260)),
      ),
      menuChildren: [
        for (final level in CopilotPermissionLevel.values)
          MenuItemButton(
            leadingIcon: Icon(
              current == level
                  ? Icons.check_rounded
                  : (level == CopilotPermissionLevel.allowAll
                        ? Icons.warning_amber_rounded
                        : level == CopilotPermissionLevel.allowTools
                        ? Icons.verified_user_outlined
                        : Icons.lock_outline_rounded),
              size: 16,
              color: current == level ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => _selectPermissionLevel(level),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  level.label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: current == level
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                Text(
                  level.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message:
              'Permisos: ${current.label}\n${current.description}\n(Los servidores/herramientas deshabilitados en MCP siempre permanecen bloqueados).',
          child: InkWell(
            key: const ValueKey('work_item_copilot_permission_picker'),
            onTap: _running
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
            borderRadius: BorderRadius.circular(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: chipBg,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(chipIcon, size: 12.5, color: chipFg),
                  const SizedBox(width: 4),
                  Text(
                    'Permisos: ${current.shortLabel}',
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: chipFg,
                    ),
                  ),
                  Icon(
                    controller.isOpen
                        ? Icons.arrow_drop_up_rounded
                        : Icons.arrow_drop_down_rounded,
                    size: 14,
                    color: chipFg,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDatabaseEnvChipPicker(ColorScheme cs, bool isDark) {
    final current = _config.defaultDatabaseEnv.trim();
    final isAsk = current.isEmpty;
    final label = isAsk ? 'BD: Preguntar' : 'BD: $current';
    final chipBg = isAsk
        ? (isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.65)
              : cs.surfaceContainerHighest.withValues(alpha: 0.8))
        : (current.toUpperCase() == 'PROD'
              ? Colors.deepOrange.withValues(alpha: isDark ? 0.22 : 0.14)
              : Colors.teal.withValues(alpha: isDark ? 0.2 : 0.12));
    final chipFg = isAsk
        ? cs.onSurfaceVariant
        : (current.toUpperCase() == 'PROD'
              ? (isDark ? Colors.deepOrangeAccent : Colors.deepOrange.shade800)
              : (isDark ? Colors.tealAccent.shade200 : Colors.teal.shade800));

    return MenuAnchor(
      style: const MenuStyle(
        maximumSize: WidgetStatePropertyAll<Size>(Size(260, 260)),
      ),
      menuChildren: [
        for (final env in CopilotConfig.databaseEnvOptions)
          MenuItemButton(
            leadingIcon: Icon(
              current == env ? Icons.check_rounded : Icons.storage_rounded,
              size: 15,
              color: current == env ? cs.primary : cs.onSurfaceVariant,
            ),
            onPressed: () => _selectDatabaseEnv(env),
            child: Text(
              env.isEmpty ? 'Preguntar cada vez' : '$env (solo lectura)',
              style: TextStyle(
                fontSize: 12,
                fontWeight: current == env ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: isAsk
              ? 'Ambiente BD: sin preferencia fija (Copilot seguirá las opciones definidas por el skill/agente).'
              : 'Ambiente BD preferido: $current (solo lectura).\nSi el skill pregunta por BD, sugerirá $current manteniendo todas las opciones del skill; si no pregunta, lo usará directo.',
          child: InkWell(
            key: const ValueKey('work_item_copilot_db_env_picker'),
            onTap: _running
                ? null
                : () => controller.isOpen
                      ? controller.close()
                      : controller.open(),
            borderRadius: BorderRadius.circular(5),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: chipBg,
                borderRadius: BorderRadius.circular(5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.storage_rounded, size: 12.5, color: chipFg),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 10.8,
                      fontWeight: FontWeight.w600,
                      color: chipFg,
                    ),
                  ),
                  Icon(
                    controller.isOpen
                        ? Icons.arrow_drop_up_rounded
                        : Icons.arrow_drop_down_rounded,
                    size: 14,
                    color: chipFg,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSirwebPriorityChip(ColorScheme cs, bool isDark) {
    final active = _config.prioritizeSirwebMcp;
    final chipBg = active
        ? Colors.indigo.withValues(alpha: isDark ? 0.24 : 0.14)
        : (isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.65)
              : cs.surfaceContainerHighest.withValues(alpha: 0.8));
    final chipFg = active
        ? (isDark ? Colors.indigo.shade200 : Colors.indigo.shade800)
        : cs.onSurfaceVariant;

    return Tooltip(
      message: active
          ? 'Prioridad SirWeb MCP activa: bloquea sqlcl-mcp-server (--disable-mcp-server) para obligar a usar Sirweb-MCP-Server como motor prioritario.\nHaz clic para habilitar fallback SQLcl.'
          : 'Fallback SQLcl habilitado: Copilot puede consultar tanto Sirweb-MCP-Server como sqlcl-mcp-server.\nHaz clic para forzar solo Sirweb-MCP-Server.',
      child: InkWell(
        key: const ValueKey('work_item_copilot_sirweb_priority_chip'),
        onTap: _running ? null : _togglePrioritizeSirwebMcp,
        borderRadius: BorderRadius.circular(5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: chipBg,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                active ? Icons.shield_rounded : Icons.hub_outlined,
                size: 12.5,
                color: chipFg,
              ),
              const SizedBox(width: 3),
              Text(
                active ? 'Solo SirWeb' : 'SirWeb + SQLcl',
                style: TextStyle(
                  fontSize: 10.8,
                  fontWeight: FontWeight.w600,
                  color: chipFg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFastModeChip(ColorScheme cs, bool isDark) {
    final active = _fastNoMcpMode;
    final chipBg = active
        ? Colors.amber.withValues(alpha: isDark ? 0.24 : 0.18)
        : (isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.65)
              : cs.surfaceContainerHighest.withValues(alpha: 0.8));
    final chipFg = active
        ? (isDark ? Colors.amber.shade200 : Colors.amber.shade900)
        : cs.onSurfaceVariant;

    return Tooltip(
      message: active
          ? 'Modo rápido (Sin MCP) activo: omite arranque de servidores MCP en preguntas de seguimiento y usa razonamiento bajo.'
          : 'Activar modo rápido (Sin MCP) para preguntas de resumen, redacción o seguimiento sin consultar Oracle/Azure.',
      child: InkWell(
        key: const ValueKey('work_item_copilot_fast_mode_chip'),
        onTap: _running
            ? null
            : () => setState(() => _fastNoMcpMode = !_fastNoMcpMode),
        borderRadius: BorderRadius.circular(5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: chipBg,
            borderRadius: BorderRadius.circular(5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                active ? Icons.bolt_rounded : Icons.bolt_outlined,
                size: 13,
                color: chipFg,
              ),
              const SizedBox(width: 3),
              Text(
                active ? 'Rápido (Sin MCP)' : 'Rápido',
                style: TextStyle(
                  fontSize: 10.8,
                  fontWeight: FontWeight.w600,
                  color: chipFg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTempEnabledToolsChip(ColorScheme cs, bool isDark) {
    final count = _sessionTempEnabledToolCount;
    final summary = _sessionTempEnabledTools.entries
        .map((e) => '${e.key}: ${e.value.join(', ')}')
        .join('\n');
    final fg = isDark ? Colors.amber.shade200 : Colors.amber.shade900;
    final bg = Colors.amber.withValues(alpha: isDark ? 0.22 : 0.16);

    return Tooltip(
      message:
          'Herramientas MCP habilitadas temporalmente para este chat '
          '(clic para revocar):\n$summary',
      child: InkWell(
        key: const ValueKey('work_item_copilot_temp_tools_chip'),
        onTap: _running
            ? null
            : () {
                setState(() => _sessionTempEnabledTools.clear());
                AppToast.info(
                  'Se revocaron las herramientas habilitadas temporalmente en este chat.',
                );
              },
        borderRadius: BorderRadius.circular(5),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(5),
            border: Border.all(
              color: Colors.amber.withValues(alpha: isDark ? 0.45 : 0.5),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.extension_rounded, size: 13, color: fg),
              const SizedBox(width: 3),
              Text(
                count == 1 ? '1 tool temp.' : '$count tools temp.',
                style: TextStyle(
                  fontSize: 10.8,
                  fontWeight: FontWeight.w600,
                  color: fg,
                ),
              ),
              const SizedBox(width: 3),
              Icon(Icons.close_rounded, size: 12, color: fg),
            ],
          ),
        ),
      ),
    );
  }
}

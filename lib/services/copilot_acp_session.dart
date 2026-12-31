import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/copilot_models.dart';
import '../models/operations_project_models.dart';
import 'copilot_attachment_store.dart';
import 'copilot_cli_service.dart';
import 'copilot_config_service.dart';

/// Abstracción mínima de un transporte bidireccional de líneas JSON-RPC
/// (por defecto un proceso `copilot --acp` vía `stdin`/`stdout`).
///
/// Permite inyectar un transporte simulado en pruebas unitarias sin spawnear
/// procesos reales.
abstract class CopilotAcpTransport {
  Stream<String> get stdoutLines;
  Stream<String> get stderrLines;
  Future<int> get exitCode;
  int? get pid;

  void writeLine(String line);
  Future<void> close();
}

/// Implementación real de [CopilotAcpTransport] sobre `dart:io` [Process].
class ProcessCopilotAcpTransport implements CopilotAcpTransport {
  ProcessCopilotAcpTransport._(this._process)
    : _stdoutLines = _process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream(),
      _stderrLines = _process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();

  final Process _process;
  final Stream<String> _stdoutLines;
  final Stream<String> _stderrLines;
  bool _closed = false;

  static Future<ProcessCopilotAcpTransport> start({
    required String executable,
    required List<String> arguments,
    String? workingDirectory,
  }) async {
    final effectiveExecutable = CopilotCliService.resolveExecutablePath(
      executable,
    );

    // En Windows, si `effectiveExecutable` es el wrapper npm `copilot.cmd`,
    // evitar `cmd.exe` (`runInShell: true`) porque `cmd.exe` corrompe JSON con
    // comillas/llaves (`--additional-mcp-config`) y puede romper/colgar pipes
    // stdin/stdout. En su lugar, invocar directamente `node.exe` con
    // `node_modules/@github/copilot/npm-loader.js` (`runInShell: false`).
    String launchExe = effectiveExecutable;
    List<String> launchArgs = arguments;
    bool useShell = false;

    if (Platform.isWindows) {
      final lower = effectiveExecutable.toLowerCase();
      if (lower.endsWith('.cmd') || lower.endsWith('.bat')) {
        final directNodeLaunch = _tryResolveDirectNodeCopilotLaunch(
          effectiveExecutable,
          arguments,
        );
        if (directNodeLaunch != null) {
          launchExe = directNodeLaunch.$1;
          launchArgs = directNodeLaunch.$2;
          useShell = false;
        } else {
          useShell = true;
        }
      }
    }

    final process = await Process.start(
      launchExe,
      launchArgs,
      workingDirectory: workingDirectory,
      runInShell: useShell,
    );
    return ProcessCopilotAcpTransport._(process);
  }

  /// Si [wrapperPath] es el wrapper npm `copilot.cmd` y existen `npm-loader.js`
  /// y `node.exe`, devuelve `(nodePath, [loaderPath, ...arguments])` para
  /// lanzar sin pasar por `cmd.exe`.
  static (String, List<String>)? _tryResolveDirectNodeCopilotLaunch(
    String wrapperPath,
    List<String> arguments,
  ) {
    try {
      final parentDir = File(wrapperPath).parent.path;
      final loaderFile = File(
        '$parentDir\\node_modules\\@github\\copilot\\npm-loader.js',
      );
      if (!loaderFile.existsSync()) return null;

      final bundledNode = File('$parentDir\\node.exe');
      if (bundledNode.existsSync()) {
        return (bundledNode.path, <String>[loaderFile.path, ...arguments]);
      }

      final programFiles = Platform.environment['ProgramFiles'];
      final localAppData = Platform.environment['LOCALAPPDATA'];
      final nodeCandidates = <String>[
        if (programFiles != null && programFiles.isNotEmpty)
          '$programFiles\\nodejs\\node.exe',
        if (localAppData != null && localAppData.isNotEmpty)
          '$localAppData\\Programs\\nodejs\\node.exe',
      ];
      for (final candidate in nodeCandidates) {
        if (File(candidate).existsSync()) {
          return (candidate, <String>[loaderFile.path, ...arguments]);
        }
      }
      // `node` directo si está en PATH (Process.start lo resuelve sin shell).
      return ('node', <String>[loaderFile.path, ...arguments]);
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<String> get stdoutLines => _stdoutLines;

  @override
  Stream<String> get stderrLines => _stderrLines;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  int? get pid => _process.pid;

  @override
  void writeLine(String line) {
    if (_closed) return;
    _process.stdin.writeln(line);
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _process.stdin.close();
    } catch (_) {}
    final procPid = _process.pid;
    try {
      if (Platform.isWindows) {
        await Process.run('taskkill', <String>[
          '/F',
          '/T',
          '/PID',
          '$procPid',
        ]).timeout(const Duration(seconds: 3));
      } else {
        _process.kill(ProcessSignal.sigkill);
      }
    } catch (_) {
      try {
        _process.kill();
      } catch (_) {}
    }
  }
}

/// Fábrica de transportes ACP (inyectable en tests).
typedef CopilotAcpTransportFactory =
    Future<CopilotAcpTransport> Function({
      required String executable,
      required List<String> arguments,
      String? workingDirectory,
    });

/// Parámetros de lanzamiento de una sesión ACP persistente.
class CopilotAcpLaunchSpec {
  const CopilotAcpLaunchSpec({
    required this.cliPath,
    required this.workingDirectory,
    required this.config,
    required this.useOperationsContext,
    this.mcpDiagnostics,
    this.agentName,
    this.extraDisabledMcpServers = const <String>[],
    this.assetsSignature = '',
  });

  final String cliPath;
  final String workingDirectory;
  final CopilotConfig config;
  final bool useOperationsContext;
  final McpDiagnosticsSnapshot? mcpDiagnostics;
  final String? agentName;
  final List<String> extraDisabledMcpServers;

  /// Firma liviana (`mtime`) de skills, agentes e instrucciones del proyecto
  /// de operaciones. Si cambia respecto al proceso ACP vivo, `processFingerprint`
  /// cambia y el daemon se reinicia automáticamente para asumir la actualización.
  final String assetsSignature;

  bool get enableProjectMcps => useOperationsContext && config.enableMcpServers;

  /// Construye los argumentos CLI para iniciar `copilot --acp`.
  List<String> buildCliArguments() {
    final denyFlags = enableProjectMcps
        ? CopilotCliService.buildMcpDenyToolFlags(
            config: config,
            diagnostics: mcpDiagnostics,
            extraDisabledServers: extraDisabledMcpServers,
          )
        : const <String>[];
    final mcpConfigFlags = enableProjectMcps
        ? CopilotCliService.buildAdditionalMcpConfigFlags(
            diagnostics: mcpDiagnostics,
          )
        : const <String>[];
    final execFlags = CopilotCliService.buildExecutionOptionFlags(config);
    final trimmedAgent = agentName?.trim();
    final modelArg = config.effectiveModelArg;

    String? attachmentsDirPath;
    try {
      final rootPath = CopilotAttachmentStore.instance
          .resolveRootDirectory()
          .path;
      if (rootPath.isNotEmpty) {
        attachmentsDirPath = rootPath;
      }
    } catch (_) {}

    return <String>[
      '--acp',
      '--no-auto-update',
      '--no-ask-user',
      if (!enableProjectMcps) '--disable-builtin-mcps',
      if (useOperationsContext &&
          trimmedAgent != null &&
          trimmedAgent.isNotEmpty) ...<String>['--agent', trimmedAgent],
      if (attachmentsDirPath != null &&
          attachmentsDirPath.isNotEmpty) ...<String>[
        '--add-dir',
        attachmentsDirPath,
      ],
      ...execFlags,
      ...mcpConfigFlags,
      ...denyFlags,
      if (modelArg != null) ...<String>['--model', modelArg],
    ];
  }

  /// Huella de los parámetros que requieren reiniciar el proceso ACP si cambian
  /// (los cambios de `model` o `reasoningEffort` se aplican en caliente vía
  /// `session/set_config_option` sin reiniciar el proceso ni los MCPs).
  String get processFingerprint {
    final denyFlags = enableProjectMcps
        ? CopilotCliService.buildMcpDenyToolFlags(
            config: config,
            diagnostics: mcpDiagnostics,
            extraDisabledServers: extraDisabledMcpServers,
          )
        : const <String>[];
    final mcpConfigFlags = enableProjectMcps
        ? CopilotCliService.buildAdditionalMcpConfigFlags(
            diagnostics: mcpDiagnostics,
          )
        : const <String>[];
    return jsonEncode(<String, Object?>{
      'cli': cliPath,
      'cwd': workingDirectory,
      'ops': useOperationsContext,
      'mcp': enableProjectMcps,
      'agent': (agentName ?? '').trim(),
      'perm': config.permissionLevel.name,
      'mode': config.chatMode.name,
      'deny': denyFlags,
      'mcpCfg': mcpConfigFlags,
      if (useOperationsContext && assetsSignature.isNotEmpty)
        'assets': assetsSignature,
    });
  }
}

/// Estado por conversación (p. ej. un Work Item) alojada dentro del daemon
/// ACP compartido.
class _AcpConversationState {
  _AcpConversationState({
    required this.sessionId,
    this.appliedModel,
    this.appliedReasoning,
    DateTime? lastUsedAt,
  }) : lastUsedAt = lastUsedAt ?? DateTime.now();

  final String sessionId;
  String? appliedModel;
  String? appliedReasoning;
  int completedTurns = 0;
  DateTime lastUsedAt;
}

/// Daemon persistente de GitHub Copilot CLI mediante Agent Client Protocol
/// (`copilot --acp`, JSON-RPC 2.0 sobre `stdin`/`stdout`).
///
/// A diferencia de `copilot -p` (que arranca un nuevo proceso de Copilot y
/// reinicia todos los servidores MCP en cada mensaje), esta clase mantiene vivo
/// **un único proceso para toda la aplicación** ([instance]):
/// - `initialize` (autenticación + arranque de MCPs + carga de skills/agentes)
///   se ejecuta **una sola vez** al arrancar la app (`CopilotConfigService.warmUp`).
/// - Cada chat/Work Item obtiene su propio `sessionId` aislado vía `session/new`
///   identificado por `conversationKey` (p. ej. `'wi_12345'`), compartiendo el
///   mismo proceso y los mismos servidores MCP ya calientes.
/// - Cerrar una ventana de chat **no** mata el proceso ni los MCPs; solo
///   [closeConversation] libera una conversación borrada vía `session/close`, y
///   [dispose] se reserva para el cierre de la aplicación.
/// - Cambios de modelo o nivel de razonamiento se aplican en caliente por
///   sesión con `session/set_config_option` sin reiniciar el proceso.
class CopilotAcpSession {
  CopilotAcpSession({
    CopilotAcpTransportFactory? transportFactory,
    this.maxActiveConversations = defaultMaxActiveConversations,
    this.idleConversationTtl = defaultIdleConversationTtl,
  }) : _transportFactory = transportFactory ?? ProcessCopilotAcpTransport.start;

  static const String defaultConversationKey = 'default';

  /// Máximo de conversaciones simultáneas mantenidas en el daemon compartido
  /// antes de cerrar las menos usadas recientemente (LRU).
  static const int defaultMaxActiveConversations = 8;

  /// Tiempo máximo de inactividad de una conversación antes de cerrarla en
  /// segundo plano al crear nuevas sesiones.
  static const Duration defaultIdleConversationTtl = Duration(minutes: 30);

  final int maxActiveConversations;
  final Duration idleConversationTtl;

  static CopilotAcpSession _instance = CopilotAcpSession();

  /// Instancia compartida a nivel de toda la aplicación.
  static CopilotAcpSession get instance => _instance;

  /// Permite sustituir la instancia compartida en pruebas unitarias.
  @visibleForTesting
  static void setInstanceForTesting(CopilotAcpSession? session) {
    _instance = session ?? CopilotAcpSession();
  }

  final CopilotAcpTransportFactory _transportFactory;

  CopilotAcpTransport? _transport;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;

  String? _processFingerprint;
  String? _processCwd;
  bool _processInitialized = false;
  bool _supportsImagePrompts = false;
  List<CopilotModelInfo> _lastDiscoveredModels = const <CopilotModelInfo>[];
  int _nextRpcId = 1;
  bool _disposed = false;
  Future<void>? _startingProcessFuture;

  final Map<int, Completer<Map<String, dynamic>>> _pendingRequests =
      <int, Completer<Map<String, dynamic>>>{};
  final StringBuffer _stderrBuffer = StringBuffer();

  /// Conversaciones activas multiplexadas sobre el mismo proceso ACP.
  final Map<String, _AcpConversationState> _conversations =
      <String, _AcpConversationState>{};

  /// Creación en vuelo de `session/new` por `conversationKey` (deduplicación).
  final Map<String, Future<_AcpConversationState>> _pendingSessionCreates =
      <String, Future<_AcpConversationState>>{};

  /// Turnos actualmente en curso indexados por `sessionId`.
  final Map<String, _ActiveAcpTurn> _activeTurnsBySessionId =
      <String, _ActiveAcpTurn>{};

  /// Estado observable del daemon global `copilot --acp` (para mostrar en la
  /// barra de estado o esperar pre-calentamiento antes de abrir el chat).
  final ValueNotifier<bool> processReadyNotifier = ValueNotifier<bool>(false);

  /// Indica si el proceso `copilot --acp` compartido está vivo e inicializado.
  bool get isProcessReady =>
      !_disposed && _transport != null && _processInitialized;

  /// Indica si el agente ACP anunció `promptCapabilities.image == true` en `initialize`.
  bool get supportsImagePrompts => _supportsImagePrompts;

  /// Modelos habilitados descubiertos en la respuesta más reciente de `session/new`.
  List<CopilotModelInfo> get lastDiscoveredModels => _lastDiscoveredModels;

  /// Identificador de sesión ACP para [conversationKey] (o `'default'`).
  String? sessionIdFor([String conversationKey = defaultConversationKey]) =>
      _conversations[conversationKey]?.sessionId;

  /// Identificador de sesión ACP para la conversación por defecto.
  String? get sessionId => sessionIdFor(defaultConversationKey);

  /// Indica si hay una sesión ACP viva para la conversación por defecto
  /// (o si el proceso está listo cuando no se especificó conversación).
  bool get isReady =>
      isProcessReady && _conversations.containsKey(defaultConversationKey);

  /// Cantidad de turnos completados para [conversationKey].
  int completedTurnsFor([String conversationKey = defaultConversationKey]) =>
      _conversations[conversationKey]?.completedTurns ?? 0;

  /// Cantidad de turnos completados en la conversación por defecto.
  int get completedTurns => completedTurnsFor(defaultConversationKey);

  /// Indica si el proceso vivo coincide con la huella de [spec].
  bool matchesProcessFingerprint(CopilotAcpLaunchSpec spec) =>
      isProcessReady && _processFingerprint == spec.processFingerprint;

  /// Indica si existe una conversación lista para [conversationKey] con la
  /// misma huella de proceso que [spec].
  bool matchesFingerprint(
    CopilotAcpLaunchSpec spec, {
    String conversationKey = defaultConversationKey,
  }) =>
      matchesProcessFingerprint(spec) &&
      _conversations.containsKey(conversationKey);

  /// Inicia (o reutiliza) únicamente el proceso `copilot --acp` y ejecuta
  /// `initialize` una sola vez (ideal para el `warmUp` al iniciar la app).
  /// Si la huella de [spec] cambió, cierra el proceso anterior y arranca uno nuevo.
  Future<void> ensureProcessReady(
    CopilotAcpLaunchSpec spec, {
    Duration initTimeout = const Duration(seconds: 90),
  }) async {
    if (_disposed) {
      throw const CopilotCliException('La sesión ACP fue cerrada.');
    }

    final targetFingerprint = spec.processFingerprint;

    // Si ya hay un arranque en curso con la misma huella, esperar a que termine.
    if (_startingProcessFuture != null &&
        _processFingerprint == targetFingerprint) {
      await _startingProcessFuture;
      if (isProcessReady) return;
    }

    // Si ya está vivo con la misma huella, no hacer nada.
    if (isProcessReady && _processFingerprint == targetFingerprint) {
      return;
    }

    // Reiniciar si la huella cambió o si el proceso anterior murió.
    await reset();

    _processFingerprint = targetFingerprint;
    final startFuture = _startAndInitializeProcess(
      spec,
      initTimeout: initTimeout,
    );
    _startingProcessFuture = startFuture;
    try {
      await startFuture;
    } catch (_) {
      await reset();
      rethrow;
    } finally {
      if (identical(_startingProcessFuture, startFuture)) {
        _startingProcessFuture = null;
      }
    }
  }

  /// Garantiza que tanto el proceso `copilot --acp` como una sesión dedicada
  /// para [conversationKey] estén listos y con el modelo/razonamiento sincronizados.
  Future<void> ensureReady(
    CopilotAcpLaunchSpec spec, {
    String conversationKey = defaultConversationKey,
    Duration initTimeout = const Duration(seconds: 90),
    CopilotCancelToken? cancelToken,
  }) async {
    await ensureProcessReady(spec, initTimeout: initTimeout);
    if (cancelToken?.isCancelled == true) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }
    final conv = await _ensureConversation(
      conversationKey,
      spec,
      initTimeout: initTimeout,
      cancelToken: cancelToken,
    );
    await _syncDynamicConfig(conv, spec);
  }

  /// Ejecuta un turno de conversación sobre la sesión ACP persistente asociada
  /// a [conversationKey] (por defecto `'default'`).
  Future<CopilotPromptResult> sendPrompt({
    required String prompt,
    required CopilotAcpLaunchSpec spec,
    String conversationKey = defaultConversationKey,
    List<CopilotImageAttachment> attachments = const <CopilotImageAttachment>[],
    CopilotCancelToken? cancelToken,
    void Function(CopilotStreamEvent event)? onEvent,
  }) async {
    final validAttachments = attachments
        .where((a) => a.isValid)
        .toList(growable: false);
    var trimmedPrompt = prompt.trim();
    if (trimmedPrompt.isEmpty && validAttachments.isEmpty) {
      throw const CopilotCliException('El prompt no puede estar vacío.');
    }
    if (trimmedPrompt.isEmpty && validAttachments.isNotEmpty) {
      final allImages = validAttachments.every((a) => a.isImage);
      if (allImages) {
        trimmedPrompt = validAttachments.length == 1
            ? 'Analiza la imagen adjunta.'
            : 'Analiza las imágenes adjuntas.';
      } else {
        trimmedPrompt = validAttachments.length == 1
            ? 'Analiza el archivo adjunto.'
            : 'Analiza los archivos adjuntos.';
      }
    }
    if (cancelToken?.isCancelled == true) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final sw = Stopwatch()..start();
    final timeout = Duration(seconds: spec.config.effectiveTimeoutSeconds);

    // 1) Garantizar que el proceso compartido y la conversación estén listos.
    //    Cualquier TimeoutException o error de arranque/handshake se envuelve
    //    en CopilotCliException para que el diálogo haga fallback limpio a `-p`
    //    en lugar de mostrar un error inesperado sin capturar.
    try {
      await ensureReady(
        spec,
        conversationKey: conversationKey,
        cancelToken: cancelToken,
      );
    } on TimeoutException {
      throw const CopilotCliException(
        'Tiempo de espera agotado al inicializar la sesión persistente de '
        'GitHub Copilot ACP.',
        isTimeout: true,
      );
    } on CopilotCliException {
      rethrow;
    } catch (e) {
      throw CopilotCliException(
        'No se pudo inicializar la sesión persistente de GitHub Copilot ACP: $e',
      );
    }
    if (cancelToken?.isCancelled == true) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final conv = _conversations[conversationKey];
    if (conv == null) {
      throw const CopilotCliException(
        'No se pudo inicializar la conversación ACP.',
      );
    }
    final sid = conv.sessionId;
    final turn = _ActiveAcpTurn(
      onEvent: onEvent,
      defaultModel: spec.config.effectiveModelArg,
    );
    _activeTurnsBySessionId[sid] = turn;

    // Registrar listener de cancelación para enviar `session/cancel` sin matar
    // el proceso ACP compartido.
    void onCancel() {
      final t = _transport;
      if (t != null) {
        try {
          t.writeLine(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'method': 'session/cancel',
              'params': <String, Object?>{'sessionId': sid},
            }),
          );
        } catch (_) {}
      }
      turn.markCancelled();
    }

    cancelToken?.addListener(onCancel);

    try {
      final promptBlocks = await _buildPromptBlocks(
        trimmedPrompt,
        validAttachments,
      );
      final response = await _sendRequest(
        'session/prompt',
        <String, Object?>{'sessionId': sid, 'prompt': promptBlocks},
        timeout: timeout,
        cancelToken: cancelToken,
      );

      sw.stop();

      if (cancelToken?.isCancelled == true || turn.cancelled) {
        throw const CopilotCliException(
          'Consulta cancelada por el usuario.',
          isCancelled: true,
        );
      }

      turn.finish(DateTime.now());
      conv.completedTurns++;

      final usageMap = response['usage'] is Map
          ? Map<String, dynamic>.from(response['usage'] as Map)
          : null;
      final usage = _parseUsage(usageMap);

      final finalText = turn.text.trim();
      final askBundle = turn.capturedQuestions.isNotEmpty
          ? CopilotAskQuestionBundle(
              questions: List<CopilotAskQuestion>.unmodifiable(
                turn.capturedQuestions,
              ),
            )
          : null;

      return CopilotPromptResult(
        text: finalText.isNotEmpty ? finalText : '(Sin respuesta de Copilot)',
        durationMs: sw.elapsedMilliseconds,
        modelUsed: turn.modelUsed ?? spec.config.effectiveModelArg,
        activitySteps: List<CopilotActivityStep>.unmodifiable(turn.steps),
        sessionId: sid,
        usage: usage,
        askQuestion: askBundle,
      );
    } on TimeoutException {
      // Cancelar y cerrar solo la conversación colgada, manteniendo vivo el
      // proceso ACP compartido y sus MCPs para el resto de los chats.
      onCancel();
      await closeConversation(conversationKey);
      throw CopilotCliException(
        'GitHub Copilot superó el tiempo máximo de espera '
        '(${timeout.inSeconds}s).',
        isTimeout: true,
      );
    } finally {
      cancelToken?.removeListener(onCancel);
      if (identical(_activeTurnsBySessionId[sid], turn)) {
        _activeTurnsBySessionId.remove(sid);
      }
    }
  }

  /// Cierra una conversación específica mediante `session/close` **sin matar**
  /// el proceso `copilot --acp` ni los servidores MCP compartidos.
  Future<void> closeConversation(String conversationKey) async {
    final conv = _conversations.remove(conversationKey);
    if (conv == null) return;
    _activeTurnsBySessionId.remove(conv.sessionId);

    if (!isProcessReady || _transport == null) return;
    try {
      await _sendRequest('session/close', <String, Object?>{
        'sessionId': conv.sessionId,
      }, timeout: const Duration(seconds: 5));
    } catch (_) {
      // Best-effort: la sesión ya se descartó localmente aunque el servidor
      // no responda o ya la haya cerrado.
    }
  }

  /// Cierra el proceso ACP actual y limpia todas sus conversaciones (p. ej.
  /// cuando cambia la configuración de proyecto/agente/MCPs). La instancia
  /// puede volver a usarse después.
  Future<void> reset() async {
    _processInitialized = false;
    _supportsImagePrompts = false;
    _lastDiscoveredModels = const <CopilotModelInfo>[];
    processReadyNotifier.value = false;
    _processFingerprint = null;
    _processCwd = null;
    _conversations.clear();
    _pendingSessionCreates.clear();
    _activeTurnsBySessionId.clear();

    final pending = Map<int, Completer<Map<String, dynamic>>>.from(
      _pendingRequests,
    );
    _pendingRequests.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(
          const CopilotCliException('La sesión ACP se reinició.'),
        );
      }
    }

    final subOut = _stdoutSub;
    final subErr = _stderrSub;
    _stdoutSub = null;
    _stderrSub = null;
    await subOut?.cancel();
    await subErr?.cancel();

    final transport = _transport;
    _transport = null;
    if (transport != null) {
      await transport.close();
    }
    _stderrBuffer.clear();
  }

  /// Libera definitivamente todos los recursos y mata el proceso ACP
  /// (pensado para el cierre de la aplicación).
  Future<void> dispose() async {
    _disposed = true;
    await reset();
  }

  // -------------------------------------------------------------------------
  // Internos JSON-RPC 2.0 / ACP
  // -------------------------------------------------------------------------

  Future<void> _startAndInitializeProcess(
    CopilotAcpLaunchSpec spec, {
    required Duration initTimeout,
  }) async {
    // Asegurar de forma asíncrona que el directorio de adjuntos exista antes
    // de pasarlo vía `--add-dir` al daemon ACP.
    try {
      final attRoot = CopilotAttachmentStore.instance.resolveRootDirectory();
      if (!await attRoot.exists()) {
        await attRoot.create(recursive: true);
      }
    } catch (_) {}

    final args = spec.buildCliArguments();
    final absCwd = Directory(spec.workingDirectory).absolute.path;

    final transport = await _transportFactory(
      executable: spec.cliPath,
      arguments: args,
      workingDirectory: absCwd,
    );
    _transport = transport;
    _processCwd = absCwd;

    _stdoutSub = transport.stdoutLines.listen(
      _handleStdoutLine,
      onError: (_) {},
      onDone: _handleProcessClosed,
    );
    _stderrSub = transport.stderrLines.listen((line) {
      if (_stderrBuffer.length < 8192) {
        _stderrBuffer.writeln(line);
      }
    }, onError: (_) {});

    // 1) initialize (se ejecuta UNA sola vez para todo el ciclo de vida del daemon)
    final initResult = await _sendRequest('initialize', <String, Object?>{
      'protocolVersion': 1,
      'clientCapabilities': <String, Object?>{
        '_meta': <String, Object?>{
          'github.com/copilot': <String, Object?>{
            'interactive': false,
            'approveReadOnlyShellCommands': true,
          },
        },
      },
      'clientInfo': <String, Object?>{
        'name': 'proc_dynamic_sirweb',
        'version': '1.0.0',
      },
    }, timeout: initTimeout);

    _supportsImagePrompts = _parseSupportsImagePrompts(initResult);
    _processInitialized = true;
    processReadyNotifier.value = true;
  }

  static bool _parseSupportsImagePrompts(Map<String, dynamic> initResult) {
    final agentCaps = initResult['agentCapabilities'];
    if (agentCaps is! Map) return false;
    final promptCaps = agentCaps['promptCapabilities'];
    if (promptCaps is! Map) return false;
    return promptCaps['image'] == true;
  }

  Future<List<Map<String, Object?>>> _buildPromptBlocks(
    String promptText,
    List<CopilotImageAttachment> attachments,
  ) async {
    if (attachments.isEmpty) {
      return <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': promptText},
      ];
    }

    final imageBlocks = <Map<String, Object?>>[];
    final fallbackImages = <CopilotImageAttachment>[];
    final fileAttachments = <CopilotImageAttachment>[];

    for (final att in attachments) {
      if (att.isImage) {
        if (_supportsImagePrompts) {
          final bytes = await CopilotAttachmentStore.instance.readBytes(att);
          if (bytes != null && bytes.isNotEmpty) {
            imageBlocks.add(<String, Object?>{
              'type': 'image',
              'data': base64Encode(bytes),
              'mimeType': att.mimeType,
            });
          } else {
            fallbackImages.add(att);
          }
        } else {
          fallbackImages.add(att);
        }
      } else {
        fileAttachments.add(att);
      }
    }

    final buffer = StringBuffer(promptText);
    if (fallbackImages.isNotEmpty) {
      buffer.writeln();
      buffer.writeln();
      buffer.writeln(
        'Imágenes adjuntas por el usuario (inspecciona estos archivos locales para analizar su contenido visual):',
      );
      for (final att in fallbackImages) {
        buffer.writeln('- ${att.fileName}: ${att.localPath}');
      }
    }

    if (fileAttachments.isNotEmpty) {
      buffer.writeln();
      buffer.writeln();
      buffer.writeln(
        'Archivos adjuntos por el usuario (puedes leerlos desde disco si necesitas inspeccionar su contenido completo):',
      );
      for (final att in fileAttachments) {
        final sizeLabel = CopilotAttachmentStore.formatBytes(att.sizeBytes);
        buffer.writeln(
          '- ${att.fileName} (${att.mimeType}, $sizeLabel): ${att.localPath}',
        );
        final inlineText = await CopilotAttachmentStore.instance.readInlineText(
          att,
        );
        if (inlineText != null && inlineText.trim().isNotEmpty) {
          final lang = att.extension;
          buffer.writeln();
          buffer.writeln('```$lang');
          buffer.writeln(inlineText.trimRight());
          buffer.writeln('```');
        }
      }
    }

    return <Map<String, Object?>>[
      <String, Object?>{'type': 'text', 'text': buffer.toString().trimRight()},
      ...imageBlocks,
    ];
  }

  Future<_AcpConversationState> _ensureConversation(
    String conversationKey,
    CopilotAcpLaunchSpec spec, {
    required Duration initTimeout,
    CopilotCancelToken? cancelToken,
  }) async {
    final existing = _conversations[conversationKey];
    if (existing != null) {
      existing.lastUsedAt = DateTime.now();
      return existing;
    }

    final inFlight = _pendingSessionCreates[conversationKey];
    if (inFlight != null) return inFlight;

    final future = _createConversation(
      conversationKey,
      spec,
      initTimeout: initTimeout,
      cancelToken: cancelToken,
    );
    _pendingSessionCreates[conversationKey] = future;
    try {
      return await future;
    } finally {
      if (identical(_pendingSessionCreates[conversationKey], future)) {
        _pendingSessionCreates.remove(conversationKey);
      }
    }
  }

  Future<_AcpConversationState> _createConversation(
    String conversationKey,
    CopilotAcpLaunchSpec spec, {
    required Duration initTimeout,
    CopilotCancelToken? cancelToken,
  }) async {
    final absCwd =
        _processCwd ?? Directory(spec.workingDirectory).absolute.path;
    final newResult = await _sendRequest(
      'session/new',
      <String, Object?>{'cwd': absCwd, 'mcpServers': const <Object>[]},
      timeout: initTimeout,
      cancelToken: cancelToken,
    );

    final sid = newResult['sessionId']?.toString().trim();
    if (sid == null || sid.isEmpty) {
      throw const CopilotCliException(
        'Copilot ACP no devolvió un sessionId válido en session/new.',
      );
    }

    final discoveredModels = CopilotCliService.parseAcpSessionModels(
      <String, dynamic>{'result': newResult},
    );
    if (discoveredModels.isNotEmpty) {
      _lastDiscoveredModels = List<CopilotModelInfo>.unmodifiable(
        discoveredModels,
      );
      if (identical(this, _instance)) {
        CopilotConfigService.instance.setAvailableModels(_lastDiscoveredModels);
      }
    }

    final state = _AcpConversationState(
      sessionId: sid,
      appliedModel: spec.config.effectiveModelArg,
      appliedReasoning: _reasoningConfigValue(spec.config.reasoningEffort),
    );
    _conversations[conversationKey] = state;
    unawaited(_evictIdleConversations(protectKey: conversationKey));
    return state;
  }

  /// Cierra de forma best-effort las conversaciones sin turno activo que hayan
  /// superado [idleConversationTtl] o el límite [maxActiveConversations] (LRU).
  Future<void> _evictIdleConversations({String? protectKey}) async {
    if (_conversations.length <= 1) return;
    final now = DateTime.now();
    final keysToClose = <String>[];

    // 1) Conversaciones vencidas por TTL de inactividad.
    for (final entry in _conversations.entries) {
      if (entry.key == protectKey) continue;
      if (_activeTurnsBySessionId.containsKey(entry.value.sessionId)) continue;
      if (now.difference(entry.value.lastUsedAt) >= idleConversationTtl) {
        keysToClose.add(entry.key);
      }
    }

    // 2) Si aún superamos `maxActiveConversations`, evictar por LRU.
    final remainingCount = _conversations.length - keysToClose.length;
    if (maxActiveConversations > 0 && remainingCount > maxActiveConversations) {
      final candidates =
          _conversations.entries
              .where(
                (e) =>
                    e.key != protectKey &&
                    !keysToClose.contains(e.key) &&
                    !_activeTurnsBySessionId.containsKey(e.value.sessionId),
              )
              .toList()
            ..sort((a, b) => a.value.lastUsedAt.compareTo(b.value.lastUsedAt));
      final excess = remainingCount - maxActiveConversations;
      for (var i = 0; i < excess && i < candidates.length; i++) {
        keysToClose.add(candidates[i].key);
      }
    }

    for (final key in keysToClose) {
      await closeConversation(key);
    }
  }

  Future<void> _syncDynamicConfig(
    _AcpConversationState conv,
    CopilotAcpLaunchSpec spec, {
    bool force = false,
  }) async {
    if (_transport == null) return;
    final sid = conv.sessionId;

    final desiredModel = spec.config.effectiveModelArg;
    if (desiredModel != null && (force || desiredModel != conv.appliedModel)) {
      try {
        await _sendRequest('session/set_config_option', <String, Object?>{
          'sessionId': sid,
          'configId': 'model',
          'value': desiredModel,
        }, timeout: const Duration(seconds: 10));
        conv.appliedModel = desiredModel;
      } catch (_) {
        // Si el modelo no acepta cambio en caliente, no bloquear el turno.
      }
    }

    final desiredReasoning = _reasoningConfigValue(spec.config.reasoningEffort);
    if (desiredReasoning != null &&
        (force || desiredReasoning != conv.appliedReasoning)) {
      try {
        await _sendRequest('session/set_config_option', <String, Object?>{
          'sessionId': sid,
          'configId': 'reasoning_effort',
          'value': desiredReasoning,
        }, timeout: const Duration(seconds: 10));
        conv.appliedReasoning = desiredReasoning;
      } catch (_) {}
    }
  }

  String? _reasoningConfigValue(CopilotReasoningEffort effort) {
    return switch (effort) {
      CopilotReasoningEffort.auto => null,
      CopilotReasoningEffort.low => 'low',
      CopilotReasoningEffort.medium => 'medium',
      CopilotReasoningEffort.high => 'high',
      CopilotReasoningEffort.xhigh => 'xhigh',
    };
  }

  Future<Map<String, dynamic>> _sendRequest(
    String method,
    Map<String, Object?> params, {
    required Duration timeout,
    CopilotCancelToken? cancelToken,
  }) async {
    final transport = _transport;
    if (transport == null) {
      throw const CopilotCliException('No hay proceso Copilot ACP activo.');
    }

    final id = _nextRpcId++;
    final completer = Completer<Map<String, dynamic>>();
    _pendingRequests[id] = completer;

    void onCancel() {
      final pending = _pendingRequests.remove(id);
      if (pending != null && !pending.isCompleted) {
        pending.completeError(
          const CopilotCliException(
            'Consulta cancelada por el usuario.',
            isCancelled: true,
          ),
        );
      }
    }

    cancelToken?.addListener(onCancel);

    try {
      transport.writeLine(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        }),
      );
      return await completer.future.timeout(timeout);
    } finally {
      cancelToken?.removeListener(onCancel);
      _pendingRequests.remove(id);
    }
  }

  void _handleStdoutLine(String rawLine) {
    final line = rawLine.trim();
    if (line.isEmpty || !line.startsWith('{')) return;

    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(line);
      if (decoded is! Map) return;
      msg = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }

    // 1) Respuesta JSON-RPC a una solicitud nuestra (tiene `id` y `result`/`error`, sin `method`).
    if (msg.containsKey('id') && !msg.containsKey('method')) {
      final rawId = msg['id'];
      final int? id = rawId is int ? rawId : int.tryParse('$rawId');
      if (id == null) return;
      final completer = _pendingRequests.remove(id);
      if (completer == null || completer.isCompleted) return;

      if (msg['error'] is Map) {
        final err = Map<String, dynamic>.from(msg['error'] as Map);
        final errMsg =
            err['message']?.toString() ?? 'Error desconocido en Copilot ACP.';
        completer.completeError(CopilotCliException(errMsg));
      } else {
        final result = msg['result'] is Map
            ? Map<String, dynamic>.from(msg['result'] as Map)
            : <String, dynamic>{};
        completer.complete(result);
      }
      return;
    }

    final method = msg['method']?.toString();
    final params = msg['params'] is Map
        ? Map<String, dynamic>.from(msg['params'] as Map)
        : const <String, dynamic>{};

    // 2) Solicitud entrante del servidor ACP (p. ej. `session/request_permission`).
    if (msg.containsKey('id') && method != null) {
      _handleServerRequest(msg['id'], method, params);
      return;
    }

    // 3) Notificaciones de streaming (`session/update`), enrutadas por `sessionId`.
    if (method == 'session/update') {
      final update = params['update'] is Map
          ? Map<String, dynamic>.from(params['update'] as Map)
          : null;
      if (update != null) {
        final sid = params['sessionId']?.toString().trim();
        _ActiveAcpTurn? targetTurn = (sid != null && sid.isNotEmpty)
            ? _activeTurnsBySessionId[sid]
            : null;
        if (targetTurn == null && _activeTurnsBySessionId.length == 1) {
          targetTurn = _activeTurnsBySessionId.values.first;
        }
        targetTurn?.handleUpdate(update);
      }
    }
  }

  void _handleServerRequest(
    Object? requestId,
    String method,
    Map<String, dynamic> params,
  ) {
    final transport = _transport;
    if (transport == null) return;

    if (method == 'session/request_permission') {
      // Seleccionar automáticamente la opción de permitir (allow_once / allow_always)
      // si la política de permisos de la sesión lo permite; si no, rechazar.
      String? chosenOptionId;
      final options = params['options'];
      if (options is List) {
        for (final item in options) {
          if (item is! Map) continue;
          final kind = item['kind']?.toString() ?? '';
          final optId = item['optionId']?.toString();
          if (optId == null) continue;
          if (kind == 'allow_once' || kind == 'allow_always') {
            chosenOptionId = optId;
            if (kind == 'allow_once') break;
          }
        }
      }
      final outcome = chosenOptionId != null
          ? <String, Object?>{'outcome': 'selected', 'optionId': chosenOptionId}
          : const <String, Object?>{'outcome': 'cancelled'};
      transport.writeLine(
        jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': requestId,
          'result': <String, Object?>{'outcome': outcome},
        }),
      );
      return;
    }

    // Responder error "Method not found" para solicitudes no soportadas para no
    // dejar bloqueado al agente esperando una respuesta JSON-RPC.
    transport.writeLine(
      jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': requestId,
        'error': const <String, Object?>{
          'code': -32601,
          'message': 'Method not supported by client',
        },
      }),
    );
  }

  void _handleProcessClosed() {
    final stderrText = _stderrBuffer.toString().trim();
    final errMsg = stderrText.isNotEmpty
        ? 'El proceso Copilot ACP terminó inesperadamente: $stderrText'
        : 'El proceso Copilot ACP se cerró inesperadamente.';
    _processInitialized = false;
    processReadyNotifier.value = false;
    _processCwd = null;
    _conversations.clear();
    _pendingSessionCreates.clear();
    _activeTurnsBySessionId.clear();
    _transport = null;
    final pending = Map<int, Completer<Map<String, dynamic>>>.from(
      _pendingRequests,
    );
    _pendingRequests.clear();
    for (final completer in pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(CopilotCliException(errMsg));
      }
    }
  }

  CopilotTurnUsage? _parseUsage(Map<String, dynamic>? usageMap) {
    if (usageMap == null || usageMap.isEmpty) return null;
    int asInt(Object? v) => v is num ? v.toInt() : (int.tryParse('$v') ?? 0);

    final inputTokens = asInt(usageMap['inputTokens']);
    final outputTokens = asInt(usageMap['outputTokens']);
    final cachedRead = asInt(
      usageMap['cachedReadTokens'] ??
          usageMap['cachedInputTokens'] ??
          usageMap['cacheReadTokens'],
    );
    if (inputTokens == 0 && outputTokens == 0 && cachedRead == 0) return null;

    return CopilotTurnUsage(
      inputTokens: inputTokens,
      outputTokens: outputTokens,
      cachedInputTokens: cachedRead,
    );
  }
}

/// Estado interno de un turno `session/prompt` en ejecución dentro de
/// [CopilotAcpSession]. Traduce las notificaciones `session/update` de ACP al
/// mismo formato [CopilotStreamEvent] y [CopilotActivityStep] que usa
/// `WorkItemCopilotDialog`.
class _ActiveAcpTurn {
  _ActiveAcpTurn({this.onEvent, this.defaultModel});

  final void Function(CopilotStreamEvent event)? onEvent;
  final String? defaultModel;

  final StringBuffer _textBuffer = StringBuffer();
  final List<CopilotActivityStep> steps = <CopilotActivityStep>[];
  final Map<String, int> _stepIndexById = <String, int>{};
  final List<CopilotAskQuestion> capturedQuestions = <CopilotAskQuestion>[];

  String? _activeMessageId;
  String? modelUsed;
  bool cancelled = false;

  String get text => _textBuffer.toString();

  void markCancelled() {
    cancelled = true;
  }

  void handleUpdate(Map<String, dynamic> update) {
    final kind = update['sessionUpdate']?.toString() ?? '';
    final now = DateTime.now();

    switch (kind) {
      case 'agent_message_chunk':
        final content = update['content'];
        final delta = content is Map ? (content['text']?.toString() ?? '') : '';
        final msgId = update['messageId']?.toString();
        if (msgId != null &&
            _activeMessageId != null &&
            msgId != _activeMessageId) {
          // Nuevo mensaje del asistente (p. ej. tras ejecutar una herramienta):
          // archivamos cualquier narración previa y empezamos la respuesta limpia.
          _archiveIntermediateText(now);
          _activeMessageId = msgId;
          _textBuffer.clear();
          _emit(
            const CopilotStreamEvent(
              type: CopilotStreamEventType.textReplaced,
              text: '',
            ),
          );
        } else if (msgId != null && _activeMessageId == null) {
          _activeMessageId = msgId;
        }
        if (delta.isNotEmpty) {
          _textBuffer.write(delta);
          _emit(
            CopilotStreamEvent(
              type: CopilotStreamEventType.textDelta,
              text: delta,
            ),
          );
        }
        break;

      case 'agent_thought_chunk':
        final content = update['content'];
        final thought = content is Map
            ? (content['text']?.toString() ?? '').trim()
            : '';
        if (thought.isNotEmpty) {
          const thoughtId = 'acp_thought';
          if (!_stepIndexById.containsKey(thoughtId)) {
            _upsertStep(
              CopilotActivityStep(
                id: thoughtId,
                kind: CopilotActivityKind.thinking,
                title: 'Razonando…',
                detail: thought.length > 140
                    ? '${thought.substring(0, 140)}…'
                    : thought,
                status: CopilotActivityStatus.running,
                startedAt: now,
              ),
            );
          }
        }
        break;

      case 'tool_call':
        _finishStepIfRunning('acp_thought', now);
        _archiveIntermediateText(now);
        final callId =
            update['toolCallId']?.toString() ??
            'acp_tool_${steps.length}_${now.microsecondsSinceEpoch}';
        final title = update['title']?.toString().trim();
        final rawToolName =
            update['toolName']?.toString().trim() ??
            update['kind']?.toString().trim() ??
            'tool';
        final rawInput = update['rawInput'];
        final isMcp =
            rawToolName.contains('__') ||
            rawToolName.toLowerCase().contains('mcp') ||
            (title != null && title.toLowerCase().contains('mcp'));

        if (_isAskQuestionToolName(rawToolName) ||
            (title != null && _isAskQuestionToolName(title))) {
          final parsedQ = CopilotAskQuestionParser.parseFromToolArguments(
            rawInput,
            baseIndex: capturedQuestions.length,
          );
          if (parsedQ.isNotEmpty) {
            capturedQuestions.addAll(parsedQ);
          }
        }

        final displayTitle = (title != null && title.isNotEmpty)
            ? title
            : 'Ejecutando $rawToolName';

        _upsertStep(
          CopilotActivityStep(
            id: callId,
            kind: isMcp
                ? CopilotActivityKind.mcpCall
                : CopilotActivityKind.toolCall,
            title: displayTitle,
            status: CopilotActivityStatus.running,
            startedAt: now,
            toolName: rawToolName,
          ),
        );
        break;

      case 'tool_call_update':
        final callId = update['toolCallId']?.toString();
        if (callId == null) break;
        final statusStr = update['status']?.toString().toLowerCase() ?? '';
        final newTitle = update['title']?.toString().trim();
        final rawInputUpdate = update['rawInput'];
        final idx = _stepIndexById[callId];
        if (rawInputUpdate != null) {
          final existingToolName = idx != null
              ? (steps[idx].toolName ?? '')
              : '';
          if (_isAskQuestionToolName(existingToolName) ||
              (newTitle != null && _isAskQuestionToolName(newTitle))) {
            final parsedQ = CopilotAskQuestionParser.parseFromToolArguments(
              rawInputUpdate,
              baseIndex: capturedQuestions.length,
            );
            for (final q in parsedQ) {
              if (!capturedQuestions.any((e) => e.question == q.question)) {
                capturedQuestions.add(q);
              }
            }
          }
        }
        if (idx == null) {
          if (newTitle != null && newTitle.isNotEmpty) {
            _upsertStep(
              CopilotActivityStep(
                id: callId,
                kind: CopilotActivityKind.toolCall,
                title: newTitle,
                status: _mapToolStatus(statusStr),
                startedAt: now,
                durationMs: _isTerminalStatus(statusStr) ? 0 : null,
              ),
            );
          }
          break;
        }
        final existing = steps[idx];
        final mappedStatus = _mapToolStatus(statusStr);
        final updated = existing.copyWith(
          title: (newTitle != null && newTitle.isNotEmpty)
              ? newTitle
              : existing.title,
          status: mappedStatus,
          durationMs: _isTerminalStatus(statusStr)
              ? now.difference(existing.startedAt).inMilliseconds
              : existing.durationMs,
        );
        steps[idx] = updated;
        _emit(
          CopilotStreamEvent(
            type: CopilotStreamEventType.stepUpdated,
            step: updated,
          ),
        );
        break;

      case 'config_option_update':
        final opts = update['configOptions'];
        if (opts is List) {
          for (final item in opts) {
            if (item is Map && item['id'] == 'model') {
              final val = item['currentValue']?.toString().trim();
              if (val != null && val.isNotEmpty) {
                modelUsed = val;
              }
            }
          }
        }
        break;

      default:
        break;
    }
  }

  void finish(DateTime ts) {
    for (var i = 0; i < steps.length; i++) {
      if (steps[i].status == CopilotActivityStatus.running) {
        final updated = steps[i].copyWith(
          status: CopilotActivityStatus.completed,
          durationMs: ts.difference(steps[i].startedAt).inMilliseconds,
        );
        steps[i] = updated;
        _emit(
          CopilotStreamEvent(
            type: CopilotStreamEventType.stepUpdated,
            step: updated,
          ),
        );
      }
    }
  }

  void _archiveIntermediateText(DateTime ts) {
    final current = _textBuffer.toString().trim();
    if (current.isEmpty) return;
    final preview = current.length > 160
        ? '${current.substring(0, 160)}…'
        : current;
    _upsertStep(
      CopilotActivityStep(
        id: 'acp_note_${steps.length}_${ts.microsecondsSinceEpoch}',
        kind: CopilotActivityKind.thinking,
        title: preview,
        status: CopilotActivityStatus.completed,
        startedAt: ts,
        durationMs: 0,
      ),
    );
  }

  static bool _isAskQuestionToolName(String raw) {
    final normalized = raw.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
    return normalized == 'askuser' ||
        normalized == 'askquestion' ||
        normalized == 'askquestions' ||
        normalized == 'vscodeaskquestions' ||
        normalized.endsWith('askuser') ||
        normalized.endsWith('askquestion') ||
        normalized.endsWith('askquestions');
  }

  void _finishStepIfRunning(String id, DateTime ts) {
    final idx = _stepIndexById[id];
    if (idx == null) return;
    if (steps[idx].status == CopilotActivityStatus.running) {
      final updated = steps[idx].copyWith(
        status: CopilotActivityStatus.completed,
        durationMs: ts.difference(steps[idx].startedAt).inMilliseconds,
      );
      steps[idx] = updated;
      _emit(
        CopilotStreamEvent(
          type: CopilotStreamEventType.stepUpdated,
          step: updated,
        ),
      );
    }
  }

  void _upsertStep(CopilotActivityStep step) {
    final existingIdx = _stepIndexById[step.id];
    if (existingIdx != null) {
      steps[existingIdx] = step;
      _emit(
        CopilotStreamEvent(
          type: CopilotStreamEventType.stepUpdated,
          step: step,
        ),
      );
    } else {
      _stepIndexById[step.id] = steps.length;
      steps.add(step);
      _emit(
        CopilotStreamEvent(
          type: CopilotStreamEventType.stepStarted,
          step: step,
        ),
      );
    }
  }

  CopilotActivityStatus _mapToolStatus(String status) {
    return switch (status) {
      'completed' || 'done' || 'success' => CopilotActivityStatus.completed,
      'failed' || 'error' || 'cancelled' => CopilotActivityStatus.failed,
      _ => CopilotActivityStatus.running,
    };
  }

  bool _isTerminalStatus(String status) =>
      status == 'completed' ||
      status == 'done' ||
      status == 'success' ||
      status == 'failed' ||
      status == 'error' ||
      status == 'cancelled';

  void _emit(CopilotStreamEvent event) {
    onEvent?.call(event);
  }
}

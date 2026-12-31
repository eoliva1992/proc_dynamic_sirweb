import 'dart:async';
import 'dart:io';

import 'copilot_ask_question.dart';
import 'copilot_tool_enable_request.dart';
import 'copilot_usage.dart';

export 'copilot_ask_question.dart';
export 'copilot_tool_enable_request.dart';
export 'copilot_usage.dart';

/// Modo de operación del agente de GitHub Copilot CLI (`--mode`).
enum CopilotChatMode {
  agent(
    label: 'Agente',
    shortLabel: 'Agente',
    description: 'Modo estándar: consulta herramientas, MCPs y responde.',
    cliFlagValue: null,
  ),
  plan(
    label: 'Plan',
    shortLabel: 'Plan',
    description:
        'Modo planificación (--plan): analiza y propone un plan sin ejecutar cambios.',
    cliFlagValue: 'plan',
  ),
  autopilot(
    label: 'Autopilot',
    shortLabel: 'Autopilot',
    description:
        'Modo autónomo (--mode autopilot): encadena pasos hasta completar la tarea.',
    cliFlagValue: 'autopilot',
  );

  final String label;
  final String shortLabel;
  final String description;
  final String? cliFlagValue;

  const CopilotChatMode({
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.cliFlagValue,
  });

  static CopilotChatMode parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotChatMode.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotChatMode.agent;
  }
}

/// Nivel de esfuerzo de razonamiento del modelo (`--reasoning-effort`).
enum CopilotReasoningEffort {
  auto(
    label: 'Auto',
    shortLabel: 'Auto',
    description: 'Usa el nivel de razonamiento predeterminado del modelo.',
    cliValue: null,
  ),
  low(
    label: 'Bajo',
    shortLabel: 'Bajo',
    description: 'Respuestas más rápidas con razonamiento ligero.',
    cliValue: 'low',
  ),
  medium(
    label: 'Medio',
    shortLabel: 'Medio',
    description: 'Equilibrio entre velocidad y profundidad de análisis.',
    cliValue: 'medium',
  ),
  high(
    label: 'Alto',
    shortLabel: 'Alto',
    description: 'Análisis más profundo para tareas complejas.',
    cliValue: 'high',
  ),
  xhigh(
    label: 'Máximo',
    shortLabel: 'Máx',
    description: 'Máximo esfuerzo de razonamiento disponible para el modelo.',
    cliValue: 'xhigh',
  );

  final String label;
  final String shortLabel;
  final String description;
  final String? cliValue;

  const CopilotReasoningEffort({
    required this.label,
    required this.shortLabel,
    required this.description,
    required this.cliValue,
  });

  static CopilotReasoningEffort parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotReasoningEffort.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotReasoningEffort.auto;
  }
}

/// Nivel de permisos para herramientas, rutas y URLs en sesiones no interactivas.
enum CopilotPermissionLevel {
  allowTools(
    label: 'Permitir herramientas',
    shortLabel: 'Herramientas',
    description:
        'Autoriza herramientas y MCPs (--allow-all-tools) respetando tus bloqueos (--deny-tool).',
  ),
  allowAll(
    label: 'Permitir todo (YOLO)',
    shortLabel: 'YOLO',
    description:
        'Autoriza herramientas, rutas y URLs (--yolo) respetando tus bloqueos (--deny-tool).',
  ),
  restricted(
    label: 'Restringido',
    shortLabel: 'Restringido',
    description:
        'No autoriza herramientas automáticamente en sesiones no interactivas.',
  );

  final String label;
  final String shortLabel;
  final String description;

  const CopilotPermissionLevel({
    required this.label,
    required this.shortLabel,
    required this.description,
  });

  static CopilotPermissionLevel parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotPermissionLevel.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotPermissionLevel.allowTools;
  }
}

/// Configuración local para enlazar GitHub Copilot Business / Enterprise
/// mediante GitHub Copilot CLI (`copilot`).
class CopilotConfig {
  /// Ruta o nombre del ejecutable de GitHub Copilot CLI.
  final String cliPath;

  /// Modelo a solicitar mediante `--model`. Si está vacío o es `'default'`,
  /// se usa el modelo predeterminado configurado en la cuenta empresarial.
  final String model;

  /// Tiempo máximo de espera por consulta en segundos.
  final int timeoutSeconds;

  /// Si es `true`, incluye los comentarios del Work Item en el contexto.
  final bool includeComments;

  /// Si es `true`, incluye las relaciones (padres, hijos, PRs, commits) en el contexto.
  final bool includeRelations;

  /// Si es `true`, incluye los builds y releases asociados al Work Item.
  final bool includePipelines;

  /// Instrucciones corporativas adicionales opcionales (p. ej. criterios internos
  /// de pase a QA/Prod en SirWeb).
  final String extraInstructions;

  /// Ruta local del proyecto de operaciones que contiene `.github/`
  /// (orquestador, agentes e instrucciones).
  final String operationsProjectPath;

  /// ID del orquestador/agente predeterminado del proyecto de operaciones.
  /// Vacío significa usar el orquestador detectado automáticamente.
  final String selectedAgentId;

  /// Permite ejecutar Copilot CLI usando los servidores MCP y las instrucciones
  /// configuradas en el proyecto de operaciones.
  final bool enableMcpServers;

  /// Mapa de estado habilitado/deshabilitado por clave de servidor MCP.
  /// Si una clave no está presente se asume `true`.
  final Map<String, bool> mcpServerEnabled;

  /// Mapa de herramientas MCP explícitamente deshabilitadas por servidor
  /// (`serverKey -> lista de nombres de herramienta`).
  final Map<String, List<String>> disabledMcpTools;

  /// Modo de ejecución del agente en el chat (`agent`, `plan`, `autopilot`).
  final CopilotChatMode chatMode;

  /// Nivel de esfuerzo de razonamiento (`auto`, `low`, `medium`, `high`, `xhigh`).
  final CopilotReasoningEffort reasoningEffort;

  /// Nivel de permisos para herramientas/MCPs en modo no interactivo.
  final CopilotPermissionLevel permissionLevel;

  /// Ambiente de base de datos predeterminado para análisis de lectura
  /// (p. ej. `''` = preguntar, `'QA'`, `'Desa'`, `'Replica'`, `'Prod'`).
  final String defaultDatabaseEnv;

  /// Cuando es `true`, bloquea `sqlcl-mcp-server` en el análisis inicial
  /// (`/find`) mediante `--disable-mcp-server` para garantizar que Copilot use
  /// `Sirweb-MCP-Server` como motor prioritario sin desviarse al fallback SQLcl.
  final bool prioritizeSirwebMcp;

  /// Si es `true`, lee automáticamente en voz alta cada respuesta de la IA al
  /// finalizar el turno.
  final bool ttsAutoRead;

  /// Nombre corto de la voz neuronal en español de Microsoft Edge TTS
  /// (`es-DO-RamonaNeural`, `es-DO-EmilioNeural` o `es-MX-DaliaNeural`).
  final String ttsVoice;

  /// Velocidad de lectura de la voz (`0.75` a `1.50`, `1.0` = normal).
  final double ttsRate;

  /// Si es `true`, pide a Copilot reescribir la respuesta en un resumen hablado
  /// natural en español antes de sintetizar el audio.
  final bool ttsAiSpokenSummary;

  const CopilotConfig({
    this.cliPath = 'copilot',
    this.model = 'default',
    this.timeoutSeconds = 120,
    this.includeComments = true,
    this.includeRelations = true,
    this.includePipelines = true,
    this.extraInstructions = '',
    this.operationsProjectPath = '',
    this.selectedAgentId = '',
    this.enableMcpServers = true,
    this.mcpServerEnabled = const <String, bool>{},
    this.disabledMcpTools = const <String, List<String>>{},
    this.chatMode = CopilotChatMode.agent,
    this.reasoningEffort = CopilotReasoningEffort.auto,
    this.permissionLevel = CopilotPermissionLevel.allowTools,
    this.defaultDatabaseEnv = '',
    this.prioritizeSirwebMcp = true,
    this.ttsAutoRead = true,
    this.ttsVoice = defaultTtsVoice,
    this.ttsRate = 1.0,
    this.ttsAiSpokenSummary = true,
  });

  static const String defaultTtsVoice = 'es-DO-RamonaNeural';

  /// 3 voces neuronales en español configurables de Microsoft Edge TTS.
  static const List<({String id, String label})> ttsVoiceOptions =
      <({String id, String label})>[
        (id: 'es-DO-RamonaNeural', label: 'Ramona — Español (Rep. Dominicana)'),
        (id: 'es-DO-EmilioNeural', label: 'Emilio — Español (Rep. Dominicana)'),
        (id: 'es-MX-DaliaNeural', label: 'Dalia — Español (México)'),
      ];

  static const List<String> databaseEnvOptions = <String>[
    '',
    'Desa',
    'Demo',
    'QA',
    'Replica',
    'Prod',
  ];

  static const List<String> suggestedModels = <String>[
    'default',
    'claude-sonnet-4',
    'claude-sonnet-4.5',
    'gpt-5',
    'gpt-4.1',
    'gemini-2.5-pro',
  ];

  String get effectiveCliPath {
    final trimmed = cliPath.trim();
    return trimmed.isEmpty ? 'copilot' : trimmed;
  }

  String? get effectiveModelArg {
    final trimmed = model.trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'default') {
      return null;
    }
    return trimmed;
  }

  int get effectiveTimeoutSeconds => timeoutSeconds.clamp(15, 600);

  String get effectiveTtsVoice {
    final trimmed = ttsVoice.trim();
    for (final opt in ttsVoiceOptions) {
      if (opt.id == trimmed) return opt.id;
    }
    return defaultTtsVoice;
  }

  double get effectiveTtsRate => ttsRate.clamp(0.75, 1.5).toDouble();

  bool get hasOperationsProject => operationsProjectPath.trim().isNotEmpty;

  bool isMcpServerEnabled(String serverKey) =>
      mcpServerEnabled[serverKey] ?? true;

  Set<String> disabledToolsForServer(String serverKey) =>
      (disabledMcpTools[serverKey] ?? const <String>[]).toSet();

  CopilotConfig copyWith({
    String? cliPath,
    String? model,
    CopilotChatMode? chatMode,
    CopilotReasoningEffort? reasoningEffort,
    CopilotPermissionLevel? permissionLevel,
    String? defaultDatabaseEnv,
    bool? prioritizeSirwebMcp,
    bool? ttsAutoRead,
    String? ttsVoice,
    double? ttsRate,
    bool? ttsAiSpokenSummary,
    int? timeoutSeconds,
    bool? includeComments,
    bool? includeRelations,
    bool? includePipelines,
    String? extraInstructions,
    String? operationsProjectPath,
    String? selectedAgentId,
    bool? enableMcpServers,
    Map<String, bool>? mcpServerEnabled,
    Map<String, List<String>>? disabledMcpTools,
  }) {
    return CopilotConfig(
      cliPath: cliPath ?? this.cliPath,
      model: model ?? this.model,
      chatMode: chatMode ?? this.chatMode,
      reasoningEffort: reasoningEffort ?? this.reasoningEffort,
      permissionLevel: permissionLevel ?? this.permissionLevel,
      defaultDatabaseEnv: defaultDatabaseEnv ?? this.defaultDatabaseEnv,
      prioritizeSirwebMcp: prioritizeSirwebMcp ?? this.prioritizeSirwebMcp,
      ttsAutoRead: ttsAutoRead ?? this.ttsAutoRead,
      ttsVoice: ttsVoice ?? this.ttsVoice,
      ttsRate: ttsRate ?? this.ttsRate,
      ttsAiSpokenSummary: ttsAiSpokenSummary ?? this.ttsAiSpokenSummary,
      timeoutSeconds: timeoutSeconds ?? this.timeoutSeconds,
      includeComments: includeComments ?? this.includeComments,
      includeRelations: includeRelations ?? this.includeRelations,
      includePipelines: includePipelines ?? this.includePipelines,
      extraInstructions: extraInstructions ?? this.extraInstructions,
      operationsProjectPath:
          operationsProjectPath ?? this.operationsProjectPath,
      selectedAgentId: selectedAgentId ?? this.selectedAgentId,
      enableMcpServers: enableMcpServers ?? this.enableMcpServers,
      mcpServerEnabled: mcpServerEnabled ?? this.mcpServerEnabled,
      disabledMcpTools: disabledMcpTools ?? this.disabledMcpTools,
    );
  }
}

/// Modelo de IA disponible en la cuenta autenticada de GitHub Copilot CLI.
class CopilotModelInfo {
  final String id;
  final String name;
  final String description;
  final String? usageMultiplier;
  final String? priceCategory;
  final bool isCurrentDefault;

  const CopilotModelInfo({
    required this.id,
    required this.name,
    this.description = '',
    this.usageMultiplier,
    this.priceCategory,
    this.isCurrentDefault = false,
  });

  String get displayLabel {
    if (usageMultiplier != null && usageMultiplier!.isNotEmpty) {
      return '$name ($usageMultiplier)';
    }
    return name;
  }

  String get subtitle {
    final parts = <String>[
      if (id.isNotEmpty) id,
      if (description.isNotEmpty && description != name) description,
    ];
    return parts.join(' · ');
  }
}

/// Estado de detección y autenticación de GitHub Copilot CLI en el equipo local.
class CopilotCliStatus {
  final bool installed;
  final bool authenticated;
  final String cliPath;
  final String? cliVersion;
  final String? accountLogin;
  final int? latencyMs;
  final String? errorMessage;
  final DateTime checkedAt;

  const CopilotCliStatus({
    required this.installed,
    required this.authenticated,
    required this.cliPath,
    this.cliVersion,
    this.accountLogin,
    this.latencyMs,
    this.errorMessage,
    required this.checkedAt,
  });

  bool get isReady => installed && authenticated;

  String get shortLabel {
    if (isReady) {
      if (accountLogin != null && accountLogin!.isNotEmpty) {
        return 'Enlazado ($accountLogin)';
      }
      return 'Enlazado';
    }
    if (installed) return 'Sin autenticar';
    return 'CLI no encontrado';
  }
}

/// Presets de análisis disponibles sobre un Work Item de Azure DevOps.
enum WorkItemAnalysisPreset {
  initialFind,
  summaryAndRisks,
  qaProdChecklist,
  customQuestion;

  String get label => switch (this) {
    WorkItemAnalysisPreset.initialFind => 'Análisis inicial (/find -az:wi)',
    WorkItemAnalysisPreset.summaryAndRisks =>
      'Resumen, riesgos y próximos pasos',
    WorkItemAnalysisPreset.qaProdChecklist =>
      'Checklist de calidad / pase a QA-Prod',
    WorkItemAnalysisPreset.customQuestion => 'Pregunta personalizada',
  };

  String get shortLabel => switch (this) {
    WorkItemAnalysisPreset.initialFind => '/find -az:wi',
    WorkItemAnalysisPreset.summaryAndRisks => 'Resumen y riesgos',
    WorkItemAnalysisPreset.qaProdChecklist => 'Checklist QA/Prod',
    WorkItemAnalysisPreset.customQuestion => 'Consulta libre',
  };

  static WorkItemAnalysisPreset? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final v in WorkItemAnalysisPreset.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

enum CopilotChatRole {
  user,
  assistant,
  system;

  static CopilotChatRole parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotChatRole.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotChatRole.assistant;
  }
}

/// Tipo de paso ejecutado por GitHub Copilot CLI durante una consulta.
enum CopilotActivityKind {
  phase,
  thinking,
  toolCall,
  mcpCall,
  info,
  error;

  static CopilotActivityKind parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotActivityKind.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotActivityKind.info;
  }
}

/// Estado de un paso de actividad de GitHub Copilot CLI.
enum CopilotActivityStatus {
  running,
  completed,
  failed;

  static CopilotActivityStatus parseOrDefault(String? raw) {
    if (raw != null) {
      for (final v in CopilotActivityStatus.values) {
        if (v.name == raw) return v;
      }
    }
    return CopilotActivityStatus.completed;
  }
}

/// Paso individual de actividad observado durante una ejecución de Copilot CLI
/// (fase de inicio, consulta al modelo, llamada a herramienta o servidor MCP).
class CopilotActivityStep {
  final String id;
  final CopilotActivityKind kind;
  final String title;
  final String? detail;
  final CopilotActivityStatus status;
  final DateTime startedAt;
  final int? durationMs;
  final String? toolName;
  final String? serverName;

  const CopilotActivityStep({
    required this.id,
    required this.kind,
    required this.title,
    this.detail,
    this.status = CopilotActivityStatus.running,
    required this.startedAt,
    this.durationMs,
    this.toolName,
    this.serverName,
  });

  CopilotActivityStep copyWith({
    CopilotActivityKind? kind,
    String? title,
    String? detail,
    CopilotActivityStatus? status,
    int? durationMs,
    String? toolName,
    String? serverName,
  }) {
    return CopilotActivityStep(
      id: id,
      kind: kind ?? this.kind,
      title: title ?? this.title,
      detail: detail ?? this.detail,
      status: status ?? this.status,
      startedAt: startedAt,
      durationMs: durationMs ?? this.durationMs,
      toolName: toolName ?? this.toolName,
      serverName: serverName ?? this.serverName,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'kind': kind.name,
    'title': title,
    if (detail != null && detail!.isNotEmpty) 'detail': detail,
    'status': status.name,
    'startedAt': startedAt.toIso8601String(),
    if (durationMs != null) 'durationMs': durationMs,
    if (toolName != null && toolName!.isNotEmpty) 'toolName': toolName,
    if (serverName != null && serverName!.isNotEmpty) 'serverName': serverName,
  };

  factory CopilotActivityStep.fromJson(Map<String, dynamic> json) {
    final tsRaw = json['startedAt']?.toString();
    final ts =
        (tsRaw != null ? DateTime.tryParse(tsRaw) : null) ?? DateTime.now();
    final durRaw = json['durationMs'];
    return CopilotActivityStep(
      id: (json['id']?.toString() ?? '').trim().isNotEmpty
          ? json['id'].toString()
          : 'step_${ts.microsecondsSinceEpoch}',
      kind: CopilotActivityKind.parseOrDefault(json['kind']?.toString()),
      title: json['title']?.toString() ?? '',
      detail: json['detail']?.toString(),
      status: CopilotActivityStatus.parseOrDefault(json['status']?.toString()),
      startedAt: ts,
      durationMs: durRaw is int
          ? durRaw
          : (durRaw is num ? durRaw.toInt() : null),
      toolName: json['toolName']?.toString(),
      serverName: json['serverName']?.toString(),
    );
  }
}

/// Tipo de evento emitido en tiempo real por [CopilotCliService.runPrompt].
enum CopilotStreamEventType {
  stepStarted,
  stepUpdated,
  stepFinished,
  textDelta,
  textReplaced,
  statusMessage,
}

/// Evento en vivo emitido durante la ejecución de un prompt en Copilot CLI.
class CopilotStreamEvent {
  final CopilotStreamEventType type;
  final CopilotActivityStep? step;
  final String? text;

  const CopilotStreamEvent({required this.type, this.step, this.text});
}

/// Snapshot Git no invasivo tomado justo antes de ejecutar un turno del chat.
/// Permite revertir archivos modificados en el proyecto de operaciones al
/// volver a este punto del historial o sobreescribir la petición.
class CopilotTurnCheckpoint {
  final String gitRepoPath;
  final String commitHash;
  final String refName;
  final String? branchName;
  final DateTime capturedAt;
  final bool hadUncommittedChanges;

  const CopilotTurnCheckpoint({
    required this.gitRepoPath,
    required this.commitHash,
    required this.refName,
    this.branchName,
    required this.capturedAt,
    this.hadUncommittedChanges = false,
  });

  bool get isValid =>
      gitRepoPath.trim().isNotEmpty && commitHash.trim().isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'gitRepoPath': gitRepoPath,
    'commitHash': commitHash,
    'refName': refName,
    if (branchName != null && branchName!.trim().isNotEmpty)
      'branchName': branchName,
    'capturedAt': capturedAt.toIso8601String(),
    if (hadUncommittedChanges) 'hadUncommittedChanges': true,
  };

  factory CopilotTurnCheckpoint.fromJson(Map<String, dynamic> json) {
    final tsRaw = json['capturedAt']?.toString();
    final ts =
        (tsRaw != null ? DateTime.tryParse(tsRaw) : null) ?? DateTime.now();
    return CopilotTurnCheckpoint(
      gitRepoPath: json['gitRepoPath']?.toString() ?? '',
      commitHash: json['commitHash']?.toString() ?? '',
      refName: json['refName']?.toString() ?? '',
      branchName: json['branchName']?.toString(),
      capturedAt: ts,
      hadUncommittedChanges: json['hadUncommittedChanges'] == true,
    );
  }
}

/// Archivo o imagen adjuntado por el usuario a un mensaje del chat de GitHub Copilot.
///
/// Los bytes se persisten en disco local (`CopilotAttachmentStore`); en
/// `SharedPreferences` solo se guardan estos metadatos ligeros.
class CopilotImageAttachment {
  final String id;
  final String fileName;
  final String mimeType;
  final String localPath;
  final int sizeBytes;

  const CopilotImageAttachment({
    required this.id,
    required this.fileName,
    required this.mimeType,
    required this.localPath,
    required this.sizeBytes,
  });

  bool get isValid =>
      fileName.trim().isNotEmpty &&
      mimeType.trim().isNotEmpty &&
      localPath.trim().isNotEmpty;

  /// Indica si el adjunto es una imagen (según MIME type o extensión).
  bool get isImage => mimeType.toLowerCase().startsWith('image/');

  /// Extensión del archivo en minúsculas sin punto (o cadena vacía si no tiene).
  String get extension {
    final trimmed = fileName.trim();
    final dot = trimmed.lastIndexOf('.');
    if (dot < 0 || dot == trimmed.length - 1) return '';
    return trimmed.substring(dot + 1).toLowerCase();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'fileName': fileName,
    'mimeType': mimeType,
    'localPath': localPath,
    'sizeBytes': sizeBytes,
  };

  factory CopilotImageAttachment.fromJson(Map<String, dynamic> json) {
    final sizeRaw = json['sizeBytes'];
    final size = sizeRaw is int
        ? sizeRaw
        : (sizeRaw is num ? sizeRaw.toInt() : 0);
    return CopilotImageAttachment(
      id: (json['id']?.toString() ?? '').trim(),
      fileName: (json['fileName']?.toString() ?? '').trim(),
      mimeType: (json['mimeType']?.toString() ?? 'application/octet-stream')
          .trim(),
      localPath: (json['localPath']?.toString() ?? '').trim(),
      sizeBytes: size < 0 ? 0 : size,
    );
  }
}

/// Mensaje dentro del chat interactivo de análisis sobre un Work Item.
class CopilotChatMessage {
  final String id;
  final CopilotChatRole role;
  final String content;
  final DateTime timestamp;
  final WorkItemAnalysisPreset? preset;
  final int? durationMs;
  final bool isError;
  final bool isPinned;
  final List<CopilotActivityStep> activitySteps;
  final CopilotAskQuestionBundle? askQuestion;
  final CopilotToolEnableRequest? toolEnableRequest;
  final CopilotTurnCheckpoint? checkpoint;
  final List<CopilotImageAttachment> attachments;

  const CopilotChatMessage({
    required this.id,
    required this.role,
    required this.content,
    required this.timestamp,
    this.preset,
    this.durationMs,
    this.isError = false,
    this.isPinned = false,
    this.activitySteps = const <CopilotActivityStep>[],
    this.askQuestion,
    this.toolEnableRequest,
    this.checkpoint,
    this.attachments = const <CopilotImageAttachment>[],
  });

  CopilotChatMessage copyWith({
    String? content,
    DateTime? timestamp,
    WorkItemAnalysisPreset? preset,
    int? durationMs,
    bool? isError,
    bool? isPinned,
    List<CopilotActivityStep>? activitySteps,
    CopilotAskQuestionBundle? askQuestion,
    CopilotToolEnableRequest? toolEnableRequest,
    CopilotTurnCheckpoint? checkpoint,
    List<CopilotImageAttachment>? attachments,
  }) {
    return CopilotChatMessage(
      id: id,
      role: role,
      content: content ?? this.content,
      timestamp: timestamp ?? this.timestamp,
      preset: preset ?? this.preset,
      durationMs: durationMs ?? this.durationMs,
      isError: isError ?? this.isError,
      isPinned: isPinned ?? this.isPinned,
      activitySteps: activitySteps ?? this.activitySteps,
      askQuestion: askQuestion ?? this.askQuestion,
      toolEnableRequest: toolEnableRequest ?? this.toolEnableRequest,
      checkpoint: checkpoint ?? this.checkpoint,
      attachments: attachments ?? this.attachments,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'role': role.name,
    'content': content,
    'timestamp': timestamp.toIso8601String(),
    if (preset != null) 'preset': preset!.name,
    if (durationMs != null) 'durationMs': durationMs,
    if (isError) 'isError': true,
    if (isPinned) 'isPinned': true,
    if (activitySteps.isNotEmpty)
      'activitySteps': activitySteps
          .map((s) => s.toJson())
          .toList(growable: false),
    if (askQuestion != null && askQuestion!.questions.isNotEmpty)
      'askQuestion': askQuestion!.toJson(),
    if (toolEnableRequest != null && toolEnableRequest!.isValid)
      'toolEnableRequest': toolEnableRequest!.toJson(),
    if (checkpoint != null && checkpoint!.isValid)
      'checkpoint': checkpoint!.toJson(),
    if (attachments.isNotEmpty)
      'attachments': attachments
          .where((a) => a.isValid)
          .map((a) => a.toJson())
          .toList(growable: false),
  };

  factory CopilotChatMessage.fromJson(Map<String, dynamic> json) {
    final tsRaw = json['timestamp']?.toString();
    final ts =
        (tsRaw != null ? DateTime.tryParse(tsRaw) : null) ?? DateTime.now();
    final durRaw = json['durationMs'];
    final rawSteps = json['activitySteps'];
    final steps = <CopilotActivityStep>[];
    if (rawSteps is List) {
      for (final item in rawSteps) {
        if (item is Map) {
          steps.add(
            CopilotActivityStep.fromJson(Map<String, dynamic>.from(item)),
          );
        }
      }
    }
    CopilotAskQuestionBundle? askQuestion;
    final rawAsk = json['askQuestion'];
    if (rawAsk is Map) {
      final parsed = CopilotAskQuestionBundle.fromJson(
        Map<String, dynamic>.from(rawAsk),
      );
      if (parsed.questions.isNotEmpty) {
        askQuestion = parsed;
      }
    }
    CopilotToolEnableRequest? toolEnableRequest;
    final rawToolReq = json['toolEnableRequest'];
    if (rawToolReq is Map) {
      final parsed = CopilotToolEnableRequest.fromJson(
        Map<String, dynamic>.from(rawToolReq),
      );
      if (parsed.isValid) {
        toolEnableRequest = parsed;
      }
    }
    CopilotTurnCheckpoint? checkpoint;
    final rawCheckpoint = json['checkpoint'];
    if (rawCheckpoint is Map) {
      final parsed = CopilotTurnCheckpoint.fromJson(
        Map<String, dynamic>.from(rawCheckpoint),
      );
      if (parsed.isValid) {
        checkpoint = parsed;
      }
    }
    final rawAttachments = json['attachments'];
    final parsedAttachments = <CopilotImageAttachment>[];
    if (rawAttachments is List) {
      for (final item in rawAttachments) {
        if (item is Map) {
          final parsed = CopilotImageAttachment.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (parsed.isValid) {
            parsedAttachments.add(parsed);
          }
        }
      }
    }
    return CopilotChatMessage(
      id: (json['id']?.toString() ?? '').trim().isNotEmpty
          ? json['id'].toString()
          : 'msg_${ts.microsecondsSinceEpoch}',
      role: CopilotChatRole.parseOrDefault(json['role']?.toString()),
      content: json['content']?.toString() ?? '',
      timestamp: ts,
      preset: WorkItemAnalysisPreset.tryParse(json['preset']?.toString()),
      durationMs: durRaw is int
          ? durRaw
          : (durRaw is num ? durRaw.toInt() : null),
      isError: json['isError'] == true,
      isPinned: json['isPinned'] == true,
      activitySteps: List<CopilotActivityStep>.unmodifiable(steps),
      askQuestion: askQuestion,
      toolEnableRequest: toolEnableRequest,
      checkpoint: checkpoint,
      attachments: List<CopilotImageAttachment>.unmodifiable(parsedAttachments),
    );
  }
}

/// Resultado de una ejecución de prompt con GitHub Copilot CLI.
class CopilotPromptResult {
  final String text;
  final int durationMs;
  final String? modelUsed;
  final List<CopilotActivityStep> activitySteps;
  final CopilotAskQuestionBundle? askQuestion;
  final CopilotTurnUsage? usage;
  final String? sessionId;

  const CopilotPromptResult({
    required this.text,
    required this.durationMs,
    this.modelUsed,
    this.activitySteps = const <CopilotActivityStep>[],
    this.askQuestion,
    this.usage,
    this.sessionId,
  });
}

/// Excepción estructurada para errores de detección, autenticación o ejecución
/// de GitHub Copilot CLI.
class CopilotCliException implements Exception {
  final String message;
  final bool isNotInstalled;
  final bool isAuthError;
  final bool isCancelled;
  final bool isTimeout;
  final bool isSessionError;
  final String? rawOutput;

  const CopilotCliException(
    this.message, {
    this.isNotInstalled = false,
    this.isAuthError = false,
    this.isCancelled = false,
    this.isTimeout = false,
    this.isSessionError = false,
    this.rawOutput,
  });

  @override
  String toString() => message;
}

/// Token de cancelación cooperativa para detener procesos de Copilot CLI
/// en curso y limpiar su árbol de procesos en Windows.
class CopilotCancelToken {
  bool _cancelled = false;
  final Completer<void> _cancelledCompleter = Completer<void>();
  final List<Process> _activeProcesses = <Process>[];
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  /// Se completa en cuanto se invoca [cancel]. Permite abortar inmediatamente
  /// cualquier `await` bloqueante (por ejemplo `process.exitCode`) mediante
  /// `Future.any`.
  Future<void> get onCancelled => _cancelledCompleter.future;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void attach(Process process) {
    if (_cancelled) {
      _terminateProcessTree(process);
      return;
    }
    _activeProcesses.add(process);
  }

  void detach(Process process) {
    _activeProcesses.remove(process);
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_cancelledCompleter.isCompleted) {
      _cancelledCompleter.complete();
    }

    final processes = List<Process>.from(_activeProcesses);
    _activeProcesses.clear();
    for (final p in processes) {
      _terminateProcessTree(p);
    }

    final listeners = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } catch (_) {}
    }
  }

  static void _terminateProcessTree(Process process) {
    if (Platform.isWindows) {
      try {
        Process.run('taskkill', ['/F', '/T', '/PID', '${process.pid}']);
      } catch (_) {}
    }
    try {
      if (!process.kill(ProcessSignal.sigkill)) {
        process.kill();
      }
    } catch (_) {
      try {
        process.kill();
      } catch (_) {}
    }
  }
}

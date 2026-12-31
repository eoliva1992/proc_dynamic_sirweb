/// Tipo de activo detectado dentro de un proyecto de operaciones (`.github/`).
enum OperationsAssetKind {
  orchestrator,
  agent,
  instruction,
  skill;

  String get label => switch (this) {
    OperationsAssetKind.orchestrator => 'Orquestador',
    OperationsAssetKind.agent => 'Agente',
    OperationsAssetKind.instruction => 'Instrucción',
    OperationsAssetKind.skill => 'Skill',
  };
}

/// Representa un archivo de orquestador, agente, instrucción o skill cargado
/// desde la carpeta del proyecto de operaciones.
class OperationsAsset {
  final String id;
  final String name;
  final String description;
  final String relativePath;
  final String fullPath;
  final OperationsAssetKind kind;
  final String? applyTo;
  final String content;
  final List<String> declaredTools;
  final DateTime? lastModified;

  const OperationsAsset({
    required this.id,
    required this.name,
    this.description = '',
    required this.relativePath,
    required this.fullPath,
    required this.kind,
    this.applyTo,
    required this.content,
    this.declaredTools = const <String>[],
    this.lastModified,
  });
}

/// Instantánea de los activos de IA encontrados en la carpeta de operaciones.
class OperationsProjectSnapshot {
  final String rootPath;
  final bool exists;
  final OperationsAsset? orchestrator;
  final List<OperationsAsset> agents;
  final List<OperationsAsset> instructions;
  final List<OperationsAsset> skills;
  final DateTime loadedAt;
  final List<String> warnings;

  const OperationsProjectSnapshot({
    required this.rootPath,
    required this.exists,
    this.orchestrator,
    this.agents = const <OperationsAsset>[],
    this.instructions = const <OperationsAsset>[],
    this.skills = const <OperationsAsset>[],
    required this.loadedAt,
    this.warnings = const <String>[],
  });

  List<OperationsAsset> get allAgents => <OperationsAsset>[
    ?orchestrator,
    ...agents,
  ];

  bool get hasAnyAssets =>
      orchestrator != null ||
      agents.isNotEmpty ||
      instructions.isNotEmpty ||
      skills.isNotEmpty;

  int get totalCount =>
      (orchestrator != null ? 1 : 0) +
      agents.length +
      instructions.length +
      skills.length;

  /// Firma determinista basada en las rutas relativas y fechas de modificación
  /// (`lastModified`) de los activos cargados (orquestador, agentes,
  /// instrucciones y skills). Permite detectar ediciones en disco sin releer
  /// el contenido completo y propagar el cambio a `CopilotAcpLaunchSpec`.
  String get assetsSignature {
    if (!exists) return 'missing';
    final entries = <String>[
      if (orchestrator != null) _assetSigEntry(orchestrator!),
      ...agents.map(_assetSigEntry),
      ...instructions.map(_assetSigEntry),
      ...skills.map(_assetSigEntry),
    ]..sort();
    return entries.join('|');
  }

  static String _assetSigEntry(OperationsAsset a) =>
      '${a.relativePath.toLowerCase()}:${a.lastModified?.millisecondsSinceEpoch ?? 0}';

  OperationsAsset? findAgentById(String? id) {
    final trimmed = id?.trim() ?? '';
    if (trimmed.isEmpty) return orchestrator;
    for (final a in allAgents) {
      if (a.id == trimmed || a.name.toLowerCase() == trimmed.toLowerCase()) {
        return a;
      }
    }
    return orchestrator;
  }
}

/// Los 3 servidores MCP requeridos para las operaciones de SirWeb.
enum RequiredMcpId {
  azureDevOps,
  sirweb,
  oracleSqlcl;

  String get displayName => switch (this) {
    RequiredMcpId.azureDevOps => 'Azure DevOps MCP',
    RequiredMcpId.sirweb => 'Sirweb-MCP-Server',
    RequiredMcpId.oracleSqlcl => 'Oracle SQLcl MCP',
  };

  String get shortLabel => switch (this) {
    RequiredMcpId.azureDevOps => 'ADO',
    RequiredMcpId.sirweb => 'SirWeb',
    RequiredMcpId.oracleSqlcl => 'Oracle',
  };

  String get canonicalKey => switch (this) {
    RequiredMcpId.azureDevOps => 'azure-devops',
    RequiredMcpId.sirweb => 'Sirweb-MCP-Server',
    RequiredMcpId.oracleSqlcl => 'sqlcl-mcp-server',
  };

  String get description => switch (this) {
    RequiredMcpId.azureDevOps =>
      'Consulta y gestión de Work Items, repositorios, PRs, pipelines y wiki en Azure DevOps.',
    RequiredMcpId.sirweb =>
      'Servidor MCP interno de SirWeb para procedimientos dinámicos, tickets de despliegue, sesiones SQL y reglas de negocio.',
    RequiredMcpId.oracleSqlcl =>
      'Servidor MCP oficial de Oracle SQLcl para consultas de esquema y ejecución SQL sobre Oracle.',
  };

  List<String> get aliases => switch (this) {
    RequiredMcpId.azureDevOps => const <String>[
      'azure-devops',
      'azure_devops',
      'azuredevops',
      'ado',
      'mcp-azure-devops',
      'azure-devops-mcp',
    ],
    RequiredMcpId.sirweb => const <String>[
      'sirweb-mcp-server',
      'sirweb_mcp_server',
      'sirweb-mcp',
      'sirweb_mcp',
      'sirweb',
      'mcpsirweb',
    ],
    RequiredMcpId.oracleSqlcl => const <String>[
      'sqlcl-mcp-server',
      'sqlcl_mcp_server',
      'sqlcl-mcp',
      'sqlcl',
      'oracle-sqlcl',
      'oracle-mcp',
      'oracle',
    ],
  };

  /// Catálogo base de herramientas conocidas para permitir activar/desactivar
  /// herramientas desde la UI incluso cuando el JSON de configuración no las lista.
  List<String> get defaultTools => switch (this) {
    RequiredMcpId.azureDevOps => const <String>[
      'wit_work_item',
      'wit_work_item_write',
      'wit_work_item_comment_write',
      'wit_query',
      'search_workitem',
      'search_code',
      'repo_pull_request',
      'repo_pull_request_write',
      'repo_file',
      'pipelines_build',
      'pipelines_run',
      'wiki',
    ],
    RequiredMcpId.sirweb => const <String>[
      'buscar_dato',
      'buscar_en_codigo_fuente',
      'buscar_usos_procedimiento',
      'actualizar_procedimiento',
      'cambiar_estado_procedimiento',
      'abrir_sesion_sql',
      'actualizar_work_item_azure_dev_ops',
      'cambiar_estado_work_item',
      'agregar_comentario_work_item',
      'asociar_nota_a_ticket_despliegue',
    ],
    RequiredMcpId.oracleSqlcl => const <String>[
      'connections_list',
      'connect',
      'disconnect',
      'schema_information',
      'sql_run',
      'sqlcl_run',
      'annotation_generate',
    ],
  };

  /// Conjunto curado de herramientas primordiales de solo lectura recomendadas
  /// para mantener bajo el consumo de contexto/tokens y evitar acciones
  /// destructivas por defecto. Si Copilot necesita otra herramienta durante un
  /// chat, podrá recomendar habilitarla temporalmente con un clic.
  List<String> get recommendedTools => switch (this) {
    RequiredMcpId.azureDevOps => const <String>[
      'wit_work_item',
      'wit_query',
      'search_workitem',
      'search_code',
      'repo_pull_request',
      'repo_file',
      'pipelines_build',
      'wiki',
    ],
    RequiredMcpId.sirweb => const <String>[
      'obtener_work_item_azure_dev_ops',
      'obtener_comentarios_work_item',
      'obtener_procedimiento',
      'buscar_en_codigo_fuente',
      'buscar_usos_procedimiento',
      'obtener_codigo_fuente_oracle',
      'buscar_dato',
      'abrir_sesion_sql',
      'ejecutar_consulta_sql',
      'cerrar_sesion_sql',
      'consultar_reglas_negocio',
      'obtener_estructura_tabla',
    ],
    RequiredMcpId.oracleSqlcl => const <String>[
      'connections_list',
      'connect',
      'disconnect',
      'schema_information',
    ],
  };

  /// Devuelve el [RequiredMcpId] que coincide con la clave del servidor en JSON,
  /// o `null` si se trata de un servidor MCP adicional.
  static RequiredMcpId? matchServerKey(String rawKey) {
    final normalized = rawKey.trim().toLowerCase().replaceAll(' ', '-');
    if (normalized.isEmpty) return null;
    for (final id in RequiredMcpId.values) {
      for (final alias in id.aliases) {
        if (normalized == alias || normalized.contains(alias)) {
          return id;
        }
      }
    }
    return null;
  }
}

/// Estado de detección y configuración de un servidor MCP individual.
class McpServerStatus {
  final RequiredMcpId? requiredId;
  final String serverKey;
  final String displayName;
  final String shortLabel;
  final bool installed;
  final String? sourceFile;
  final String? transportType;
  final String? commandOrUrl;
  final bool enabled;
  final List<String> availableTools;
  final Set<String> disabledTools;
  final Map<String, dynamic>? rawConfig;

  const McpServerStatus({
    this.requiredId,
    required this.serverKey,
    required this.displayName,
    required this.shortLabel,
    required this.installed,
    this.sourceFile,
    this.transportType,
    this.commandOrUrl,
    this.enabled = true,
    this.availableTools = const <String>[],
    this.disabledTools = const <String>{},
    this.rawConfig,
  });

  bool get isRequired => requiredId != null;

  bool get isActive => installed && enabled;

  bool isToolEnabled(String toolName) =>
      enabled && !disabledTools.contains(toolName);

  int get enabledToolsCount {
    if (!enabled) return 0;
    return availableTools.where((t) => !disabledTools.contains(t)).length;
  }

  bool get hasDisabledTools => disabledTools.isNotEmpty;

  /// Herramientas recomendadas de este servidor presentes en [availableTools].
  List<String> get recommendedTools {
    final req = requiredId;
    if (req == null || availableTools.isEmpty) return const <String>[];
    final recommendedLower = req.recommendedTools
        .map((t) => t.trim().toLowerCase())
        .toSet();
    return availableTools
        .where((t) => recommendedLower.contains(t.trim().toLowerCase()))
        .toList(growable: false);
  }

  bool isToolRecommended(String toolName) {
    final req = requiredId;
    if (req == null) return false;
    final lower = toolName.trim().toLowerCase();
    for (final r in req.recommendedTools) {
      if (r.trim().toLowerCase() == lower) return true;
    }
    return false;
  }

  /// Calcula el conjunto de herramientas a deshabilitar para dejar activas
  /// únicamente las herramientas recomendadas presentes en [availableTools].
  Set<String> computeRecommendedDisabledTools() {
    final rec = recommendedTools;
    if (rec.isEmpty) return const <String>{};
    final recLower = rec.map((t) => t.trim().toLowerCase()).toSet();
    return availableTools
        .where((t) => !recLower.contains(t.trim().toLowerCase()))
        .toSet();
  }

  /// Indica si la configuración actual de [disabledTools] coincide exactamente
  /// con el preset "Solo recomendadas".
  bool get isUsingRecommendedPreset {
    final expected = computeRecommendedDisabledTools();
    if (expected.isEmpty) return false;
    final currentLower = disabledTools
        .map((t) => t.trim().toLowerCase())
        .toSet();
    final expectedLower = expected.map((t) => t.trim().toLowerCase()).toSet();
    return currentLower.length == expectedLower.length &&
        currentLower.containsAll(expectedLower);
  }

  McpServerStatus copyWith({
    bool? enabled,
    Set<String>? disabledTools,
    List<String>? availableTools,
  }) {
    return McpServerStatus(
      requiredId: requiredId,
      serverKey: serverKey,
      displayName: displayName,
      shortLabel: shortLabel,
      installed: installed,
      sourceFile: sourceFile,
      transportType: transportType,
      commandOrUrl: commandOrUrl,
      enabled: enabled ?? this.enabled,
      availableTools: availableTools ?? this.availableTools,
      disabledTools: disabledTools ?? this.disabledTools,
      rawConfig: rawConfig,
    );
  }
}

/// Resultado consolidado del diagnóstico de servidores MCP.
class McpDiagnosticsSnapshot {
  final List<McpServerStatus> servers;
  final List<String> checkedFiles;
  final DateTime checkedAt;

  const McpDiagnosticsSnapshot({
    required this.servers,
    required this.checkedFiles,
    required this.checkedAt,
  });

  List<McpServerStatus> get requiredServers =>
      servers.where((s) => s.isRequired).toList(growable: false);

  List<McpServerStatus> get extraServers =>
      servers.where((s) => !s.isRequired).toList(growable: false);

  int get installedRequiredCount =>
      requiredServers.where((s) => s.installed).length;

  int get activeRequiredCount =>
      requiredServers.where((s) => s.isActive).length;

  bool get allRequiredInstalled =>
      requiredServers.length == RequiredMcpId.values.length &&
      requiredServers.every((s) => s.installed);

  List<McpServerStatus> get missingRequired =>
      requiredServers.where((s) => !s.installed).toList(growable: false);

  McpServerStatus? byRequiredId(RequiredMcpId id) {
    for (final s in servers) {
      if (s.requiredId == id) return s;
    }
    return null;
  }
}

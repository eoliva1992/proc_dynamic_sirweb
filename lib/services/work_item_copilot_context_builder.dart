import '../models/azure_devops_models.dart';
import '../models/copilot_models.dart';
import '../models/operations_project_models.dart';
import '../widgets/deploy_ticket/devops_markdown_view.dart';

/// Construye prompts estructurados y acotados para analizar Work Items de
/// Azure DevOps con GitHub Copilot.
class WorkItemCopilotContextBuilder {
  const WorkItemCopilotContextBuilder._();

  static const int _maxDescriptionChars = 6000;
  static const int _maxExtraFieldChars = 2500;
  static const int _maxCommentsCount = 20;
  static const int _maxTotalCommentsChars = 8000;
  static const int _maxHistoryMessages = 8;
  static const int _maxAgentPromptChars = 6000;
  static const int _maxInstructionsTotalChars = 6000;

  /// Instrucciones de protocolo para que Copilot pueda formular preguntas
  /// interactivas (`askQuestion`) que la UI renderiza como tarjetas clicables.
  static const String askQuestionProtocolInstructions = '''
## Preguntas interactivas al usuario (askQuestion)
Cuando necesites una aclaración, confirmación o decisión del usuario antes de continuar (por ejemplo elegir ambiente, alcance, estrategia o confirmar una acción), puedes emitir al final de tu respuesta un bloque cercado `copilot-ask-question` con JSON válido:

```copilot-ask-question
{
  "questions": [
    {
      "header": "Título corto",
      "question": "Pregunta clara y directa en una frase",
      "message": "Contexto breve opcional",
      "multiSelect": false,
      "allowFreeformInput": true,
      "options": [
        {"label": "Opción A", "description": "Detalle breve", "recommended": true},
        {"label": "Opción B", "description": "Detalle breve"}
      ]
    }
  ]
}
```

Reglas para `copilot-ask-question`:
- Si un skill (como `/find` u otro) o una instrucción solicita usar `ask_user`, `askQuestion` o `ask_questions`, **emite siempre** el bloque `copilot-ask-question` en lugar de preguntar en texto plano, ya que la app de escritorio renderiza ese bloque como tarjeta interactiva.
- NUNCA digas al usuario que `ask_user` no está disponible ni te disculpes por ejecutar en modo no interactivo: el bloque `copilot-ask-question` ES el mecanismo interactivo de esta app.
- Úsalo solo cuando realmente falte una decisión o confirmación del usuario; si ya tienes suficiente contexto, responde directamente.
- Incluye entre 1 y 3 preguntas concisas. No repitas las mismas preguntas en texto plano fuera del bloque.
- Cuando `options` se omita o quede vacío, el chat mostrará un campo de texto libre.
- El usuario responderá desde la tarjeta interactiva y recibirás su selección en el siguiente turno.''';

  /// Instrucción compacta en una sola línea para comandos slash (`/find ...`)
  /// que viajan directamente dentro del flag `-p` (ya que Copilot CLI ignora
  /// `stdin` cuando se pasa `-p`).
  static const String compactSlashAskQuestionHint =
      'Nota UI: si el skill requiere preguntar o confirmar con el usuario '
      '(en lugar de ask_user, nunca menciones que ask_user no esta disponible), '
      'emite al final un bloque cercado ```copilot-ask-question con JSON '
      '{"questions":[{"header":"...","question":"...","multiSelect":false,'
      '"allowFreeformInput":true,"options":[{"label":"...","description":"...",'
      '"recommended":true}]}]}.';

  /// Construye un aviso compacto con los nombres de herramientas MCP
  /// deshabilitadas y el protocolo `copilot-enable-tools` para que Copilot
  /// pueda recomendar habilitar temporalmente una herramienta si la necesita.
  static String? buildDisabledToolsRecommendationHint(
    Map<String, List<String>> disabledToolsByServer,
  ) {
    final entries = <String>[];
    for (final entry in disabledToolsByServer.entries) {
      final server = entry.key.trim();
      final tools = entry.value
          .map((t) => t.trim())
          .where((t) => t.isNotEmpty)
          .toList(growable: false);
      if (server.isEmpty || tools.isEmpty) continue;
      entries.add('$server: ${tools.join(', ')}');
    }
    if (entries.isEmpty) return null;
    return 'Tools MCP deshabilitados por el usuario (${entries.join(' | ')}). '
        'NO los invoques. Si para completar la tarea necesitas alguno, '
        'recomienda habilitarlo temporalmente emitiendo al final un bloque '
        'cercado ```copilot-enable-tools con JSON '
        '{"server":"<servidor>","tools":["<tool1>"],"reason":"<motivo breve>"}.';
  }

  /// Envuelve un comando slash (por ejemplo `/find -az:wi 123`) conservando el
  /// comando al inicio y adjuntando el ambiente DB preseleccionado (si existe),
  /// la prioridad de motor MCP (`Sirweb-MCP-Server`), el aprendizaje previo
  /// recuperado de `.copilot-memory/` y la instrucción compacta del protocolo
  /// `copilot-ask-question`.
  static String buildSlashCommandPrompt(
    String slashCommand, {
    String? memorySection,
    String? databaseEnv,
    bool prioritizeSirwebMcp = true,
    Map<String, List<String>> disabledMcpTools = const <String, List<String>>{},
  }) {
    final cmd = slashCommand.trim();
    final parts = <String>[cmd];
    final db = databaseEnv?.trim() ?? '';
    final isFindCommand = RegExp(
      r'^/find(?:\s|$)',
      caseSensitive: false,
    ).hasMatch(cmd);

    if (isFindCommand) {
      final recommendedDb = db.isNotEmpty ? db : 'QA';
      parts.add(
        'FORMULARIO INTERACTIVO OBLIGATORIO DE /find: justo despues del resumen '
        'tecnico del Work Item, emite UN UNICO bloque cercado '
        '```copilot-ask-question con DOS preguntas juntas en "questions" '
        '(nunca en texto plano y NUNCA omitas el Campo 2):\n'
        '- Campo 1 (header "Confirmacion de analisis"): '
        '"¿Deseas que proceda a buscar la causa raiz y la solucion de este ticket?" '
        'con opciones "Si, buscar causa raiz y solucion" (recommended: true) y '
        '"No, solo el resumen".\n'
        '- Campo 2 (header "Base de datos del analisis"): '
        '"¿En que base de datos deseas realizar el analisis?" con opciones '
        '"QA", "DESA" y "Replica", marcando "$recommendedDb" con '
        '"recommended": true.',
      );
    } else if (db.isNotEmpty) {
      parts.add(
        'Ambiente BD preseleccionado: $db (solo lectura). '
        'Usa $db directamente sin volver a preguntar el ambiente de BD y '
        'optimiza consultas MCP para responder rapido en pocos pasos.',
      );
    }
    if (prioritizeSirwebMcp) {
      parts.add(
        'REGLA ESTRICTA DE MOTOR MCP: usa SIEMPRE Sirweb-MCP-Server como motor '
        'prioritario para consultar procedimientos dinamicos, reglas, datos y '
        'codigo fuente Oracle. NO invoques sqlcl-mcp-server salvo fallo '
        'explícito de Sirweb-MCP-Server o consulta imposible en Sirweb.',
      );
    }
    final disabledHint = buildDisabledToolsRecommendationHint(disabledMcpTools);
    if (disabledHint != null) {
      parts.add(disabledHint);
    }
    final trimmedMem = memorySection?.trim() ?? '';
    if (trimmedMem.isNotEmpty) {
      parts.add(trimmedMem);
    }
    parts.add(compactSlashAskQuestionHint);
    return parts.join('\n\n');
  }

  /// Resumen compacto de cuántos elementos de contexto se enviarán al modelo.
  static String buildContextSummaryBadge({
    required AzureDevOpsWorkItemDetail detail,
    AzureDevOpsPipelinesPaseResult? pipelines,
    required CopilotConfig config,
  }) {
    final parts = <String>[
      'WI #${detail.summary.id}',
      if (config.includeComments) '${detail.comments.length} comentarios',
      '${detail.attachments.length} adjuntos',
      if (config.includeRelations) '${detail.relations.length} relaciones',
      if (config.includePipelines && pipelines != null)
        '${pipelines.builds.length} builds · ${pipelines.releases.length} releases',
    ];
    return parts.join(' · ');
  }

  /// Construye el bloque de contexto completo del Work Item en Markdown.
  static String buildWorkItemContext({
    required AzureDevOpsWorkItemDetail detail,
    AzureDevOpsPipelinesPaseResult? pipelines,
    String? ticketDespliegueId,
    required CopilotConfig config,
  }) {
    final s = detail.summary;
    final buf = StringBuffer();

    buf.writeln('# Contexto del Work Item de Azure DevOps');
    buf.writeln('- **ID:** #${s.id} (rev ${s.rev})');
    buf.writeln('- **Tipo:** ${s.workItemType}');
    buf.writeln('- **Título:** ${s.title}');
    buf.writeln('- **Estado:** ${s.state}');
    if (s.reason != null && s.reason!.trim().isNotEmpty) {
      buf.writeln('- **Motivo:** ${s.reason!.trim()}');
    }
    buf.writeln(
      '- **Asignado a:** ${s.assignedTo ?? 'Sin asignar'}'
      '${s.assignedToEmail != null ? ' (${s.assignedToEmail})' : ''}',
    );
    if (s.createdBy != null && s.createdBy!.trim().isNotEmpty) {
      buf.writeln('- **Creado por:** ${s.createdBy!.trim()}');
    }
    if (s.priority != null) {
      buf.writeln('- **Prioridad:** P${s.priority}');
    }
    if (s.iterationPath != null && s.iterationPath!.trim().isNotEmpty) {
      buf.writeln('- **Iteración / Sprint:** ${s.iterationPath!.trim()}');
    }
    if (s.areaPath != null && s.areaPath!.trim().isNotEmpty) {
      buf.writeln('- **Área:** ${s.areaPath!.trim()}');
    }
    if (s.changedDate != null && s.changedDate!.trim().isNotEmpty) {
      buf.writeln('- **Última actualización:** ${s.changedDate!.trim()}');
    }
    if (s.tags.isNotEmpty) {
      buf.writeln('- **Etiquetas (Tags):** ${s.tags.join(', ')}');
    }
    final linkedTicket = ticketDespliegueId?.trim().isNotEmpty == true
        ? ticketDespliegueId!.trim()
        : (s.ticketsDespliegueIds.isNotEmpty
              ? s.ticketsDespliegueIds.join(', ')
              : null);
    buf.writeln(
      '- **Ticket de despliegue local:** '
      '${linkedTicket != null ? 'Vinculado ($linkedTicket)' : (s.tieneTicketDespliegueLocal ? 'Vinculado' : 'No vinculado')}',
    );

    // Descripción
    final rawDesc = detail.description?.trim() ?? '';
    buf.writeln();
    buf.writeln('## Descripción');
    if (rawDesc.isEmpty) {
      buf.writeln('_(Sin descripción)_');
    } else {
      buf.writeln(
        _truncate(
          normalizeDevOpsRichTextToMarkdown(rawDesc),
          _maxDescriptionChars,
        ),
      );
    }

    // Campos relevantes de extraFields (criterios, repro, resolución, certificación, etc.)
    final interestingFields = <String, String>{
      'Microsoft.VSTS.Common.AcceptanceCriteria': 'Criterios de aceptación',
      'Microsoft.VSTS.TCM.ReproSteps': 'Pasos de reproducción',
      'Microsoft.VSTS.TCM.SystemInfo': 'Información del sistema',
      'Custom.Resolution': 'Resolución',
      'Microsoft.VSTS.Common.Resolution': 'Resolución',
      'Custom.Certification': 'Certificación / QA',
      'Custom.Ambiente': 'Ambiente',
    };

    final renderedLabels = <String>{};
    for (final entry in interestingFields.entries) {
      final val = detail.readExtraField(entry.key);
      if (val == null) continue;
      final text = val.toString().trim();
      if (text.isEmpty || renderedLabels.contains(entry.value)) continue;
      renderedLabels.add(entry.value);
      buf.writeln();
      buf.writeln('## ${entry.value}');
      buf.writeln(
        _truncate(normalizeDevOpsRichTextToMarkdown(text), _maxExtraFieldChars),
      );
    }

    // Adjuntos (nombres y tamaños; no se envían binarios)
    buf.writeln();
    buf.writeln('## Adjuntos (${detail.attachments.length})');
    if (detail.attachments.isEmpty) {
      buf.writeln('_(Sin adjuntos)_');
    } else {
      for (final att in detail.attachments) {
        final sizePart = att.size != null
            ? ' (${_formatBytes(att.size!)})'
            : '';
        final commentPart =
            att.comment != null && att.comment!.trim().isNotEmpty
            ? ' — ${att.comment!.trim()}'
            : '';
        buf.writeln('- ${att.fileName}$sizePart$commentPart');
      }
    }

    // Relaciones
    if (config.includeRelations) {
      buf.writeln();
      buf.writeln('## Relaciones (${detail.relations.length})');
      if (detail.relations.isEmpty) {
        buf.writeln('_(Sin relaciones)_');
      } else {
        for (final rel in detail.relations.take(25)) {
          final title = rel.title?.trim().isNotEmpty == true
              ? ' — ${rel.title!.trim()}'
              : '';
          buf.writeln('- [${rel.rel}]$title (${rel.url})');
        }
        if (detail.relations.length > 25) {
          buf.writeln(
            '_(...y ${detail.relations.length - 25} relaciones adicionales)_',
          );
        }
      }
    }

    // Pipelines (Builds y Releases)
    if (config.includePipelines && pipelines != null) {
      buf.writeln();
      buf.writeln(
        '## Pipelines (Builds: ${pipelines.builds.length}, Releases: ${pipelines.releases.length})',
      );
      if (pipelines.builds.isEmpty && pipelines.releases.isEmpty) {
        buf.writeln('_(Sin builds ni releases asociados)_');
      } else {
        for (final b in pipelines.builds.take(10)) {
          buf.writeln(
            '- **Build #${b.buildNumber}** (${b.definitionName}): '
            'status=${b.status}, result=${b.result ?? 'N/A'}, '
            'branch=${b.sourceBranch ?? 'N/A'}',
          );
        }
        for (final r in pipelines.releases.take(10)) {
          final envs = r.environments
              .map((e) => '${e.name}:${e.status}')
              .join(', ');
          buf.writeln(
            '- **Release ${r.name}** (${r.definitionName}): '
            'status=${r.status}${envs.isNotEmpty ? ' [$envs]' : ''}',
          );
        }
      }
    }

    // Comentarios (más recientes primero al recortar, pero mostrados en orden cronológico)
    if (config.includeComments) {
      buf.writeln();
      buf.writeln('## Comentarios (${detail.comments.length})');
      if (detail.comments.isEmpty) {
        buf.writeln('_(Sin comentarios)_');
      } else {
        final total = detail.comments.length;
        final recent = total > _maxCommentsCount
            ? detail.comments.sublist(total - _maxCommentsCount)
            : detail.comments;
        if (total > _maxCommentsCount) {
          buf.writeln(
            '_(Mostrando los últimos $_maxCommentsCount de $total comentarios)_',
          );
        }
        var remaining = _maxTotalCommentsChars;
        for (final c in recent) {
          final normalized = normalizeDevOpsRichTextToMarkdown(c.text);
          final author = c.createdBy ?? c.createdByEmail ?? 'Usuario';
          final date = c.createdDate ?? '';
          final entry = '### $author ($date)\n$normalized\n';
          if (entry.length > remaining) {
            if (remaining > 120) {
              buf.writeln(_truncate(entry, remaining));
            } else {
              buf.writeln(
                '_(Comentarios adicionales omitidos por límite de tamaño)_',
              );
            }
            break;
          }
          buf.writeln(entry);
          remaining -= entry.length;
        }
      }
    }

    return buf.toString().trim();
  }

  /// Construye el prompt completo para un preset o una pregunta de chat libre.
  static String buildPrompt({
    required WorkItemAnalysisPreset preset,
    required AzureDevOpsWorkItemDetail detail,
    AzureDevOpsPipelinesPaseResult? pipelines,
    String? ticketDespliegueId,
    required CopilotConfig config,
    String? userQuestion,
    List<CopilotChatMessage> history = const <CopilotChatMessage>[],
    OperationsProjectSnapshot? projectSnapshot,
    OperationsAsset? selectedAgent,
    McpDiagnosticsSnapshot? mcpDiagnostics,
    String? memorySection,
  }) {
    final contextBlock = buildWorkItemContext(
      detail: detail,
      pipelines: pipelines,
      ticketDespliegueId: ticketDespliegueId,
      config: config,
    );

    final buf = StringBuffer();
    buf.writeln(
      'Eres un analista técnico senior de ingeniería de software y gestión de pases '
      '(Azure DevOps / Oracle / SirWeb). Responde siempre en español claro, directo '
      'y en formato Markdown bien estructurado. No inventes datos que no estén en el '
      'contexto; cuando falte información, indícalo explícitamente.',
    );

    buf.writeln();
    buf.writeln(askQuestionProtocolInstructions);

    if (config.defaultDatabaseEnv.trim().isNotEmpty) {
      final db = config.defaultDatabaseEnv.trim();
      buf.writeln();
      buf.writeln('## Ambiente de base de datos preseleccionado');
      buf.writeln(
        'Usa directamente el ambiente **$db** (solo lectura) para consultas '
        'Oracle/SirWeb sin volver a preguntar al usuario qué ambiente consultar. '
        'Minimiza el número de llamadas MCP agrupando consultas y yendo '
        'directo a los objetos relevantes.',
      );
    }

    if (config.prioritizeSirwebMcp) {
      buf.writeln();
      buf.writeln('## Regla estricta de prioridad de motor MCP');
      buf.writeln(
        'Usa SIEMPRE `Sirweb-MCP-Server` como motor prioritario para '
        'procedimientos dinámicos, reglas de negocio, datos y código fuente '
        'Oracle. NO invoques `sqlcl-mcp-server` salvo fallo explícito de '
        '`Sirweb-MCP-Server` o una consulta imposible de resolver en SirWeb.',
      );
    }

    if (config.extraInstructions.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln('## Instrucciones específicas del equipo');
      buf.writeln(config.extraInstructions.trim());
    }

    final activeAgent =
        selectedAgent ?? projectSnapshot?.findAgentById(config.selectedAgentId);
    if (activeAgent != null && activeAgent.content.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln(
        '## ${activeAgent.kind.label} activo: ${activeAgent.name} (${activeAgent.relativePath})',
      );
      buf.writeln(_truncate(activeAgent.content.trim(), _maxAgentPromptChars));
    }

    if (projectSnapshot != null && projectSnapshot.instructions.isNotEmpty) {
      buf.writeln();
      buf.writeln('## Instrucciones del proyecto de operaciones');
      var remaining = _maxInstructionsTotalChars;
      for (final inst in projectSnapshot.instructions) {
        if (remaining <= 0) break;
        final text = inst.content.trim();
        if (text.isEmpty) continue;
        final slice = _truncate(text, remaining);
        buf.writeln('### ${inst.name} (${inst.relativePath})');
        buf.writeln(slice);
        buf.writeln();
        remaining -= slice.length;
      }
    }

    if (mcpDiagnostics != null) {
      final disabledServers = mcpDiagnostics.servers
          .where((s) => s.installed && !s.enabled)
          .toList();
      final serversWithDisabledTools = mcpDiagnostics.servers
          .where((s) => s.installed && s.enabled && s.disabledTools.isNotEmpty)
          .toList();
      if (disabledServers.isNotEmpty || serversWithDisabledTools.isNotEmpty) {
        buf.writeln();
        buf.writeln('## Restricciones de herramientas MCP');
        buf.writeln(
          'El usuario ha deshabilitado explícitamente los siguientes servidores o herramientas MCP; NO debes invocarlos:',
        );
        for (final srv in disabledServers) {
          buf.writeln(
            '- Servidor deshabilitado: `${srv.serverKey}` (${srv.displayName})',
          );
        }
        for (final srv in serversWithDisabledTools) {
          buf.writeln(
            '- En `${srv.serverKey}`, herramientas deshabilitadas: ${srv.disabledTools.map((t) => '`$t`').join(', ')}',
          );
        }
        if (serversWithDisabledTools.isNotEmpty) {
          buf.writeln();
          buf.writeln(
            'Si para completar el análisis necesitas una herramienta deshabilitada, '
            'recomienda al usuario habilitarla temporalmente emitiendo al final un '
            'bloque cercado ```` ```copilot-enable-tools ```` con JSON '
            '`{"server":"<clave_servidor>","tools":["<nombre_tool>"],"reason":"<motivo breve>"}`.',
          );
        }
      }
    }

    buf.writeln();
    buf.writeln(contextBlock);
    if (memorySection != null && memorySection.trim().isNotEmpty) {
      buf.writeln();
      buf.writeln(memorySection.trim());
    }
    buf.writeln();

    switch (preset) {
      case WorkItemAnalysisPreset.initialFind:
        return '/find -az:wi ${detail.summary.id}';
      case WorkItemAnalysisPreset.summaryAndRisks:
        buf.writeln('## Tarea solicitada');
        buf.writeln(
          'Analiza este Work Item y entrega:\n'
          '1. **Resumen ejecutivo** (2–4 líneas claras sobre qué solicita y cuál es el estado real según descripción + comentarios).\n'
          '2. **Estado real vs. estado declarado** (detecta si el estado en Azure DevOps coincide con lo último dicho en comentarios/pipelines).\n'
          '3. **Bloqueos, dependencias y riesgos** (técnicos, funcionales, de despliegue o de falta de información).\n'
          '4. **Próximos pasos concretos** (acciones ordenadas por prioridad indicando quién debería ejecutarlas si se deduce del contexto).',
        );
      case WorkItemAnalysisPreset.qaProdChecklist:
        buf.writeln('## Tarea solicitada');
        buf.writeln(
          'Evalúa si este Work Item está listo para pase a **QA / Producción** usando una tabla Markdown de verificación con semáforo (`✅ Cumple`, `⚠️ Incompleto`, `❌ Falta`):\n'
          '- Descripción y alcance claros\n'
          '- Criterios de aceptación definidos y cubiertos\n'
          '- Evidencias / adjuntos de pruebas\n'
          '- Comentarios de validación / aprobaciones\n'
          '- Ticket de despliegue local vinculado\n'
          '- Builds / Releases recientes sin errores\n'
          '- Estado, asignación y etiquetas consistentes\n\n'
          'Cierra con un **Veredicto final** (`Listo para pase`, `Listo con observaciones` o `No listo — bloqueadores`) y una lista puntual de qué corregir antes del pase.',
        );
      case WorkItemAnalysisPreset.customQuestion:
        final relevantHistory = history
            .where((m) => !m.isError && m.role != CopilotChatRole.system)
            .toList();
        if (relevantHistory.isNotEmpty) {
          final slice = relevantHistory.length > _maxHistoryMessages
              ? relevantHistory.sublist(
                  relevantHistory.length - _maxHistoryMessages,
                )
              : relevantHistory;
          buf.writeln('## Conversación previa sobre este Work Item');
          for (final msg in slice) {
            final speaker = msg.role == CopilotChatRole.user
                ? 'Usuario'
                : 'Copilot';
            final msgText = StringBuffer(_truncate(msg.content, 1600));
            if (msg.askQuestion != null &&
                msg.askQuestion!.questions.isNotEmpty) {
              if (msgText.isNotEmpty) msgText.write('\n');
              msgText.write(msg.askQuestion!.toHistorySummary());
            }
            buf.writeln('**$speaker:** $msgText');
            buf.writeln();
          }
        }
        buf.writeln('## Pregunta actual del usuario');
        buf.writeln((userQuestion ?? '').trim());
    }

    return buf.toString().trim();
  }

  static String _truncate(String value, int maxChars) {
    if (value.length <= maxChars) return value;
    return '${value.substring(0, maxChars).trimRight()}\n_(...truncado)_';
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

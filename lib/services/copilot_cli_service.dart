import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../models/copilot_models.dart';
import '../models/operations_project_models.dart';
import 'copilot_acp_session.dart';
import 'copilot_attachment_store.dart';
import 'copilot_config_service.dart';

/// Resultado crudo de ejecutar un proceso externo.
class CopilotProcessOutput {
  final int exitCode;
  final String stdout;
  final String stderr;

  const CopilotProcessOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });
}

/// Firma inyectable para ejecutar procesos (permite pruebas unitarias sin CLI real).
typedef CopilotProcessRunner =
    Future<CopilotProcessOutput> Function(
      String executable,
      List<String> arguments, {
      String? stdinText,
      String? workingDirectory,
      required Duration timeout,
      CopilotCancelToken? cancelToken,
    });

/// Firma opcional para ejecutar procesos entregando líneas de stdout/stderr en
/// tiempo real (usada para streaming con `--output-format json`).
typedef CopilotStreamingProcessRunner =
    Future<CopilotProcessOutput> Function(
      String executable,
      List<String> arguments, {
      String? stdinText,
      String? workingDirectory,
      required Duration timeout,
      CopilotCancelToken? cancelToken,
      void Function(String line)? onStdoutLine,
      void Function(String line)? onStderrLine,
    });

/// Parser puro y stateful de la salida JSONL de `copilot --output-format json`.
///
/// Traduce cada línea JSONL a eventos [CopilotStreamEvent] de alto nivel
/// (fases, llamadas a herramientas/MCPs, deltas de respuesta en streaming) y
/// mantiene el resumen cronológico de [CopilotActivityStep] y el texto final.
class CopilotCliEventParser {
  CopilotCliEventParser({this.onEvent});

  final void Function(CopilotStreamEvent event)? onEvent;
  final List<CopilotActivityStep> _steps = <CopilotActivityStep>[];
  final Map<String, int> _stepIndexById = <String, int>{};
  final List<CopilotAskQuestion> _capturedQuestions = <CopilotAskQuestion>[];
  final StringBuffer _currentMessageText = StringBuffer();
  final StringBuffer _plainFallbackText = StringBuffer();

  bool _sawJsonEvent = false;
  bool _hasCompletedResult = false;
  int? _resultExitCode;
  String? _currentMessageFinalText;
  String? _lastArchivedNarration;
  String? _modelUsed;
  String? _sessionId;
  int _modelTurnCounter = 0;
  int _narrationCounter = 0;
  String? _activeModelStepId;
  String? _activeInitStepId;
  String? _activeMessageId;
  bool _receivedDeltaForCurrentMessage = false;
  bool _hasEmittedLiveText = false;
  CopilotTurnUsage _accumulatedTurnUsage = CopilotTurnUsage.empty;
  CopilotTurnUsage? _resultSummaryUsage;

  /// Pasos acumulados hasta el momento (inmutable).
  List<CopilotActivityStep> get steps =>
      List<CopilotActivityStep>.unmodifiable(_steps);

  /// Uso de tokens y premium requests reportado en los eventos JSONL del turno.
  /// Prioriza los totales agregados del evento `result` cuando están presentes,
  /// complementando campos faltantes con la suma por turno para evitar doble conteo.
  CopilotTurnUsage? get usage {
    final summary = _resultSummaryUsage;
    final acc = _accumulatedTurnUsage;
    if (summary == null && !acc.hasData) return null;
    if (summary == null) return acc;
    if (!acc.hasData) return summary.hasData ? summary : null;

    final merged = CopilotTurnUsage(
      inputTokens: summary.inputTokens > 0
          ? summary.inputTokens
          : acc.inputTokens,
      outputTokens: summary.outputTokens > 0
          ? summary.outputTokens
          : acc.outputTokens,
      cachedInputTokens: summary.cachedInputTokens > 0
          ? summary.cachedInputTokens
          : acc.cachedInputTokens,
      premiumRequests: summary.premiumRequests ?? acc.premiumRequests,
    );
    return merged.hasData ? merged : null;
  }

  /// Preguntas interceptadas si el agente invocó herramientas como `ask_user`,
  /// `ask_questions` o `vscode_askQuestions` durante el turno.
  CopilotAskQuestionBundle? get capturedAskQuestion =>
      _capturedQuestions.isEmpty
      ? null
      : CopilotAskQuestionBundle(
          questions: List<CopilotAskQuestion>.unmodifiable(_capturedQuestions),
        );

  /// Modelo reportado por el CLI en los eventos JSONL, si está disponible.
  String? get modelUsed => _modelUsed;

  /// Identificador de sesión reportado por Copilot CLI (para `--resume`).
  String? get sessionId => _sessionId;

  /// Indica si se recibió al menos un evento JSONL válido.
  bool get sawJsonEvent => _sawJsonEvent;

  /// Indica si Copilot CLI ya emitió el evento terminal `result`.
  bool get hasCompletedResult => _hasCompletedResult;

  /// Código de salida reportado en el evento `result`, si existió.
  int? get resultExitCode => _resultExitCode;

  /// Texto final reconstruido de la respuesta del asistente (excluyendo
  /// narración intermedia previa a llamadas a herramientas/MCP, que queda
  /// archivada dentro de [steps]).
  String get resolvedText {
    if (!_sawJsonEvent) {
      return _plainFallbackText.toString();
    }
    final finalMsg = _currentMessageFinalText?.trim() ?? '';
    if (finalMsg.isNotEmpty) {
      return finalMsg;
    }
    final streamed = _currentMessageText.toString().trim();
    if (streamed.isNotEmpty) {
      return _currentMessageText.toString();
    }
    if (_lastArchivedNarration != null && _lastArchivedNarration!.isNotEmpty) {
      return _lastArchivedNarration!;
    }
    return _plainFallbackText.toString();
  }

  /// Procesa una línea de stdout emitida por `copilot --output-format json`.
  void processStdoutLine(String rawLine) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) return;

    Map<String, dynamic>? event;
    if (trimmed.startsWith('{') && trimmed.endsWith('}')) {
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          event = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        event = null;
      }
    }

    if (event == null) {
      // Fallback para texto plano cuando el CLI no emite JSONL.
      if (!_sawJsonEvent) {
        if (_plainFallbackText.isNotEmpty) _plainFallbackText.write('\n');
        _plainFallbackText.write(rawLine);
        _emit(
          CopilotStreamEvent(
            type: CopilotStreamEventType.textDelta,
            text: _plainFallbackText.length == rawLine.length
                ? rawLine
                : '\n$rawLine',
          ),
        );
      }
      return;
    }

    _sawJsonEvent = true;
    final type = (event['type']?.toString() ?? '').trim();
    final data = event['data'] is Map
        ? Map<String, dynamic>.from(event['data'] as Map)
        : const <String, dynamic>{};
    final ts = _parseTimestamp(event['timestamp']?.toString());

    switch (type) {
      case 'session.start':
        final sid =
            (data['sessionId'] ?? data['session_id'] ?? event['sessionId'])
                ?.toString()
                .trim();
        if (sid != null && sid.isNotEmpty) {
          _sessionId = sid;
        }
        final version = data['copilotVersion']?.toString();
        _activeInitStepId = 'phase_session_start';
        _startStep(
          CopilotActivityStep(
            id: _activeInitStepId!,
            kind: CopilotActivityKind.phase,
            title: 'Iniciando sesión de Copilot CLI',
            detail: version != null && version.isNotEmpty
                ? 'Copilot CLI v$version'
                : null,
            status: CopilotActivityStatus.running,
            startedAt: ts,
          ),
        );
        break;

      case 'session.mcp_servers_loaded':
        _finishStepIfRunning(_activeInitStepId, ts);
        final serversRaw = data['servers'];
        final connected = <String>[];
        final pending = <String>[];
        if (serversRaw is List) {
          for (final item in serversRaw) {
            if (item is! Map) continue;
            final name = item['name']?.toString().trim() ?? '';
            final status =
                item['status']?.toString().trim().toLowerCase() ?? '';
            if (name.isEmpty || status == 'disabled') continue;
            if (status == 'connected' || status == 'ready') {
              connected.add(name);
            } else {
              pending.add(name);
            }
          }
        }
        final active = <String>[...connected, ...pending];
        if (active.isNotEmpty) {
          _startStep(
            CopilotActivityStep(
              id: 'phase_mcp_loaded',
              kind: CopilotActivityKind.phase,
              title: 'Servidores MCP disponibles (${active.length})',
              detail: active.take(6).join(', '),
              status: CopilotActivityStatus.completed,
              startedAt: ts,
              durationMs: 0,
            ),
          );
        }
        break;

      case 'session.tools_updated':
        final model = data['model']?.toString().trim();
        if (model != null && model.isNotEmpty) {
          _modelUsed = model;
        }
        _finishStepIfRunning(_activeInitStepId, ts);
        break;

      case 'model.call_start':
        _finishStepIfRunning(_activeInitStepId, ts);
        _finishStepIfRunning(_activeModelStepId, ts);
        _modelTurnCounter++;
        final model = data['model']?.toString().trim();
        if (model != null && model.isNotEmpty) {
          _modelUsed = model;
        }
        _activeModelStepId = 'model_turn_$_modelTurnCounter';
        _startStep(
          CopilotActivityStep(
            id: _activeModelStepId!,
            kind: CopilotActivityKind.thinking,
            title: _modelTurnCounter == 1
                ? 'Analizando solicitud con el modelo'
                : 'Procesando resultados (paso $_modelTurnCounter)',
            detail: _modelUsed,
            status: CopilotActivityStatus.running,
            startedAt: ts,
          ),
        );
        break;

      case 'model.call_finished':
        final outcome = data['outcome']?.toString().toLowerCase() ?? 'success';
        final rawDur = data['dispatchDurationMs'];
        final durMs = rawDur is num ? rawDur.toInt() : null;
        _recordUsageFromPayload(data, isSummary: false);
        _finishStep(
          _activeModelStepId,
          ts,
          status: outcome == 'success'
              ? CopilotActivityStatus.completed
              : CopilotActivityStatus.failed,
          overrideDurationMs: durMs,
        );
        _activeModelStepId = null;
        break;

      case 'assistant.usage':
      case 'session.usage':
        _recordUsageFromPayload(data, isSummary: false);
        break;

      case 'assistant.message_start':
        _activeMessageId = data['messageId']?.toString();
        _receivedDeltaForCurrentMessage = false;
        _currentMessageText.clear();
        _currentMessageFinalText = null;
        break;

      case 'assistant.message_delta':
        final deltaMsgId = data['messageId']?.toString();
        if (deltaMsgId != null &&
            _activeMessageId != null &&
            deltaMsgId != _activeMessageId) {
          _activeMessageId = deltaMsgId;
          _receivedDeltaForCurrentMessage = false;
          _currentMessageText.clear();
          _currentMessageFinalText = null;
          if (_hasEmittedLiveText) {
            _hasEmittedLiveText = false;
            _emit(
              const CopilotStreamEvent(
                type: CopilotStreamEventType.textReplaced,
                text: '',
              ),
            );
          }
        }
        final delta = data['deltaContent']?.toString() ?? '';
        if (delta.isNotEmpty) {
          _receivedDeltaForCurrentMessage = true;
          _currentMessageText.write(delta);
          _hasEmittedLiveText = true;
          _emit(
            CopilotStreamEvent(
              type: CopilotStreamEventType.textDelta,
              text: delta,
            ),
          );
        }
        break;

      case 'assistant.message':
        final model = data['model']?.toString().trim();
        if (model != null && model.isNotEmpty) {
          _modelUsed = model;
        }
        _recordUsageFromPayload(data, isSummary: false);
        final content = data['content']?.toString() ?? '';
        final msgId = data['messageId']?.toString();
        if (content.isNotEmpty) {
          _currentMessageFinalText = content;
          if (!_receivedDeltaForCurrentMessage ||
              (msgId != null && msgId != _activeMessageId)) {
            if (msgId != null) {
              _activeMessageId = msgId;
            }
            _currentMessageText
              ..clear()
              ..write(content);
            _hasEmittedLiveText = true;
            _emit(
              CopilotStreamEvent(
                type: CopilotStreamEventType.textReplaced,
                text: content,
              ),
            );
          }
        }
        break;

      case 'tool.execution_start':
        _finishStepIfRunning(_activeModelStepId, ts);
        _activeModelStepId = null;
        _archiveIntermediateNarrationIfAny(ts);
        final callId =
            data['toolCallId']?.toString() ??
            'tool_${_steps.length}_${ts.microsecondsSinceEpoch}';
        final rawToolName = data['toolName']?.toString().trim() ?? 'tool';
        final rawTitle = data['toolTitle']?.toString().trim();
        if (_isAskQuestionTool(rawToolName)) {
          final parsedQuestions =
              CopilotAskQuestionParser.parseFromToolArguments(
                data['arguments'],
                baseIndex: _capturedQuestions.length,
              );
          if (parsedQuestions.isNotEmpty) {
            _capturedQuestions.addAll(parsedQuestions);
          }
        }
        final parsed = _describeToolCall(
          rawToolName: rawToolName,
          rawTitle: rawTitle,
          arguments: data['arguments'],
        );
        _startStep(
          CopilotActivityStep(
            id: callId,
            kind: parsed.kind,
            title: parsed.title,
            detail: parsed.detail,
            status: CopilotActivityStatus.running,
            startedAt: ts,
            toolName: parsed.toolName,
            serverName: parsed.serverName,
          ),
        );
        break;

      case 'tool.execution_complete':
        final callId = data['toolCallId']?.toString();
        final success = data['success'] != false;
        String? errorDetail;
        if (!success && data['result'] is Map) {
          final res = data['result'] as Map;
          errorDetail = res['error']?.toString() ?? res['content']?.toString();
          if (errorDetail != null && errorDetail.length > 140) {
            errorDetail = '${errorDetail.substring(0, 140)}…';
          }
        }
        _finishStep(
          callId,
          ts,
          status: success
              ? CopilotActivityStatus.completed
              : CopilotActivityStatus.failed,
          overrideDetail: errorDetail,
        );
        break;

      case 'subagent.started':
        _archiveIntermediateNarrationIfAny(ts);
        final agentId =
            data['agentId']?.toString() ??
            data['id']?.toString() ??
            'subagent_${_steps.length}';
        final name = data['name']?.toString() ?? 'Subagente';
        _startStep(
          CopilotActivityStep(
            id: agentId,
            kind: CopilotActivityKind.toolCall,
            title: 'Ejecutando subagente: $name',
            status: CopilotActivityStatus.running,
            startedAt: ts,
          ),
        );
        break;

      case 'subagent.completed':
      case 'subagent.failed':
        final agentId = data['agentId']?.toString() ?? data['id']?.toString();
        _finishStep(
          agentId,
          ts,
          status: type == 'subagent.failed'
              ? CopilotActivityStatus.failed
              : CopilotActivityStatus.completed,
        );
        break;

      case 'result':
        final sid =
            (data['sessionId'] ?? data['session_id'] ?? event['sessionId'])
                ?.toString()
                .trim();
        if (sid != null && sid.isNotEmpty) {
          _sessionId = sid;
        }
        _recordUsageFromPayload(data, isSummary: true);
        _recordUsageFromPayload(event, isSummary: true);
        final exitCode = data['exitCode'] ?? event['exitCode'];
        _hasCompletedResult = true;
        _resultExitCode = exitCode is num ? exitCode.toInt() : 0;
        final isErr = exitCode is num && exitCode != 0;
        _finishAllRunning(
          ts,
          status: isErr
              ? CopilotActivityStatus.failed
              : CopilotActivityStatus.completed,
        );
        break;

      default:
        break;
    }
  }

  void _recordUsageFromPayload(
    Map<String, dynamic> payload, {
    required bool isSummary,
  }) {
    final rawUsage = payload['usage'];
    final Map<String, dynamic> usageMap;
    if (rawUsage is Map) {
      usageMap = Map<String, dynamic>.from(rawUsage);
    } else {
      usageMap = payload;
    }

    final parsed = CopilotTurnUsage.fromJson(usageMap);
    if (!parsed.hasData) return;

    if (isSummary) {
      final prev = _resultSummaryUsage;
      if (prev == null) {
        _resultSummaryUsage = parsed;
      } else {
        _resultSummaryUsage = CopilotTurnUsage(
          inputTokens: parsed.inputTokens > 0
              ? parsed.inputTokens
              : prev.inputTokens,
          outputTokens: parsed.outputTokens > 0
              ? parsed.outputTokens
              : prev.outputTokens,
          cachedInputTokens: parsed.cachedInputTokens > 0
              ? parsed.cachedInputTokens
              : prev.cachedInputTokens,
          premiumRequests: parsed.premiumRequests ?? prev.premiumRequests,
        );
      }
    } else {
      _accumulatedTurnUsage = _accumulatedTurnUsage + parsed;
    }
  }

  /// Marca como finalizados todos los pasos que sigan en estado `running` al
  /// concluir el proceso.
  void finalize({bool failed = false}) {
    _finishAllRunning(
      DateTime.now(),
      status: failed
          ? CopilotActivityStatus.failed
          : CopilotActivityStatus.completed,
    );
  }

  void _startStep(CopilotActivityStep step) {
    final existingIdx = _stepIndexById[step.id];
    if (existingIdx != null) {
      _steps[existingIdx] = step;
      _emit(
        CopilotStreamEvent(
          type: CopilotStreamEventType.stepUpdated,
          step: step,
        ),
      );
      return;
    }
    _stepIndexById[step.id] = _steps.length;
    _steps.add(step);
    _emit(
      CopilotStreamEvent(type: CopilotStreamEventType.stepStarted, step: step),
    );
  }

  /// Archiva el texto emitido por el asistente justo antes de una llamada a
  /// herramienta o subagente como un paso de actividad colapsable (narración
  /// intermedia) y limpia el preview de respuesta en vivo.
  void _archiveIntermediateNarrationIfAny(DateTime ts) {
    final candidate = (_currentMessageFinalText?.trim().isNotEmpty ?? false)
        ? _currentMessageFinalText!.trim()
        : _currentMessageText.toString().trim();
    if (candidate.isEmpty) return;

    _lastArchivedNarration = candidate;
    _currentMessageText.clear();
    _currentMessageFinalText = null;
    _receivedDeltaForCurrentMessage = false;

    _narrationCounter++;
    _startStep(
      CopilotActivityStep(
        id: 'narration_$_narrationCounter',
        kind: CopilotActivityKind.info,
        title: 'Nota del agente',
        detail: candidate,
        status: CopilotActivityStatus.completed,
        startedAt: ts,
        durationMs: 0,
      ),
    );

    if (_hasEmittedLiveText) {
      _hasEmittedLiveText = false;
      _emit(
        const CopilotStreamEvent(
          type: CopilotStreamEventType.textReplaced,
          text: '',
        ),
      );
    }
  }

  void _finishStepIfRunning(String? id, DateTime finishedAt) {
    if (id == null) return;
    final idx = _stepIndexById[id];
    if (idx == null) return;
    if (_steps[idx].status != CopilotActivityStatus.running) return;
    _finishStep(id, finishedAt);
  }

  void _finishStep(
    String? id,
    DateTime finishedAt, {
    CopilotActivityStatus status = CopilotActivityStatus.completed,
    int? overrideDurationMs,
    String? overrideDetail,
  }) {
    if (id == null) return;
    final idx = _stepIndexById[id];
    if (idx == null) return;
    final current = _steps[idx];
    final computedDur =
        overrideDurationMs ??
        finishedAt.difference(current.startedAt).inMilliseconds;
    final updated = current.copyWith(
      status: status,
      durationMs: computedDur < 0 ? 0 : computedDur,
      detail: overrideDetail != null && overrideDetail.isNotEmpty
          ? overrideDetail
          : current.detail,
    );
    _steps[idx] = updated;
    _emit(
      CopilotStreamEvent(
        type: CopilotStreamEventType.stepFinished,
        step: updated,
      ),
    );
  }

  void _finishAllRunning(
    DateTime finishedAt, {
    CopilotActivityStatus status = CopilotActivityStatus.completed,
  }) {
    for (var i = 0; i < _steps.length; i++) {
      if (_steps[i].status == CopilotActivityStatus.running) {
        _finishStep(_steps[i].id, finishedAt, status: status);
      }
    }
  }

  void _emit(CopilotStreamEvent event) {
    onEvent?.call(event);
  }

  static DateTime _parseTimestamp(String? raw) {
    if (raw != null && raw.isNotEmpty) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed.toLocal();
    }
    return DateTime.now();
  }

  static bool _isAskQuestionTool(String rawToolName) {
    final normalized = rawToolName.toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9]'),
      '',
    );
    return normalized == 'askuser' ||
        normalized == 'askquestion' ||
        normalized == 'askquestions' ||
        normalized == 'vscodeaskquestions' ||
        normalized.endsWith('askuser') ||
        normalized.endsWith('askquestion') ||
        normalized.endsWith('askquestions');
  }

  static _ToolDisplayInfo _describeToolCall({
    required String rawToolName,
    String? rawTitle,
    Object? arguments,
  }) {
    String? serverName;
    String toolName = rawToolName;
    CopilotActivityKind kind = CopilotActivityKind.toolCall;

    // Formato típico de herramientas MCP en Copilot CLI:
    // "azure-wit_work_item", "sqlcl-sql_run", "mcp_azure_devops__wit_work_item"
    final doubleUnderscore = rawToolName.indexOf('__');
    if (doubleUnderscore > 0) {
      serverName = rawToolName
          .substring(0, doubleUnderscore)
          .replaceFirst(RegExp(r'^mcp_'), '');
      toolName = rawToolName.substring(doubleUnderscore + 2);
      kind = CopilotActivityKind.mcpCall;
    } else {
      final dashIdx = rawToolName.indexOf('-');
      if (dashIdx > 0 && dashIdx < rawToolName.length - 1) {
        serverName = rawToolName.substring(0, dashIdx);
        toolName = rawToolName.substring(dashIdx + 1);
        kind = CopilotActivityKind.mcpCall;
      }
    }

    final detail = _summarizeToolArguments(arguments);

    final String title;
    if (kind == CopilotActivityKind.mcpCall && serverName != null) {
      title = '$serverName · $toolName';
    } else if (rawTitle != null &&
        rawTitle.isNotEmpty &&
        rawTitle.toLowerCase() != rawToolName.toLowerCase()) {
      title = '$rawTitle ($toolName)';
    } else {
      title = _friendlyBuiltinToolTitle(toolName);
    }

    return _ToolDisplayInfo(
      kind: kind,
      title: title,
      detail: detail,
      toolName: toolName,
      serverName: serverName,
    );
  }

  static String _friendlyBuiltinToolTitle(String toolName) {
    switch (toolName.toLowerCase()) {
      case 'view':
        return 'Leyendo archivo';
      case 'grep':
        return 'Buscando en archivos (grep)';
      case 'glob':
        return 'Buscando archivos (glob)';
      case 'powershell':
      case 'bash':
      case 'shell':
        return 'Ejecutando comando en terminal';
      case 'web_fetch':
        return 'Consultando página web';
      case 'skill':
        return 'Cargando skill';
      case 'task':
        return 'Ejecutando subtarea';
      case 'tool_search':
      case 'search_tools':
        return 'Buscando herramientas disponibles';
      default:
        return 'Herramienta: $toolName';
    }
  }

  static String? _summarizeToolArguments(Object? arguments) {
    if (arguments is! Map || arguments.isEmpty) return null;
    const priorityKeys = <String>[
      'path',
      'filePath',
      'query',
      'pattern',
      'command',
      'id',
      'workItemId',
      'project',
      'repository',
      'name',
      'url',
      'sql',
    ];
    for (final key in priorityKeys) {
      final val = arguments[key];
      if (val == null) continue;
      final str = val.toString().trim();
      if (str.isEmpty) continue;
      final compact = _compactPathOrText(key, str);
      return compact.length > 90 ? '${compact.substring(0, 90)}…' : compact;
    }
    return null;
  }

  static String _compactPathOrText(String key, String value) {
    final singleLine = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (key == 'path' || key == 'filePath') {
      final parts = singleLine.split(RegExp(r'[/\\]'));
      if (parts.length > 3) {
        return '…/${parts.sublist(parts.length - 2).join('/')}';
      }
    }
    return singleLine;
  }
}

class _ToolDisplayInfo {
  final CopilotActivityKind kind;
  final String title;
  final String? detail;
  final String toolName;
  final String? serverName;

  const _ToolDisplayInfo({
    required this.kind,
    required this.title,
    this.detail,
    required this.toolName,
    this.serverName,
  });
}

/// Wrapper local para GitHub Copilot CLI (`copilot`) usando la sesión oficial
/// autenticada del usuario en GitHub Copilot Business / Enterprise.
class CopilotCliService {
  CopilotCliService._({
    CopilotProcessRunner? processRunner,
    CopilotStreamingProcessRunner? streamingProcessRunner,
  }) : _processRunner = processRunner ?? _defaultProcessRunner,
       _streamingProcessRunner =
           streamingProcessRunner ??
           (processRunner == null ? _defaultStreamingProcessRunner : null);

  static CopilotCliService _instance = CopilotCliService._();
  static CopilotCliService get instance => _instance;

  @visibleForTesting
  static void setInstanceForTesting(CopilotCliService? service) {
    _instance = service ?? CopilotCliService._();
  }

  @visibleForTesting
  factory CopilotCliService.forTesting(
    CopilotProcessRunner runner, {
    CopilotStreamingProcessRunner? streamingRunner,
  }) {
    return CopilotCliService._(
      processRunner: runner,
      streamingProcessRunner: streamingRunner,
    );
  }

  final CopilotProcessRunner _processRunner;
  final CopilotStreamingProcessRunner? _streamingProcessRunner;

  /// `true` cuando el servicio está usando un runner simulado (tests unitarios),
  /// en cuyo caso los diálogos deben usar `runPrompt` y no lanzar procesos ACP reales.
  bool get hasCustomTestRunner =>
      !identical(_processRunner, _defaultProcessRunner);

  /// Deduplicación de llamadas concurrentes a `detectAndVerifyStatus(testPrompt: false)`.
  Future<CopilotCliStatus>? _inFlightStatusCheck;
  String? _inFlightStatusCliPath;

  /// Deduplicación y cooldown para `fetchAvailableModels` (`copilot --acp`).
  Future<List<CopilotModelInfo>>? _inFlightModelsFetch;
  String? _inFlightModelsCliPath;
  DateTime? _lastModelsAttemptAt;
  String? _lastModelsAttemptCliPath;

  /// Limpia las cachés internas de ejecución (estado en vuelo y cooldown).
  void resetRuntimeCaches() {
    _inFlightStatusCheck = null;
    _inFlightStatusCliPath = null;
    _inFlightModelsFetch = null;
    _inFlightModelsCliPath = null;
    _lastModelsAttemptAt = null;
    _lastModelsAttemptCliPath = null;
  }

  static final RegExp _ansiEscapeRegex = RegExp(r'\x1B\[[0-?]*[ -/]*[@-~]');

  /// Resuelve el ejecutable real de GitHub Copilot CLI en Windows cuando el
  /// usuario dejó el valor por defecto `'copilot'` y el PATH de la app de
  /// escritorio no incluye las rutas globales de npm o VS Code Copilot CLI.
  static String resolveExecutablePath(String configuredPath) {
    final trimmed = configuredPath.trim();
    if (trimmed.isNotEmpty && trimmed.toLowerCase() != 'copilot') {
      return trimmed;
    }

    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      final localAppData = Platform.environment['LOCALAPPDATA'];
      final candidates = <String>[
        if (appData != null && appData.isNotEmpty) ...<String>[
          '$appData\\npm\\copilot.cmd',
          '$appData\\Code\\User\\globalStorage\\github.copilot-chat\\copilotCli\\copilot.bat',
        ],
        if (localAppData != null && localAppData.isNotEmpty) ...<String>[
          '$localAppData\\Microsoft\\WinGet\\Links\\copilot.exe',
          '$localAppData\\Programs\\GitHub Copilot CLI\\copilot.exe',
        ],
      ];
      for (final candidate in candidates) {
        if (File(candidate).existsSync()) {
          return candidate;
        }
      }
    }

    return trimmed.isEmpty ? 'copilot' : trimmed;
  }

  /// Flags base seguros para ejecución no interactiva desde la app de escritorio.
  static const List<String> _baseNonInteractiveFlags = <String>[
    '--silent',
    '--no-color',
    '--no-auto-update',
    '--no-ask-user',
  ];

  /// Flags base para ejecución con eventos JSONL en streaming (`--output-format json`).
  static const List<String> _baseStreamingFlags = <String>[
    '--output-format',
    'json',
    '--no-color',
    '--no-auto-update',
    '--no-ask-user',
  ];

  /// Flags estrictos (sin MCPs ni instrucciones externas) usados en pings rápidos
  /// o cuando no se habilitan MCPs / proyecto de operaciones.
  static const List<String> _nonInteractiveFlags = <String>[
    ..._baseNonInteractiveFlags,
    '--disable-builtin-mcps',
    '--no-custom-instructions',
  ];

  static const List<String> _streamingStrictFlags = <String>[
    ..._baseStreamingFlags,
    '--disable-builtin-mcps',
    '--no-custom-instructions',
  ];

  /// Verifica si GitHub Copilot CLI está instalado y, opcionalmente, si la
  /// sesión empresarial está autenticada y lista para responder prompts.
  ///
  /// Cuando [testPrompt] y [forceRefresh] son `false`, reutiliza el último
  /// estado en memoria si coincide el `cliPath` y su antigüedad es menor a
  /// [cacheTtl], y deduplica llamadas concurrentes para evitar lanzar
  /// subprocesos repetidos al abrir el chat.
  Future<CopilotCliStatus> detectAndVerifyStatus({
    String? overrideCliPath,
    String? overrideModel,
    bool testPrompt = true,
    bool updateSharedState = true,
    bool forceRefresh = false,
    Duration cacheTtl = const Duration(minutes: 10),
    CopilotCancelToken? cancelToken,
  }) async {
    final cfg = await CopilotConfigService.instance.loadConfig();
    final configuredCliPath =
        (overrideCliPath != null && overrideCliPath.trim().isNotEmpty)
        ? overrideCliPath.trim()
        : cfg.effectiveCliPath;
    final cliPath = resolveExecutablePath(configuredCliPath);
    final modelArg = overrideModel != null
        ? (overrideModel.trim().isEmpty ||
                  overrideModel.trim().toLowerCase() == 'default'
              ? null
              : overrideModel.trim())
        : cfg.effectiveModelArg;

    if (!forceRefresh && !testPrompt) {
      final cached = CopilotConfigService.instance.status.value;
      if (cached != null &&
          cached.cliPath == cliPath &&
          DateTime.now().difference(cached.checkedAt) < cacheTtl) {
        return cached;
      }
      final existing = _inFlightStatusCheck;
      if (existing != null && _inFlightStatusCliPath == cliPath) {
        return existing;
      }
    }

    final future = _runDetectAndVerifyStatus(
      cliPath: cliPath,
      modelArg: modelArg,
      testPrompt: testPrompt,
      updateSharedState: updateSharedState,
      cancelToken: cancelToken,
    );

    if (!testPrompt) {
      _inFlightStatusCheck = future;
      _inFlightStatusCliPath = cliPath;
      future.whenComplete(() {
        if (identical(_inFlightStatusCheck, future)) {
          _inFlightStatusCheck = null;
          _inFlightStatusCliPath = null;
        }
      });
    }

    return future;
  }

  Future<CopilotCliStatus> _runDetectAndVerifyStatus({
    required String cliPath,
    required String? modelArg,
    required bool testPrompt,
    required bool updateSharedState,
    CopilotCancelToken? cancelToken,
  }) async {
    final now = DateTime.now();

    // 1) Comprobar que el ejecutable existe y responde --version.
    CopilotProcessOutput versionOut;
    try {
      versionOut = await _processRunner(
        cliPath,
        const <String>['--version'],
        timeout: const Duration(seconds: 20),
        cancelToken: cancelToken,
      );
    } on CopilotCliException catch (e) {
      final st = CopilotCliStatus(
        installed: !e.isNotInstalled,
        authenticated: false,
        cliPath: cliPath,
        errorMessage: e.message,
        checkedAt: now,
      );
      if (updateSharedState) CopilotConfigService.instance.setStatus(st);
      return st;
    }

    if (versionOut.exitCode != 0) {
      final combined = _combineOutputs(versionOut);
      final notFound = _looksLikeNotInstalled(combined, versionOut.exitCode);
      final st = CopilotCliStatus(
        installed: !notFound,
        authenticated: false,
        cliPath: cliPath,
        errorMessage: notFound
            ? _notInstalledMessage(cliPath)
            : (combined.isNotEmpty
                  ? combined
                  : 'No se pudo obtener la versión de "$cliPath" (código ${versionOut.exitCode}).'),
        checkedAt: now,
      );
      if (updateSharedState) CopilotConfigService.instance.setStatus(st);
      return st;
    }

    final versionText = _cleanCliOutput(
      versionOut.stdout,
    ).split('\n').first.trim();

    // 2) Intentar leer el usuario de GitHub (informativo, no bloqueante).
    final accountLogin = await _tryReadGitHubAccount(cancelToken: cancelToken);

    if (!testPrompt) {
      final previous = CopilotConfigService.instance.status.value;
      final modelsLoaded =
          CopilotConfigService.instance.availableModels.value.isNotEmpty;
      final isAuthenticated =
          (previous?.authenticated ?? false) || modelsLoaded;
      final st = CopilotCliStatus(
        installed: true,
        authenticated: isAuthenticated,
        cliPath: cliPath,
        cliVersion: versionText.isNotEmpty ? versionText : null,
        accountLogin: accountLogin ?? previous?.accountLogin,
        checkedAt: now,
      );
      if (updateSharedState) CopilotConfigService.instance.setStatus(st);
      return st;
    }

    // 3) Verificar sesión activa ejecutando un prompt mínimo en modo silencioso.
    final sw = Stopwatch()..start();
    try {
      final args = <String>[
        '-p',
        'Responde unicamente con: OK',
        ..._nonInteractiveFlags,
        if (modelArg != null) ...<String>['--model', modelArg],
      ];
      final pingOut = await _processRunner(
        cliPath,
        args,
        timeout: const Duration(seconds: 90),
        cancelToken: cancelToken,
      );
      sw.stop();

      if (pingOut.exitCode != 0) {
        final combined = _combineOutputs(pingOut);
        final st = CopilotCliStatus(
          installed: true,
          authenticated: false,
          cliPath: cliPath,
          cliVersion: versionText.isNotEmpty ? versionText : null,
          accountLogin: accountLogin,
          latencyMs: sw.elapsedMilliseconds,
          errorMessage: _friendlyErrorMessage(
            combined,
            pingOut.exitCode,
            cliPath,
          ),
          checkedAt: now,
        );
        if (updateSharedState) CopilotConfigService.instance.setStatus(st);
        return st;
      }

      final st = CopilotCliStatus(
        installed: true,
        authenticated: true,
        cliPath: cliPath,
        cliVersion: versionText.isNotEmpty ? versionText : null,
        accountLogin: accountLogin,
        latencyMs: sw.elapsedMilliseconds,
        checkedAt: now,
      );
      if (updateSharedState) CopilotConfigService.instance.setStatus(st);
      return st;
    } on CopilotCliException catch (e) {
      sw.stop();
      final st = CopilotCliStatus(
        installed: !e.isNotInstalled,
        authenticated: false,
        cliPath: cliPath,
        cliVersion: versionText.isNotEmpty ? versionText : null,
        accountLogin: accountLogin,
        latencyMs: sw.elapsedMilliseconds,
        errorMessage: e.message,
        checkedAt: now,
      );
      if (updateSharedState) CopilotConfigService.instance.setStatus(st);
      return st;
    }
  }

  /// Abre una consola interactiva de Windows para iniciar sesión con la cuenta
  /// empresarial de GitHub Copilot (`copilot login`) mediante el flujo oficial
  /// de dispositivo OAuth.
  Future<void> launchInteractiveLogin({String? overrideCliPath}) async {
    final cfg = await CopilotConfigService.instance.loadConfig();
    final configuredCliPath =
        (overrideCliPath != null && overrideCliPath.trim().isNotEmpty)
        ? overrideCliPath.trim()
        : cfg.effectiveCliPath;
    final cliPath = resolveExecutablePath(configuredCliPath);

    if (Platform.isWindows) {
      final escapedCli = cliPath.contains(' ') ? '"$cliPath"' : cliPath;
      await Process.start('cmd', <String>[
        '/c',
        'start',
        'GitHub Copilot Login',
        'cmd',
        '/k',
        '$escapedCli login',
      ], mode: ProcessStartMode.detached);
      return;
    }

    throw const CopilotCliException(
      'El inicio de sesión interactivo automático solo está disponible en Windows. '
      'Ejecuta "copilot login" en tu terminal.',
    );
  }

  /// Ejecuta un prompt contra GitHub Copilot CLI usando la sesión empresarial
  /// del usuario. Pasa prompts largos por `stdin` para evitar el límite de
  /// longitud de argumentos de Windows (`cmd.exe` ~8191 caracteres).
  ///
  /// Cuando [useOperationsContext] es `true` y [effectiveConfig] tiene habilitados
  /// los servidores MCP o un proyecto de operaciones, ejecuta Copilot en
  /// [workingDirectory] (o `effectiveConfig.operationsProjectPath`), permite los
  /// MCPs configurados y aplica las exclusiones de servidores/herramientas
  /// deshabilitadas mediante `--deny-tool`.
  ///
  /// Cuando [onEvent] es proporcionado (y hay un runner de streaming disponible),
  /// invoca el CLI con `--output-format json` y entrega en vivo cada paso
  /// ejecutado (herramientas, servidores MCP, modelo) y el texto en streaming.
  Future<CopilotPromptResult> runPrompt({
    required String prompt,
    CopilotConfig? config,
    CopilotCancelToken? cancelToken,
    String? workingDirectory,
    bool useOperationsContext = false,
    McpDiagnosticsSnapshot? mcpDiagnostics,
    String? resumeSessionId,
    String? agentName,
    List<String> extraDisabledMcpServers = const <String>[],
    List<CopilotImageAttachment> attachments = const <CopilotImageAttachment>[],
    void Function(CopilotStreamEvent event)? onEvent,
  }) async {
    final effectiveConfig =
        config ?? await CopilotConfigService.instance.loadConfig();
    final cliPath = resolveExecutablePath(effectiveConfig.effectiveCliPath);
    final modelArg = effectiveConfig.effectiveModelArg;
    final timeout = Duration(seconds: effectiveConfig.effectiveTimeoutSeconds);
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
    if (validAttachments.isNotEmpty) {
      final buf = StringBuffer(trimmedPrompt);
      buf.writeln();
      buf.writeln();
      buf.writeln(
        'Archivos/imágenes adjuntos por el usuario (inspecciona estos archivos locales para analizar su contenido):',
      );
      for (final att in validAttachments) {
        final sizeLabel = CopilotAttachmentStore.formatBytes(att.sizeBytes);
        buf.writeln(
          '- ${att.fileName} (${att.mimeType}, $sizeLabel): ${att.localPath}',
        );
        final inlineText = await CopilotAttachmentStore.instance.readInlineText(
          att,
        );
        if (inlineText != null && inlineText.trim().isNotEmpty) {
          final lang = att.extension;
          buf.writeln();
          buf.writeln('```$lang');
          buf.writeln(inlineText.trimRight());
          buf.writeln('```');
        }
      }
      trimmedPrompt = buf.toString().trimRight();
    }

    if (cancelToken?.isCancelled == true) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final sw = Stopwatch()..start();

    String? effectiveWorkingDir = workingDirectory?.trim();
    if ((effectiveWorkingDir == null || effectiveWorkingDir.isEmpty) &&
        useOperationsContext &&
        effectiveConfig.hasOperationsProject) {
      final candidateDir = Directory(
        effectiveConfig.operationsProjectPath.trim(),
      );
      if (candidateDir.existsSync()) {
        effectiveWorkingDir = candidateDir.path;
      }
    }

    final bool enableProjectMcps =
        useOperationsContext && effectiveConfig.enableMcpServers;

    final denyToolFlags = enableProjectMcps
        ? buildMcpDenyToolFlags(
            config: effectiveConfig,
            diagnostics: mcpDiagnostics,
            extraDisabledServers: extraDisabledMcpServers,
          )
        : const <String>[];

    final mcpConfigFlags = enableProjectMcps
        ? buildAdditionalMcpConfigFlags(diagnostics: mcpDiagnostics)
        : const <String>[];

    final trimmedAgentName = agentName?.trim();
    final executionOptionFlags = buildExecutionOptionFlags(effectiveConfig);

    final bool useStreaming =
        onEvent != null && _streamingProcessRunner != null;

    // Para prompts cortos en una sola línea (o comandos slash <= 2500 chars)
    // pasamos el prompt directamente en `-p`.
    // Para prompts largos o multilínea (análisis de Work Items con contexto,
    // historial y protocolo `copilot-ask-question`):
    // - En Windows, Copilot CLI SIN `-p` abre el TUI interactivo (bloquea
    //   hasta timeout) y CON `-p` ignora `stdin`.
    // - Por eso, cuando el prompt es multilínea o extenso y no es un comando
    //   slash corto, lo persistimos en un archivo temporal dentro del
    //   directorio de trabajo (o `Directory.systemTemp` si no hay workingDir)
    //   y pasamos `-p` instruyendo al agente a leer ese archivo directamente
    //   (y lo eliminamos en `finally`).
    final bool isSlashPrompt = trimmedPrompt.startsWith('/');
    final String singleLineSlashPrompt = isSlashPrompt
        ? trimmedPrompt.replaceAll(RegExp(r'\s*\r?\n+\s*'), ' | ').trim()
        : trimmedPrompt;
    // Ampliar el umbral inline para comandos slash (/find + ambiente BD +
    // memoria + objetos/archivos locales) hasta 4000 chars para evitar crear
    // archivo temporal (y ahorrarse 1 turno de herramienta extra).
    final bool sendSlashDirectlyInP =
        isSlashPrompt && singleLineSlashPrompt.length <= 4000;
    final bool useTempPromptFile =
        !sendSlashDirectlyInP &&
        (trimmedPrompt.length > 2500 || trimmedPrompt.contains('\n'));

    File? tempPromptFile;
    String pArg = sendSlashDirectlyInP ? singleLineSlashPrompt : trimmedPrompt;
    String? stdinPayload;

    if (useTempPromptFile) {
      final baseDirPath =
          (effectiveWorkingDir != null && effectiveWorkingDir.trim().isNotEmpty)
          ? effectiveWorkingDir.trim()
          : Directory.systemTemp.path;
      final promptFileName =
          '.copilot_prompt_${DateTime.now().microsecondsSinceEpoch}.md';
      final candidate = File(
        '$baseDirPath${Platform.pathSeparator}$promptFileName',
      );
      try {
        candidate.writeAsStringSync(trimmedPrompt, flush: true);
        tempPromptFile = candidate;
        pArg =
            'Lee y ejecuta exactamente todas las instrucciones y el contexto del archivo "$promptFileName" (ruta: ${candidate.path}). No menciones este archivo temporal en tu respuesta final.';
      } catch (_) {
        // Fallback: si no se pudo escribir en disco (p. ej. permisos o
        // directorio inexistente en pruebas), compactamos a una sola línea
        // dentro de `-p` si cabe, o usamos stdin.
        final flattened = trimmedPrompt
            .replaceAll(RegExp(r'\s*\r?\n+\s*'), ' ')
            .trim();
        if (flattened.length <= 6000) {
          pArg = flattened;
        } else {
          pArg =
              'Lee y responde siguiendo exactamente las instrucciones y el contexto recibidos por entrada estandar (stdin).';
          stdinPayload = trimmedPrompt;
        }
      }
    }

    final attachmentDirs = <String>{
      for (final att in validAttachments)
        if (File(att.localPath).parent.path.trim().isNotEmpty)
          File(att.localPath).parent.path.trim(),
    };

    final trimmedResumeId = resumeSessionId?.trim();
    final args = <String>[
      if (trimmedResumeId != null && trimmedResumeId.isNotEmpty) ...<String>[
        '--resume',
        trimmedResumeId,
      ],
      if (useOperationsContext &&
          trimmedAgentName != null &&
          trimmedAgentName.isNotEmpty) ...<String>['--agent', trimmedAgentName],
      for (final dir in attachmentDirs) ...<String>['--add-dir', dir],
      '-p',
      pArg,
      if (useStreaming)
        ...(enableProjectMcps ? _baseStreamingFlags : _streamingStrictFlags)
      else if (enableProjectMcps)
        ..._baseNonInteractiveFlags
      else
        ..._nonInteractiveFlags,
      ...executionOptionFlags,
      ...mcpConfigFlags,
      ...denyToolFlags,
      if (modelArg != null) ...<String>['--model', modelArg],
    ];

    CopilotCliEventParser? parser;
    CopilotProcessOutput output;
    try {
      if (useStreaming) {
        parser = CopilotCliEventParser(
          onEvent: (event) {
            if (cancelToken?.isCancelled == true) return;
            onEvent(event);
          },
        );
        output = await _runCancellable(
          cancelToken: cancelToken,
          action: () => _streamingProcessRunner(
            cliPath,
            args,
            stdinText: stdinPayload,
            workingDirectory: effectiveWorkingDir,
            timeout: timeout,
            cancelToken: cancelToken,
            onStdoutLine: (line) {
              if (cancelToken?.isCancelled == true) return;
              parser!.processStdoutLine(line);
            },
          ),
        );
      } else {
        output = await _runCancellable(
          cancelToken: cancelToken,
          action: () => _processRunner(
            cliPath,
            args,
            stdinText: stdinPayload,
            workingDirectory: effectiveWorkingDir,
            timeout: timeout,
            cancelToken: cancelToken,
          ),
        );
      }
    } finally {
      if (tempPromptFile != null) {
        try {
          if (tempPromptFile.existsSync()) {
            tempPromptFile.deleteSync();
          }
        } catch (_) {}
      }
    }
    sw.stop();

    if (cancelToken?.isCancelled == true) {
      parser?.finalize(failed: true);
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    if (output.exitCode != 0) {
      parser?.finalize(failed: true);
      final combined = _combineOutputs(output);
      throw CopilotCliException(
        _friendlyErrorMessage(combined, output.exitCode, cliPath),
        isNotInstalled: _looksLikeNotInstalled(combined, output.exitCode),
        isAuthError: _looksLikeAuthError(combined),
        isSessionError:
            trimmedResumeId != null &&
            trimmedResumeId.isNotEmpty &&
            _looksLikeSessionResumeError(combined),
        rawOutput: combined,
      );
    }

    parser?.finalize(failed: false);

    final String cleaned = parser != null
        ? _cleanCliOutput(parser.resolvedText).trim()
        : _cleanCliOutput(output.stdout).trim();
    final capturedAsk = parser?.capturedAskQuestion;
    if (cleaned.isEmpty && capturedAsk == null) {
      final errText = _cleanCliOutput(output.stderr).trim();
      throw CopilotCliException(
        errText.isNotEmpty
            ? errText
            : 'GitHub Copilot CLI no devolvió contenido en la respuesta.',
        rawOutput: errText,
      );
    }

    return CopilotPromptResult(
      text: cleaned,
      sessionId: parser?.sessionId ?? trimmedResumeId,
      durationMs: sw.elapsedMilliseconds,
      modelUsed: parser?.modelUsed ?? modelArg ?? 'predeterminado',
      activitySteps: parser?.steps ?? const <CopilotActivityStep>[],
      askQuestion: capturedAsk,
      usage: parser?.usage,
    );
  }

  /// Limpia de forma best-effort archivos temporales `.copilot_prompt_*.md`
  /// antiguos que hayan quedado huérfanos tras cierres abruptos o bloqueos.
  Future<int> cleanupOrphanedTempPromptFiles({
    Duration maxAge = const Duration(hours: 1),
    String? extraWorkingDirectory,
  }) async {
    final dirsToScan = <Directory>[Directory.systemTemp];
    final trimmedExtra = extraWorkingDirectory?.trim();
    if (trimmedExtra != null && trimmedExtra.isNotEmpty) {
      final d = Directory(trimmedExtra);
      if (d.existsSync() && d.path != Directory.systemTemp.path) {
        dirsToScan.add(d);
      }
    }
    final cutoff = DateTime.now().subtract(maxAge);
    var removed = 0;
    for (final dir in dirsToScan) {
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is! File) continue;
          final name = entity.path.split(Platform.pathSeparator).last;
          if (!name.startsWith('.copilot_prompt_') || !name.endsWith('.md')) {
            continue;
          }
          try {
            final stat = await entity.stat();
            if (stat.modified.isBefore(cutoff)) {
              await entity.delete();
              removed++;
            }
          } catch (_) {}
        }
      } catch (_) {}
    }
    return removed;
  }

  /// Firma inyectable para consultar modelos disponibles en pruebas.
  static Future<List<CopilotModelInfo>> Function({
    String? overrideCliPath,
    Duration timeout,
  })?
  _modelsFetcherForTesting;

  @visibleForTesting
  static void setModelsFetcherForTesting(
    Future<List<CopilotModelInfo>> Function({
      String? overrideCliPath,
      Duration timeout,
    })?
    fetcher,
  ) {
    _modelsFetcherForTesting = fetcher;
  }

  /// Parsea la respuesta JSON-RPC de `session/new` de `copilot --acp`
  /// extrayendo los modelos habilitados para la cuenta autenticada.
  static List<CopilotModelInfo> parseAcpSessionModels(
    Map<String, dynamic> rpcMessage,
  ) {
    final result = rpcMessage['result'];
    if (result is! Map) return const <CopilotModelInfo>[];
    final modelsObj = result['models'];
    if (modelsObj is! Map) return const <CopilotModelInfo>[];
    final currentModelId = modelsObj['currentModelId']?.toString().trim() ?? '';
    final rawList = modelsObj['availableModels'];
    if (rawList is! List) return const <CopilotModelInfo>[];

    final byId = <String, CopilotModelInfo>{};
    for (final item in rawList) {
      if (item is! Map) continue;
      final id = item['modelId']?.toString().trim() ?? '';
      if (id.isEmpty) continue;

      final meta = item['_meta'];
      String? usage;
      String? priceCategory;
      String? enablement;
      if (meta is Map) {
        usage = meta['copilotUsage']?.toString().trim();
        priceCategory = meta['copilotPriceCategory']?.toString().trim();
        enablement = meta['copilotEnablement']?.toString().trim();
      }
      if (enablement != null &&
          enablement.isNotEmpty &&
          enablement.toLowerCase() != 'enabled') {
        continue;
      }

      final name = (item['name']?.toString().trim() ?? '').isNotEmpty
          ? item['name'].toString().trim()
          : id;
      final rawDesc = item['description']?.toString().trim() ?? '';
      final desc = rawDesc.replaceAll('┬╖', '·');

      final candidate = CopilotModelInfo(
        id: id,
        name: name,
        description: desc,
        usageMultiplier: (usage != null && usage.isNotEmpty) ? usage : null,
        priceCategory: (priceCategory != null && priceCategory.isNotEmpty)
            ? priceCategory
            : null,
        isCurrentDefault: id == currentModelId,
      );

      final existing = byId[id];
      if (existing == null ||
          (existing.usageMultiplier == null &&
              candidate.usageMultiplier != null)) {
        byId[id] = candidate;
      }
    }

    return List<CopilotModelInfo>.unmodifiable(byId.values);
  }

  /// Consulta dinámicamente los modelos disponibles en la cuenta autenticada
  /// de GitHub Copilot CLI usando el protocolo ACP (`copilot --acp`).
  ///
  /// Cuando [forceRefresh] es `false`, reutiliza la lista ya cargada en
  /// memoria, respeta un cooldown de [emptyRetryCooldown] si un intento previo
  /// retornó vacío y deduplica llamadas concurrentes en vuelo.
  Future<List<CopilotModelInfo>> fetchAvailableModels({
    String? overrideCliPath,
    bool updateSharedState = true,
    bool forceRefresh = false,
    Duration timeout = const Duration(seconds: 20),
    Duration emptyRetryCooldown = const Duration(minutes: 2),
  }) async {
    final cfg = await CopilotConfigService.instance.loadConfig();
    final configuredCli = (overrideCliPath ?? cfg.effectiveCliPath).trim();
    final cliPath = resolveExecutablePath(
      configuredCli.isEmpty ? 'copilot' : configuredCli,
    );

    if (!forceRefresh) {
      final cached = CopilotConfigService.instance.availableModels.value;
      if (cached.isNotEmpty) {
        return cached;
      }
      final fromAcp = CopilotAcpSession.instance.lastDiscoveredModels;
      if (fromAcp.isNotEmpty) {
        if (updateSharedState) {
          CopilotConfigService.instance.setAvailableModels(fromAcp);
        }
        return fromAcp;
      }
      final existing = _inFlightModelsFetch;
      if (existing != null && _inFlightModelsCliPath == cliPath) {
        return existing;
      }
      if (_lastModelsAttemptAt != null &&
          _lastModelsAttemptCliPath == cliPath &&
          DateTime.now().difference(_lastModelsAttemptAt!) <
              emptyRetryCooldown) {
        return const <CopilotModelInfo>[];
      }
    }

    final future = _runFetchAvailableModels(
      cliPath: cliPath,
      overrideCliPath: overrideCliPath,
      updateSharedState: updateSharedState,
      timeout: timeout,
    );

    _inFlightModelsFetch = future;
    _inFlightModelsCliPath = cliPath;
    future.whenComplete(() {
      if (identical(_inFlightModelsFetch, future)) {
        _inFlightModelsFetch = null;
        _inFlightModelsCliPath = null;
      }
    });

    return future;
  }

  Future<List<CopilotModelInfo>> _runFetchAvailableModels({
    required String cliPath,
    required String? overrideCliPath,
    required bool updateSharedState,
    required Duration timeout,
  }) async {
    _lastModelsAttemptAt = DateTime.now();
    _lastModelsAttemptCliPath = cliPath;

    if (_modelsFetcherForTesting != null) {
      final models = await _modelsFetcherForTesting!(
        overrideCliPath: overrideCliPath,
        timeout: timeout,
      );
      if (updateSharedState) {
        CopilotConfigService.instance.setAvailableModels(models);
        if (models.isNotEmpty) {
          _markAuthenticatedFromModelsFetch(cliPath);
        }
      }
      return models;
    }

    final runInShell =
        Platform.isWindows &&
        (cliPath.toLowerCase().endsWith('.cmd') ||
            cliPath.toLowerCase().endsWith('.bat') ||
            !cliPath.contains(Platform.pathSeparator));

    Process? proc;
    try {
      proc = await Process.start(cliPath, const <String>[
        '--acp',
      ], runInShell: runInShell);

      final completer = Completer<List<CopilotModelInfo>>();
      var sentSessionNew = false;

      final sub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              final trimmed = line.trim();
              if (trimmed.isEmpty || !trimmed.startsWith('{')) return;
              try {
                final decoded = jsonDecode(trimmed);
                if (decoded is! Map) return;
                final map = Map<String, dynamic>.from(decoded);
                final id = map['id'];
                if (id == 1 && !sentSessionNew) {
                  sentSessionNew = true;
                  final cwd = Directory.current.path;
                  proc?.stdin.writeln(
                    jsonEncode(<String, dynamic>{
                      'jsonrpc': '2.0',
                      'id': 2,
                      'method': 'session/new',
                      'params': <String, dynamic>{
                        'cwd': cwd,
                        'mcpServers': const <dynamic>[],
                      },
                    }),
                  );
                } else if (id == 2 && !completer.isCompleted) {
                  completer.complete(parseAcpSessionModels(map));
                }
              } catch (_) {}
            },
            onError: (_) {
              if (!completer.isCompleted) {
                completer.complete(const <CopilotModelInfo>[]);
              }
            },
            onDone: () {
              if (!completer.isCompleted) {
                completer.complete(const <CopilotModelInfo>[]);
              }
            },
          );

      // Drenar stderr para evitar bloqueo del buffer en Windows.
      final errSub = proc.stderr.listen((_) {});

      proc.stdin.writeln(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': <String, dynamic>{
            'protocolVersion': 1,
            'clientCapabilities': const <String, dynamic>{},
            'clientInfo': const <String, dynamic>{
              'name': 'proc_dynamic_sirweb',
              'version': '1.0',
            },
          },
        }),
      );

      final models = await completer.future.timeout(
        timeout,
        onTimeout: () => const <CopilotModelInfo>[],
      );

      await sub.cancel();
      await errSub.cancel();
      if (updateSharedState && models.isNotEmpty) {
        CopilotConfigService.instance.setAvailableModels(models);
        _markAuthenticatedFromModelsFetch(cliPath);
      }
      return models;
    } catch (_) {
      return const <CopilotModelInfo>[];
    } finally {
      try {
        proc?.kill();
      } catch (_) {}
    }
  }

  /// Si `fetchAvailableModels` recibió modelos válidos vía `copilot --acp`
  /// (`session/new`), la sesión de Copilot CLI está autenticada; promueve el
  /// estado compartido si todavía marcaba `authenticated: false`.
  static void _markAuthenticatedFromModelsFetch(String cliPath) {
    final current = CopilotConfigService.instance.status.value;
    if (current != null && current.authenticated) return;
    CopilotConfigService.instance.setStatus(
      CopilotCliStatus(
        installed: true,
        authenticated: true,
        cliPath: current?.cliPath ?? cliPath,
        cliVersion: current?.cliVersion,
        accountLogin: current?.accountLogin,
        latencyMs: current?.latencyMs,
        checkedAt: DateTime.now(),
      ),
    );
  }

  Future<String?> _tryReadGitHubAccount({
    CopilotCancelToken? cancelToken,
  }) async {
    try {
      final out = await _processRunner(
        'gh',
        const <String>['auth', 'status'],
        timeout: const Duration(seconds: 6),
        cancelToken: cancelToken,
      );
      final combined = '${out.stdout}\n${out.stderr}';
      final match = RegExp(
        r'Logged in to [^\s]+ account ([^\s(]+)',
        caseSensitive: false,
      ).firstMatch(combined);
      if (match != null) {
        return match.group(1)?.trim();
      }
      final alt = RegExp(
        r'Logged in to [^\s]+ as ([^\s(]+)',
        caseSensitive: false,
      ).firstMatch(combined);
      return alt?.group(1)?.trim();
    } catch (_) {
      return null;
    }
  }

  static String _cleanCliOutput(String raw) {
    return raw.replaceAll(_ansiEscapeRegex, '').replaceAll('\r\n', '\n').trim();
  }

  static String _combineOutputs(CopilotProcessOutput out) {
    final err = _cleanCliOutput(out.stderr);
    final std = _cleanCliOutput(out.stdout);
    if (err.isNotEmpty && std.isNotEmpty) return '$err\n$std';
    return err.isNotEmpty ? err : std;
  }

  static bool _looksLikeNotInstalled(String text, int exitCode) {
    final lower = text.toLowerCase();
    return exitCode == 9009 ||
        exitCode == 127 ||
        lower.contains(
          'is not recognized as an internal or external command',
        ) ||
        lower.contains('no se reconoce como un comando interno o externo') ||
        lower.contains('cannot find the file') ||
        lower.contains('no such file or directory');
  }

  static bool _looksLikeAuthError(String text) {
    final lower = text.toLowerCase();
    return lower.contains('not authenticated') ||
        lower.contains('not logged in') ||
        lower.contains('authentication') ||
        lower.contains('unauthorized') ||
        lower.contains('copilot login') ||
        lower.contains('gh auth login') ||
        lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('token expired') ||
        lower.contains('forbidden');
  }

  /// Detecta errores recuperables de `--resume <sessionId>` (sesión bloqueada
  /// por otro proceso, no encontrada o corrupta) para reintentar en una sesión
  /// nueva con el contexto completo.
  static bool _looksLikeSessionResumeError(String text) {
    final lower = text.toLowerCase();
    return lower.contains('sessioninuseerror') ||
        lower.contains('is in use by another copilot process') ||
        lower.contains('was found but could not be loaded') ||
        lower.contains('session not found') ||
        lower.contains('failed to resume session') ||
        lower.contains('could not resume session') ||
        lower.contains('cannot resume session');
  }

  static String _notInstalledMessage(String cliPath) {
    return 'No se encontró GitHub Copilot CLI ("$cliPath") en este equipo. '
        'Instálalo en Windows con "winget install GitHub.Copilot" o '
        '"npm install -g @github/copilot", o indica la ruta completa del ejecutable.';
  }

  static String _friendlyErrorMessage(
    String combined,
    int exitCode,
    String cliPath,
  ) {
    if (_looksLikeNotInstalled(combined, exitCode)) {
      return _notInstalledMessage(cliPath);
    }
    if (_looksLikeAuthError(combined)) {
      return 'Tu sesión empresarial de GitHub Copilot no está iniciada o expiró. '
          'Usa el botón "Iniciar sesión con GitHub Copilot" (copilot login) y vuelve a probar.'
          '${combined.isNotEmpty ? '\n\nDetalle: $combined' : ''}';
    }
    if (combined.toLowerCase().contains('policy') ||
        combined.toLowerCase().contains('disabled by your organization')) {
      return 'Tu organización restringe esta acción o modelo en GitHub Copilot Enterprise.\n\nDetalle: $combined';
    }
    if (combined.isNotEmpty) {
      return 'GitHub Copilot CLI finalizó con error (código $exitCode):\n$combined';
    }
    return 'GitHub Copilot CLI finalizó con código de error $exitCode.';
  }

  /// Construye los flags de ejecución de Copilot CLI según el modo, el
  /// esfuerzo de razonamiento y el nivel de permisos elegidos en [config].
  ///
  /// Nota: En Copilot CLI las reglas `--deny-tool` tienen precedencia sobre
  /// `--allow-all-tools` y `--yolo`, por lo que los bloqueos MCP del usuario
  /// siguen respetándose siempre.
  static List<String> buildExecutionOptionFlags(CopilotConfig config) {
    final flags = <String>[];

    switch (config.permissionLevel) {
      case CopilotPermissionLevel.allowTools:
        flags.add('--allow-all-tools');
        break;
      case CopilotPermissionLevel.allowAll:
        flags.add('--yolo');
        break;
      case CopilotPermissionLevel.restricted:
        break;
    }

    switch (config.chatMode) {
      case CopilotChatMode.agent:
        break;
      case CopilotChatMode.plan:
        flags.add('--plan');
        break;
      case CopilotChatMode.autopilot:
        flags
          ..add('--mode')
          ..add('autopilot');
        break;
    }

    final effortVal = config.reasoningEffort.cliValue;
    if (effortVal != null && effortVal.isNotEmpty) {
      flags
        ..add('--reasoning-effort')
        ..add(effortVal);
    }

    return flags;
  }

  /// Ejecuta [action] y aborta inmediatamente con [CopilotCliException]
  /// (`isCancelled: true`) en cuanto [cancelToken] es cancelado.
  static Future<T> _runCancellable<T>({
    required CopilotCancelToken? cancelToken,
    required Future<T> Function() action,
  }) async {
    if (cancelToken == null) return action();
    if (cancelToken.isCancelled) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final completer = Completer<T>();

    void onCancel() {
      if (!completer.isCompleted) {
        completer.completeError(
          const CopilotCliException(
            'Consulta cancelada por el usuario.',
            isCancelled: true,
          ),
        );
      }
    }

    cancelToken.addListener(onCancel);
    try {
      final future = action();
      future.then(
        (value) {
          if (!completer.isCompleted) completer.complete(value);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        },
      );
      return await completer.future;
    } finally {
      cancelToken.removeListener(onCancel);
    }
  }

  /// Normaliza una clave de servidor MCP para que sea válida como identificador
  /// de regla en `--deny-tool <server>(<tool>)` y `--disable-mcp-server <server>`
  /// de GitHub Copilot CLI (el parser rechaza espacios en blanco en el nombre).
  ///
  /// Ej: `"Sirweb MCP Server"` → `"Sirweb-MCP-Server"`.
  static String normalizeMcpCliServerKey(String rawKey) {
    final trimmed = rawKey.trim();
    if (trimmed.isEmpty) return '';
    return trimmed
        .replaceAll(RegExp(r'\s+'), '-')
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '-')
        .replaceAll(RegExp(r'-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  /// Construye los flags `--disable-mcp-server` y `--deny-tool` para Copilot
  /// CLI a partir de los servidores MCP y herramientas deshabilitadas en
  /// [config], [diagnostics] y [extraDisabledServers].
  static List<String> buildMcpDenyToolFlags({
    required CopilotConfig config,
    McpDiagnosticsSnapshot? diagnostics,
    List<String> extraDisabledServers = const <String>[],
  }) {
    final flags = <String>[];
    final deniedServers = <String>{};

    for (final entry in config.mcpServerEnabled.entries) {
      if (!entry.value) {
        final cliKey = normalizeMcpCliServerKey(entry.key);
        if (cliKey.isNotEmpty) deniedServers.add(cliKey);
      }
    }

    if (diagnostics != null) {
      for (final srv in diagnostics.servers) {
        if (!srv.enabled) {
          final cliKey = normalizeMcpCliServerKey(srv.serverKey);
          if (cliKey.isNotEmpty) deniedServers.add(cliKey);
        }
      }
    }

    for (final extra in extraDisabledServers) {
      final cliKey = normalizeMcpCliServerKey(extra);
      if (cliKey.isNotEmpty) {
        deniedServers.add(cliKey);
      }
    }

    for (final srvKey in deniedServers) {
      flags
        ..add('--disable-mcp-server')
        ..add(srvKey)
        ..add('--deny-tool')
        ..add(srvKey);
    }

    final deniedToolsByServer = <String, Set<String>>{};
    for (final entry in config.disabledMcpTools.entries) {
      final cliKey = normalizeMcpCliServerKey(entry.key);
      if (cliKey.isEmpty || deniedServers.contains(cliKey)) continue;
      deniedToolsByServer
          .putIfAbsent(cliKey, () => <String>{})
          .addAll(
            entry.value
                .map((e) => e.trim())
                .where((e) => e.isNotEmpty && !e.contains(RegExp(r'\s'))),
          );
    }
    if (diagnostics != null) {
      for (final srv in diagnostics.servers) {
        final cliKey = normalizeMcpCliServerKey(srv.serverKey);
        if (!srv.enabled || cliKey.isEmpty || deniedServers.contains(cliKey)) {
          continue;
        }
        if (srv.disabledTools.isNotEmpty) {
          deniedToolsByServer
              .putIfAbsent(cliKey, () => <String>{})
              .addAll(
                srv.disabledTools
                    .map((e) => e.trim())
                    .where((e) => e.isNotEmpty && !e.contains(RegExp(r'\s'))),
              );
        }
      }
    }

    for (final entry in deniedToolsByServer.entries) {
      for (final tool in entry.value) {
        flags
          ..add('--deny-tool')
          ..add('${entry.key}($tool)');
      }
    }
    return flags;
  }

  /// Genera `--additional-mcp-config <json>` para servidores MCP habilitados
  /// que fueron descubiertos en `.vscode/mcp.json` o `Code/User/mcp.json`
  /// (y NO provienen de `~/.copilot/mcp-config.json`), asegurando que Copilot
  /// CLI siempre vea `Sirweb-MCP-Server` y demás MCPs del proyecto.
  ///
  /// Además normaliza las claves con espacios (p. ej. `"Sirweb MCP Server"` →
  /// `"Sirweb-MCP-Server"`) para que coincidan con las reglas `--deny-tool`
  /// aceptadas por el parser de Copilot CLI.
  static List<String> buildAdditionalMcpConfigFlags({
    McpDiagnosticsSnapshot? diagnostics,
  }) {
    if (diagnostics == null) return const <String>[];
    final extraServers = <String, Map<String, dynamic>>{};
    for (final srv in diagnostics.servers) {
      if (!srv.installed || !srv.enabled || srv.rawConfig == null) continue;
      final source = (srv.sourceFile ?? '').replaceAll('\\', '/').toLowerCase();
      if (source.endsWith('/.copilot/mcp-config.json')) {
        continue;
      }
      final cliKey = normalizeMcpCliServerKey(srv.serverKey);
      if (cliKey.isEmpty) continue;
      extraServers[cliKey] = srv.rawConfig!;
    }
    if (extraServers.isEmpty) return const <String>[];
    final payload = jsonEncode(<String, dynamic>{'mcpServers': extraServers});
    return <String>['--additional-mcp-config', payload];
  }

  static Future<CopilotProcessOutput> _defaultProcessRunner(
    String executable,
    List<String> arguments, {
    String? stdinText,
    String? workingDirectory,
    required Duration timeout,
    CopilotCancelToken? cancelToken,
  }) async {
    Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        runInShell: true,
      );
    } on ProcessException catch (e) {
      throw CopilotCliException(
        _notInstalledMessage(executable),
        isNotInstalled: true,
        rawOutput: e.message,
      );
    }

    cancelToken?.attach(process);
    if (cancelToken?.isCancelled == true) {
      cancelToken?.detach(process);
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    try {
      final stdoutFuture = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final stderrFuture = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();

      if (stdinText != null) {
        process.stdin.add(utf8.encode(stdinText));
      }
      await process.stdin.close();

      final exitCode = await _awaitExitCodeOrCancel(
        process: process,
        timeout: timeout,
        cancelToken: cancelToken,
      );

      final results = await Future.wait<String>(<Future<String>>[
        stdoutFuture.timeout(const Duration(seconds: 2), onTimeout: () => ''),
        stderrFuture.timeout(const Duration(seconds: 2), onTimeout: () => ''),
      ]);

      return CopilotProcessOutput(
        exitCode: exitCode,
        stdout: results[0],
        stderr: results[1],
      );
    } finally {
      cancelToken?.detach(process);
    }
  }

  static Future<int> _awaitExitCodeOrCancel({
    required Process process,
    required Duration timeout,
    required CopilotCancelToken? cancelToken,
    Stream<void>? activityStream,
    Future<int>? terminalResultFuture,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final completer = Completer<int>();
    Timer? idleTimer;
    Timer? maxTotalTimer;
    Timer? postResultGraceTimer;
    StreamSubscription<void>? activitySub;

    void killProcessTree() {
      if (Platform.isWindows) {
        try {
          Process.run('taskkill', ['/F', '/T', '/PID', '${process.pid}']);
        } catch (_) {}
      }
      try {
        process.kill(ProcessSignal.sigkill);
      } catch (_) {
        try {
          process.kill();
        } catch (_) {}
      }
    }

    // Tope de espera sin actividad: cuando hay streaming con MCPs/herramientas
    // activas, las llamadas a MCPs lentos (Oracle/Azure DevOps) o modelos con
    // razonamiento alto pueden tardar >120s entre eventos; garantizamos un piso
    // razonable de 180s en streaming si el usuario dejó el valor por defecto.
    final effectiveIdleTimeout =
        (activityStream != null && timeout.inSeconds < 180)
        ? const Duration(seconds: 180)
        : timeout;

    void resetIdleTimer() {
      idleTimer?.cancel();
      idleTimer = Timer(effectiveIdleTimeout, () {
        if (completer.isCompleted) return;
        killProcessTree();
        completer.completeError(
          CopilotCliException(
            'Tiempo de espera agotado (${effectiveIdleTimeout.inSeconds}s sin actividad) esperando respuesta de GitHub Copilot CLI.',
            isTimeout: true,
          ),
        );
      });
    }

    void onCancel() {
      if (completer.isCompleted) return;
      completer.completeError(
        const CopilotCliException(
          'Consulta cancelada por el usuario.',
          isCancelled: true,
        ),
      );
    }

    resetIdleTimer();

    // Tope absoluto generoso (3x timeout, mínimo 10 min) cuando hay actividad
    // en streaming, para evitar procesos zombis infinitos sin cortar análisis
    // legítimos con múltiples llamadas MCP.
    if (activityStream != null) {
      final maxTotalSeconds = (timeout.inSeconds * 3).clamp(600, 1800);
      maxTotalTimer = Timer(Duration(seconds: maxTotalSeconds), () {
        if (completer.isCompleted) return;
        killProcessTree();
        completer.completeError(
          CopilotCliException(
            'Tiempo máximo total agotado (${maxTotalSeconds}s) esperando respuesta de GitHub Copilot CLI.',
            isTimeout: true,
          ),
        );
      });
      activitySub = activityStream.listen((_) => resetIdleTimer());
    }

    // Si Copilot CLI ya emitió el evento terminal `result` pero algún subproceso
    // MCP hijo mantiene vivos los pipes o el árbol de proceso en Windows, damos
    // un breve periodo de gracia (3s) para un cierre limpio y luego cerramos el
    // árbol de proceso liberando inmediatamente el lock de la sesión.
    if (terminalResultFuture != null) {
      unawaited(
        terminalResultFuture.then((reportedExitCode) {
          if (completer.isCompleted) return;
          postResultGraceTimer?.cancel();
          postResultGraceTimer = Timer(const Duration(seconds: 3), () {
            if (completer.isCompleted) return;
            killProcessTree();
            completer.complete(reportedExitCode);
          });
        }),
      );
    }

    cancelToken?.addListener(onCancel);

    unawaited(
      process.exitCode.then(
        (code) {
          if (!completer.isCompleted) {
            completer.complete(code);
          }
        },
        onError: (Object err, StackTrace st) {
          if (!completer.isCompleted) {
            completer.completeError(err, st);
          }
        },
      ),
    );

    try {
      return await completer.future;
    } finally {
      idleTimer?.cancel();
      maxTotalTimer?.cancel();
      postResultGraceTimer?.cancel();
      unawaited(activitySub?.cancel());
      cancelToken?.removeListener(onCancel);
    }
  }

  static Future<CopilotProcessOutput> _defaultStreamingProcessRunner(
    String executable,
    List<String> arguments, {
    String? stdinText,
    String? workingDirectory,
    required Duration timeout,
    CopilotCancelToken? cancelToken,
    void Function(String line)? onStdoutLine,
    void Function(String line)? onStderrLine,
  }) async {
    Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        runInShell: true,
      );
    } on ProcessException catch (e) {
      throw CopilotCliException(
        _notInstalledMessage(executable),
        isNotInstalled: true,
        rawOutput: e.message,
      );
    }

    cancelToken?.attach(process);
    if (cancelToken?.isCancelled == true) {
      cancelToken?.detach(process);
      throw const CopilotCliException(
        'Consulta cancelada por el usuario.',
        isCancelled: true,
      );
    }

    final stdoutBuf = StringBuffer();
    final stderrBuf = StringBuffer();
    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    final idleActivity = StreamController<void>.broadcast();
    final resultEventCompleter = Completer<int>();

    bool looksLikeTerminalResultLine(String line) {
      final trimmed = line.trim();
      if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) return false;
      if (!trimmed.contains('"type"') || !trimmed.contains('"result"')) {
        return false;
      }
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map && decoded['type']?.toString().trim() == 'result') {
          return true;
        }
      } catch (_) {}
      return false;
    }

    int parseTerminalResultExitCode(String line) {
      try {
        final decoded = jsonDecode(line.trim());
        if (decoded is Map) {
          final data = decoded['data'];
          final rawCode =
              (data is Map ? data['exitCode'] : null) ?? decoded['exitCode'];
          if (rawCode is num) return rawCode.toInt();
        }
      } catch (_) {}
      return 0;
    }

    final stdoutSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (cancelToken?.isCancelled == true) return;
            if (!idleActivity.isClosed) {
              idleActivity.add(null);
            }
            if (stdoutBuf.isNotEmpty) stdoutBuf.write('\n');
            stdoutBuf.write(line);
            try {
              onStdoutLine?.call(line);
            } catch (_) {}
            if (!resultEventCompleter.isCompleted &&
                looksLikeTerminalResultLine(line)) {
              resultEventCompleter.complete(parseTerminalResultExitCode(line));
            }
          },
          onError: (_) {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          },
          onDone: () {
            if (!stdoutDone.isCompleted) stdoutDone.complete();
          },
        );

    final stderrSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (cancelToken?.isCancelled == true) return;
            if (!idleActivity.isClosed) {
              idleActivity.add(null);
            }
            if (stderrBuf.isNotEmpty) stderrBuf.write('\n');
            stderrBuf.write(line);
            try {
              onStderrLine?.call(line);
            } catch (_) {}
          },
          onError: (_) {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
          onDone: () {
            if (!stderrDone.isCompleted) stderrDone.complete();
          },
        );

    try {
      if (stdinText != null) {
        process.stdin.add(utf8.encode(stdinText));
      }
      await process.stdin.close();

      final exitCode = await _awaitExitCodeOrCancel(
        process: process,
        timeout: timeout,
        cancelToken: cancelToken,
        activityStream: idleActivity.stream,
        terminalResultFuture: resultEventCompleter.future,
      );

      if (cancelToken?.isCancelled != true) {
        await Future.wait<void>(<Future<void>>[
          stdoutDone.future.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          ),
          stderrDone.future.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          ),
        ]);
      }

      return CopilotProcessOutput(
        exitCode: exitCode,
        stdout: stdoutBuf.toString(),
        stderr: stderrBuf.toString(),
      );
    } finally {
      unawaited(stdoutSub.cancel());
      unawaited(stderrSub.cancel());
      unawaited(idleActivity.close());
      cancelToken?.detach(process);
    }
  }
}

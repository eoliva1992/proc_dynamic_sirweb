import 'dart:convert';

/// Opción seleccionable dentro de una pregunta interactiva (`askQuestion`)
/// emitida por GitHub Copilot dentro del chat.
class CopilotAskQuestionOption {
  final String label;
  final String? description;
  final bool recommended;

  const CopilotAskQuestionOption({
    required this.label,
    this.description,
    this.recommended = false,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'label': label,
    if (description != null && description!.trim().isNotEmpty)
      'description': description!.trim(),
    if (recommended) 'recommended': true,
  };

  factory CopilotAskQuestionOption.fromJson(Map<String, dynamic> json) {
    final label = (json['label'] ?? json['value'] ?? '').toString().trim();
    final descRaw = json['description']?.toString().trim();
    return CopilotAskQuestionOption(
      label: label,
      description: (descRaw != null && descRaw.isNotEmpty) ? descRaw : null,
      recommended: json['recommended'] == true,
    );
  }
}

/// Pregunta individual dentro de un bloque interactivo `copilot-ask-question`.
class CopilotAskQuestion {
  final String id;
  final String header;
  final String question;
  final String? message;
  final bool multiSelect;
  final bool allowFreeformInput;
  final List<CopilotAskQuestionOption> options;

  const CopilotAskQuestion({
    required this.id,
    required this.header,
    required this.question,
    this.message,
    this.multiSelect = false,
    this.allowFreeformInput = true,
    this.options = const <CopilotAskQuestionOption>[],
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'header': header,
    'question': question,
    if (message != null && message!.trim().isNotEmpty)
      'message': message!.trim(),
    if (multiSelect) 'multiSelect': true,
    'allowFreeformInput': allowFreeformInput,
    if (options.isNotEmpty)
      'options': options.map((o) => o.toJson()).toList(growable: false),
  };

  factory CopilotAskQuestion.fromJson(
    Map<String, dynamic> json, {
    int index = 0,
  }) {
    final headerRaw = (json['header'] ?? json['title'] ?? '').toString().trim();
    final questionRaw = (json['question'] ?? json['prompt'] ?? '')
        .toString()
        .trim();
    final idRaw = (json['id'] ?? '').toString().trim();
    final header = headerRaw.isNotEmpty ? headerRaw : 'Pregunta ${index + 1}';
    final id = idRaw.isNotEmpty ? idRaw : 'q_${index + 1}';
    final msgRaw = json['message']?.toString().trim();

    final parsedOptions = <CopilotAskQuestionOption>[];
    final rawOpts = json['options'] ?? json['choices'];
    if (rawOpts is List) {
      for (final item in rawOpts) {
        if (item is Map) {
          final opt = CopilotAskQuestionOption.fromJson(
            Map<String, dynamic>.from(item),
          );
          if (opt.label.isNotEmpty) {
            parsedOptions.add(opt);
          }
        } else if (item is String && item.trim().isNotEmpty) {
          parsedOptions.add(CopilotAskQuestionOption(label: item.trim()));
        }
      }
    }

    final allowFreeformRaw =
        json['allowFreeformInput'] ?? json['allow_freeform'];
    final allowFreeform = allowFreeformRaw is bool ? allowFreeformRaw : true;

    return CopilotAskQuestion(
      id: id,
      header: header,
      question: questionRaw,
      message: (msgRaw != null && msgRaw.isNotEmpty) ? msgRaw : null,
      multiSelect: json['multiSelect'] == true || json['multi_select'] == true,
      allowFreeformInput: parsedOptions.isEmpty ? true : allowFreeform,
      options: List<CopilotAskQuestionOption>.unmodifiable(parsedOptions),
    );
  }
}

/// Respuesta seleccionada/ingresada por el usuario para una pregunta.
class CopilotAskQuestionAnswer {
  final List<String> selectedOptions;
  final String freeText;

  const CopilotAskQuestionAnswer({
    this.selectedOptions = const <String>[],
    this.freeText = '',
  });

  bool get hasAnswer =>
      selectedOptions.isNotEmpty || freeText.trim().isNotEmpty;

  String toReadableSummary() {
    final parts = <String>[];
    if (selectedOptions.isNotEmpty) {
      parts.add(selectedOptions.join(', '));
    }
    final trimmed = freeText.trim();
    if (trimmed.isNotEmpty) {
      parts.add(trimmed);
    }
    return parts.join(' — ');
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (selectedOptions.isNotEmpty) 'selectedOptions': selectedOptions,
    if (freeText.trim().isNotEmpty) 'freeText': freeText.trim(),
  };

  factory CopilotAskQuestionAnswer.fromJson(Map<String, dynamic> json) {
    final rawSelected = json['selectedOptions'];
    final selected = <String>[];
    if (rawSelected is List) {
      for (final item in rawSelected) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) selected.add(s);
      }
    }
    return CopilotAskQuestionAnswer(
      selectedOptions: List<String>.unmodifiable(selected),
      freeText: json['freeText']?.toString().trim() ?? '',
    );
  }
}

/// Conjunto de preguntas interactivas asociadas a un mensaje del asistente,
/// junto con el estado de respuesta para persistencia en el historial.
class CopilotAskQuestionBundle {
  final List<CopilotAskQuestion> questions;
  final Map<String, CopilotAskQuestionAnswer> answers;
  final bool isAnswered;
  final bool isSkipped;
  final DateTime? answeredAt;

  const CopilotAskQuestionBundle({
    required this.questions,
    this.answers = const <String, CopilotAskQuestionAnswer>{},
    this.isAnswered = false,
    this.isSkipped = false,
    this.answeredAt,
  });

  bool get isResolved => isAnswered || isSkipped;

  CopilotAskQuestionBundle copyWith({
    List<CopilotAskQuestion>? questions,
    Map<String, CopilotAskQuestionAnswer>? answers,
    bool? isAnswered,
    bool? isSkipped,
    DateTime? answeredAt,
  }) {
    return CopilotAskQuestionBundle(
      questions: questions ?? this.questions,
      answers: answers ?? this.answers,
      isAnswered: isAnswered ?? this.isAnswered,
      isSkipped: isSkipped ?? this.isSkipped,
      answeredAt: answeredAt ?? this.answeredAt,
    );
  }

  /// Formatea las respuestas en Markdown claro para enviarlas como mensaje
  /// del usuario al siguiente turno de Copilot.
  String formatUserReply(Map<String, CopilotAskQuestionAnswer> submitted) {
    if (questions.length == 1) {
      final q = questions.first;
      final ans = submitted[q.id];
      final summary = ans?.toReadableSummary() ?? '';
      return '**${q.header}:** $summary';
    }
    final buf = StringBuffer('Respuestas a tus preguntas:\n');
    for (final q in questions) {
      final ans = submitted[q.id];
      if (ans == null || !ans.hasAnswer) continue;
      buf.writeln('- **${q.header}:** ${ans.toReadableSummary()}');
    }
    return buf.toString().trim();
  }

  /// Resumen compacto de las preguntas formuladas para incluir en el historial
  /// enviado en turnos posteriores sin reenviar JSON crudo.
  String toHistorySummary() {
    final buf = StringBuffer('[Preguntas interactivas formuladas al usuario:');
    for (final q in questions) {
      buf.write(' (${q.header}: ${q.question}');
      if (q.options.isNotEmpty) {
        buf.write(' | Opciones: ${q.options.map((o) => o.label).join(', ')}');
      }
      buf.write(')');
    }
    buf.write(']');
    return buf.toString();
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'questions': questions.map((q) => q.toJson()).toList(growable: false),
    if (answers.isNotEmpty)
      'answers': answers.map((k, v) => MapEntry(k, v.toJson())),
    if (isAnswered) 'isAnswered': true,
    if (isSkipped) 'isSkipped': true,
    if (answeredAt != null) 'answeredAt': answeredAt!.toIso8601String(),
  };

  factory CopilotAskQuestionBundle.fromJson(Map<String, dynamic> json) {
    final rawQuestions = json['questions'];
    final questions = <CopilotAskQuestion>[];
    if (rawQuestions is List) {
      for (var i = 0; i < rawQuestions.length; i++) {
        final item = rawQuestions[i];
        if (item is Map) {
          final q = CopilotAskQuestion.fromJson(
            Map<String, dynamic>.from(item),
            index: i,
          );
          if (q.question.isNotEmpty) {
            questions.add(q);
          }
        }
      }
    }

    final answers = <String, CopilotAskQuestionAnswer>{};
    final rawAnswers = json['answers'];
    if (rawAnswers is Map) {
      for (final entry in rawAnswers.entries) {
        if (entry.value is Map) {
          answers[entry.key.toString()] = CopilotAskQuestionAnswer.fromJson(
            Map<String, dynamic>.from(entry.value as Map),
          );
        }
      }
    }

    final tsRaw = json['answeredAt']?.toString();
    return CopilotAskQuestionBundle(
      questions: List<CopilotAskQuestion>.unmodifiable(questions),
      answers: Map<String, CopilotAskQuestionAnswer>.unmodifiable(answers),
      isAnswered: json['isAnswered'] == true,
      isSkipped: json['isSkipped'] == true,
      answeredAt: tsRaw != null ? DateTime.tryParse(tsRaw) : null,
    );
  }
}

/// Resultado de parsear una respuesta Markdown de Copilot buscando bloques
/// estructurados `copilot-ask-question`.
class CopilotAskQuestionParseResult {
  final String cleanMarkdown;
  final CopilotAskQuestionBundle? bundle;

  const CopilotAskQuestionParseResult({
    required this.cleanMarkdown,
    this.bundle,
  });
}

/// Parser tolerante para bloques cercados ` ```copilot-ask-question ... ``` `
/// (o ` ```ask-question ... ``` `).
class CopilotAskQuestionParser {
  const CopilotAskQuestionParser._();

  static final RegExp _completeFenceRegex = RegExp(
    r'```(?:copilot-ask-question|ask-question|askquestion)\s*\r?\n([\s\S]*?)```',
    caseSensitive: false,
  );

  static final RegExp _openingFenceRegex = RegExp(
    r'```(?:copilot-ask-question|ask-question|askquestion)\b',
    caseSensitive: false,
  );

  /// Extrae todos los bloques válidos de preguntas y devuelve el Markdown
  /// limpio sin el JSON crudo. Si un bloque tiene JSON inválido, se conserva
  /// el texto intacto sin lanzar excepciones.
  static CopilotAskQuestionParseResult parse(String rawMarkdown) {
    if (rawMarkdown.trim().isEmpty) {
      return CopilotAskQuestionParseResult(cleanMarkdown: rawMarkdown);
    }

    final matches = _completeFenceRegex.allMatches(rawMarkdown).toList();
    if (matches.isEmpty) {
      return CopilotAskQuestionParseResult(cleanMarkdown: rawMarkdown);
    }

    final extractedQuestions = <CopilotAskQuestion>[];
    final rangesToStrip = <(int, int)>[];

    for (final match in matches) {
      final jsonBody = (match.group(1) ?? '').trim();
      final parsed = _tryDecodeQuestions(jsonBody, extractedQuestions.length);
      if (parsed.isNotEmpty) {
        extractedQuestions.addAll(parsed);
        rangesToStrip.add((match.start, match.end));
      }
    }

    if (extractedQuestions.isEmpty) {
      return CopilotAskQuestionParseResult(cleanMarkdown: rawMarkdown);
    }

    final buf = StringBuffer();
    var cursor = 0;
    for (final (start, end) in rangesToStrip) {
      if (start > cursor) {
        buf.write(rawMarkdown.substring(cursor, start));
      }
      cursor = end;
    }
    if (cursor < rawMarkdown.length) {
      buf.write(rawMarkdown.substring(cursor));
    }

    final clean = buf.toString().replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();

    return CopilotAskQuestionParseResult(
      cleanMarkdown: clean,
      bundle: CopilotAskQuestionBundle(
        questions: List<CopilotAskQuestion>.unmodifiable(extractedQuestions),
      ),
    );
  }

  /// Durante el streaming en vivo, oculta bloques `copilot-ask-question`
  /// completos o todavía abiertos para que el usuario no vea JSON crudo
  /// mientras Copilot termina de emitir la pregunta interactiva.
  static String stripForStreamingPreview(String liveMarkdown) {
    if (liveMarkdown.isEmpty) return liveMarkdown;
    var cleaned = liveMarkdown.replaceAll(_completeFenceRegex, '');
    final openMatch = _openingFenceRegex.firstMatch(cleaned);
    if (openMatch != null) {
      cleaned = cleaned.substring(0, openMatch.start);
    }
    return cleaned.replaceAll(RegExp(r'\n{3,}'), '\n\n').trimRight();
  }

  /// Indica si el texto en streaming ya comenzó a emitir un bloque
  /// `copilot-ask-question`.
  static bool hasAskQuestionFence(String text) =>
      _openingFenceRegex.hasMatch(text);

  /// Extrae preguntas desde los argumentos de una llamada a herramienta
  /// `ask_user`, `ask_questions`, `askQuestion` o `vscode_askQuestions`.
  static List<CopilotAskQuestion> parseFromToolArguments(
    dynamic arguments, {
    int baseIndex = 0,
  }) {
    if (arguments == null) return const <CopilotAskQuestion>[];
    dynamic decoded = arguments;
    if (decoded is String) {
      final trimmed = decoded.trim();
      if (trimmed.isEmpty) return const <CopilotAskQuestion>[];
      try {
        decoded = jsonDecode(trimmed);
      } catch (_) {
        return const <CopilotAskQuestion>[];
      }
    }
    return _extractQuestionsFromDecoded(decoded, baseIndex);
  }

  static List<CopilotAskQuestion> _tryDecodeQuestions(
    String rawJson,
    int baseIndex,
  ) {
    if (rawJson.isEmpty) return const <CopilotAskQuestion>[];
    try {
      final decoded = jsonDecode(rawJson);
      return _extractQuestionsFromDecoded(decoded, baseIndex);
    } catch (_) {
      return const <CopilotAskQuestion>[];
    }
  }

  static List<CopilotAskQuestion> _extractQuestionsFromDecoded(
    dynamic decoded,
    int baseIndex,
  ) {
    final rawList = <dynamic>[];
    if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);
      final qs = map['questions'];
      if (qs is List) {
        rawList.addAll(qs);
      } else if (map.containsKey('question') || map.containsKey('prompt')) {
        rawList.add(map);
      }
    } else if (decoded is List) {
      rawList.addAll(decoded);
    }

    final result = <CopilotAskQuestion>[];
    for (var i = 0; i < rawList.length; i++) {
      final item = rawList[i];
      if (item is Map) {
        final q = CopilotAskQuestion.fromJson(
          Map<String, dynamic>.from(item),
          index: baseIndex + result.length,
        );
        if (q.question.isNotEmpty) {
          result.add(q);
        }
      }
    }
    return result;
  }
}

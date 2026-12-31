import 'package:flutter/material.dart';

import '../../models/copilot_ask_question.dart';

/// Tarjeta interactiva embebida en una burbuja de Copilot para responder
/// bloques `copilot-ask-question` (opción única, múltiple o texto libre).
class CopilotAskQuestionCard extends StatefulWidget {
  final CopilotAskQuestionBundle bundle;
  final bool disabled;
  final void Function(Map<String, CopilotAskQuestionAnswer> answers) onSubmit;
  final VoidCallback? onSkip;

  const CopilotAskQuestionCard({
    super.key,
    required this.bundle,
    required this.onSubmit,
    this.disabled = false,
    this.onSkip,
  });

  @override
  State<CopilotAskQuestionCard> createState() => _CopilotAskQuestionCardState();
}

class _CopilotAskQuestionCardState extends State<CopilotAskQuestionCard> {
  final Map<String, Set<String>> _selectedByQuestion = <String, Set<String>>{};
  final Map<String, TextEditingController> _freeTextCtrls =
      <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    _syncControllers();
  }

  @override
  void didUpdateWidget(covariant CopilotAskQuestionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bundle != widget.bundle) {
      _syncControllers();
    }
  }

  void _syncControllers() {
    final validIds = widget.bundle.questions.map((q) => q.id).toSet();
    final staleIds = _freeTextCtrls.keys
        .where((id) => !validIds.contains(id))
        .toList();
    for (final id in staleIds) {
      _freeTextCtrls.remove(id)?.dispose();
      _selectedByQuestion.remove(id);
    }

    for (final q in widget.bundle.questions) {
      _selectedByQuestion.putIfAbsent(q.id, () => <String>{});
      _freeTextCtrls.putIfAbsent(q.id, () {
        final ctrl = TextEditingController();
        ctrl.addListener(_onFreeTextChanged);
        return ctrl;
      });
    }
  }

  void _onFreeTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final ctrl in _freeTextCtrls.values) {
      ctrl.removeListener(_onFreeTextChanged);
      ctrl.dispose();
    }
    super.dispose();
  }

  bool _questionHasAnswer(CopilotAskQuestion q) {
    final selected = _selectedByQuestion[q.id];
    final free = _freeTextCtrls[q.id]?.text.trim() ?? '';
    return (selected != null && selected.isNotEmpty) || free.isNotEmpty;
  }

  bool get _canSubmit {
    if (widget.disabled || widget.bundle.isResolved) return false;
    if (widget.bundle.questions.isEmpty) return false;
    return widget.bundle.questions.every(_questionHasAnswer);
  }

  int get _answeredCount =>
      widget.bundle.questions.where(_questionHasAnswer).length;

  void _toggleOption(CopilotAskQuestion q, String label) {
    if (widget.disabled || widget.bundle.isResolved) return;
    setState(() {
      final current = _selectedByQuestion.putIfAbsent(q.id, () => <String>{});
      if (q.multiSelect) {
        if (current.contains(label)) {
          current.remove(label);
        } else {
          current.add(label);
        }
      } else {
        if (current.contains(label)) {
          current.clear();
        } else {
          current
            ..clear()
            ..add(label);
        }
      }
    });
  }

  void _handleSubmit() {
    if (!_canSubmit) return;
    final answers = <String, CopilotAskQuestionAnswer>{};
    for (final q in widget.bundle.questions) {
      final selected = _selectedByQuestion[q.id] ?? const <String>{};
      final freeText = _freeTextCtrls[q.id]?.text.trim() ?? '';
      // Preserva el orden original de las opciones.
      final orderedSelected = <String>[
        for (final opt in q.options)
          if (selected.contains(opt.label)) opt.label,
      ];
      answers[q.id] = CopilotAskQuestionAnswer(
        selectedOptions: orderedSelected,
        freeText: freeText,
      );
    }
    widget.onSubmit(answers);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (widget.bundle.isResolved) {
      return _buildResolvedView(cs, isDark);
    }

    return Container(
      key: const ValueKey('copilot_ask_question_card'),
      decoration: BoxDecoration(
        color: isDark
            ? cs.surfaceContainerHigh.withValues(alpha: 0.72)
            : cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: cs.primary.withValues(alpha: isDark ? 0.42 : 0.30),
        ),
        boxShadow: [
          BoxShadow(
            color: cs.primary.withValues(alpha: isDark ? 0.08 : 0.05),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Encabezado de la tarjeta
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: cs.primaryContainer.withValues(
                alpha: isDark ? 0.34 : 0.42,
              ),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(11),
              ),
              border: Border(
                bottom: BorderSide(
                  color: cs.primary.withValues(alpha: isDark ? 0.25 : 0.16),
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.quiz_outlined, size: 15, color: cs.primary),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    widget.bundle.questions.length == 1
                        ? 'Copilot necesita tu confirmación'
                        : 'Copilot tiene ${widget.bundle.questions.length} preguntas',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                if (widget.bundle.questions.length > 1)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surface.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$_answeredCount/${widget.bundle.questions.length}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: cs.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // Preguntas
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < widget.bundle.questions.length; i++) ...[
                  if (i > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.55),
                      ),
                    ),
                  _buildQuestionBlock(
                    cs,
                    isDark,
                    widget.bundle.questions[i],
                    index: i,
                  ),
                ],
              ],
            ),
          ),

          // Barra de acciones inferior
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 12, 9),
            decoration: BoxDecoration(
              color: cs.surfaceContainerHighest.withValues(
                alpha: isDark ? 0.25 : 0.35,
              ),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(11),
              ),
              border: Border(
                top: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ),
            child: Row(
              children: [
                if (widget.onSkip != null)
                  TextButton(
                    key: const ValueKey('copilot_ask_question_skip_btn'),
                    onPressed: widget.disabled ? null : widget.onSkip,
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      foregroundColor: cs.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                    ),
                    child: const Text(
                      'Omitir',
                      style: TextStyle(fontSize: 11.5),
                    ),
                  ),
                const Spacer(),
                FilledButton.icon(
                  key: const ValueKey('copilot_ask_question_submit_btn'),
                  onPressed: _canSubmit ? _handleSubmit : null,
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  icon: const Icon(Icons.send_rounded, size: 14),
                  label: Text(
                    widget.bundle.questions.length == 1
                        ? 'Enviar respuesta'
                        : 'Enviar respuestas',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuestionBlock(
    ColorScheme cs,
    bool isDark,
    CopilotAskQuestion q, {
    required int index,
  }) {
    final selected = _selectedByQuestion[q.id] ?? const <String>{};
    final ctrl = _freeTextCtrls[q.id]!;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: cs.secondaryContainer.withValues(alpha: 0.75),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Text(
                q.header,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: cs.onSecondaryContainer,
                ),
              ),
            ),
            if (q.multiSelect) ...[
              const SizedBox(width: 6),
              Text(
                'Selección múltiple',
                style: TextStyle(
                  fontSize: 10.5,
                  color: cs.onSurfaceVariant,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 5),
        Text(
          q.question,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
            height: 1.35,
          ),
        ),
        if (q.message != null && q.message!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            q.message!,
            style: TextStyle(
              fontSize: 11.5,
              color: cs.onSurfaceVariant,
              height: 1.35,
            ),
          ),
        ],
        if (q.options.isNotEmpty) ...[
          const SizedBox(height: 8),
          Column(
            children: [
              for (var optIdx = 0; optIdx < q.options.length; optIdx++) ...[
                if (optIdx > 0) const SizedBox(height: 6),
                _buildOptionTile(
                  cs,
                  isDark,
                  q,
                  q.options[optIdx],
                  isSelected: selected.contains(q.options[optIdx].label),
                  optionKey: ValueKey('copilot_ask_q_${q.id}_opt_$optIdx'),
                ),
              ],
            ],
          ),
        ],
        if (q.allowFreeformInput) ...[
          const SizedBox(height: 8),
          TextField(
            key: ValueKey('copilot_ask_q_${q.id}_freetext'),
            controller: ctrl,
            enabled: !widget.disabled,
            minLines: 1,
            maxLines: 3,
            textInputAction: TextInputAction.send,
            style: const TextStyle(fontSize: 12),
            onSubmitted: (_) {
              if (_canSubmit) _handleSubmit();
            },
            decoration: InputDecoration(
              isDense: true,
              hintText: q.options.isEmpty
                  ? 'Escribe tu respuesta… (Enter para enviar)'
                  : 'Otra respuesta o comentario adicional (opcional · Enter para enviar)…',
              hintStyle: TextStyle(
                fontSize: 11.5,
                color: cs.onSurfaceVariant.withValues(alpha: 0.72),
              ),
              filled: true,
              fillColor: cs.surfaceContainerLowest.withValues(
                alpha: isDark ? 0.45 : 0.9,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.7),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.65),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: cs.primary, width: 1.3),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildOptionTile(
    ColorScheme cs,
    bool isDark,
    CopilotAskQuestion q,
    CopilotAskQuestionOption opt, {
    required bool isSelected,
    required Key optionKey,
  }) {
    final bg = isSelected
        ? cs.primaryContainer.withValues(alpha: isDark ? 0.48 : 0.62)
        : cs.surfaceContainerLow.withValues(alpha: isDark ? 0.48 : 0.8);
    final borderColor = isSelected
        ? cs.primary.withValues(alpha: 0.85)
        : cs.outlineVariant.withValues(alpha: 0.55);

    return Material(
      key: optionKey,
      color: Colors.transparent,
      child: InkWell(
        onTap: widget.disabled ? null : () => _toggleOption(q, opt.label),
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor, width: isSelected ? 1.3 : 1),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  q.multiSelect
                      ? (isSelected
                            ? Icons.check_box_rounded
                            : Icons.check_box_outline_blank_rounded)
                      : (isSelected
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded),
                  size: 16,
                  color: isSelected ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            opt.label,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: isSelected
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                        if (opt.recommended) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: cs.primary.withValues(
                                alpha: isDark ? 0.28 : 0.14,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              'Recomendado',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: cs.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (opt.description != null &&
                        opt.description!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        opt.description!,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildResolvedView(ColorScheme cs, bool isDark) {
    final isSkipped = widget.bundle.isSkipped && !widget.bundle.isAnswered;
    final accent = isSkipped ? cs.onSurfaceVariant : const Color(0xFF2EA043);
    return Container(
      key: const ValueKey('copilot_ask_question_resolved'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.12 : 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: accent.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isSkipped
                    ? Icons.fast_forward_rounded
                    : Icons.check_circle_outline_rounded,
                size: 14,
                color: accent,
              ),
              const SizedBox(width: 6),
              Text(
                isSkipped
                    ? 'Pregunta omitida'
                    : (widget.bundle.questions.length == 1
                          ? 'Respuesta enviada'
                          : 'Respuestas enviadas'),
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
            ],
          ),
          if (!isSkipped) ...[
            const SizedBox(height: 5),
            for (final q in widget.bundle.questions)
              if (widget.bundle.answers[q.id]?.hasAnswer == true)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '${q.header}: ',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        TextSpan(
                          text: widget.bundle.answers[q.id]!
                              .toReadableSummary(),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

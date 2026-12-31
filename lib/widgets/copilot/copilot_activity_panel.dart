import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/copilot_models.dart';
import '../app_toast.dart';

/// Panel compacto y expandible que muestra los pasos ejecutados por GitHub
/// Copilot CLI (fases, llamadas al modelo, herramientas y servidores MCP).
///
/// Soporta dos modos:
/// - **En vivo (`isLive: true`)**: inicia colapsado en una línea con transición
///   animada del paso activo, barra fina de progreso, cronómetro en vivo,
///   contador de pasos, botón discreto de cancelar y timeline vertical
///   expandible al hacer clic.
/// - **Historial (`isLive: false`)**: resumen colapsado en una sola línea
///   (por ejemplo `"Actividad · 4 pasos · 1 MCP"`) adjunto a cada respuesta
///   del asistente, expandible suavemente en cualquier momento.
class CopilotActivityPanel extends StatefulWidget {
  final List<CopilotActivityStep> steps;
  final bool isLive;
  final Duration? elapsed;
  final bool initiallyExpanded;
  final VoidCallback? onCancel;

  const CopilotActivityPanel({
    super.key,
    required this.steps,
    required this.isLive,
    this.elapsed,
    this.initiallyExpanded = false,
    this.onCancel,
  });

  @override
  State<CopilotActivityPanel> createState() => _CopilotActivityPanelState();
}

class _CopilotActivityPanelState extends State<CopilotActivityPanel> {
  late bool _expanded;
  String? _copiedStepId;
  Timer? _copiedStepTimer;

  static const Color _runningColor = Color(0xFF388BFD);
  static const Color _successColor = Color(0xFF2EA043);
  static const Color _errorColor = Color(0xFFE5484D);
  static const Color _mcpColor = Color(0xFF8B5CF6);

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  void dispose() {
    _copiedStepTimer?.cancel();
    super.dispose();
  }

  void _copyStepDetail(CopilotActivityStep step) {
    final detail = step.detail?.trim() ?? '';
    if (detail.isEmpty) return;
    Clipboard.setData(ClipboardData(text: detail));
    AppToast.info('Detalle del paso copiado al portapapeles.');
    _copiedStepTimer?.cancel();
    setState(() => _copiedStepId = step.id);
    _copiedStepTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) {
        setState(() => _copiedStepId = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final steps = widget.steps;
    final activeStep = _findActiveStep(steps);
    final failedCount = steps
        .where((s) => s.status == CopilotActivityStatus.failed)
        .length;
    final mcpCount = steps
        .where((s) => s.kind == CopilotActivityKind.mcpCall)
        .length;
    final toolCount = steps
        .where(
          (s) =>
              s.kind == CopilotActivityKind.toolCall ||
              s.kind == CopilotActivityKind.mcpCall,
        )
        .length;

    final headerBg = widget.isLive
        ? (isDark
              ? _runningColor.withValues(alpha: 0.08)
              : _runningColor.withValues(alpha: 0.05))
        : (isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.36)
              : cs.surfaceContainerHighest.withValues(alpha: 0.55));
    final borderColor = widget.isLive
        ? _runningColor.withValues(alpha: isDark ? 0.38 : 0.30)
        : cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.65);

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        decoration: BoxDecoration(
          color: headerBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: borderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.isLive)
              SizedBox(
                height: 2,
                child: LinearProgressIndicator(
                  backgroundColor: _runningColor.withValues(alpha: 0.12),
                  valueColor: const AlwaysStoppedAnimation<Color>(
                    _runningColor,
                  ),
                ),
              ),
            InkWell(
              key: const ValueKey('copilot_activity_panel_toggle'),
              onTap: steps.isEmpty
                  ? null
                  : () => setState(() => _expanded = !_expanded),
              borderRadius: BorderRadius.circular(9),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                child: Row(
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: KeyedSubtree(
                        key: ValueKey<String>(
                          widget.isLive
                              ? 'live'
                              : (failedCount > 0 ? 'failed' : 'ok'),
                        ),
                        child: _buildHeaderLeading(failedCount),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _buildHeaderTitle(
                        theme: theme,
                        cs: cs,
                        activeStep: activeStep,
                        stepCount: steps.length,
                        toolCount: toolCount,
                        mcpCount: mcpCount,
                        failedCount: failedCount,
                      ),
                    ),
                    if (widget.isLive && steps.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _runningColor.withValues(
                            alpha: isDark ? 0.18 : 0.11,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          steps.length == 1
                              ? '1 paso'
                              : '${steps.length} pasos',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? const Color(0xFF79C0FF)
                                : const Color(0xFF0969DA),
                          ),
                        ),
                      ),
                    ],
                    if (widget.elapsed != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surface.withValues(
                            alpha: isDark ? 0.55 : 0.85,
                          ),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: cs.outlineVariant.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          _formatDuration(widget.elapsed!),
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.2,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    if (widget.isLive && widget.onCancel != null) ...[
                      const SizedBox(width: 6),
                      TextButton.icon(
                        onPressed: widget.onCancel,
                        icon: const Icon(
                          Icons.stop_circle_outlined,
                          size: 13.5,
                        ),
                        label: const Text('Cancelar'),
                        style: TextButton.styleFrom(
                          foregroundColor: _errorColor,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          textStyle: const TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                    if (steps.isNotEmpty) ...[
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: (_expanded && steps.isNotEmpty)
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Divider(
                          height: 1,
                          thickness: 1,
                          color: cs.outlineVariant.withValues(alpha: 0.4),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 0; i < steps.length; i++)
                                _buildTimelineStepRow(
                                  theme: theme,
                                  cs: cs,
                                  isDark: isDark,
                                  step: steps[i],
                                  isLast: i == steps.length - 1,
                                ),
                            ],
                          ),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeaderLeading(int failedCount) {
    if (widget.isLive) {
      return const SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 2, color: _runningColor),
      );
    }
    if (failedCount > 0) {
      return const Icon(
        Icons.warning_amber_rounded,
        size: 15,
        color: _errorColor,
      );
    }
    return const Icon(
      Icons.check_circle_rounded,
      size: 15,
      color: _successColor,
    );
  }

  Widget _buildHeaderTitle({
    required ThemeData theme,
    required ColorScheme cs,
    required CopilotActivityStep? activeStep,
    required int stepCount,
    required int toolCount,
    required int mcpCount,
    required int failedCount,
  }) {
    if (widget.isLive) {
      final primaryText = activeStep != null
          ? activeStep.title
          : 'Iniciando GitHub Copilot CLI…';
      final detailText =
          (activeStep?.detail != null && activeStep!.detail!.trim().isNotEmpty)
          ? activeStep.detail!.trim()
          : null;
      final animKey = ValueKey<String>(
        '${activeStep?.id ?? 'init'}_$primaryText',
      );

      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) {
          final slide = Tween<Offset>(
            begin: const Offset(0, 0.22),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: slide, child: child),
          );
        },
        child: Align(
          key: animKey,
          alignment: Alignment.centerLeft,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (activeStep != null &&
                      activeStep.kind == CopilotActivityKind.mcpCall) ...[
                    _buildKindPill('MCP', _mcpColor),
                    const SizedBox(width: 6),
                  ] else if (activeStep != null &&
                      activeStep.kind == CopilotActivityKind.toolCall) ...[
                    _buildKindPill('Tool', _runningColor),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      primaryText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              if (detailText != null)
                Text(
                  detailText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10.4,
                    color: cs.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final parts = <String>[
      'Actividad',
      stepCount == 1 ? '1 paso' : '$stepCount pasos',
      if (mcpCount > 0) '$mcpCount MCP',
      if (toolCount > mcpCount) '${toolCount - mcpCount} herramientas',
      if (failedCount > 0) '$failedCount con error',
    ];
    return Text(
      parts.join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelSmall?.copyWith(
        fontSize: 11.2,
        fontWeight: FontWeight.w600,
        color: cs.onSurfaceVariant,
      ),
    );
  }

  Widget _buildKindPill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.7),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.2,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
          color: color,
        ),
      ),
    );
  }

  Widget _buildTimelineStepRow({
    required ThemeData theme,
    required ColorScheme cs,
    required bool isDark,
    required CopilotActivityStep step,
    required bool isLast,
  }) {
    final isRunning = step.status == CopilotActivityStatus.running;
    final isFailed = step.status == CopilotActivityStatus.failed;
    final lineColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.65);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 18,
            child: Column(
              children: [
                const SizedBox(height: 2),
                _buildStepStatusIcon(step.status),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 1.5,
                      margin: const EdgeInsets.symmetric(vertical: 3),
                      color: lineColor,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Icon(
                      _kindIcon(step.kind),
                      size: 13,
                      color: _kindColor(step.kind, cs),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            if (step.kind == CopilotActivityKind.mcpCall) ...[
                              _buildKindPill('MCP', _mcpColor),
                              const SizedBox(width: 5),
                            ] else if (step.kind ==
                                CopilotActivityKind.toolCall) ...[
                              _buildKindPill('Tool', _runningColor),
                              const SizedBox(width: 5),
                            ],
                            Expanded(
                              child: Text(
                                step.title,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontSize: 11.5,
                                  fontWeight: isRunning
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: isFailed ? _errorColor : cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (step.detail != null && step.detail!.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2.5),
                            child: step.kind == CopilotActivityKind.info
                                ? Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: cs.surface.withValues(
                                        alpha: isDark ? 0.45 : 0.7,
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: cs.outlineVariant.withValues(
                                          alpha: 0.35,
                                        ),
                                      ),
                                    ),
                                    child: Text(
                                      step.detail!,
                                      maxLines: 6,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: 10.6,
                                            height: 1.35,
                                            color: cs.onSurfaceVariant,
                                          ),
                                    ),
                                  )
                                : Text(
                                    step.detail!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      fontSize: 10.4,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                          ),
                      ],
                    ),
                  ),
                  if (step.detail != null &&
                      step.detail!.trim().isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message: _copiedStepId == step.id
                          ? 'Copiado'
                          : 'Copiar detalle del paso',
                      child: InkWell(
                        key: ValueKey('copilot_activity_copy_step_${step.id}'),
                        borderRadius: BorderRadius.circular(4),
                        onTap: () => _copyStepDetail(step),
                        child: Padding(
                          padding: const EdgeInsets.all(2.5),
                          child: Icon(
                            _copiedStepId == step.id
                                ? Icons.check_rounded
                                : Icons.copy_rounded,
                            size: 12,
                            color: _copiedStepId == step.id
                                ? _successColor
                                : cs.onSurfaceVariant.withValues(alpha: 0.78),
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (step.durationMs != null && step.durationMs! > 0) ...[
                    const SizedBox(width: 8),
                    Text(
                      _formatDuration(Duration(milliseconds: step.durationMs!)),
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 10,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepStatusIcon(CopilotActivityStatus status) {
    switch (status) {
      case CopilotActivityStatus.running:
        return const SizedBox(
          width: 12,
          height: 12,
          child: CircularProgressIndicator(
            strokeWidth: 1.8,
            color: _runningColor,
          ),
        );
      case CopilotActivityStatus.completed:
        return Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: _successColor.withValues(alpha: 0.14),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.check_rounded,
            size: 10,
            color: _successColor,
          ),
        );
      case CopilotActivityStatus.failed:
        return Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: _errorColor.withValues(alpha: 0.15),
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.close_rounded, size: 10, color: _errorColor),
        );
    }
  }

  static IconData _kindIcon(CopilotActivityKind kind) {
    switch (kind) {
      case CopilotActivityKind.phase:
        return Icons.bolt_outlined;
      case CopilotActivityKind.thinking:
        return Icons.psychology_outlined;
      case CopilotActivityKind.toolCall:
        return Icons.build_outlined;
      case CopilotActivityKind.mcpCall:
        return Icons.hub_outlined;
      case CopilotActivityKind.info:
        return Icons.notes_rounded;
      case CopilotActivityKind.error:
        return Icons.error_outline;
    }
  }

  static Color _kindColor(CopilotActivityKind kind, ColorScheme cs) {
    switch (kind) {
      case CopilotActivityKind.mcpCall:
        return _mcpColor;
      case CopilotActivityKind.toolCall:
        return _runningColor;
      case CopilotActivityKind.error:
        return _errorColor;
      case CopilotActivityKind.phase:
      case CopilotActivityKind.thinking:
      case CopilotActivityKind.info:
        return cs.onSurfaceVariant;
    }
  }

  static CopilotActivityStep? _findActiveStep(List<CopilotActivityStep> steps) {
    for (var i = steps.length - 1; i >= 0; i--) {
      if (steps[i].status == CopilotActivityStatus.running) {
        return steps[i];
      }
    }
    return steps.isNotEmpty ? steps.last : null;
  }

  static String _formatDuration(Duration d) {
    if (d.inMilliseconds < 1000) {
      return '${d.inMilliseconds} ms';
    }
    final secs = d.inMilliseconds / 1000.0;
    if (secs < 60) {
      return '${secs.toStringAsFixed(1)} s';
    }
    final mins = d.inMinutes;
    final remSecs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '${mins}m ${remSecs}s';
  }
}

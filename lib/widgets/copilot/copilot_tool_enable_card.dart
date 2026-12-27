import 'package:flutter/material.dart';

import '../../models/copilot_tool_enable_request.dart';

/// Tarjeta interactiva dentro del chat de Copilot que aparece cuando el modelo
/// recomienda habilitar una o más herramientas MCP actualmente deshabilitadas
/// (o cuando la UI detecta un rechazo por `--deny-tool`).
class CopilotToolEnableCard extends StatelessWidget {
  final CopilotToolEnableRequest request;
  final bool disabled;
  final VoidCallback onEnableTemporarily;
  final VoidCallback onEnablePermanently;
  final VoidCallback onDismiss;

  const CopilotToolEnableCard({
    super.key,
    required this.request,
    this.disabled = false,
    required this.onEnableTemporarily,
    required this.onEnablePermanently,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const accent = Color(0xFFD97706);

    if (request.resolved) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(
            alpha: isDark ? 0.35 : 0.6,
          ),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.55)),
        ),
        child: Row(
          children: [
            Icon(
              Icons.check_circle_outline_rounded,
              size: 15,
              color: cs.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                request.resolutionLabel ??
                    'Solicitud de herramientas (${request.tools.join(', ')}) atendida.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: cs.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.45 : 0.38),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.extension_rounded, size: 16, color: accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Herramienta(s) deshabilitada(s) en ${request.serverKey}',
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
              ),
            ],
          ),
          if (request.reason.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              request.reason,
              style: TextStyle(
                fontSize: 11.8,
                color: cs.onSurfaceVariant,
                height: 1.38,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final tool in request.tools)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surface.withValues(alpha: isDark ? 0.75 : 0.92),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: accent.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    tool,
                    style: TextStyle(
                      fontSize: 11.2,
                      fontFamily: 'Consolas',
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.icon(
                key: const ValueKey('copilot_enable_tools_temp_btn'),
                onPressed: disabled ? null : onEnableTemporarily,
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: const Icon(Icons.bolt_rounded, size: 14),
                label: const Text('Activar solo para este chat'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('copilot_enable_tools_perm_btn'),
                onPressed: disabled ? null : onEnablePermanently,
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                icon: const Icon(Icons.lock_open_rounded, size: 14),
                label: const Text('Activar permanentemente'),
              ),
              TextButton(
                key: const ValueKey('copilot_enable_tools_dismiss_btn'),
                onPressed: disabled ? null : onDismiss,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  textStyle: const TextStyle(fontSize: 11.5),
                ),
                child: const Text('Mantener deshabilitado'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

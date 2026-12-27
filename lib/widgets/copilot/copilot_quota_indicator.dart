import 'package:flutter/material.dart';

import '../../models/copilot_usage.dart';

/// Indicador compacto de cuota mensual de GitHub Copilot y uso de tokens de
/// la sesión actual, pensado para la barra superior de contexto del chat.
class CopilotQuotaIndicator extends StatelessWidget {
  final CopilotAccountQuota? quota;
  final CopilotTurnUsage sessionUsage;
  final bool loading;
  final VoidCallback? onRefresh;

  const CopilotQuotaIndicator({
    super.key,
    required this.quota,
    this.sessionUsage = CopilotTurnUsage.empty,
    this.loading = false,
    this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = _resolveAccentColor(cs);
    final chipLabel = _buildChipLabel();
    final tooltipText = _buildTooltipText();

    return MenuAnchor(
      alignmentOffset: const Offset(0, 6),
      style: MenuStyle(
        padding: WidgetStateProperty.all(EdgeInsets.zero),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.6)),
          ),
        ),
        backgroundColor: WidgetStateProperty.all(
          isDark ? cs.surfaceContainerHigh : cs.surface,
        ),
        elevation: WidgetStateProperty.all(6),
      ),
      menuChildren: [
        _QuotaPopoverContent(
          quota: quota,
          sessionUsage: sessionUsage,
          loading: loading,
          accentColor: accent,
          onRefresh: onRefresh,
        ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: tooltipText,
          child: InkWell(
            key: const ValueKey('copilot_quota_indicator_chip'),
            borderRadius: BorderRadius.circular(999),
            onTap: () {
              if (controller.isOpen) {
                controller.close();
              } else {
                controller.open();
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 7.5,
                vertical: 2.5,
              ),
              decoration: BoxDecoration(
                color: accent.withValues(alpha: isDark ? 0.16 : 0.10),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: accent.withValues(alpha: 0.35),
                  width: 0.8,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (loading && quota == null)
                    SizedBox(
                      width: 10,
                      height: 10,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: accent,
                      ),
                    )
                  else
                    Icon(Icons.bolt_rounded, size: 12.5, color: accent),
                  const SizedBox(width: 4),
                  Text(
                    chipLabel,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Color _resolveAccentColor(ColorScheme cs) {
    final q = quota;
    if (q != null && q.hasPremiumQuota) {
      if (q.premiumUnlimited) return const Color(0xFF16A34A);
      final pct = q.effectivePercentRemaining;
      if (pct != null) {
        if (pct < 10) return cs.error;
        if (pct <= 30) return const Color(0xFFD97706);
        return const Color(0xFF16A34A);
      }
    }
    if (sessionUsage.hasData) return cs.primary;
    return cs.onSurfaceVariant;
  }

  String _buildChipLabel() {
    if (loading && quota == null) {
      return 'Cuota…';
    }
    final q = quota;
    if (q != null && q.hasPremiumQuota) {
      if (q.premiumUnlimited) {
        if (sessionUsage.hasTokens) {
          return 'Ilimitado · ${CopilotTurnUsage.formatTokens(sessionUsage.totalTokens)} tok';
        }
        return 'Ilimitado';
      }
      if (q.premiumRemaining != null && q.premiumEntitlement != null) {
        final pct = q.effectivePercentRemaining;
        final pctText = pct != null ? ' (${pct.round()}%)' : '';
        return '${q.premiumRemaining}/${q.premiumEntitlement} req$pctText';
      }
      final pct = q.effectivePercentRemaining;
      if (pct != null) {
        return '${pct.round()}% cuota';
      }
    }
    if (sessionUsage.hasTokens) {
      return 'Sesión: ${CopilotTurnUsage.formatTokens(sessionUsage.totalTokens)} tok';
    }
    if (sessionUsage.premiumRequests != null &&
        sessionUsage.premiumRequests! > 0) {
      return 'Sesión: ${_formatPremium(sessionUsage.premiumRequests!)} req';
    }
    return 'Cuota N/D';
  }

  String _buildTooltipText() {
    final lines = <String>[];
    final q = quota;
    if (q != null && q.hasPremiumQuota) {
      if (q.premiumUnlimited) {
        lines.add('Cuota mensual Copilot: Ilimitada');
      } else if (q.premiumRemaining != null && q.premiumEntitlement != null) {
        final pct = q.effectivePercentRemaining;
        final pctText = pct != null ? ' (${pct.round()}%)' : '';
        lines.add(
          'Premium Requests restantes: ${q.premiumRemaining} / ${q.premiumEntitlement}$pctText',
        );
      }
      if (q.resetDate != null) {
        lines.add('Reinicio de cuota: ${_formatDate(q.resetDate!)}');
      }
    } else if (q != null && !q.isAvailable) {
      lines.add(_unavailableShortMessage(q.unavailableReason));
    }

    if (sessionUsage.hasTokens) {
      lines.add(
        'Tokens en esta sesión: ${CopilotTurnUsage.formatTokens(sessionUsage.totalTokens)} '
        '(entrada ${CopilotTurnUsage.formatTokens(sessionUsage.inputTokens)} · '
        'salida ${CopilotTurnUsage.formatTokens(sessionUsage.outputTokens)})',
      );
    }
    lines.add('Clic para ver detalle y actualizar');
    return lines.join('\n');
  }

  static String _unavailableShortMessage(
    CopilotQuotaUnavailableReason? reason,
  ) {
    switch (reason) {
      case CopilotQuotaUnavailableReason.ghNotInstalled:
        return 'Cuota de cuenta no disponible: instala GitHub CLI (gh).';
      case CopilotQuotaUnavailableReason.ghNotAuthenticated:
        return 'Cuota de cuenta no disponible: autentica gh (gh auth login).';
      case CopilotQuotaUnavailableReason.apiError:
      case null:
        return 'No se pudo consultar la cuota de la cuenta.';
    }
  }

  static String _formatPremium(double value) {
    if (value == value.roundToDouble()) return value.round().toString();
    return value.toStringAsFixed(2);
  }

  static String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    return '$d/$m/${local.year}';
  }
}

class _QuotaPopoverContent extends StatelessWidget {
  final CopilotAccountQuota? quota;
  final CopilotTurnUsage sessionUsage;
  final bool loading;
  final Color accentColor;
  final VoidCallback? onRefresh;

  const _QuotaPopoverContent({
    required this.quota,
    required this.sessionUsage,
    required this.loading,
    required this.accentColor,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final q = quota;

    return SizedBox(
      width: 285,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.bolt_rounded, size: 15, color: accentColor),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Cuota y consumo Copilot',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                Tooltip(
                  message: 'Actualizar cuota ahora',
                  child: InkWell(
                    key: const ValueKey('copilot_quota_refresh_btn'),
                    onTap: loading ? null : onRefresh,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: loading
                          ? SizedBox(
                              width: 12,
                              height: 12,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                                color: cs.primary,
                              ),
                            )
                          : Icon(
                              Icons.refresh_rounded,
                              size: 14,
                              color: cs.onSurfaceVariant,
                            ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (q != null && q.hasPremiumQuota) ...[
              if (q.planName != null && q.planName!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: _kvRow(cs, 'Plan', _prettyPlanName(q.planName!)),
                ),
              if (q.premiumUnlimited)
                _kvRow(cs, 'Premium Requests', 'Ilimitado')
              else ...[
                _kvRow(
                  cs,
                  'Premium Requests',
                  q.premiumRemaining != null && q.premiumEntitlement != null
                      ? '${q.premiumRemaining} / ${q.premiumEntitlement} rest.'
                      : '${q.effectivePercentRemaining?.round() ?? 0}% rest.',
                ),
                if (q.effectivePercentRemaining != null) ...[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      minHeight: 5,
                      value: (q.effectivePercentRemaining! / 100.0).clamp(
                        0.0,
                        1.0,
                      ),
                      backgroundColor: cs.surfaceContainerHighest.withValues(
                        alpha: isDark ? 0.55 : 0.85,
                      ),
                      valueColor: AlwaysStoppedAnimation<Color>(accentColor),
                    ),
                  ),
                ],
                if (q.premiumUsed != null) ...[
                  const SizedBox(height: 4),
                  _kvRow(cs, 'Consumidas este mes', '${q.premiumUsed} req'),
                ],
              ],
              if (q.chatEntitlement != null || q.chatUnlimited) ...[
                const SizedBox(height: 4),
                _kvRow(
                  cs,
                  'Cuota Chat',
                  q.chatUnlimited
                      ? 'Ilimitado'
                      : '${q.chatRemaining ?? 0} / ${q.chatEntitlement}',
                ),
              ],
              if (q.resetDate != null) ...[
                const SizedBox(height: 4),
                _kvRow(
                  cs,
                  'Reinicio mensual',
                  CopilotQuotaIndicator._formatDate(q.resetDate!),
                ),
              ],
            ] else ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(
                    alpha: isDark ? 0.45 : 0.65,
                  ),
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      CopilotQuotaIndicator._unavailableShortMessage(
                        q?.unavailableReason,
                      ),
                      style: TextStyle(
                        fontSize: 10.8,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      q?.unavailableReason ==
                              CopilotQuotaUnavailableReason.ghNotAuthenticated
                          ? 'Ejecuta "gh auth login" en tu terminal y pulsa actualizar.'
                          : (q?.unavailableReason ==
                                    CopilotQuotaUnavailableReason.ghNotInstalled
                                ? 'Instala GitHub CLI (gh) y autentícate con "gh auth login".'
                                : (q?.errorMessage ??
                                      'Pulsa actualizar para reintentar.')),
                      style: TextStyle(
                        fontSize: 10.2,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Divider(
                height: 1,
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            Text(
              'Uso en esta sesión',
              style: TextStyle(
                fontSize: 10.8,
                fontWeight: FontWeight.w700,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            if (sessionUsage.hasData) ...[
              if (sessionUsage.hasTokens) ...[
                _kvRow(
                  cs,
                  'Tokens totales',
                  CopilotTurnUsage.formatTokens(sessionUsage.totalTokens),
                ),
                const SizedBox(height: 2),
                _kvRow(
                  cs,
                  'Entrada / Salida',
                  '${CopilotTurnUsage.formatTokens(sessionUsage.inputTokens)} / '
                      '${CopilotTurnUsage.formatTokens(sessionUsage.outputTokens)}',
                ),
                if (sessionUsage.cachedInputTokens > 0) ...[
                  const SizedBox(height: 2),
                  _kvRow(
                    cs,
                    'Caché de entrada',
                    CopilotTurnUsage.formatTokens(
                      sessionUsage.cachedInputTokens,
                    ),
                  ),
                ],
              ],
              if (sessionUsage.premiumRequests != null &&
                  sessionUsage.premiumRequests! > 0) ...[
                const SizedBox(height: 2),
                _kvRow(
                  cs,
                  'Premium requests',
                  '${CopilotQuotaIndicator._formatPremium(sessionUsage.premiumRequests!)} req',
                ),
              ],
            ] else
              Text(
                'Aún sin consumo registrado en este chat.',
                style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
              ),
          ],
        ),
      ),
    );
  }

  Widget _kvRow(ColorScheme cs, String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 10.8, color: cs.onSurfaceVariant),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            value,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.8,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }

  static String _prettyPlanName(String raw) {
    final cleaned = raw.trim().replaceAll('_', ' ');
    if (cleaned.isEmpty) return raw;
    return cleaned[0].toUpperCase() + cleaned.substring(1);
  }
}

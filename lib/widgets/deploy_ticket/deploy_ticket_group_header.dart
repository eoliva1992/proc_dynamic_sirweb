import 'package:flutter/material.dart';

/// Paleta determinista para colorear grupos de proyectos Azure DevOps
/// con buen contraste tanto en modo claro como en modo oscuro.
const List<Color> _kProjectPaletteLight = [
  Color(0xFF3949AB), // Indigo
  Color(0xFF00796B), // Teal
  Color(0xFF6A1B9A), // Purple
  Color(0xFF0277BD), // Ocean Blue
  Color(0xFFBF360C), // Deep Orange
  Color(0xFF2E7D32), // Forest Green
  Color(0xFFAD1457), // Pink / Magenta
  Color(0xFFEF6C00), // Amber Orange
  Color(0xFF283593), // Deep Indigo
  Color(0xFF00838F), // Cyan Dark
];

const List<Color> _kProjectPaletteDark = [
  Color(0xFF8C9EFF), // Indigo Accent
  Color(0xFF4DB6AC), // Teal 300
  Color(0xFFCE93D8), // Purple 200
  Color(0xFF4FC3F7), // Light Blue 300
  Color(0xFFFF8A65), // Deep Orange 300
  Color(0xFF81C784), // Green 300
  Color(0xFFF48FB1), // Pink 200
  Color(0xFFFFB74D), // Orange 300
  Color(0xFF9FA8DA), // Indigo 200
  Color(0xFF4DD0E1), // Cyan 300
];

/// Devuelve un color de acento estable para el nombre de proyecto [projectName].
/// Para `'Sin proyecto'` o cadenas vacías devuelve un tono neutro.
Color projectGroupAccentColor(String projectName, {required bool isDark}) {
  final normalized = projectName.trim().toLowerCase();
  if (normalized.isEmpty || normalized == 'sin proyecto') {
    return isDark ? Colors.blueGrey.shade300 : Colors.blueGrey.shade600;
  }
  // Hash FNV-1a de 32 bits para distribución estable entre plataformas.
  var hash = 0x811c9dc5;
  for (final unit in normalized.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0x7fffffff;
  }
  final palette = isDark ? _kProjectPaletteDark : _kProjectPaletteLight;
  return palette[hash % palette.length];
}

/// Encabezado visual destacado para grupos en las listas de Tickets y Candidatos.
///
/// Incluye barra lateral de acento de 4px, fondo tintado con el color del grupo,
/// ícono de categoría, chevron interactivo para colapsar/expandir y pill de
/// contador con unidad descriptiva.
class DeployTicketGroupHeader extends StatelessWidget {
  final Key? headerKey;
  final String label;
  final int count;
  final String singularUnit;
  final String pluralUnit;
  final Color accent;
  final IconData categoryIcon;
  final bool collapsed;
  final VoidCallback onToggleCollapsed;
  final bool isFirst;
  final double bottomSpacing;
  final bool rounded;
  final EdgeInsetsGeometry? horizontalMargin;
  final String? trailingHint;

  const DeployTicketGroupHeader({
    super.key,
    this.headerKey,
    required this.label,
    required this.count,
    required this.singularUnit,
    required this.pluralUnit,
    required this.accent,
    required this.categoryIcon,
    required this.collapsed,
    required this.onToggleCollapsed,
    required this.isFirst,
    this.bottomSpacing = 0,
    this.rounded = true,
    this.horizontalMargin,
    this.trailingHint,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final baseSurface = isDark
        ? const Color(0xFF1F222A)
        : cs.surfaceContainerLowest;
    final tintedBg = Color.alphaBlend(
      accent.withValues(alpha: isDark ? 0.17 : 0.09),
      baseSurface,
    );
    final borderColor = accent.withValues(alpha: isDark ? 0.38 : 0.28);
    final radius = rounded ? BorderRadius.circular(9) : BorderRadius.zero;
    final countLabel = count == 1 ? '1 $singularUnit' : '$count $pluralUnit';

    final resolvedH =
        horizontalMargin?.resolve(Directionality.of(context)) ??
        EdgeInsets.zero;

    return Padding(
      padding: EdgeInsets.only(
        left: resolvedH.left,
        right: resolvedH.right,
        top: isFirst ? 0 : 14,
        bottom: bottomSpacing,
      ),
      child: Material(
        key: headerKey,
        color: tintedBg,
        shape: rounded
            ? RoundedRectangleBorder(
                borderRadius: radius,
                side: BorderSide(color: borderColor, width: 1),
              )
            : Border(
                top: BorderSide(color: borderColor, width: 1),
                bottom: BorderSide(color: borderColor, width: 1),
              ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 4,
              child: ColoredBox(color: accent),
            ),
            InkWell(
              onTap: onToggleCollapsed,
              hoverColor: accent.withValues(alpha: isDark ? 0.12 : 0.08),
              splashColor: accent.withValues(alpha: 0.16),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Row(
                  children: [
                    Icon(
                      collapsed
                          ? Icons.chevron_right_rounded
                          : Icons.expand_more_rounded,
                      size: 18,
                      color: accent,
                    ),
                    const SizedBox(width: 6),
                    Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: isDark ? 0.22 : 0.15),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      alignment: Alignment.center,
                      child: Icon(categoryIcon, size: 13.5, color: accent),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.15,
                          color: cs.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (trailingHint != null &&
                        trailingHint!.trim().isNotEmpty &&
                        !collapsed) ...[
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.drag_indicator_rounded,
                            size: 13,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.72),
                          ),
                          const SizedBox(width: 3),
                          Text(
                            trailingHint!,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurfaceVariant.withValues(
                                alpha: 0.78,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(width: 8),
                    ],
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: isDark ? 0.24 : 0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: accent.withValues(alpha: isDark ? 0.45 : 0.32),
                          width: 0.8,
                        ),
                      ),
                      child: Text(
                        countLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

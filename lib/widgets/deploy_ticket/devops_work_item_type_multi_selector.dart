import 'package:flutter/material.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_state_multi_selector.dart';

/// Selector compacto multi-selección de tipos de Work Item de Azure DevOps.
///
/// Usa un popover en `Overlay` (`CompositedTransformTarget/Follower`) con
/// buscador rápido, acciones de limpieza y checkboxes con el ícono y color
/// real de cada tipo, evitando saturar las barras de filtros con chips.
class DevOpsWorkItemTypeMultiSelector extends StatefulWidget {
  final List<AzureDevOpsWorkItemTypeOption> availableTypes;
  final List<String> selectedTypes;
  final ValueChanged<List<String>> onChanged;
  final String placeholder;
  final bool dense;
  final bool loading;
  final Key? triggerKey;

  const DevOpsWorkItemTypeMultiSelector({
    super.key,
    required this.availableTypes,
    required this.selectedTypes,
    required this.onChanged,
    this.placeholder = 'Todos los tipos',
    this.dense = true,
    this.loading = false,
    this.triggerKey,
  });

  static IconData iconForType(String type) {
    final lower = type.toLowerCase();
    if (lower.contains('bug')) return Icons.bug_report_outlined;
    if (lower.contains('task') || lower.contains('tarea')) {
      return Icons.check_box_outlined;
    }
    if (lower.contains('impediment')) return Icons.warning_amber_rounded;
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return Icons.support_agent_rounded;
    }
    if (lower.contains('feature') || lower.contains('epic')) {
      return Icons.auto_awesome_outlined;
    }
    return Icons.assignment_outlined;
  }

  static Color accentForType(String type, ColorScheme cs) {
    final lower = type.toLowerCase();
    if (lower.contains('bug')) return cs.error;
    if (lower.contains('impediment')) return const Color(0xFFD97706);
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return const Color(0xFF7C3AED);
    }
    if (lower.contains('task') || lower.contains('tarea')) {
      return const Color(0xFF0F766E);
    }
    return const Color(0xFF0078D4);
  }

  @override
  State<DevOpsWorkItemTypeMultiSelector> createState() =>
      _DevOpsWorkItemTypeMultiSelectorState();
}

class _DevOpsWorkItemTypeMultiSelectorState
    extends State<DevOpsWorkItemTypeMultiSelector> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;
  final TextEditingController _searchCtrl = TextEditingController();
  late List<String> _draftSelected;

  bool get _isOpen => _overlayEntry != null;

  @override
  void initState() {
    super.initState();
    _draftSelected = List<String>.from(widget.selectedTypes);
  }

  @override
  void didUpdateWidget(covariant DevOpsWorkItemTypeMultiSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isOpen) {
      _draftSelected = List<String>.from(widget.selectedTypes);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _overlayEntry?.markNeedsBuild();
      });
    }
  }

  @override
  void dispose() {
    _removeOverlay(notify: false);
    _searchCtrl.dispose();
    super.dispose();
  }

  bool _isSelected(String name) {
    final lower = name.trim().toLowerCase();
    return _draftSelected.any((s) => s.trim().toLowerCase() == lower);
  }

  void _toggleType(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    final lower = clean.toLowerCase();
    final idx = _draftSelected.indexWhere(
      (s) => s.trim().toLowerCase() == lower,
    );
    if (idx >= 0) {
      _draftSelected.removeAt(idx);
    } else {
      _draftSelected.add(clean);
    }
    _overlayEntry?.markNeedsBuild();
    widget.onChanged(List<String>.from(_draftSelected));
    if (mounted) setState(() {});
  }

  void _clearAll() {
    _draftSelected = [];
    _overlayEntry?.markNeedsBuild();
    widget.onChanged(const []);
    if (mounted) setState(() {});
  }

  void _toggleOverlay() {
    if (_isOpen) {
      _removeOverlay();
    } else {
      _openOverlay();
    }
  }

  void _removeOverlay({bool notify = true}) {
    _overlayEntry?.remove();
    _overlayEntry = null;
    if (notify) {
      _searchCtrl.clear();
      if (mounted) {
        setState(() {});
      }
    }
  }

  void _openOverlay() {
    final overlay = Overlay.of(context, rootOverlay: true);
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? const Size(240, 32);
    final triggerPos = renderBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    final screenSize = MediaQuery.of(context).size;

    _draftSelected = List<String>.from(widget.selectedTypes);

    const popupMaxHeight = 320.0;
    final popupWidth = size.width.clamp(270.0, 340.0);
    final spaceBelow = screenSize.height - (triggerPos.dy + size.height) - 16;
    final openUpwards = spaceBelow < 220 && triggerPos.dy > spaceBelow;
    final offsetY = openUpwards ? -(popupMaxHeight + 4) : (size.height + 4);
    final overflowRight =
        (triggerPos.dx + popupWidth) - (screenSize.width - 12);
    final offsetX = overflowRight > 0 ? -overflowRight : 0.0;

    _overlayEntry = OverlayEntry(
      builder: (overlayContext) {
        final cs = Theme.of(overlayContext).colorScheme;
        final isDark = Theme.of(overlayContext).brightness == Brightness.dark;
        final query = _searchCtrl.text.trim().toLowerCase();

        final seen = <String>{};
        final allOptions = <AzureDevOpsWorkItemTypeOption>[];
        for (final opt in widget.availableTypes) {
          final clean = opt.name.trim();
          if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
            allOptions.add(opt);
          }
        }
        for (final sel in _draftSelected) {
          final clean = sel.trim();
          if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
            allOptions.add(AzureDevOpsWorkItemTypeOption(name: clean));
          }
        }

        final filtered = query.isEmpty
            ? allOptions
            : allOptions
                  .where((o) => o.name.toLowerCase().contains(query))
                  .toList();

        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _removeOverlay,
              ),
            ),
            CompositedTransformFollower(
              link: _layerLink,
              showWhenUnlinked: false,
              offset: Offset(offsetX, offsetY),
              child: Material(
                elevation: 8,
                borderRadius: BorderRadius.circular(10),
                color: isDark ? const Color(0xFF23252A) : cs.surface,
                child: Container(
                  width: popupWidth,
                  constraints: const BoxConstraints(maxHeight: popupMaxHeight),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.7),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                        child: SizedBox(
                          height: 30,
                          child: TextField(
                            key: const ValueKey('devops_types_popover_search'),
                            controller: _searchCtrl,
                            onChanged: (_) => _overlayEntry?.markNeedsBuild(),
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              hintText: 'Filtrar tipo...',
                              hintStyle: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                              prefixIcon: const Icon(
                                Icons.search_rounded,
                                size: 15,
                              ),
                              prefixIconConstraints: const BoxConstraints(
                                minWidth: 28,
                              ),
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(7),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                '${_draftSelected.length} selec.',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (_draftSelected.isNotEmpty)
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: _clearAll,
                                child: const Text(
                                  'Limpiar',
                                  style: TextStyle(fontSize: 10.5),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                      Flexible(
                        child: filtered.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.all(14),
                                child: Text(
                                  widget.loading
                                      ? 'Cargando tipos...'
                                      : (allOptions.isEmpty
                                            ? 'Sin tipos cargados'
                                            : 'Sin coincidencias'),
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                itemCount: filtered.length,
                                itemBuilder: (_, idx) {
                                  final opt = filtered[idx];
                                  final selected = _isSelected(opt.name);
                                  final accent =
                                      DevOpsStateMultiSelector.parseHexColor(
                                        opt.color,
                                      ) ??
                                      DevOpsWorkItemTypeMultiSelector.accentForType(
                                        opt.name,
                                        cs,
                                      );
                                  return InkWell(
                                    key: ValueKey(
                                      'devops_type_option_${opt.name.toLowerCase()}',
                                    ),
                                    onTap: () => _toggleType(opt.name),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 5,
                                      ),
                                      child: Row(
                                        children: [
                                          SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: Checkbox(
                                              value: selected,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              materialTapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              onChanged: (_) =>
                                                  _toggleType(opt.name),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Icon(
                                            DevOpsWorkItemTypeMultiSelector.iconForType(
                                              opt.name,
                                            ),
                                            size: 14,
                                            color: accent,
                                          ),
                                          const SizedBox(width: 7),
                                          Expanded(
                                            child: Text(
                                              opt.name,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: selected
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                                color: cs.onSurface,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );

    overlay.insert(_overlayEntry!);
    if (mounted) setState(() {});
  }

  String _buildSummaryText() {
    final selected = widget.selectedTypes;
    if (selected.isEmpty) return widget.placeholder;
    if (selected.length <= 2) return selected.join(', ');
    return '${selected.take(2).join(', ')} +${selected.length - 2}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasSelection = widget.selectedTypes.isNotEmpty;
    final accent = isDark ? cs.primary : const Color(0xFF0078D4);

    return CompositedTransformTarget(
      link: _layerLink,
      child: Tooltip(
        message: hasSelection
            ? 'Tipos: ${widget.selectedTypes.join(', ')}'
            : widget.placeholder,
        child: InkWell(
          key: widget.triggerKey,
          borderRadius: BorderRadius.circular(8),
          onTap: _toggleOverlay,
          child: Container(
            height: widget.dense ? 32 : 36,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: BoxDecoration(
              color: hasSelection
                  ? accent.withValues(alpha: isDark ? 0.14 : 0.07)
                  : (isDark
                        ? cs.surfaceContainerHighest.withValues(alpha: 0.42)
                        : cs.surface),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _isOpen
                    ? accent
                    : (hasSelection
                          ? accent.withValues(alpha: 0.55)
                          : cs.outlineVariant.withValues(
                              alpha: isDark ? 0.48 : 0.72,
                            )),
                width: _isOpen ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.category_outlined,
                  size: 14,
                  color: hasSelection ? accent : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _buildSummaryText(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: hasSelection
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: hasSelection ? cs.onSurface : cs.onSurfaceVariant,
                    ),
                  ),
                ),
                if (hasSelection) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: isDark ? 0.28 : 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${widget.selectedTypes.length}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 2),
                if (widget.loading)
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: accent,
                    ),
                  )
                else
                  Icon(
                    _isOpen
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

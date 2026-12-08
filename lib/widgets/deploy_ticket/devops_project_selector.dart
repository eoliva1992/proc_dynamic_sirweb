import 'package:flutter/material.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';

/// Selector compacto de proyecto de Azure DevOps.
///
/// Usa un popover en `Overlay` (`CompositedTransformTarget/Follower`) con
/// buscador rápido, estado de carga y acción opcional de refresco, consistente
/// con [DevOpsStateMultiSelector] y [DevOpsWorkItemTypeMultiSelector].
class DevOpsProjectSelector extends StatefulWidget {
  final List<AzureDevOpsProjectOption> availableProjects;
  final String selectedProject;
  final ValueChanged<String> onChanged;
  final bool loading;
  final VoidCallback? onRefresh;
  final String placeholder;
  final bool dense;
  final bool allowCustomInput;
  final Key? triggerKey;

  const DevOpsProjectSelector({
    super.key,
    required this.availableProjects,
    required this.selectedProject,
    required this.onChanged,
    this.loading = false,
    this.onRefresh,
    this.placeholder = 'SirWeb',
    this.dense = true,
    this.allowCustomInput = true,
    this.triggerKey,
  });

  @override
  State<DevOpsProjectSelector> createState() => _DevOpsProjectSelectorState();
}

class _DevOpsProjectSelectorState extends State<DevOpsProjectSelector> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;
  final TextEditingController _searchCtrl = TextEditingController();

  bool get _isOpen => _overlayEntry != null;

  @override
  void didUpdateWidget(covariant DevOpsProjectSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isOpen) {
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

  void _selectProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    _removeOverlay();
    if (clean.toLowerCase() != widget.selectedProject.trim().toLowerCase()) {
      widget.onChanged(clean);
    }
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
    _searchCtrl.clear();
    if (notify && mounted) {
      setState(() {});
    }
  }

  List<AzureDevOpsProjectOption> _buildOptions() {
    final seen = <String>{};
    final result = <AzureDevOpsProjectOption>[];
    for (final opt in widget.availableProjects) {
      final clean = opt.name.trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        result.add(opt);
      }
    }
    final current = widget.selectedProject.trim();
    if (current.isNotEmpty && seen.add(current.toLowerCase())) {
      result.add(AzureDevOpsProjectOption(name: current));
    }
    if (result.isEmpty && widget.placeholder.trim().isNotEmpty) {
      result.add(AzureDevOpsProjectOption(name: widget.placeholder.trim()));
    }
    result.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  void _openOverlay() {
    final overlay = Overlay.of(context, rootOverlay: true);
    final renderBox = context.findRenderObject() as RenderBox?;
    final size = renderBox?.size ?? const Size(210, 32);
    final triggerPos = renderBox?.localToGlobal(Offset.zero) ?? Offset.zero;
    final screenSize = MediaQuery.of(context).size;

    const popupMaxHeight = 320.0;
    final popupWidth = size.width.clamp(240.0, 340.0);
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
        final query = _searchCtrl.text.trim();
        final queryLower = query.toLowerCase();
        final allOptions = _buildOptions();

        final filtered = queryLower.isEmpty
            ? allOptions
            : allOptions.where((o) {
                final nameMatch = o.name.toLowerCase().contains(queryLower);
                final descMatch = (o.description ?? '').toLowerCase().contains(
                  queryLower,
                );
                return nameMatch || descMatch;
              }).toList();

        final hasExactMatch =
            query.isNotEmpty &&
            allOptions.any((o) => o.name.toLowerCase() == queryLower);
        final selectedLower = widget.selectedProject.trim().toLowerCase();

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
                        child: Row(
                          children: [
                            Expanded(
                              child: SizedBox(
                                height: 30,
                                child: TextField(
                                  key: const ValueKey(
                                    'devops_projects_popover_search',
                                  ),
                                  controller: _searchCtrl,
                                  onChanged: (_) =>
                                      _overlayEntry?.markNeedsBuild(),
                                  onSubmitted: (val) {
                                    final trimmed = val.trim();
                                    if (filtered.length == 1) {
                                      _selectProject(filtered.first.name);
                                    } else if (widget.allowCustomInput &&
                                        trimmed.isNotEmpty) {
                                      _selectProject(trimmed);
                                    }
                                  },
                                  style: const TextStyle(fontSize: 12),
                                  decoration: InputDecoration(
                                    hintText: 'Buscar proyecto...',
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
                            if (widget.onRefresh != null) ...[
                              const SizedBox(width: 4),
                              Tooltip(
                                message: 'Recargar proyectos de Azure DevOps',
                                child: IconButton(
                                  key: const ValueKey(
                                    'devops_projects_popover_refresh',
                                  ),
                                  onPressed: widget.loading
                                      ? null
                                      : widget.onRefresh,
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.all(4),
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                  icon: widget.loading
                                      ? SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: cs.primary,
                                          ),
                                        )
                                      : Icon(
                                          Icons.refresh_rounded,
                                          size: 15,
                                          color: cs.primary,
                                        ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 2,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.loading
                                    ? 'Consultando proyectos...'
                                    : '${allOptions.length} proyecto(s)',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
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
                        child:
                            filtered.isEmpty &&
                                !(widget.allowCustomInput && query.isNotEmpty)
                            ? Padding(
                                padding: const EdgeInsets.all(14),
                                child: Text(
                                  allOptions.isEmpty
                                      ? 'Sin proyectos cargados'
                                      : 'Sin coincidencias',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              )
                            : ListView(
                                shrinkWrap: true,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                children: [
                                  for (final opt in filtered)
                                    _buildOptionRow(
                                      opt: opt,
                                      selected:
                                          opt.name.trim().toLowerCase() ==
                                          selectedLower,
                                      cs: cs,
                                    ),
                                  if (widget.allowCustomInput &&
                                      query.isNotEmpty &&
                                      !hasExactMatch)
                                    InkWell(
                                      key: const ValueKey(
                                        'devops_project_custom_option',
                                      ),
                                      onTap: () => _selectProject(query),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 7,
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.add_circle_outline_rounded,
                                              size: 15,
                                              color: cs.primary,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Text(
                                                'Usar proyecto "$query"',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                  color: cs.primary,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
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

  Widget _buildOptionRow({
    required AzureDevOpsProjectOption opt,
    required bool selected,
    required ColorScheme cs,
  }) {
    final desc = opt.description?.trim() ?? '';
    return InkWell(
      key: ValueKey('devops_project_option_${opt.name.toLowerCase()}'),
      onTap: () => _selectProject(opt.name),
      child: Container(
        color: selected ? cs.primary.withValues(alpha: 0.1) : null,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Icon(
              selected ? Icons.folder_rounded : Icons.folder_outlined,
              size: 15,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    opt.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: selected ? cs.primary : cs.onSurface,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (desc.isNotEmpty)
                    Text(
                      desc,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                      ),
                    ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_rounded, size: 15, color: cs.primary),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final label = widget.selectedProject.trim().isNotEmpty
        ? widget.selectedProject.trim()
        : widget.placeholder;
    final isNonDefault = label.toLowerCase() != 'sirweb';
    final accent = isDark ? cs.primary : const Color(0xFF0078D4);

    return CompositedTransformTarget(
      link: _layerLink,
      child: Tooltip(
        message: 'Proyecto Azure DevOps: $label',
        child: InkWell(
          key: widget.triggerKey,
          onTap: _toggleOverlay,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: widget.dense ? 34 : 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isNonDefault
                  ? accent.withValues(alpha: isDark ? 0.16 : 0.08)
                  : (isDark
                        ? cs.surfaceContainerHighest.withValues(alpha: 0.38)
                        : cs.surface),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _isOpen || isNonDefault
                    ? accent.withValues(alpha: 0.6)
                    : cs.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.65),
                width: _isOpen ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              children: [
                if (widget.loading)
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: accent,
                    ),
                  )
                else
                  Icon(
                    Icons.folder_outlined,
                    size: 15,
                    color: isNonDefault ? accent : cs.onSurfaceVariant,
                  ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isNonDefault
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: isNonDefault ? accent : cs.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _isOpen
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_down_rounded,
                  size: 17,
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

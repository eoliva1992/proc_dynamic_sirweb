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

/// Selector compacto multi-proyecto de Azure DevOps.
///
/// Permite seleccionar uno, varios o todos los proyectos (`['*']`) desde un
/// popover con buscador, checkboxes, botón de refresco y acción rápida "Todos".
class DevOpsProjectMultiSelector extends StatefulWidget {
  static const String allProjectsToken = '*';

  final List<AzureDevOpsProjectOption> availableProjects;
  final List<String> selectedProjects;
  final ValueChanged<List<String>> onChanged;
  final bool loading;
  final VoidCallback? onRefresh;
  final String placeholder;
  final bool dense;
  final bool allowCustomInput;
  final Key? triggerKey;

  const DevOpsProjectMultiSelector({
    super.key,
    required this.availableProjects,
    required this.selectedProjects,
    required this.onChanged,
    this.loading = false,
    this.onRefresh,
    this.placeholder = 'Todos los proyectos',
    this.dense = true,
    this.allowCustomInput = true,
    this.triggerKey,
  });

  static bool isAllSelected(List<String> projects) {
    final clean = projects
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return clean.isEmpty || clean.contains(allProjectsToken);
  }

  @override
  State<DevOpsProjectMultiSelector> createState() =>
      _DevOpsProjectMultiSelectorState();
}

class _DevOpsProjectMultiSelectorState
    extends State<DevOpsProjectMultiSelector> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;
  final TextEditingController _searchCtrl = TextEditingController();
  late List<String> _draftSelected;

  bool get _isOpen => _overlayEntry != null;
  bool get _isAll => DevOpsProjectMultiSelector.isAllSelected(_draftSelected);

  @override
  void initState() {
    super.initState();
    _draftSelected = _normalizeSelection(widget.selectedProjects);
  }

  @override
  void didUpdateWidget(covariant DevOpsProjectMultiSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isOpen) {
      _draftSelected = _normalizeSelection(widget.selectedProjects);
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

  List<String> _normalizeSelection(List<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final p in raw) {
      final clean = p.trim();
      if (clean.isEmpty) continue;
      if (clean == DevOpsProjectMultiSelector.allProjectsToken) {
        return const [DevOpsProjectMultiSelector.allProjectsToken];
      }
      if (seen.add(clean.toLowerCase())) {
        out.add(clean);
      }
    }
    if (out.isEmpty) {
      return const [DevOpsProjectMultiSelector.allProjectsToken];
    }
    return out;
  }

  bool _isProjectSelected(String name) {
    if (_isAll) return false;
    final lower = name.trim().toLowerCase();
    return _draftSelected.any((p) => p.trim().toLowerCase() == lower);
  }

  void _selectAll() {
    if (_isAll) return;
    _draftSelected = const [DevOpsProjectMultiSelector.allProjectsToken];
    _overlayEntry?.markNeedsBuild();
    widget.onChanged(List<String>.from(_draftSelected));
    if (mounted) setState(() {});
  }

  void _toggleProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    if (clean == DevOpsProjectMultiSelector.allProjectsToken) {
      _selectAll();
      return;
    }
    final next = _isAll ? <String>[] : List<String>.from(_draftSelected);
    final lower = clean.toLowerCase();
    final idx = next.indexWhere((p) => p.trim().toLowerCase() == lower);
    if (idx >= 0) {
      next.removeAt(idx);
    } else {
      next.add(clean);
    }
    _draftSelected = next.isEmpty
        ? const [DevOpsProjectMultiSelector.allProjectsToken]
        : next;
    _overlayEntry?.markNeedsBuild();
    widget.onChanged(List<String>.from(_draftSelected));
    if (mounted) setState(() {});
  }

  void _selectOnlyProject(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    _draftSelected = [clean];
    _overlayEntry?.markNeedsBuild();
    widget.onChanged(List<String>.from(_draftSelected));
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
      if (clean.isNotEmpty &&
          clean != DevOpsProjectMultiSelector.allProjectsToken &&
          seen.add(clean.toLowerCase())) {
        result.add(opt);
      }
    }
    for (final sel in _draftSelected) {
      final clean = sel.trim();
      if (clean.isNotEmpty &&
          clean != DevOpsProjectMultiSelector.allProjectsToken &&
          seen.add(clean.toLowerCase())) {
        result.add(AzureDevOpsProjectOption(name: clean));
      }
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

    const popupMaxHeight = 350.0;
    final popupWidth = size.width.clamp(250.0, 350.0);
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
                                      _toggleProject(filtered.first.name);
                                    } else if (widget.allowCustomInput &&
                                        trimmed.isNotEmpty) {
                                      _toggleProject(trimmed);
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
                                    : _isAll
                                    ? 'Todos (${allOptions.length})'
                                    : '${_draftSelected.length} de ${allOptions.length} sel.',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (!_isAll)
                              TextButton(
                                onPressed: _selectAll,
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                child: const Text(
                                  'Todos',
                                  style: TextStyle(fontSize: 11),
                                ),
                              ),
                          ],
                        ),
                      ),
                      Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.45),
                      ),
                      // Opción "Todos los proyectos (*)"
                      if (queryLower.isEmpty ||
                          'todos los proyectos'.contains(queryLower) ||
                          queryLower == '*')
                        InkWell(
                          key: const ValueKey('devops_project_option_all'),
                          onTap: _selectAll,
                          child: Container(
                            color: _isAll
                                ? cs.primary.withValues(alpha: 0.1)
                                : null,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 7,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  _isAll
                                      ? Icons.check_box_rounded
                                      : Icons.check_box_outline_blank_rounded,
                                  size: 16,
                                  color: _isAll
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 8),
                                Icon(
                                  Icons.all_inclusive_rounded,
                                  size: 14,
                                  color: _isAll
                                      ? cs.primary
                                      : cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Todos los proyectos',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: _isAll
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      color: _isAll ? cs.primary : cs.onSurface,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      Divider(
                        height: 1,
                        color: cs.outlineVariant.withValues(alpha: 0.35),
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
                                      selected: _isProjectSelected(opt.name),
                                      cs: cs,
                                    ),
                                  if (widget.allowCustomInput &&
                                      query.isNotEmpty &&
                                      !hasExactMatch)
                                    InkWell(
                                      key: const ValueKey(
                                        'devops_project_custom_option',
                                      ),
                                      onTap: () => _toggleProject(query),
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
                                                'Agregar proyecto "$query"',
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
      onTap: () => _toggleProject(opt.name),
      child: Container(
        color: selected ? cs.primary.withValues(alpha: 0.1) : null,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.check_box_rounded
                  : Icons.check_box_outline_blank_rounded,
              size: 16,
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
            if (!_isAll && _draftSelected.length > 1 && selected)
              Tooltip(
                message: 'Solo ${opt.name}',
                child: InkWell(
                  key: ValueKey(
                    'devops_project_only_${opt.name.toLowerCase()}',
                  ),
                  onTap: () {
                    _selectOnlyProject(opt.name);
                    _removeOverlay();
                  },
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    child: Text(
                      'Solo',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: cs.primary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _buildDisplayLabel() {
    if (_isAll) return widget.placeholder;
    if (_draftSelected.length == 1) return _draftSelected.first;
    return '${_draftSelected.first} +${_draftSelected.length - 1}';
  }

  String _buildTooltip() {
    if (_isAll) return 'Proyectos Azure DevOps: Todos (*)';
    return 'Proyectos Azure DevOps: ${_draftSelected.join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final label = _buildDisplayLabel();
    final isSingleSirWeb =
        !_isAll &&
        _draftSelected.length == 1 &&
        _draftSelected.first.toLowerCase() == 'sirweb';
    final isHighlighted = !isSingleSirWeb;
    final accent = isDark ? cs.primary : const Color(0xFF0078D4);

    return CompositedTransformTarget(
      link: _layerLink,
      child: Tooltip(
        message: _buildTooltip(),
        child: InkWell(
          key: widget.triggerKey,
          onTap: _toggleOverlay,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: widget.dense ? 34 : 40,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isHighlighted
                  ? accent.withValues(alpha: isDark ? 0.16 : 0.08)
                  : (isDark
                        ? cs.surfaceContainerHighest.withValues(alpha: 0.38)
                        : cs.surface),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: _isOpen || isHighlighted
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
                    _isAll
                        ? Icons.all_inclusive_rounded
                        : (_draftSelected.length > 1
                              ? Icons.folder_copy_outlined
                              : Icons.folder_outlined),
                    size: 15,
                    color: isHighlighted ? accent : cs.onSurfaceVariant,
                  ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isHighlighted
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: isHighlighted ? accent : cs.onSurface,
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

import 'package:flutter/material.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';

/// Selector compacto multi-selección de estados de Azure DevOps.
///
/// En lugar de saturar la barra o el sidebar con decenas de chips, muestra:
/// - Un botón desplegable compacto con los estados seleccionados (o resumen).
/// - Al abrir el popover (`MenuAnchor` / diálogo anclado), un buscador rápido,
///   acciones de selección (`Todos`, `Limpiar` y preset opcional) y la lista
///   completa de estados con su color real de Azure DevOps y checkboxes.
class DevOpsStateMultiSelector extends StatefulWidget {
  final List<AzureDevOpsWorkItemStateOption> availableStates;
  final List<String> selectedStates;
  final ValueChanged<List<String>> onChanged;
  final String placeholder;
  final String? presetLabel;
  final List<String>? presetStates;
  final bool dense;
  final bool loading;
  final Key? triggerKey;

  const DevOpsStateMultiSelector({
    super.key,
    required this.availableStates,
    required this.selectedStates,
    required this.onChanged,
    this.placeholder = 'Todos los estados',
    this.presetLabel,
    this.presetStates,
    this.dense = true,
    this.loading = false,
    this.triggerKey,
  });

  static Color? parseHexColor(String? rawHex) {
    if (rawHex == null || rawHex.trim().isEmpty) return null;
    final clean = rawHex.trim().replaceFirst('#', '');
    if (clean.length != 6 && clean.length != 8) return null;
    final hex = clean.length == 6 ? 'FF$clean' : clean;
    final value = int.tryParse(hex, radix: 16);
    return value != null ? Color(value) : null;
  }

  @override
  State<DevOpsStateMultiSelector> createState() =>
      _DevOpsStateMultiSelectorState();
}

class _DevOpsStateMultiSelectorState extends State<DevOpsStateMultiSelector> {
  final LayerLink _layerLink = LayerLink();
  OverlayEntry? _overlayEntry;
  final TextEditingController _searchCtrl = TextEditingController();
  late List<String> _draftSelected;

  bool get _isOpen => _overlayEntry != null;

  @override
  void initState() {
    super.initState();
    _draftSelected = List<String>.from(widget.selectedStates);
  }

  @override
  void didUpdateWidget(covariant DevOpsStateMultiSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isOpen) {
      _draftSelected = List<String>.from(widget.selectedStates);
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

  void _toggleState(String name) {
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

  void _applyPreset(List<String> targets) {
    final byLower = {
      for (final st in widget.availableStates)
        st.name.trim().toLowerCase(): st.name.trim(),
    };
    final next = <String>[];
    for (final t in targets) {
      final match = byLower[t.trim().toLowerCase()];
      if (match != null) {
        next.add(match);
      }
    }
    _draftSelected = next.isNotEmpty ? next : List<String>.from(targets);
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

    _draftSelected = List<String>.from(widget.selectedStates);

    const popupMaxHeight = 320.0;
    final popupWidth = size.width.clamp(270.0, 320.0);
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
        final allOptions = <AzureDevOpsWorkItemStateOption>[];
        for (final opt in widget.availableStates) {
          final clean = opt.name.trim();
          if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
            allOptions.add(opt);
          }
        }
        for (final sel in _draftSelected) {
          final clean = sel.trim();
          if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
            allOptions.add(AzureDevOpsWorkItemStateOption(name: clean));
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
                      // Buscador dentro del popover
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                        child: SizedBox(
                          height: 30,
                          child: TextField(
                            key: const ValueKey('devops_states_popover_search'),
                            controller: _searchCtrl,
                            onChanged: (_) => _overlayEntry?.markNeedsBuild(),
                            style: const TextStyle(fontSize: 12),
                            decoration: InputDecoration(
                              hintText: 'Filtrar estado...',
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
                      // Acciones rápidas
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
                            if (widget.presetStates != null &&
                                widget.presetStates!.isNotEmpty)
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
                                onPressed: () =>
                                    _applyPreset(widget.presetStates!),
                                child: Text(
                                  widget.presetLabel ?? 'Por defecto',
                                  style: const TextStyle(fontSize: 10.5),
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
                      // Lista scrollable de estados reales
                      Flexible(
                        child: filtered.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.all(14),
                                child: Text(
                                  widget.loading
                                      ? 'Cargando estados...'
                                      : (allOptions.isEmpty
                                            ? 'Sin estados cargados'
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
                                  final dotColor =
                                      DevOpsStateMultiSelector.parseHexColor(
                                        opt.color,
                                      );
                                  return InkWell(
                                    key: ValueKey(
                                      'devops_state_option_${opt.name.toLowerCase()}',
                                    ),
                                    onTap: () => _toggleState(opt.name),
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
                                                  _toggleState(opt.name),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color:
                                                  dotColor ??
                                                  cs.outline.withValues(
                                                    alpha: 0.6,
                                                  ),
                                              shape: BoxShape.circle,
                                            ),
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
    final selected = widget.selectedStates;
    if (selected.isEmpty) return widget.placeholder;
    if (selected.length <= 2) return selected.join(', ');
    return '${selected.take(2).join(', ')} +${selected.length - 2}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasSelection = widget.selectedStates.isNotEmpty;
    final accent = isDark ? cs.primary : const Color(0xFF0078D4);

    return CompositedTransformTarget(
      link: _layerLink,
      child: Tooltip(
        message: hasSelection
            ? 'Estados: ${widget.selectedStates.join(', ')}'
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
                color: _isOpen || hasSelection
                    ? accent.withValues(alpha: 0.65)
                    : cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.85),
                width: _isOpen ? 1.2 : 0.9,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.flag_outlined,
                  size: 14,
                  color: hasSelection ? accent : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _buildSummaryText(),
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: hasSelection
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: hasSelection ? cs.onSurface : cs.onSurfaceVariant,
                    ),
                    overflow: TextOverflow.ellipsis,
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
                      color: accent.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${widget.selectedStates.length}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: _clearAll,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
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

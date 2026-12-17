import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import '../models/configuracion_tipo.dart';
import '../providers/procedimientos_provider.dart';
import 'ambiente_selector.dart';
import 'guided_tour/tour_catalog.dart';
import 'guided_tour/tour_host.dart';
import 'guided_tour/tour_tooltip_card.dart';
import 'search_tab_state.dart';

class SearchBarWidget extends StatefulWidget {
  final SearchTabState tabState;
  final String ambiente;
  final ValueChanged<String> onAmbienteChanged;
  final VoidCallback? onNewProcedure;
  final VoidCallback? onStartTour;
  final GlobalKey? tourAmbienteKey;
  final GlobalKey? tourSearchInputKey;
  final GlobalKey? tourFavoritesKey;
  final GlobalKey? tourFiltersKey;
  final GlobalKey? tourBuscarKey;
  final GlobalKey? tourRefreshKey;
  final GlobalKey? tourNewProcKey;

  const SearchBarWidget({
    super.key,
    required this.tabState,
    required this.ambiente,
    required this.onAmbienteChanged,
    this.onNewProcedure,
    this.onStartTour,
    this.tourAmbienteKey,
    this.tourSearchInputKey,
    this.tourFavoritesKey,
    this.tourFiltersKey,
    this.tourBuscarKey,
    this.tourRefreshKey,
    this.tourNewProcKey,
  });

  @override
  State<SearchBarWidget> createState() => _SearchBarWidgetState();
}

class _SearchBarWidgetState extends State<SearchBarWidget> {
  late final TextEditingController _searchCtrl;
  late String? _selectedConfig;
  late String? _selectedEstado;
  final FocusNode _searchFocus = FocusNode();
  bool _filtersExpanded = false;

  static const _estados = {'1': 'Activos', '0': 'Inactivos', '': 'Todos'};

  /// Debajo de este ancho los botones colapsan a solo icono.
  static const double _kCompactWidth = 780;

  /// Debajo de este ancho las acciones secundarias pasan al menú overflow.
  static const double _kUltraWidth = 560;

  /// Ancho mínimo útil: por debajo se habilita scroll horizontal.
  static const double _kMinUsableWidth = 380;

  void _onAmbienteChanged(String v) {
    widget.onAmbienteChanged(v);
    // Re-ejecutar búsqueda en el nuevo ambiente
    if (widget.tabState.hasSearched) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _buscar());
    }
  }

  @override
  void initState() {
    super.initState();
    _searchCtrl = TextEditingController(text: widget.tabState.searchText);
    _selectedConfig = widget.tabState.config;
    _selectedEstado = widget.tabState.estado;
    _filtersExpanded =
        _selectedConfig != null || (_selectedEstado ?? '1') != '1';
    _searchCtrl.addListener(
      () => widget.tabState.searchText = _searchCtrl.text,
    );
    widget.tabState.loadHistory();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  @override
  void didUpdateWidget(SearchBarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tabState != oldWidget.tabState) {
      setState(() {
        _searchCtrl.text = widget.tabState.searchText;
        _selectedConfig = widget.tabState.config;
        _selectedEstado = widget.tabState.estado;
        _filtersExpanded =
            _selectedConfig != null || (_selectedEstado ?? '1') != '1';
      });
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _buscar() {
    widget.tabState.buscar(
      busqueda: _searchCtrl.text.trim(),
      cfg: _selectedConfig,
      est: _selectedEstado,
      ambiente: procedimientosProvider.ambiente,
    );
  }

  bool get _hasActiveFilters =>
      _selectedConfig != null || _selectedEstado != '1';

  void _clearFilters() {
    setState(() {
      _selectedConfig = null;
      _selectedEstado = '1';
    });
    widget.tabState.config = null;
    widget.tabState.estado = '1';
    if (widget.tabState.hasSearched) _buscar();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: widget.tabState,
      builder: (context, child) => Observer(
        builder: (context) {
          final provider = procedimientosProvider;
          // Read observable length to register MobX tracking on configuraciones
          final configuraciones = provider.configuraciones;
          final _ = configuraciones.length;
          final hasSearched = widget.tabState.hasSearched;
          // Sync filter local state when mutated externally (e.g., clear from results panel)
          final stateConfig = widget.tabState.config;
          final stateEstado = widget.tabState.estado ?? '1';
          if (_selectedConfig != stateConfig) _selectedConfig = stateConfig;
          if (_selectedEstado != stateEstado) _selectedEstado = stateEstado;
          return AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              border: Border(
                bottom: BorderSide(
                  color: hasSearched
                      ? const Color(0xFF0078D4).withValues(alpha: 0.6)
                      : cs.outlineVariant.withValues(alpha: 0.4),
                  width: hasSearched ? 2 : 1,
                ),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Breakpoints responsive de la barra de búsqueda
                final compact = constraints.maxWidth < _kCompactWidth;
                final ultra = constraints.maxWidth < _kUltraWidth;

                final searchFieldWidget = _buildSearchField(
                  cs,
                  compact: compact,
                );
                final filtersToggleWidget = _buildFiltersToggle(cs);
                final ambienteWidget = AmbienteSelector(
                  value: widget.ambiente,
                  onChanged: _onAmbienteChanged,
                );

                final content = Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: widget.tourSearchInputKey != null
                              ? GuidedShowcase(
                                  showcaseKey: widget.tourSearchInputKey!,
                                  step: TourCatalog.searchInput,
                                  child: searchFieldWidget,
                                )
                              : searchFieldWidget,
                        ),
                        const SizedBox(width: 8),
                        if (widget.tourFavoritesKey != null)
                          GuidedShowcase(
                            showcaseKey: widget.tourFavoritesKey!,
                            step: TourCatalog.searchFavoritesBtn,
                            child: _buildFavoritesButton(provider),
                          )
                        else
                          _buildFavoritesButton(provider),
                        const SizedBox(width: 8),
                        if (widget.tourFiltersKey != null)
                          GuidedShowcase(
                            showcaseKey: widget.tourFiltersKey!,
                            step: TourCatalog.searchFilters,
                            child: filtersToggleWidget,
                          )
                        else
                          filtersToggleWidget,
                        const SizedBox(width: 8),
                        if (widget.tourBuscarKey != null)
                          GuidedShowcase(
                            showcaseKey: widget.tourBuscarKey!,
                            step: TourCatalog.searchRunBtn,
                            child: _buildBuscarButton(compact: compact),
                          )
                        else
                          _buildBuscarButton(compact: compact),
                        if (hasSearched) ...[
                          const SizedBox(width: 4),
                          if (widget.tourRefreshKey != null)
                            GuidedShowcase(
                              showcaseKey: widget.tourRefreshKey!,
                              step: TourCatalog.searchRefreshBtn,
                              child: _buildRefreshButton(compact: compact),
                            )
                          else
                            _buildRefreshButton(compact: compact),
                        ],
                        const SizedBox(width: 8),
                        if (widget.tourAmbienteKey != null)
                          GuidedShowcase(
                            showcaseKey: widget.tourAmbienteKey!,
                            step: TourCatalog.searchAmbiente,
                            child: ambienteWidget,
                          )
                        else
                          ambienteWidget,
                        if (widget.onNewProcedure != null)
                          if (ultra)
                            ..._buildOverflowMenu()
                          else if (widget.tourNewProcKey != null) ...[
                            const SizedBox(width: 8),
                            GuidedShowcase(
                              showcaseKey: widget.tourNewProcKey!,
                              step: TourCatalog.searchNewProc,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: _buildNewProcButton(
                                  compact: compact,
                                ).where((w) => w is! SizedBox).toList(),
                              ),
                            ),
                          ] else
                            ..._buildNewProcButton(compact: compact),
                        if (widget.onStartTour != null) ...[
                          const SizedBox(width: 6),
                          TourHelpButton(
                            onPressed: widget.onStartTour!,
                            tooltip: 'Ver guía del buscador de procedimientos',
                            size: 34,
                          ),
                        ],
                      ],
                    ),
                    AnimatedSize(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeInOut,
                      child: _filtersExpanded
                          ? Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  _buildConfigFilter(configuraciones, cs),
                                  _buildEstadoFilter(cs),
                                  if (_hasActiveFilters)
                                    ..._buildClearFiltersButton(cs),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                    _buildHistoryRow(provider),
                  ],
                );

                // Red de seguridad: por debajo del ancho mínimo útil,
                // se habilita scroll horizontal en vez de desbordar.
                if (constraints.maxWidth < _kMinUsableWidth) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(width: _kMinUsableWidth, child: content),
                  );
                }
                return content;
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildFiltersToggle(ColorScheme cs) {
    final count =
        (_selectedConfig != null ? 1 : 0) + (_selectedEstado != '1' ? 1 : 0);
    return Tooltip(
      message: _filtersExpanded ? 'Ocultar filtros' : 'Mostrar filtros',
      child: Badge(
        isLabelVisible: count > 0,
        label: Text('$count', style: const TextStyle(fontSize: 9)),
        backgroundColor: const Color(0xFF0078D4),
        child: InkWell(
          onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
          borderRadius: BorderRadius.circular(4),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: _filtersExpanded || count > 0
                  ? const Color(0xFF0078D4).withValues(alpha: 0.1)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: _filtersExpanded || count > 0
                    ? const Color(0xFF0078D4)
                    : cs.outline,
              ),
            ),
            child: Icon(
              Icons.tune_rounded,
              size: 18,
              color: _filtersExpanded || count > 0
                  ? const Color(0xFF0078D4)
                  : cs.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFavoritesButton(ProcedimientosProvider _) {
    return ListenableBuilder(
      listenable: widget.tabState,
      builder: (_, _) {
        final active = widget.tabState.showFavoritesOnly;
        return Tooltip(
          message: active ? 'Mostrando favoritos' : 'Filtrar por favoritos',
          child: InkWell(
            onTap: widget.tabState.toggleFavorites,
            borderRadius: BorderRadius.circular(4),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: active
                    ? Colors.amber.shade600.withValues(alpha: 0.15)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: active
                      ? Colors.amber.shade600
                      : Theme.of(context).colorScheme.outline,
                ),
              ),
              child: Icon(
                active ? Icons.star_rounded : Icons.star_border_rounded,
                size: 18,
                color: active
                    ? Colors.amber.shade600
                    : Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHistoryRow(ProcedimientosProvider _) {
    return ListenableBuilder(
      listenable: widget.tabState,
      builder: (_, _) {
        final hist = widget.tabState.history;
        if (hist.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            children: [
              Icon(
                Icons.history,
                size: 13,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final q in hist)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: _HistoryChip(
                            query: q,
                            onTap: () {
                              _searchCtrl.text = q;
                              setState(() {});
                              widget.tabState.buscar(
                                busqueda: q,
                                cfg: _selectedConfig,
                                est: _selectedEstado,
                                ambiente: procedimientosProvider.ambiente,
                              );
                            },
                            onRemove: () =>
                                widget.tabState.removeFromHistory(q),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSearchField(ColorScheme cs, {bool compact = false}) {
    return Focus(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowDown) {
          FocusScope.of(context).nextFocus();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: SizedBox(
        height: 38,
        child: TextField(
          controller: _searchCtrl,
          focusNode: _searchFocus,
          style: TextStyle(color: cs.onSurface, fontSize: 13),
          decoration: InputDecoration(
            hintText: compact
                ? 'Buscar…'
                : 'Buscar por código o contenido… (↵ Enter para buscar)',
            hintMaxLines: 1,
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 18),
            suffixIcon: _searchCtrl.text.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear, size: 16),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {});
                    },
                  )
                : null,
          ),
          onChanged: (v) {
            widget.tabState.searchText = v;
            setState(() {});
          },
          onSubmitted: (_) => _buscar(),
        ),
      ),
    );
  }

  Widget _buildConfigFilter(List<ConfiguracionTipo> configs, ColorScheme cs) {
    return Tooltip(
      message: 'Filtrar procedimientos por tipo de configuración',
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: cs.outline),
        ),
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            DropdownButtonHideUnderline(
              child: DropdownButton<String?>(
                value: _selectedConfig,
                hint: Text(
                  'Tipo',
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
                ),
                dropdownColor: cs.surfaceContainerHigh,
                isDense: true,
                style: TextStyle(color: cs.onSurface, fontSize: 12),
                icon: Icon(
                  Icons.arrow_drop_down,
                  color: cs.onSurfaceVariant,
                  size: 18,
                ),
                items: [
                  DropdownMenuItem<String?>(
                    value: null,
                    child: Text(
                      'Todos los tipos',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  ),
                  if (configs.isEmpty)
                    // Fallback si no cargaron aún
                    ...[
                      'D',
                      'J',
                      'A',
                      'G',
                      'S',
                      'C',
                      'F',
                      'T',
                      'V',
                      'O',
                      'I',
                    ].map(
                      (c) => DropdownMenuItem<String?>(
                        value: c,
                        child: Text(c, style: TextStyle(color: cs.onSurface)),
                      ),
                    )
                  else
                    ...configs.map(
                      (c) => DropdownMenuItem<String?>(
                        value: c.cdModulo,
                        child: Text(
                          '${c.cdModulo} — ${c.deArgumento}',
                          style: TextStyle(color: cs.onSurface),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
                onChanged: (v) {
                  setState(() => _selectedConfig = v);
                  widget.tabState.config = v;
                  if (widget.tabState.hasSearched) _buscar();
                },
              ),
            ),
            if (configs.isEmpty)
              LinearProgressIndicator(
                minHeight: 2,
                color: cs.primary,
                backgroundColor: Colors.transparent,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildEstadoFilter(ColorScheme cs) {
    return Container(
      height: 38,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: cs.outline),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: _selectedEstado,
          dropdownColor: cs.surfaceContainerHigh,
          isDense: true,
          style: TextStyle(color: cs.onSurface, fontSize: 12),
          icon: Icon(
            Icons.arrow_drop_down,
            color: cs.onSurfaceVariant,
            size: 18,
          ),
          items: _estados.entries
              .map(
                (e) => DropdownMenuItem<String?>(
                  value: e.key,
                  child: Text(e.value),
                ),
              )
              .toList(),
          onChanged: (v) {
            setState(() => _selectedEstado = v);
            widget.tabState.estado = v;
            if (widget.tabState.hasSearched) _buscar();
          },
        ),
      ),
    );
  }

  Widget _buildBuscarButton({bool compact = false}) {
    final style = ElevatedButton.styleFrom(
      backgroundColor: const Color(0xFF0078D4),
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 16),
      minimumSize: compact ? const Size(40, 38) : null,
    );
    return SizedBox(
      height: 38,
      child: compact
          ? Tooltip(
              message: 'Buscar',
              child: ElevatedButton(
                onPressed: _buscar,
                style: style,
                child: const Icon(Icons.search, size: 16),
              ),
            )
          : ElevatedButton.icon(
              onPressed: _buscar,
              icon: const Icon(Icons.search, size: 16),
              label: const Text('Buscar', style: TextStyle(fontSize: 13)),
              style: style,
            ),
    );
  }

  Widget _buildRefreshButton({bool compact = false}) {
    final loading = widget.tabState.cargando;
    final button = IconButton(
      onPressed: loading
          ? null
          : () => widget.tabState.refrescar(ambiente: widget.ambiente),
      tooltip: 'Refrescar procedimientos',
      icon: loading
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 1.5),
            )
          : const Icon(Icons.refresh_rounded, size: 18),
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: compact ? 32 : 38, minHeight: 38),
    );
    return Tooltip(message: 'Refrescar procedimientos', child: button);
  }

  List<Widget> _buildOverflowMenu() {
    return [
      const SizedBox(width: 4),
      PopupMenuButton<String>(
        tooltip: 'Más acciones',
        icon: const Icon(Icons.more_vert, size: 18),
        padding: EdgeInsets.zero,
        itemBuilder: (_) => const [
          PopupMenuItem<String>(
            value: 'nuevo',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.add, size: 16, color: Color(0xFF107C10)),
              title: Text(
                'Nuevo procedimiento',
                style: TextStyle(fontSize: 13),
              ),
            ),
          ),
        ],
        onSelected: (v) {
          if (v == 'nuevo') widget.onNewProcedure?.call();
        },
      ),
    ];
  }

  List<Widget> _buildClearFiltersButton(ColorScheme cs) {
    return [
      Tooltip(
        message: 'Limpiar filtros',
        child: InkWell(
          onTap: _clearFilters,
          borderRadius: BorderRadius.circular(4),
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: cs.outline),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.filter_alt_off_rounded,
                  size: 15,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  'Limpiar',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildNewProcButton({bool compact = false}) {
    final style = FilledButton.styleFrom(
      backgroundColor: const Color(0xFF107C10),
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      padding: EdgeInsets.symmetric(horizontal: compact ? 10 : 14),
      minimumSize: compact ? const Size(40, 38) : null,
    );
    return [
      const SizedBox(width: 8),
      const SizedBox(height: 24, child: VerticalDivider(width: 1)),
      const SizedBox(width: 8),
      SizedBox(
        height: 38,
        child: compact
            ? Tooltip(
                message: 'Nuevo procedimiento',
                child: FilledButton(
                  onPressed: widget.onNewProcedure,
                  style: style,
                  child: const Icon(Icons.add, size: 16),
                ),
              )
            : FilledButton.icon(
                onPressed: widget.onNewProcedure,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Nuevo', style: TextStyle(fontSize: 13)),
                style: style,
              ),
      ),
    ];
  }
}

class _HistoryChip extends StatefulWidget {
  final String query;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _HistoryChip({
    required this.query,
    required this.onTap,
    required this.onRemove,
  });

  @override
  State<_HistoryChip> createState() => _HistoryChipState();
}

class _HistoryChipState extends State<_HistoryChip> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.fromLTRB(8, 3, 4, 3),
          decoration: BoxDecoration(
            color: _hovered
                ? cs.surfaceContainerHighest
                : cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _hovered ? cs.outline : cs.outlineVariant,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.query,
                style: TextStyle(
                  fontSize: 11,
                  color: _hovered ? cs.onSurface : cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 2),
              InkWell(
                onTap: widget.onRemove,
                borderRadius: BorderRadius.circular(8),
                child: Icon(Icons.close, size: 12, color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

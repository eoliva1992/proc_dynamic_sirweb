import 'package:flutter/material.dart';
import '../models/procedimiento.dart';
import '../providers/procedimientos_provider.dart';
import '../services/tour_service.dart';
import 'guided_tour/tour_catalog.dart';
import 'guided_tour/tour_host.dart';
import 'guided_tour/tour_tooltip_card.dart';
import 'search_tab_state.dart';
import 'search_bar_widget.dart';
import 'procedure_list.dart';

class SearchTabView extends StatefulWidget {
  final SearchTabState state;
  final String ambiente;
  final ValueChanged<String> onAmbienteChanged;
  final VoidCallback? onNewProcedure;
  final ValueChanged<Procedimiento>? onSelect;
  final ValueChanged<Procedimiento>? onOpenInNewTab;
  final VoidCallback? onOpenBlank;
  final VoidCallback? onOpenNewDocument;
  final VoidCallback? onOpenSqlExecutor;
  final VoidCallback? onBatchTransfer;
  final VoidCallback? onDeployTickets;
  final VoidCallback? onNewNote;
  final VoidCallback? onCompare;

  /// Callback opcional que recibe una función para iniciar el tour de esta
  /// instancia del buscador (solo cuando la pestaña está activa).
  final ValueChanged<VoidCallback?>? onRegisterTourStarter;

  /// Indica si esta pestaña es actualmente la activa en el shell principal.
  final bool isActiveTab;

  const SearchTabView({
    super.key,
    required this.state,
    required this.ambiente,
    required this.onAmbienteChanged,
    this.onNewProcedure,
    this.onSelect,
    this.onOpenInNewTab,
    this.onOpenBlank,
    this.onOpenNewDocument,
    this.onOpenSqlExecutor,
    this.onBatchTransfer,
    this.onDeployTickets,
    this.onNewNote,
    this.onCompare,
    this.onRegisterTourStarter,
    this.isActiveTab = false,
  });

  @override
  State<SearchTabView> createState() => _SearchTabViewState();
}

class _SearchTabViewState extends State<SearchTabView> {
  final GlobalKey _welcomeKey = GlobalKey();
  final GlobalKey _ambienteKey = GlobalKey();
  final GlobalKey _searchInputKey = GlobalKey();
  final GlobalKey _favoritesKey = GlobalKey();
  final GlobalKey _filtersKey = GlobalKey();
  final GlobalKey _buscarKey = GlobalKey();
  final GlobalKey _refreshKey = GlobalKey();
  final GlobalKey _newProcKey = GlobalKey();
  final GlobalKey _resultsKey = GlobalKey();

  List<GlobalKey> get _tourKeys => [
    _welcomeKey,
    _searchInputKey,
    _favoritesKey,
    _filtersKey,
    _buscarKey,
    _refreshKey,
    _ambienteKey,
    _newProcKey,
    _resultsKey,
  ];

  void _startTour({bool isAuto = false}) {
    if (!mounted) return;
    TourService.instance.startTour(
      scope: TourScope.search,
      keys: _tourKeys,
      context: context,
      isAuto: isAuto,
    );
  }

  void _maybeAutoStart() {
    if (!widget.isActiveTab) return;
    // Esperar a que el tour del shell principal haya sido visto antes de
    // lanzar automáticamente el del buscador para evitar solapamientos.
    if (!TourService.instance.hasSeen(TourScope.mainShell)) return;
    if (!TourService.instance.shouldAutoStart(TourScope.search)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActiveTab) return;
      _startTour(isAuto: true);
    });
  }

  @override
  void initState() {
    super.initState();
    widget.onRegisterTourStarter?.call(() => _startTour(isAuto: false));
    TourService.instance.addListener(_onTourServiceChanged);
    _maybeAutoStart();
  }

  @override
  void didUpdateWidget(SearchTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterTourStarter != widget.onRegisterTourStarter) {
      oldWidget.onRegisterTourStarter?.call(null);
      widget.onRegisterTourStarter?.call(() => _startTour(isAuto: false));
    }
    if (!oldWidget.isActiveTab && widget.isActiveTab) {
      _maybeAutoStart();
    }
  }

  @override
  void dispose() {
    TourService.instance.removeListener(_onTourServiceChanged);
    widget.onRegisterTourStarter?.call(null);
    super.dispose();
  }

  void _onTourServiceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Column(
          children: [
            SearchBarWidget(
              tabState: widget.state,
              ambiente: widget.ambiente,
              onAmbienteChanged: widget.onAmbienteChanged,
              onNewProcedure: widget.onNewProcedure,
              onStartTour: () => _startTour(isAuto: false),
              tourAmbienteKey: _ambienteKey,
              tourSearchInputKey: _searchInputKey,
              tourFavoritesKey: _favoritesKey,
              tourFiltersKey: _filtersKey,
              tourBuscarKey: _buscarKey,
              tourRefreshKey: _refreshKey,
              tourNewProcKey: _newProcKey,
            ),
            Expanded(
              child: GuidedShowcase(
                showcaseKey: _resultsKey,
                step: TourCatalog.searchResults,
                targetPadding: EdgeInsets.zero,
                child: ProcedureList(
                  tabState: widget.state,
                  ambiente: widget.ambiente,
                  onSelect: widget.onSelect,
                  onOpenInNewTab: widget.onOpenInNewTab,
                  onOpenBlank: widget.onOpenBlank,
                  onOpenNewDocument: widget.onOpenNewDocument,
                  onOpenSqlExecutor: widget.onOpenSqlExecutor,
                  onBatchTransfer: widget.onBatchTransfer,
                  onDeployTickets: widget.onDeployTickets,
                  onNewNote: widget.onNewNote,
                  onCompare: widget.onCompare,
                  onClearFilters: () {
                    widget.state.config = null;
                    widget.state.estado = '1';
                    widget.state.buscar(
                      busqueda: widget.state.searchText,
                      cfg: null,
                      est: '1',
                      ambiente: procedimientosProvider.ambiente,
                    );
                  },
                ),
              ),
            ),
          ],
        ),
        TourWelcomeAnchor(
          showcaseKey: _welcomeKey,
          step: TourCatalog.welcomeSearch,
        ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../providers/procedimientos_provider.dart';
import '../../services/app_log.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/backup_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../../services/deploy_ticket_service.dart';
import '../../services/git_repository_config_service.dart';
import '../../services/git_service.dart';
import '../../services/note_service.dart';
import '../../services/notification_service.dart';
import '../../services/pinned_items_service.dart';
import '../../services/tour_service.dart';
import '../ambiente_selector.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../copilot/work_item_copilot_dialog.dart';
import '../floating_window.dart';
import '../git_repository_config_dialog.dart';
import '../guided_tour/tour_catalog.dart';
import '../guided_tour/tour_host.dart';
import '../guided_tour/tour_tooltip_card.dart';
import '../notes/note_editor_window.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_pases_views.dart';
import 'azure_devops_quick_action_dialogs.dart';
import 'azure_devops_upload_ticket_files_dialog.dart';
import 'azure_devops_work_item_panel.dart';
import 'azure_devops_work_item_window.dart';
import 'create_hotfix_branch_dialog.dart';
import 'create_ticket_folder_dialog.dart';
import 'deploy_script_config_dialog.dart';
import 'deploy_ticket_artifact_opener.dart';
import 'deploy_ticket_card_menu.dart';
import 'deploy_ticket_editor_dialog.dart';
import 'deploy_ticket_group_header.dart';
import 'deploy_ticket_export_progress_dialog.dart';
import 'deploy_ticket_transfer_dialog.dart';
import 'devops_project_selector.dart';
import 'devops_state_multi_selector.dart';
import 'devops_work_item_type_multi_selector.dart';
import 'push_hotfix_dialog.dart';
import 'reverse_sql_config_dialog.dart';
import 'script_code_editor_dialog.dart';

enum DeployTicketViewMode { list, grid }

enum DeployTicketGroupBy { none, devOpsState, destinationEnv, project }

enum DeployBrowserSection { tickets, devOpsCandidates }

enum _InspectorMode { local, devOps }

/// Abre la ventana flotante de consulta y mantenimiento de tickets de despliegue.
VoidCallback showDeployTicketsBrowser(
  BuildContext context, {
  DeployBrowserSection initialSection = DeployBrowserSection.tickets,
  int? initialWorkItemId,
}) {
  return showFloatingWindow(
    context,
    (close) => DeployTicketsBrowserDialog(
      onClose: close,
      initialSection: initialSection,
      initialWorkItemId: initialWorkItemId,
    ),
  );
}

class DeployTicketsBrowserDialog extends StatefulWidget {
  final VoidCallback onClose;
  final DeployBrowserSection initialSection;
  final int? initialWorkItemId;

  const DeployTicketsBrowserDialog({
    super.key,
    required this.onClose,
    this.initialSection = DeployBrowserSection.tickets,
    this.initialWorkItemId,
  });

  @override
  State<DeployTicketsBrowserDialog> createState() =>
      _DeployTicketsBrowserDialogState();
}

class _DeployTicketsBrowserDialogState extends State<DeployTicketsBrowserDialog>
    with TickerProviderStateMixin {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _autorizaCtrl = TextEditingController();
  final TextEditingController _tipoSolicitudCtrl = TextEditingController();
  final TextEditingController _usuarioCreaCtrl = TextEditingController();
  final TextEditingController _devOpsEstadosCtrl = TextEditingController();
  final TextEditingController _devOpsWorkItemTypesCtrl =
      TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final FocusNode _tipoSolicitudFocus = FocusNode();
  final FocusNode _devOpsEstadosFocus = FocusNode();
  final FocusNode _devOpsWorkItemTypesFocus = FocusNode();
  Timer? _debounceTimer;

  // Estado de ventana flotante
  bool _maximized = false;
  bool _minimized = false;
  int? _slot;
  Offset _position = Offset.zero;
  Offset _restorePos = Offset.zero;
  double? _winW;
  double? _winH;
  double _restoreW = 1180;
  double _restoreH = 760;
  Duration _anim = Duration.zero;

  // Filtros
  String? _selectedDb;
  String? _selectedDbd;
  DateTime? _fechaDesde;
  DateTime? _fechaHasta;
  // Preset de fecha activo: '3m', '30d', 'all' o 'custom'.
  // Los presets relativos ('3m', '30d') actualizan automáticamente `_fechaHasta`
  // al día actual al reabrir la ventana o al refrescar manualmente.
  String _datePreset = '3m';
  DateTime? _lastUpdatedAt;

  static const List<String> _defaultWorkItemTypes = [
    'Product Backlog Item',
    'Solicitud Mesa Ayuda',
    'Impediment',
    'Bug',
  ];

  static const List<String> _tipoSolicitudSugerencias =
      DeployTicket.tiposSolicitudSugerencias;

  static const String _prefKeyViewMode = 'deploy_tickets_browser_view_mode';
  static const String _prefKeyCompactRows =
      'deploy_tickets_browser_compact_rows';
  static const String _prefKeyGroupBy = 'deploy_tickets_browser_group_by';
  static const String _prefKeyCollapsedGroups =
      'deploy_tickets_browser_collapsed_groups_v1';
  static const String _prefKeyInspectorWidth =
      'deploy_tickets_browser_inspector_width';
  static const String _prefKeyFilters = 'deploy_tickets_browser_filters_v1';

  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 440.0;
  static const double _maxInspectorWidth = 780.0;
  static const double _filtersSidebarWidth = 312.0;

  // Modos de vista e inspector
  DeployTicketViewMode _viewMode = DeployTicketViewMode.list;
  DeployTicketGroupBy _groupBy = DeployTicketGroupBy.none;
  bool _compactRows = false;
  bool _showEmptyArtifactCounters = false;
  final ValueNotifier<String?> _hoveredTicketKeyNotifier =
      ValueNotifier<String?>(null);
  int? _hoveredPinnedDropIndex;
  final Map<String, DeployTicketCardMenuController> _ticketMenuControllers = {};
  bool _inspectorOpen = false;
  bool _advancedFiltersExpanded = false;
  double _inspectorWidth = _defaultInspectorWidth;
  _InspectorMode _inspectorMode = _InspectorMode.local;
  late DeployBrowserSection _activeSection;
  bool _candidatesMounted = false;

  // Controladores de animación dedicados para drawers laterales superpuestos (60fps, reversibles)
  late final AnimationController _filtersSidebarAnimCtrl;
  late final Animation<double> _filtersFadeAnim;
  late final Animation<Offset> _filtersSlideAnim;

  late final AnimationController _inspectorAnimCtrl;
  late final Animation<double> _inspectorFadeAnim;
  late final Animation<Offset> _inspectorSlideAnim;

  // Pestaña en el inspector local (0: Resumen & Metadatos, 1: Artefactos, 2: index.txt, 3: Notas)
  int _inspectorTab = 0;

  List<DeployTicket> _items = [];
  List<DeployTicket> _pinnedTickets = [];
  Set<String> _filteredTicketIds = const {};
  bool _pinnedSectionCollapsed = false;
  int _pinnedResolveEpoch = 0;
  bool _skipNextPinnedHydration = false;
  final Map<String, DateTime> _pinnedHydratedAt = {};
  static const Duration _pinnedHydrationTtl = Duration(seconds: 60);
  final Map<String, DeployTicket> _sessionTicketCacheById = {};
  bool _loading = true;
  String? _error;
  Set<String> _ticketIdsWithLastPublish = const {};
  final Set<String> _regeneratingPublishTicketIds = <String>{};
  final Set<String> _collapsedGroups = <String>{};

  // Enriquecimiento consolidado de Azure DevOps (no bloqueante)
  Map<String, TicketPaseConsolidado> _consolidatedByTicketId = {};
  List<AzureDevOpsProjectOption> _availableDevOpsProjects = const [];
  List<String> _selectedDevOpsProjects = const ['SirWeb'];
  final Map<String, Map<String, dynamic>> _filtersByProject = {};
  bool _loadingDevOpsProjects = false;
  bool _loadingDevOpsTypes = false;
  bool _loadingDevOpsStates = false;
  int _devOpsProjectEpoch = 0;
  List<AzureDevOpsWorkItemStateOption> _availableDevOpsStates = const [];
  List<AzureDevOpsWorkItemTypeOption> _availableDevOpsWorkItemTypes = const [];
  PasesConsolidadosResult? _consolidatedSummary;
  bool _loadingDevOps = false;
  DateTime? _lastDevOpsConsolidationAt;
  String? _lastDevOpsConsolidationKey;
  static const Duration _devOpsConsolidationTtl = Duration(seconds: 45);
  String? _syncingTicketId;
  int? _focusedWorkItemId;
  int _devOpsInspectorRefreshTick = 0;
  StreamSubscription? _devOpsEventsSub;

  int _page = 1;
  int _pageSize = 25;
  bool _hasMore = false;
  bool _hasPrev = false;

  DeployTicket? _selectedTicket;
  String? _lastTappedTicketKey;
  DateTime? _lastTapTime;

  String _resolveDefaultUser() {
    final providerUser = procedimientosProvider.cdUsuario.trim();
    if (providerUser.isNotEmpty) return providerUser.toUpperCase();
    return DeployTicketService.currentUser;
  }

  int get _activeFiltersCount {
    var count = 0;
    if (_searchCtrl.text.trim().isNotEmpty) count++;
    if (_autorizaCtrl.text.trim().isNotEmpty) count++;
    if (_tipoSolicitudCtrl.text.trim().isNotEmpty) count++;
    if (_usuarioCreaCtrl.text.trim().isNotEmpty) count++;
    if (_selectedDb != null) count++;
    if (_selectedDbd != null) count++;
    if (_devOpsEstadosCtrl.text.trim().isNotEmpty) count++;
    if (_devOpsWorkItemTypesCtrl.text.trim().isNotEmpty) count++;
    if (_fechaDesde != null || _fechaHasta != null) count++;
    return count;
  }

  int get _advancedActiveFiltersCount {
    var count = 0;
    if (_autorizaCtrl.text.trim().isNotEmpty) count++;
    if (_tipoSolicitudCtrl.text.trim().isNotEmpty) count++;
    if (_usuarioCreaCtrl.text.trim().isNotEmpty) count++;
    if (_devOpsEstadosCtrl.text.trim().isNotEmpty) count++;
    if (_devOpsWorkItemTypesCtrl.text.trim().isNotEmpty) count++;
    return count;
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  static ({DateTime desde, DateTime hasta}) _defaultThreeMonthsRange() {
    final now = DateTime.now();
    final today = _dateOnly(now);
    final threeMonthsAgo = DateTime(today.year, today.month - 3, today.day);
    return (desde: threeMonthsAgo, hasta: today);
  }

  final GlobalKey _tourTabsKey = GlobalKey();
  final GlobalKey _tourNewTicketBtnKey = GlobalKey();
  final GlobalKey _tourHeaderDevOpsGitKey = GlobalKey();
  final GlobalKey _tourDevOpsSummaryKey = GlobalKey();
  final GlobalKey _tourFiltersKey = GlobalKey();
  final GlobalKey _tourViewControlsKey = GlobalKey();
  final GlobalKey _tourTicketsListKey = GlobalKey();
  final GlobalKey _tourPaginationKey = GlobalKey();
  final GlobalKey _tourCandidatesToolbarKey = GlobalKey();
  final GlobalKey _tourCandidatesQuickFiltersKey = GlobalKey();
  final GlobalKey _tourCandidatesListKey = GlobalKey();
  DeployBrowserSection? _sectionBeforeTour;
  VoidCallback? _startWindowTour;

  Set<GlobalKey> get _ticketsTabTourKeys => {
    _tourDevOpsSummaryKey,
    _tourFiltersKey,
    _tourViewControlsKey,
    _tourTicketsListKey,
    _tourPaginationKey,
  };

  Set<GlobalKey> get _candidatesTabTourKeys => {
    _tourCandidatesToolbarKey,
    _tourCandidatesQuickFiltersKey,
    _tourCandidatesListKey,
  };

  void _handleTourBeforeStart() {
    _sectionBeforeTour = _activeSection;
    if (!_candidatesMounted) {
      setState(() {
        _candidatesMounted = true;
      });
    }
  }

  void _handleTourStepChanged(int index, GlobalKey key) {
    if (_candidatesTabTourKeys.contains(key)) {
      if (_activeSection != DeployBrowserSection.devOpsCandidates) {
        setState(() {
          _activeSection = DeployBrowserSection.devOpsCandidates;
          _candidatesMounted = true;
        });
      }
    } else if (_ticketsTabTourKeys.contains(key)) {
      if (_activeSection != DeployBrowserSection.tickets) {
        setState(() {
          _activeSection = DeployBrowserSection.tickets;
        });
      }
    }
  }

  void _restoreSectionAfterTour() {
    final prev = _sectionBeforeTour;
    _sectionBeforeTour = null;
    if (prev != null && prev != _activeSection && mounted) {
      setState(() {
        _activeSection = prev;
      });
    }
  }

  static String _formatIsoDate(DateTime d) {
    final y = d.year.toString().padLeft(4, '0');
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '$y-$m-$day';
  }

  static DateTime? _parseIsoDate(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parsed = DateTime.tryParse(raw.trim());
    if (parsed == null) return null;
    return _dateOnly(parsed);
  }

  String? get _fechaDesdeParam =>
      _fechaDesde != null ? _formatIsoDate(_fechaDesde!) : null;

  String? get _fechaHastaParam =>
      _fechaHasta != null ? _formatIsoDate(_fechaHasta!) : null;

  /// Parámetro `fechaHasta` enviado a los endpoints de consulta.
  /// El backend evalúa `fechaHasta` a las 00:00:00 (límite superior exclusivo),
  /// por lo que se envía el día siguiente (`YYYY-MM-DD + 1 día`) para incluir
  /// los tickets creados durante el día seleccionado sin alterar la fecha
  /// visible ni persistida en `_fechaHastaParam`.
  String? get _fechaHastaApiParam {
    final hasta = _fechaHasta;
    if (hasta == null) return null;
    final nextDay = DateTime(hasta.year, hasta.month, hasta.day + 1);
    return _formatIsoDate(nextDay);
  }

  bool _isSameDay(DateTime? a, DateTime? b) {
    if (a == null || b == null) return a == b;
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  bool get _hasDevOpsStateFilter =>
      _devOpsEstadosCtrl.text.trim().isNotEmpty ||
      _devOpsWorkItemTypesCtrl.text.trim().isNotEmpty;

  bool get _hasActiveFilters => _activeFiltersCount > 0;

  bool get _isFilteringMyTickets {
    final defUser = _resolveDefaultUser().toUpperCase();
    return _usuarioCreaCtrl.text.trim().toUpperCase() == defUser &&
        defUser.isNotEmpty;
  }

  void _toggleMyTicketsFilter() {
    final defUser = _resolveDefaultUser();
    if (_isFilteringMyTickets) {
      _usuarioCreaCtrl.clear();
    } else {
      _usuarioCreaCtrl.text = defUser;
    }
    _fetchTickets(resetPage: true);
  }

  void _setAdvancedFiltersExpanded(bool expanded, {bool animate = true}) {
    if (_advancedFiltersExpanded == expanded &&
        (!animate ||
            (expanded
                ? _filtersSidebarAnimCtrl.value == 1.0
                : _filtersSidebarAnimCtrl.value == 0.0))) {
      return;
    }
    setState(() {
      _advancedFiltersExpanded = expanded;
      if (expanded && _inspectorOpen) {
        _inspectorOpen = false;
        if (animate) {
          _inspectorAnimCtrl.reverse();
        } else {
          _inspectorAnimCtrl.value = 0.0;
        }
      }
    });
    if (animate) {
      if (expanded) {
        _filtersSidebarAnimCtrl.forward();
      } else {
        _filtersSidebarAnimCtrl.reverse();
      }
    } else {
      _filtersSidebarAnimCtrl.value = expanded ? 1.0 : 0.0;
    }
  }

  void _setInspectorOpen(
    bool open, {
    bool savePref = true,
    bool animate = true,
  }) {
    if (_inspectorOpen == open &&
        (!animate ||
            (open
                ? _inspectorAnimCtrl.value == 1.0
                : _inspectorAnimCtrl.value == 0.0))) {
      return;
    }
    setState(() {
      _inspectorOpen = open;
      if (open && _advancedFiltersExpanded) {
        _advancedFiltersExpanded = false;
        if (animate) {
          _filtersSidebarAnimCtrl.reverse();
        } else {
          _filtersSidebarAnimCtrl.value = 0.0;
        }
      }
    });
    if (animate) {
      if (open) {
        _inspectorAnimCtrl.forward();
      } else {
        _inspectorAnimCtrl.reverse();
      }
    } else {
      _inspectorAnimCtrl.value = open ? 1.0 : 0.0;
    }
  }

  void _closeActiveSideModal() {
    if (_advancedFiltersExpanded) {
      _setAdvancedFiltersExpanded(false);
    }
    if (_inspectorOpen) {
      _setInspectorOpen(false);
    }
  }

  void _handleEscapeKey() {
    if (_advancedFiltersExpanded || _inspectorOpen) {
      _closeActiveSideModal();
      return;
    }
    _close();
  }

  @override
  void initState() {
    super.initState();
    _activeSection = widget.initialSection;
    _candidatesMounted =
        _activeSection == DeployBrowserSection.devOpsCandidates;
    if (widget.initialWorkItemId != null) {
      _focusedWorkItemId = widget.initialWorkItemId;
      _inspectorOpen = true;
      _inspectorMode = _InspectorMode.devOps;
    }

    _filtersSidebarAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 200),
      value: _advancedFiltersExpanded ? 1.0 : 0.0,
    );
    _filtersFadeAnim = CurvedAnimation(
      parent: _filtersSidebarAnimCtrl,
      curve: const Interval(0.12, 1.0, curve: Curves.easeOut),
      reverseCurve: const Interval(0.0, 0.78, curve: Curves.easeIn),
    );
    _filtersSlideAnim =
        Tween<Offset>(begin: const Offset(-1.0, 0.0), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _filtersSidebarAnimCtrl,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );

    _inspectorAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 200),
      value: _inspectorOpen ? 1.0 : 0.0,
    );
    _inspectorFadeAnim = CurvedAnimation(
      parent: _inspectorAnimCtrl,
      curve: const Interval(0.12, 1.0, curve: Curves.easeOut),
      reverseCurve: const Interval(0.0, 0.78, curve: Curves.easeIn),
    );
    _inspectorSlideAnim =
        Tween<Offset>(begin: const Offset(1.0, 0.0), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _inspectorAnimCtrl,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ),
        );

    _usuarioCreaCtrl.text = _resolveDefaultUser();
    final defaultRange = _defaultThreeMonthsRange();
    _fechaDesde = defaultRange.desde;
    _fechaHasta = defaultRange.hasta;
    PinnedItemsService.ticketIdsListenable.addListener(_onPinnedTicketsChanged);
    _refreshGitConfigCache();
    unawaited(_initAsync());
    _devOpsEventsSub = NotificationService
        .instance
        .azureDevOpsEventsController
        .stream
        .listen((notif) {
          if (NotificationService.isCommentOnlyAzureDevOpsEvent(notif)) {
            return;
          }
          if (mounted && !_loadingDevOps) {
            unawaited(
              _fetchDevOpsConsolidation(silent: true, forceRefresh: true),
            );
          }
        });
  }

  Future<void> _initAsync() async {
    await Future.wait([_loadPreferences(), PinnedItemsService.load()]);
    if (!mounted) return;
    // Mostrar anclados inmediatamente desde snapshots locales mientras carga la red
    if (PinnedItemsService.pinnedTicketIds.isNotEmpty &&
        _pinnedTickets.isEmpty) {
      final cached = <DeployTicket>[];
      for (final id in PinnedItemsService.pinnedTicketIds) {
        final snap = PinnedItemsService.getTicketSnapshot(id);
        if (snap != null) cached.add(snap);
      }
      if (cached.isNotEmpty && mounted) {
        setState(() => _pinnedTickets = cached);
      }
    }
    // Lanzar carga de tickets y verificación DevOps en paralelo para evitar waterfall
    unawaited(_verifyAndLoadDevOpsSilently());
    await _fetchTickets();
  }

  void _onPinnedTicketsChanged() {
    if (!mounted) return;
    unawaited(_resolvePinnedTickets());
  }

  List<DeployTicket> get _unpinnedItems {
    if (_pinnedTickets.isEmpty) return _items;
    final pinnedIds = _pinnedTickets.map((t) => t.id).toSet();
    return _items.where((t) => !pinnedIds.contains(t.id)).toList();
  }

  List<DeployTicket> get _visibleTicketsOrder {
    final pinnedVisible = _pinnedSectionCollapsed
        ? const <DeployTicket>[]
        : _pinnedTickets;
    return [...pinnedVisible, ..._unpinnedItems];
  }

  List<DeployTicket> get _allKnownTickets => [
    ..._pinnedTickets,
    ..._unpinnedItems,
  ];

  bool _isPinnedOutOfFilter(DeployTicket ticket) {
    if (_loading && _items.isEmpty) return false;
    return !_filteredTicketIds.contains(ticket.id);
  }

  Future<void> _togglePinTicket(DeployTicket ticket) async {
    if (ticket.id.trim().isEmpty) return;
    final nowPinned = await PinnedItemsService.toggleTicketPin(ticket);
    if (!mounted) return;
    AppToast.info(
      nowPinned
          ? 'Ticket ${ticket.numeroSolicitud} anclado'
          : 'Ticket ${ticket.numeroSolicitud} desanclado',
    );
  }

  Future<void> _onMovePinnedTicket(int fromIndex, int toIndex) async {
    if (_pinnedTickets.length < 2 || fromIndex == toIndex) return;
    _skipNextPinnedHydration = true;
    final moved = await PinnedItemsService.movePinnedTicket(fromIndex, toIndex);
    if (!moved) {
      _skipNextPinnedHydration = false;
    }
  }

  Future<void> _resolvePinnedTickets() async {
    final skipHydration = _skipNextPinnedHydration;
    _skipNextPinnedHydration = false;
    final epoch = ++_pinnedResolveEpoch;
    final pinnedIds = PinnedItemsService.pinnedTicketIds;
    if (pinnedIds.isEmpty) {
      if (mounted && _pinnedTickets.isNotEmpty) {
        setState(() {
          _pinnedTickets = [];
          if (_selectedTicket != null &&
              !_items.any((t) => t.id == _selectedTicket!.id)) {
            _selectedTicket = _items.firstOrNull;
          }
        });
      }
      return;
    }

    final currentById = <String, DeployTicket>{
      for (final t in _items)
        if (t.id.isNotEmpty) t.id: t,
    };
    final prevPinnedById = <String, DeployTicket>{
      for (final t in _pinnedTickets)
        if (t.id.isNotEmpty) t.id: t,
    };

    // Si el evento proviene de un reordenamiento local (drag & drop) y todos
    // los IDs ya están resueltos en memoria, aplicar el nuevo orden sin refetch HTTP.
    final isPureReorder =
        skipHydration &&
        _pinnedTickets.length == pinnedIds.length &&
        pinnedIds.every(
          (id) => currentById.containsKey(id) || prevPinnedById.containsKey(id),
        );
    if (isPureReorder) {
      final reordered = <DeployTicket>[];
      for (final id in pinnedIds) {
        final ticket = currentById[id] ?? prevPinnedById[id];
        if (ticket != null) {
          reordered.add(ticket);
        }
      }
      if (mounted) {
        setState(() {
          _pinnedTickets = reordered;
          _syncSelectedTicketAfterListChange();
        });
      }
      return;
    }

    // 1) Mostrar inmediatamente desde _items, estado previo o snapshot en caché.
    final now = DateTime.now();
    final immediate = <DeployTicket>[];
    final missingIds = <String>[];
    for (final id in pinnedIds) {
      final fromFiltered = currentById[id];
      if (fromFiltered != null) {
        immediate.add(fromFiltered);
        _sessionTicketCacheById[id] = fromFiltered;
        unawaited(PinnedItemsService.updateTicketSnapshot(fromFiltered));
      } else {
        final fallback =
            prevPinnedById[id] ??
            _sessionTicketCacheById[id] ??
            PinnedItemsService.getTicketSnapshot(id);
        if (fallback != null) {
          immediate.add(fallback);
        }
        final hydratedAt = _pinnedHydratedAt[id];
        final isFresh =
            hydratedAt != null &&
            now.difference(hydratedAt) < _pinnedHydrationTtl &&
            fallback != null;
        if (!isFresh) {
          missingIds.add(id);
        }
      }
    }

    if (mounted) {
      setState(() {
        _pinnedTickets = immediate;
        _syncSelectedTicketAfterListChange();
      });
    }

    if (missingIds.isEmpty) return;

    // 2) Hidratar en paralelo por ID solo los anclados sin hidratación reciente.
    final fetchedById = <String, DeployTicket>{};
    await Future.wait(
      missingIds.map((id) async {
        try {
          final fresh = await DeployTicketService.instance.getById(id);
          fetchedById[id] = fresh;
          _pinnedHydratedAt[id] = DateTime.now();
          _sessionTicketCacheById[id] = fresh;
          unawaited(PinnedItemsService.updateTicketSnapshot(fresh));
        } catch (_) {
          // Si falla la carga individual, se conserva el snapshot cacheado.
        }
      }),
    );

    if (!mounted || epoch != _pinnedResolveEpoch) return;

    final refreshedIds = PinnedItemsService.pinnedTicketIds;
    final resolved = <DeployTicket>[];
    for (final id in refreshedIds) {
      final ticket =
          currentById[id] ??
          fetchedById[id] ??
          prevPinnedById[id] ??
          PinnedItemsService.getTicketSnapshot(id);
      if (ticket != null) {
        resolved.add(ticket);
      }
    }

    setState(() {
      _pinnedTickets = resolved;
      _syncSelectedTicketAfterListChange();
    });
    if (fetchedById.isNotEmpty) {
      unawaited(_refreshLastPublishCache(fetchedById.values.toList()));
    }
  }

  void _syncSelectedTicketAfterListChange() {
    final all = _allKnownTickets;
    if (_selectedTicket != null) {
      final match = all.where((t) => t.id == _selectedTicket!.id);
      _selectedTicket = match.isNotEmpty ? match.first : all.firstOrNull;
    } else if (_focusedWorkItemId != null) {
      final matchByWi = all
          .where((t) => _resolveWorkItemId(t) == _focusedWorkItemId)
          .firstOrNull;
      _selectedTicket = matchByWi ?? all.firstOrNull;
    } else {
      _selectedTicket = all.firstOrNull;
    }
  }

  Future<void> _verifyAndLoadDevOpsSilently() async {
    final creds = await AzureDevOpsAuthService.instance.loadCredentials();
    if (creds == null || !creds.isConfigured) return;
    try {
      await AzureDevOpsService.instance.getAuthStatus(updateSharedState: true);
    } catch (_) {
      // El servicio ya actualiza needsRenewal si la credencial fue rechazada.
      return;
    }
    if (!mounted) return;
    // Paralelizar proyectos, tipos y consolidación DevOps en lugar de encadenar secuencialmente
    final metadataFuture =
        Future.wait([
          _loadAvailableDevOpsProjects(),
          _loadAvailableDevOpsTypes(),
        ]).then((_) {
          if (mounted) unawaited(_loadAvailableDevOpsStates());
        });
    if (!_hasDevOpsStateFilter) {
      await Future.wait([
        metadataFuture,
        _fetchDevOpsConsolidation(silent: true),
      ]);
    } else {
      await metadataFuture;
    }
  }

  bool get _isAllDevOpsProjectsSelected =>
      DevOpsProjectMultiSelector.isAllSelected(_selectedDevOpsProjects);

  String get _devOpsProjectsQueryParam =>
      _isAllDevOpsProjectsSelected ? '*' : _selectedDevOpsProjects.join(',');

  bool get _isSingleDefaultSirWeb =>
      !_isAllDevOpsProjectsSelected &&
      _selectedDevOpsProjects.length == 1 &&
      _selectedDevOpsProjects.first.trim().toLowerCase() == 'sirweb';

  List<String> _normalizeDevOpsProjects(List<String> raw) {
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
    return out.isEmpty
        ? const [DevOpsProjectMultiSelector.allProjectsToken]
        : out;
  }

  List<String> _resolveMetadataProjectsFor(List<String> selected) {
    if (DevOpsProjectMultiSelector.isAllSelected(selected)) {
      final avail = _availableDevOpsProjects
          .map((e) => e.name.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      return avail.isNotEmpty ? avail : const ['SirWeb'];
    }
    return selected;
  }

  Future<void> _loadAvailableDevOpsProjects() async {
    if (mounted) {
      setState(() => _loadingDevOpsProjects = true);
    }
    try {
      final projects = await AzureDevOpsService.instance.getProjects();
      if (!mounted) return;
      final hadEmptyCatalog = _availableDevOpsProjects.isEmpty;
      setState(() {
        if (projects.isNotEmpty) {
          _availableDevOpsProjects = projects;
        }
        _loadingDevOpsProjects = false;
      });
      if (hadEmptyCatalog &&
          _availableDevOpsProjects.isNotEmpty &&
          _isAllDevOpsProjectsSelected) {
        final epoch = _devOpsProjectEpoch;
        await _loadAvailableDevOpsTypes(epoch: epoch);
        if (!mounted || epoch != _devOpsProjectEpoch) return;
        await _loadAvailableDevOpsStates(epoch: epoch);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingDevOpsProjects = false);
      }
    }
  }

  Future<void> _loadAvailableDevOpsTypes({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _devOpsProjectEpoch;
    final targetProjects = _resolveMetadataProjectsFor(_selectedDevOpsProjects);
    if (mounted) {
      setState(() => _loadingDevOpsTypes = true);
    }
    try {
      final types = await AzureDevOpsService.instance
          .getWorkItemTypesForProjects(
            targetProjects,
            forceRefresh: forceRefresh,
          );
      if (!mounted || targetEpoch != _devOpsProjectEpoch) return;
      setState(() {
        _availableDevOpsWorkItemTypes = types;
        _loadingDevOpsTypes = false;
      });
    } catch (_) {
      if (!mounted || targetEpoch != _devOpsProjectEpoch) return;
      setState(() {
        _availableDevOpsWorkItemTypes = const [];
        _loadingDevOpsTypes = false;
      });
    }
  }

  Future<void> _loadAvailableDevOpsStates({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _devOpsProjectEpoch;
    final targetProjects = _resolveMetadataProjectsFor(_selectedDevOpsProjects);
    final selectedTypes = _parseEstadoTokens(_devOpsWorkItemTypesCtrl.text);
    final embeddedStates = AzureDevOpsService.extractStatesFromWorkItemTypes(
      _availableDevOpsWorkItemTypes,
      selectedWorkItemTypes: selectedTypes,
    );
    if (embeddedStates.isNotEmpty) {
      if (mounted && targetEpoch == _devOpsProjectEpoch) {
        setState(() {
          _availableDevOpsStates = embeddedStates;
          _loadingDevOpsStates = false;
        });
      }
      return;
    }

    if (mounted && targetEpoch == _devOpsProjectEpoch) {
      setState(() => _loadingDevOpsStates = true);
    }
    try {
      final states = await AzureDevOpsService.instance
          .getWorkItemStatesForProjects(
            targetProjects,
            workItemTypes: _devOpsWorkItemTypesCtrl.text.trim().isEmpty
                ? null
                : _devOpsWorkItemTypesCtrl.text.trim(),
            forceRefresh: forceRefresh,
          );
      if (!mounted || targetEpoch != _devOpsProjectEpoch) return;
      setState(() {
        _availableDevOpsStates = states;
        _loadingDevOpsStates = false;
      });
    } catch (_) {
      if (!mounted || targetEpoch != _devOpsProjectEpoch) return;
      setState(() {
        _availableDevOpsStates = const [];
        _loadingDevOpsStates = false;
      });
    }
  }

  Future<void> _onDevOpsProjectsChanged(List<String> projects) async {
    final normalized = _normalizeDevOpsProjects(projects);
    final currentKey = _projectsStorageKey(_selectedDevOpsProjects);
    final targetKey = _projectsStorageKey(normalized);
    if (targetKey == currentKey) {
      return;
    }
    _filtersByProject[currentKey] = _buildCurrentProjectFiltersMap();
    final savedForTarget = _filtersByProject[targetKey];
    final epoch = ++_devOpsProjectEpoch;
    setState(() {
      _selectedDevOpsProjects = normalized;
      if (savedForTarget != null) {
        _applyProjectFiltersMap(savedForTarget);
      } else {
        _applyDefaultProjectFilters();
      }
      _availableDevOpsWorkItemTypes = const [];
      _availableDevOpsStates = const [];
      _consolidatedByTicketId = {};
      _loadingDevOpsTypes = true;
      _loadingDevOpsStates = true;
    });
    unawaited(_saveFilters());
    await _loadAvailableDevOpsTypes(forceRefresh: true, epoch: epoch);
    if (!mounted || epoch != _devOpsProjectEpoch) return;
    await _loadAvailableDevOpsStates(forceRefresh: true, epoch: epoch);
    if (!mounted || epoch != _devOpsProjectEpoch) return;
    _fetchTickets(resetPage: true);
  }

  Future<void> _onDevOpsWorkItemTypesChanged(List<String> types) async {
    final epoch = _devOpsProjectEpoch;
    setState(() {
      _devOpsWorkItemTypesCtrl.text = types.join(', ');
    });
    unawaited(_saveFilters());
    await _loadAvailableDevOpsStates(epoch: epoch);
    if (!mounted || epoch != _devOpsProjectEpoch) return;

    if (_availableDevOpsStates.isNotEmpty) {
      final validLower = {
        for (final s in _availableDevOpsStates) s.name.trim().toLowerCase(),
      };
      final currentStates = _parseEstadoTokens(_devOpsEstadosCtrl.text);
      final pruned = currentStates
          .where((s) => validLower.contains(s.trim().toLowerCase()))
          .toList();
      if (pruned.length != currentStates.length) {
        setState(() {
          _devOpsEstadosCtrl.text = pruned.join(', ');
        });
        unawaited(_saveFilters());
      }
    }
    _fetchTickets(resetPage: true);
  }

  Future<void> _fetchDevOpsConsolidation({
    bool silent = true,
    bool forceRefresh = false,
  }) async {
    final creds = await AzureDevOpsAuthService.instance.loadCredentials();
    if (creds == null || !creds.isConfigured) return;
    if (_loadingDevOps) return;

    final estadosFilter = _devOpsEstadosCtrl.text.trim();
    final workItemTypesFilter = _devOpsWorkItemTypesCtrl.text.trim();
    final requestKey = [
      _devOpsProjectsQueryParam,
      _tipoSolicitudCtrl.text.trim(),
      _selectedDbd ?? '',
      _fechaDesdeParam ?? '',
      _fechaHastaApiParam ?? '',
      estadosFilter,
      workItemTypesFilter,
      _hasDevOpsStateFilter ? '$_pageSize:$_page' : '100:1',
    ].join('|');

    final lastAt = _lastDevOpsConsolidationAt;
    if (!forceRefresh &&
        lastAt != null &&
        _lastDevOpsConsolidationKey == requestKey &&
        DateTime.now().difference(lastAt) < _devOpsConsolidationTtl) {
      return;
    }

    if (!silent && mounted) {
      setState(() => _loadingDevOps = true);
    } else {
      _loadingDevOps = true;
    }

    try {
      final res = await AzureDevOpsService.instance.getPasesRegistrados(
        projects: _devOpsProjectsQueryParam,
        tipoSolicitud: _tipoSolicitudCtrl.text,
        databaseDestino: _selectedDbd,
        fechaDesde: _fechaDesdeParam,
        fechaHasta: _fechaHastaApiParam,
        estados: estadosFilter.isEmpty ? null : estadosFilter,
        workItemTypes: workItemTypesFilter.isEmpty ? null : workItemTypesFilter,
        top: _hasDevOpsStateFilter ? _pageSize : 100,
        pagina: _hasDevOpsStateFilter ? _page : 1,
      );
      if (!mounted) return;
      final map = <String, TicketPaseConsolidado>{};
      for (final item in res.items) {
        if (item.ticketDespliegueId.isNotEmpty) {
          map[item.ticketDespliegueId] = item;
        }
      }
      _lastDevOpsConsolidationAt = DateTime.now();
      _lastDevOpsConsolidationKey = requestKey;
      setState(() {
        _consolidatedSummary = res;
        _consolidatedByTicketId = map;
        _loadingDevOps = false;
        if (_focusedWorkItemId != null && _selectedTicket == null) {
          final linked = res.items
              .where((i) => i.workItemId == _focusedWorkItemId)
              .firstOrNull;
          if (linked != null) {
            final matchLocal = _items
                .where((t) => t.id == linked.ticketDespliegueId)
                .firstOrNull;
            if (matchLocal != null) {
              _selectedTicket = matchLocal;
            }
          }
        }
      });
      unawaited(_prefetchWorkItemTypeMetadata(map.values));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      setState(() => _loadingDevOps = false);
      if (!silent) {
        AppToast.error(e.message);
        if (e.isAuthError) {
          final renewed = await AzureDevOpsAuthDialog.show(
            context,
            renewalReason: e.message,
          );
          if (renewed && mounted) {
            unawaited(_fetchDevOpsConsolidation(silent: false));
          }
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingDevOps = false);
      if (!silent) {
        AppToast.error(e.toString().replaceFirst('Exception: ', ''));
      }
    }
  }

  TicketPaseConsolidado? _consolidatedFor(DeployTicket? ticket) {
    if (ticket == null) return null;
    if (ticket.id.isNotEmpty) {
      final byId = _consolidatedByTicketId[ticket.id];
      if (byId != null) return byId;
    }
    final numClean = ticket.numeroSolicitud.trim();
    if (numClean.isEmpty) return null;
    for (final item in _consolidatedByTicketId.values) {
      if (item.numeroSolicitud.trim() == numClean) return item;
    }
    return null;
  }

  int? _resolveWorkItemId(DeployTicket? ticket) {
    if (ticket == null) return null;
    final consolidated = _consolidatedFor(ticket);
    if (consolidated?.workItemId != null) {
      return consolidated!.workItemId;
    }
    return extractAzureDevOpsWorkItemId(url: ticket.url);
  }

  void _openWorkItemCopilot(int workItemId, {DeployTicket? ticket}) {
    final wi = ticket != null ? _consolidatedFor(ticket)?.workItem : null;
    final initialTitle = wi?.title.trim().isNotEmpty == true
        ? wi!.title
        : (ticket?.numeroSolicitud.trim().isNotEmpty == true
              ? ticket!.numeroSolicitud
              : null);
    WorkItemCopilotDialog.showForWorkItemId(
      context,
      workItemId: workItemId,
      initialTitle: initialTitle,
      initialWorkItemType: wi?.workItemType,
      ticketDespliegueId: ticket != null && ticket.id.isNotEmpty
          ? ticket.id
          : null,
    );
  }

  /// Precarga los metadatos de cada `workItemType` distinto (1 solicitud por tipo)
  /// para saber cuáles tipos disponen de caja de comentarios de Certificación.
  Future<void> _prefetchWorkItemTypeMetadata(
    Iterable<TicketPaseConsolidado> consolidatedItems,
  ) async {
    final samples = <String, int>{};
    for (final item in consolidatedItems) {
      final wi = item.workItem;
      final wiId = wi?.id ?? item.workItemId;
      final type = wi?.workItemType.trim() ?? '';
      if (wiId != null && wiId > 0 && type.isNotEmpty) {
        samples.putIfAbsent(type, () => wiId);
      }
    }
    if (samples.isEmpty) return;
    final updated = await AzureDevOpsService.instance.prefetchMetadataForTypes(
      samples,
    );
    if (updated && mounted) {
      setState(() {});
    }
  }

  bool _hasCertificationCommentBox(DeployTicket? ticket) {
    if (ticket == null) return false;
    final wiType = _consolidatedFor(ticket)?.workItem?.workItemType;
    final meta = AzureDevOpsService.instance.getCachedMetadataForType(wiType);
    return meta?.hasCertificationCommentBox ?? false;
  }

  void _handleQuickWorkItemMutated(int workItemId, {bool refreshList = true}) {
    if (!mounted) return;
    setState(() {
      if (_resolveWorkItemId(_selectedTicket) == workItemId ||
          _focusedWorkItemId == workItemId) {
        _devOpsInspectorRefreshTick++;
      }
    });
    if (refreshList) {
      unawaited(_fetchDevOpsConsolidation(silent: true));
    }
  }

  Future<void> _openQuickStateChangeDialog(DeployTicket ticket) async {
    final wiId = _resolveWorkItemId(ticket);
    if (wiId == null) return;
    await _openQuickStateChangeForWorkItem(wiId, ticket: ticket);
  }

  String? _resolveWorkItemProject(AzureDevOpsWorkItemSummary? wi) {
    if (wi == null) return null;
    final direct = wi.project?.trim() ?? '';
    if (direct.isNotEmpty) return direct;
    final areaRoot = wi.areaPath?.split('\\').first.trim() ?? '';
    return areaRoot.isNotEmpty ? areaRoot : null;
  }

  List<String> _observedDevOpsStatesForProject(String? project) {
    final cleanProject = (project ?? '').trim().toLowerCase();
    if (cleanProject.isEmpty) return _observedDevOpsStates;
    return _consolidatedByTicketId.values
        .map((e) => e.workItem)
        .whereType<AzureDevOpsWorkItemSummary>()
        .where(
          (wi) =>
              (_resolveWorkItemProject(wi) ?? '').toLowerCase() == cleanProject,
        )
        .map((wi) => wi.state.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
  }

  Future<void> _openQuickStateChangeForWorkItem(
    int workItemId, {
    DeployTicket? ticket,
  }) async {
    final wi = ticket != null ? _consolidatedFor(ticket)?.workItem : null;
    final wiProject = _resolveWorkItemProject(wi);
    await showAzureDevOpsStateChangeDialog(
      context,
      workItemId: workItemId,
      project: wiProject,
      ticketDespliegueId: ticket != null && ticket.id.isNotEmpty
          ? ticket.id
          : null,
      initialState: wi?.state,
      workItemTitle: wi?.title,
      workItemType: wi?.workItemType,
      knownStates: _observedDevOpsStatesForProject(wiProject),
      onMutated: () => _handleQuickWorkItemMutated(workItemId),
    );
  }

  Future<void> _openQuickCertificationDialog(DeployTicket ticket) async {
    final wiId = _resolveWorkItemId(ticket);
    if (wiId == null) return;
    await _openQuickCertificationForWorkItem(wiId, ticket: ticket);
  }

  Future<void> _openQuickCertificationForWorkItem(
    int workItemId, {
    DeployTicket? ticket,
  }) async {
    final wi = ticket != null ? _consolidatedFor(ticket)?.workItem : null;
    await showAzureDevOpsCertificationDialog(
      context,
      workItemId: workItemId,
      ticketDespliegueId: ticket != null && ticket.id.isNotEmpty
          ? ticket.id
          : null,
      workItemTitle: wi?.title,
      workItemType: wi?.workItemType,
      onMutated: () => _handleQuickWorkItemMutated(workItemId),
    );
  }

  Future<void> _openQuickCommentsDialog(
    DeployTicket ticket, {
    int initialTabIndex = 0,
  }) async {
    final wiId = _resolveWorkItemId(ticket);
    if (wiId == null) return;
    await _openQuickCommentsForWorkItem(
      wiId,
      ticket: ticket,
      initialTabIndex: initialTabIndex,
    );
  }

  Future<void> _openQuickCommentsForWorkItem(
    int workItemId, {
    DeployTicket? ticket,
    int initialTabIndex = 0,
  }) async {
    final wi = ticket != null ? _consolidatedFor(ticket)?.workItem : null;
    await showAzureDevOpsCommentsDialog(
      context,
      workItemId: workItemId,
      ticketDespliegueId: ticket != null && ticket.id.isNotEmpty
          ? ticket.id
          : null,
      workItemTitle: wi?.title,
      workItemType: wi?.workItemType,
      initialTabIndex: initialTabIndex,
      onMutated: () =>
          _handleQuickWorkItemMutated(workItemId, refreshList: false),
    );
  }

  List<String> get _observedDevOpsStates {
    return _consolidatedByTicketId.values
        .map((e) => e.workItem?.state ?? '')
        .where((s) => s.trim().isNotEmpty)
        .toSet()
        .toList();
  }

  List<String> get _observedDevOpsWorkItemTypes {
    return _consolidatedByTicketId.values
        .map((e) => e.workItem?.workItemType ?? '')
        .where((t) => t.trim().isNotEmpty)
        .toSet()
        .toList();
  }

  Future<void> _syncTicketWithDevOps(DeployTicket ticket) async {
    if (ticket.id.isEmpty) return;
    setState(() => _syncingTicketId = ticket.id);
    try {
      final updated = await AzureDevOpsService.instance.sincronizarTicket(
        ticket.id,
      );
      if (!mounted) return;
      setState(() {
        _consolidatedByTicketId = {
          ..._consolidatedByTicketId,
          updated.ticketDespliegueId: updated,
        };
        if (_selectedTicket?.id == updated.ticketDespliegueId) {
          _focusedWorkItemId = updated.workItemId;
        }
      });
      AppToast.success(
        'Ficha #${updated.numeroSolicitud} sincronizada (${updated.estadoVinculo}).',
      );
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      AppToast.error(e.message);
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          unawaited(_syncTicketWithDevOps(ticket));
        }
      }
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _syncingTicketId = null);
    }
  }

  Future<void> _openAzureDevOpsAuthDialog() async {
    final ok = await AzureDevOpsAuthDialog.show(context);
    if (ok && mounted) {
      unawaited(_fetchDevOpsConsolidation(silent: false));
    }
  }

  Future<void> _refreshGitConfigCache() async {
    await GitRepositoryConfigService().getConfig();
    if (mounted) {
      setState(() {});
    }
  }

  Future<void> _openGitRepositoryConfig() async {
    await GitRepositoryConfigDialog.show(
      context,
      onConfigChanged: () {
        _refreshGitConfigCache();
      },
    );
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedView = prefs.getString(_prefKeyViewMode);
      final savedCompact = prefs.getBool(_prefKeyCompactRows);
      final savedGroupBy = prefs.getString(_prefKeyGroupBy);
      final savedCollapsed = prefs.getStringList(_prefKeyCollapsedGroups);
      final savedWidth = prefs.getDouble(_prefKeyInspectorWidth);
      final savedFiltersRaw = prefs.getString(_prefKeyFilters);

      if (!mounted) return;
      setState(() {
        if (savedView != null) {
          _viewMode = DeployTicketViewMode.values.firstWhere(
            (v) => v.name == savedView,
            orElse: () => DeployTicketViewMode.list,
          );
        }
        if (savedCompact != null) {
          _compactRows = savedCompact;
        }
        if (savedGroupBy != null) {
          _groupBy = DeployTicketGroupBy.values.firstWhere(
            (g) => g.name == savedGroupBy,
            orElse: () => DeployTicketGroupBy.none,
          );
        }
        if (savedCollapsed != null) {
          _collapsedGroups
            ..clear()
            ..addAll(savedCollapsed);
        }
        if (savedWidth != null) {
          _inspectorWidth = savedWidth.clamp(
            _minInspectorWidth,
            _maxInspectorWidth,
          );
        }
        if (savedFiltersRaw != null && savedFiltersRaw.trim().isNotEmpty) {
          _restoreFiltersFromJson(savedFiltersRaw);
        }
      });
    } catch (_) {}
  }

  String _projectsStorageKey(List<String> projects) {
    final normalized = _normalizeDevOpsProjects(projects);
    if (DevOpsProjectMultiSelector.isAllSelected(normalized)) {
      return DevOpsProjectMultiSelector.allProjectsToken;
    }
    final keys = normalized.map((p) => p.trim().toLowerCase()).toList()..sort();
    return keys.join(',');
  }

  String _projectStorageKeyFromRaw(String rawKey) {
    final tokens = rawKey
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return 'sirweb';
    return _projectsStorageKey(tokens);
  }

  Map<String, dynamic> _buildCurrentProjectFiltersMap() {
    return <String, dynamic>{
      'search': _searchCtrl.text,
      'autoriza': _autorizaCtrl.text,
      'tipoSolicitud': _tipoSolicitudCtrl.text,
      'usuarioCrea': _usuarioCreaCtrl.text,
      'selectedDb': _selectedDb,
      'selectedDbd': _selectedDbd,
      'devOpsEstados': _devOpsEstadosCtrl.text,
      'devOpsWorkItemTypes': _devOpsWorkItemTypesCtrl.text,
      'fechaDesde': _fechaDesdeParam,
      'fechaHasta': _fechaHastaParam,
      'datePreset': _datePreset,
    };
  }

  void _applyDefaultProjectFilters() {
    _searchCtrl.clear();
    _autorizaCtrl.clear();
    _tipoSolicitudCtrl.clear();
    _usuarioCreaCtrl.text = _resolveDefaultUser();
    _selectedDb = null;
    _selectedDbd = null;
    _devOpsEstadosCtrl.clear();
    _devOpsWorkItemTypesCtrl.clear();
    final range = _defaultThreeMonthsRange();
    _fechaDesde = range.desde;
    _fechaHasta = range.hasta;
    _datePreset = '3m';
  }

  void _applyProjectFiltersMap(Map<String, dynamic> decoded) {
    _searchCtrl.text = (decoded['search'] as String?) ?? '';
    _autorizaCtrl.text = (decoded['autoriza'] as String?) ?? '';
    _tipoSolicitudCtrl.text = (decoded['tipoSolicitud'] as String?) ?? '';
    if (decoded.containsKey('usuarioCrea')) {
      _usuarioCreaCtrl.text = (decoded['usuarioCrea'] as String?) ?? '';
    } else {
      _usuarioCreaCtrl.text = _resolveDefaultUser();
    }
    final db = (decoded['selectedDb'] as String?)?.trim();
    final dbd = (decoded['selectedDbd'] as String?)?.trim();
    _selectedDb = (db != null && db.isNotEmpty) ? db : null;
    _selectedDbd = (dbd != null && dbd.isNotEmpty) ? dbd : null;
    _devOpsEstadosCtrl.text = (decoded['devOpsEstados'] as String?) ?? '';
    _devOpsWorkItemTypesCtrl.text =
        (decoded['devOpsWorkItemTypes'] as String?) ?? '';
    final savedPreset = decoded['datePreset'] as String?;
    if (savedPreset == '3m') {
      _datePreset = '3m';
      final range = _defaultThreeMonthsRange();
      _fechaDesde = range.desde;
      _fechaHasta = range.hasta;
    } else if (savedPreset == '30d') {
      _datePreset = '30d';
      final today = _dateOnly(DateTime.now());
      _fechaDesde = today.subtract(const Duration(days: 30));
      _fechaHasta = today;
    } else if (savedPreset == 'all') {
      _datePreset = 'all';
      _fechaDesde = null;
      _fechaHasta = null;
    } else if (decoded.containsKey('fechaDesde') ||
        decoded.containsKey('fechaHasta')) {
      _fechaDesde = _parseIsoDate(decoded['fechaDesde'] as String?);
      _fechaHasta = _parseIsoDate(decoded['fechaHasta'] as String?);
      if (_fechaDesde != null &&
          _fechaHasta != null &&
          _fechaDesde!.isAfter(_fechaHasta!)) {
        _fechaHasta = _fechaDesde;
      }
      _datePreset = _inferDatePreset(_fechaDesde, _fechaHasta);
    } else {
      _datePreset = '3m';
      final range = _defaultThreeMonthsRange();
      _fechaDesde = range.desde;
      _fechaHasta = range.hasta;
    }
  }

  void _restoreFiltersFromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      final savedProjectsList = decoded['devOpsProjects'];
      if (savedProjectsList is List) {
        final parsed = savedProjectsList
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList();
        if (parsed.isNotEmpty) {
          _selectedDevOpsProjects = _normalizeDevOpsProjects(parsed);
        }
      } else {
        final savedProject = (decoded['devOpsProject'] as String?)?.trim();
        if (savedProject != null && savedProject.isNotEmpty) {
          final parsed = savedProject
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          if (parsed.isNotEmpty) {
            _selectedDevOpsProjects = _normalizeDevOpsProjects(parsed);
          }
        }
      }
      _filtersByProject.clear();
      final rawByProject = decoded['byProject'];
      if (rawByProject is Map) {
        for (final entry in rawByProject.entries) {
          final key = _projectStorageKeyFromRaw(entry.key.toString());
          if (entry.value is Map) {
            _filtersByProject[key] = Map<String, dynamic>.from(
              entry.value as Map,
            );
          }
        }
      }
      final activeKey = _projectsStorageKey(_selectedDevOpsProjects);
      final activeMap = _filtersByProject[activeKey];
      if (activeMap != null) {
        _applyProjectFiltersMap(activeMap);
      } else {
        _applyProjectFiltersMap(decoded);
        _filtersByProject[activeKey] = _buildCurrentProjectFiltersMap();
      }
    } catch (_) {}
  }

  String _inferDatePreset(DateTime? desde, DateTime? hasta) {
    if (desde == null && hasta == null) return 'all';
    if (desde != null && hasta != null) {
      final threeMonthsBeforeHasta = DateTime(
        hasta.year,
        hasta.month - 3,
        hasta.day,
      );
      if (_isSameDay(desde, threeMonthsBeforeHasta)) return '3m';
      if (_isSameDay(desde, hasta.subtract(const Duration(days: 30)))) {
        return '30d';
      }
    }
    return 'custom';
  }

  void _syncRelativeDateRangeToToday() {
    final today = _dateOnly(DateTime.now());
    if (_datePreset == '3m') {
      _fechaDesde = DateTime(today.year, today.month - 3, today.day);
      _fechaHasta = today;
    } else if (_datePreset == '30d') {
      _fechaDesde = today.subtract(const Duration(days: 30));
      _fechaHasta = today;
    }
  }

  Future<void> _saveFilters() async {
    try {
      final currentSnapshot = _buildCurrentProjectFiltersMap();
      _filtersByProject[_projectsStorageKey(_selectedDevOpsProjects)] =
          currentSnapshot;
      final payload = <String, dynamic>{
        ...currentSnapshot,
        'devOpsProjects': _selectedDevOpsProjects,
        'devOpsProject': _devOpsProjectsQueryParam,
        'byProject': _filtersByProject,
      };
      await _savePreference(_prefKeyFilters, jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> _savePreference(String key, dynamic value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (value is String) await prefs.setString(key, value);
      if (value is bool) await prefs.setBool(key, value);
      if (value is double) await prefs.setDouble(key, value);
      if (value is List<String>) await prefs.setStringList(key, value);
    } catch (_) {}
  }

  void _toggleCollapsedGroup(String collapseKey) {
    setState(() {
      if (_collapsedGroups.contains(collapseKey)) {
        _collapsedGroups.remove(collapseKey);
      } else {
        _collapsedGroups.add(collapseKey);
      }
    });
    unawaited(
      _savePreference(
        _prefKeyCollapsedGroups,
        _collapsedGroups.toList()..sort(),
      ),
    );
  }

  @override
  void dispose() {
    PinnedItemsService.ticketIdsListenable.removeListener(
      _onPinnedTicketsChanged,
    );
    _hoveredTicketKeyNotifier.dispose();
    _filtersSidebarAnimCtrl.dispose();
    _inspectorAnimCtrl.dispose();
    _devOpsEventsSub?.cancel();
    FloatingWindowSlots.release(_slot);
    _searchCtrl.dispose();
    _autorizaCtrl.dispose();
    _tipoSolicitudCtrl.dispose();
    _usuarioCreaCtrl.dispose();
    _devOpsEstadosCtrl.dispose();
    _devOpsWorkItemTypesCtrl.dispose();
    _searchFocus.dispose();
    _tipoSolicitudFocus.dispose();
    _devOpsEstadosFocus.dispose();
    _devOpsWorkItemTypesFocus.dispose();
    _debounceTimer?.cancel();
    _singleTapInspectorTimer?.cancel();
    super.dispose();
  }

  void _toggleMaximized() {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_maximized) {
        _winW = _restoreW;
        _winH = _restoreH;
        _position = _restorePos;
        _maximized = false;
      } else {
        _restoreW = _winW ?? 1180;
        _restoreH = _winH ?? 760;
        _restorePos = _position;
        _position = Offset.zero;
        _maximized = true;
      }
    });
  }

  void _toggleMinimized() {
    setState(() {
      _anim = const Duration(milliseconds: 180);
      if (_minimized) {
        FloatingWindowSlots.release(_slot);
        _slot = null;
        _minimized = false;
      } else {
        _slot = FloatingWindowSlots.take();
        _minimized = true;
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });
  }

  void _close() {
    FloatingWindowSlots.release(_slot);
    _slot = null;
    widget.onClose();
  }

  void _clearFilters() {
    setState(() {
      _searchCtrl.clear();
      _autorizaCtrl.clear();
      _tipoSolicitudCtrl.clear();
      _devOpsWorkItemTypesCtrl.clear();
      _usuarioCreaCtrl.clear();
      _devOpsEstadosCtrl.clear();
      _selectedDb = null;
      _selectedDbd = null;
      _fechaDesde = null;
      _fechaHasta = null;
      _datePreset = 'all';
    });
    unawaited(_saveFilters());
    unawaited(_loadAvailableDevOpsStates());
    _fetchTickets(resetPage: true);
  }

  void _handleManualRefresh() {
    if (_loading) return;
    _pinnedHydratedAt.clear();
    setState(() {
      _syncRelativeDateRangeToToday();
    });
    _fetchTickets(resetPage: true);
  }

  DeployTicket _deployTicketFromConsolidado(TicketPaseConsolidado item) {
    return DeployTicket(
      id: item.ticketDespliegueId,
      version: item.version,
      tipoSolicitud: item.tipoSolicitud,
      numeroSolicitud: item.numeroSolicitud,
      autoriza: item.autoriza,
      usuarioCrea: item.usuarioCrea,
      database: item.database,
      databaseDestino: item.databaseDestino,
      url: item.url ?? item.workItem?.webUrl,
    );
  }

  Future<void> _fetchTickets({bool resetPage = false}) async {
    if (!mounted) return;
    if (_fechaDesde != null &&
        _fechaHasta != null &&
        _fechaDesde!.isAfter(_fechaHasta!)) {
      AppToast.warning(
        'La fecha "Desde" no puede ser mayor que la fecha "Hasta".',
      );
      return;
    }

    if (resetPage) {
      _page = 1;
      unawaited(_saveFilters());
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final queryText = _searchCtrl.text.trim();
      final autorizaText = _autorizaCtrl.text.trim();
      final tipoSolText = _tipoSolicitudCtrl.text.trim();
      final usuarioCreaText = _usuarioCreaCtrl.text.trim();
      final estadosFilter = _devOpsEstadosCtrl.text.trim();
      final workItemTypesFilter = _devOpsWorkItemTypesCtrl.text.trim();

      if (_hasDevOpsStateFilter) {
        final enrichTop = _pageSize * 3 < 60 ? 60 : _pageSize * 3;

        // Ejecutar consulta consolidada DevOps y enriquecimiento local en paralelo (~1 RTT en vez de 2)
        final devOpsFuture = AzureDevOpsService.instance.getPasesRegistrados(
          projects: _devOpsProjectsQueryParam,
          tipoSolicitud: tipoSolText.isEmpty ? null : tipoSolText,
          databaseDestino: _selectedDbd,
          estados: estadosFilter.isEmpty ? null : estadosFilter,
          workItemTypes: workItemTypesFilter.isEmpty
              ? null
              : workItemTypesFilter,
          fechaDesde: _fechaDesdeParam,
          fechaHasta: _fechaHastaApiParam,
          top: _pageSize,
          pagina: _page,
        );
        final localFuture = DeployTicketService.instance
            .search(
              numeroSolicitud: queryText.isEmpty ? null : queryText,
              autoriza: autorizaText.isEmpty ? null : autorizaText,
              tipoSolicitud: tipoSolText.isEmpty ? null : tipoSolText,
              usuarioCrea: usuarioCreaText.isEmpty ? null : usuarioCreaText,
              database: _selectedDb,
              databaseDestino: _selectedDbd,
              fechaDesde: _fechaDesdeParam,
              fechaHasta: _fechaHastaApiParam,
              top: enrichTop,
              pagina: 1,
            )
            .then<DeployTicketPage?>((v) => v)
            .catchError((_) => null);

        final res = await devOpsFuture;
        final localRes = await localFuture;

        final consolidatedMap = <String, TicketPaseConsolidado>{};
        for (final item in res.items) {
          if (item.ticketDespliegueId.isNotEmpty) {
            consolidatedMap[item.ticketDespliegueId] = item;
          }
        }

        // Enriquecer con las fichas locales completas disponibles + caché de sesión
        final localById = <String, DeployTicket>{..._sessionTicketCacheById};
        if (localRes != null) {
          for (final local in localRes.items) {
            if (local.id.isNotEmpty) {
              localById[local.id] = local;
              _sessionTicketCacheById[local.id] = local;
            }
          }
        }

        var mergedItems = res.items
            .map(
              (c) =>
                  localById[c.ticketDespliegueId] ??
                  _deployTicketFromConsolidado(c),
            )
            .toList();

        // Aplicar filtros locales adicionales que el endpoint consolidado no recibe
        if (queryText.isNotEmpty) {
          final q = queryText.toLowerCase();
          mergedItems = mergedItems
              .where(
                (t) =>
                    t.numeroSolicitud.toLowerCase().contains(q) ||
                    (t.url?.toLowerCase().contains(q) ?? false) ||
                    (_consolidatedByTicketId[t.id]?.workItem?.title
                            .toLowerCase()
                            .contains(q) ??
                        consolidatedMap[t.id]?.workItem?.title
                            .toLowerCase()
                            .contains(q) ??
                        false),
              )
              .toList();
        }
        if (autorizaText.isNotEmpty) {
          final a = autorizaText.toLowerCase();
          mergedItems = mergedItems
              .where((t) => t.autoriza.toLowerCase().contains(a))
              .toList();
        }
        if (usuarioCreaText.isNotEmpty) {
          final u = usuarioCreaText.toLowerCase();
          mergedItems = mergedItems
              .where((t) => t.usuarioCrea.toLowerCase().contains(u))
              .toList();
        }
        if (_selectedDb != null) {
          final db = _selectedDb!.toUpperCase();
          mergedItems = mergedItems
              .where((t) => (t.database ?? '').toUpperCase() == db)
              .toList();
        }

        if (!mounted) return;
        setState(() {
          _consolidatedSummary = res;
          _consolidatedByTicketId = consolidatedMap;
          _items = mergedItems;
          _filteredTicketIds = {
            for (final t in mergedItems)
              if (t.id.isNotEmpty) t.id,
          };
          _page = res.pagina;
          _hasMore = res.tieneSiguiente;
          _hasPrev = res.tienePrevio;
          _loading = false;
          _loadingDevOps = false;
          _lastUpdatedAt = DateTime.now();

          _syncSelectedTicketAfterListChange();
          unawaited(_refreshLastPublishCache(mergedItems));
        });
        unawaited(_resolvePinnedTickets());
        unawaited(_prefetchWorkItemTypeMetadata(consolidatedMap.values));
        return;
      }

      final result = await DeployTicketService.instance.search(
        numeroSolicitud: queryText.isEmpty ? null : queryText,
        autoriza: autorizaText.isEmpty ? null : autorizaText,
        tipoSolicitud: tipoSolText.isEmpty ? null : tipoSolText,
        usuarioCrea: usuarioCreaText.isEmpty ? null : usuarioCreaText,
        database: _selectedDb,
        databaseDestino: _selectedDbd,
        fechaDesde: _fechaDesdeParam,
        fechaHasta: _fechaHastaApiParam,
        top: _pageSize,
        pagina: _page,
      );

      for (final t in result.items) {
        if (t.id.isNotEmpty) _sessionTicketCacheById[t.id] = t;
      }

      if (!mounted) return;
      setState(() {
        _items = result.items;
        _filteredTicketIds = {
          for (final t in result.items)
            if (t.id.isNotEmpty) t.id,
        };
        _page = result.pagina;
        _hasMore = result.tieneSiguiente;
        _hasPrev = result.tienePrevio;
        _loading = false;
        _lastUpdatedAt = DateTime.now();

        _syncSelectedTicketAfterListChange();
      });
      unawaited(_resolvePinnedTickets());
      unawaited(_fetchDevOpsConsolidation(silent: true));
      unawaited(_refreshLastPublishCache(result.items));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingDevOps = false;
        _error = e.message;
      });
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          unawaited(_fetchTickets(resetPage: resetPage));
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  void _onFilterChanged() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 350), () {
      _fetchTickets(resetPage: true);
    });
  }

  void _openCreateDialog() {
    showDeployTicketEditorWindow(
      context,
      onSaved: (_) => _fetchTickets(resetPage: true),
    );
  }

  void _openEditDialog(DeployTicket ticket) {
    showDeployTicketEditorWindow(
      context,
      initialTicket: ticket,
      onSaved: (_) => _fetchTickets(),
      onDeleted: () => _fetchTickets(),
    );
  }

  bool _canDeleteTicket(DeployTicket ticket) {
    final activeUser = _resolveDefaultUser().trim().toUpperCase();
    final creatorUser = ticket.usuarioCrea.trim().toUpperCase();
    if (activeUser.isEmpty || creatorUser.isEmpty) {
      return false;
    }
    return activeUser == creatorUser;
  }

  Future<void> _confirmDelete(DeployTicket ticket) async {
    final activeUser = _resolveDefaultUser().trim().toUpperCase();

    if (!_canDeleteTicket(ticket)) {
      await showFloatingDialog<void>(
        context,
        (ctx, close) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.shield_outlined, color: Colors.orangeAccent),
              SizedBox(width: 8),
              Text('Permiso Denegado'),
            ],
          ),
          content: Text(
            'Solo el usuario que creó este ticket puede eliminarlo.\n\n'
            '• Creado por: ${ticket.usuarioCrea.isNotEmpty ? ticket.usuarioCrea : "Desconocido"}\n'
            '• Usuario actual: ${activeUser.isNotEmpty ? activeUser : "Sin usuario"}\n\n'
            'Si requieres eliminar este pase, solicita al autor original que lo realice.',
          ),
          actions: [
            FilledButton(
              onPressed: () => close(),
              child: const Text('Entendido'),
            ),
          ],
        ),
      );
      return;
    }

    if (ticket.noteIds.isNotEmpty) {
      await showFloatingDialog<void>(
        context,
        (ctx, close) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.link_off_rounded, color: Colors.orangeAccent),
              SizedBox(width: 8),
              Text('Ticket con Notas Vinculadas'),
            ],
          ),
          content: Text(
            'El ticket ${ticket.numeroSolicitud} (${ticket.tipoSolicitud}) tiene '
            '${ticket.noteIds.length} nota(s) vinculada(s).\n\n'
            'Por restricciones de integridad, debes desasociar las notas antes de poder eliminar el ticket.',
          ),
          actions: [
            FilledButton(
              onPressed: () => close(),
              child: const Text('Entendido'),
            ),
          ],
        ),
      );
      return;
    }

    final confirmed = await showFloatingDialog<bool>(
      context,
      (ctx, close) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            SizedBox(width: 8),
            Text('Confirmar Eliminación'),
          ],
        ),
        content: Text(
          '¿Estás seguro de que deseas eliminar la ficha de pase '
          '${ticket.numeroSolicitud} (${ticket.tipoSolicitud})?\n\n'
          'Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => close(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => close(true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        await DeployTicketService.instance.delete(ticket.id);
        await PinnedItemsService.unpinTicket(ticket.id);
        AppToast.success(
          'Ticket ${ticket.numeroSolicitud} eliminado correctamente',
        );
        _fetchTickets();
      } catch (e) {
        AppToast.error('Error al eliminar ticket: $e');
      }
    }
  }

  bool _canPushTicket(DeployTicket ticket) {
    final cfgService = GitRepositoryConfigService();
    final hasRemote =
        (ticket.rutaRepositorio?.trim().isNotEmpty ?? false) ||
        cfgService.getConfigSync().rutaRepositorio.trim().isNotEmpty;
    final resolvedLocal = cfgService.resolveEffectiveLocalRepoPathSync(ticket);
    return hasRemote && resolvedLocal.isNotEmpty;
  }

  Future<void> _exportDeployProduction(DeployTicket ticket) async {
    await DeployTicketExportProgressDialog.show(context, ticket: ticket);
  }

  Future<void> _uploadTicketFilesToAzure(DeployTicket ticket) async {
    final wiId = _resolveWorkItemId(ticket);
    if (wiId == null) {
      AppToast.warning(
        'Este ticket no tiene una URL de Azure DevOps válida para subir archivos.',
      );
      return;
    }
    final wi = _consolidatedFor(ticket)?.workItem;
    await showAzureDevOpsUploadTicketFilesDialog(
      context,
      ticket: ticket,
      workItemId: wiId,
      workItemTitle: wi?.title,
      workItemType: wi?.workItemType,
      selectBeforeGenerate: true,
      refreshTicketBeforeGenerate: ticket.id.trim().isNotEmpty,
      onMutated: () => _handleQuickWorkItemMutated(wiId, refreshList: false),
    );
  }

  Future<void> _openTicketRootDirectory(DeployTicket ticket) async {
    var dirPath = await DeployTicketExporterService.getExportRootDir(
      ticket: ticket,
      includeGlobalFallback: false,
    );

    final exists =
        dirPath != null &&
        dirPath.trim().isNotEmpty &&
        Directory(dirPath.trim()).existsSync();

    if (!exists) {
      final fallbackDir = await DeployTicketExporterService.getExportRootDir(
        ticket: ticket,
      );
      final initialDir =
          (fallbackDir != null &&
              fallbackDir.trim().isNotEmpty &&
              Directory(fallbackDir.trim()).existsSync())
          ? fallbackDir.trim()
          : null;

      final picked = await FilePicker.getDirectoryPath(
        dialogTitle:
            'Selecciona o registra el directorio raíz destino para #${ticket.numeroSolicitud}',
        initialDirectory: initialDir,
      );
      if (picked == null || picked.trim().isEmpty) return;

      dirPath = picked.trim();
      await DeployTicketExporterService.saveExportRootDir(
        dirPath,
        ticketId: ticket.id,
      );

      // Si el ticket ya estaba creado sin rutaDirectorioLocal, registrarla también en el ticket
      if (ticket.isPersisted &&
          (ticket.rutaDirectorioLocal == null ||
              ticket.rutaDirectorioLocal!.trim().isEmpty)) {
        try {
          final updated = ticket.copyWith(
            rutaDirectorioLocal: dirPath,
            usuarioActualiza: _resolveDefaultUser(),
          );
          final saved = await DeployTicketService.instance.save(updated);
          if (mounted) {
            setState(() {
              final idx = _items.indexWhere((it) => it.id == saved.id);
              if (idx != -1) {
                _items[idx] = saved;
              }
              if (_selectedTicket?.id == saved.id) {
                _selectedTicket = saved;
              }
            });
          }
          AppToast.success(
            'Directorio raíz registrado en el ticket ${saved.numeroSolicitud}',
          );
        } catch (e) {
          debugPrint(
            'No se pudo actualizar rutaDirectorioLocal en el ticket: $e',
          );
        }
      }
    }

    final resolved = dirPath.trim();
    if (!Directory(resolved).existsSync()) {
      AppToast.warning('El directorio no existe en disco: $resolved');
      return;
    }

    final opened = await BackupService.openFolderInExplorer(resolved);
    if (!opened) {
      AppToast.error('No se pudo abrir el directorio: $resolved');
    }
  }

  Future<void> _saveReverseSqlFromArtifact(
    DeployTicket ticket,
    String originalItemName,
    String yamlContent,
    String scriptName,
  ) async {
    final targetName = scriptName.trim().isNotEmpty
        ? scriptName.trim()
        : originalItemName;

    final updatedList = List<DeployTicketScript>.from(ticket.reverseSql);
    var idx = updatedList.indexWhere((s) => s.nombre == originalItemName);
    if (idx < 0) {
      idx = updatedList.indexWhere((s) => s.nombre == targetName);
    }

    if (idx >= 0) {
      updatedList[idx] = updatedList[idx].copyWith(
        nombre: targetName,
        contenido: yamlContent,
      );
    } else {
      updatedList.add(
        DeployTicketScript(nombre: targetName, contenido: yamlContent),
      );
    }

    try {
      final updatedTicket = ticket.copyWith(
        reverseSql: updatedList,
        usuarioActualiza: _resolveDefaultUser(),
      );
      final saved = await DeployTicketService.instance.save(updatedTicket);
      if (mounted) {
        setState(() {
          final itemIdx = _items.indexWhere((it) => it.id == saved.id);
          if (itemIdx != -1) {
            _items[itemIdx] = saved;
          }
          if (_selectedTicket?.id == saved.id) {
            _selectedTicket = saved;
          }
        });
      }
      AppToast.success(
        'Configuración YAML ($targetName) guardada en el ticket ${saved.numeroSolicitud}',
      );
    } catch (e) {
      AppToast.error('Error al guardar configuración YAML en el ticket: $e');
      rethrow;
    }
  }

  Future<void> _createTicketFolder(DeployTicket ticket) async {
    final createdPath = await CreateTicketFolderDialog.show(
      context,
      ticket: ticket,
    );

    if (createdPath != null && createdPath.trim().isNotEmpty && mounted) {
      // Si el ticket no tenía rutaDirectorioLocal asignada, actualizarla en el backend
      if (ticket.isPersisted &&
          (ticket.rutaDirectorioLocal == null ||
              ticket.rutaDirectorioLocal!.trim() != createdPath.trim())) {
        try {
          final updated = ticket.copyWith(
            rutaDirectorioLocal: createdPath.trim(),
          );
          final saved = await DeployTicketService.instance.save(updated);
          if (mounted) {
            setState(() {
              final idx = _items.indexWhere((it) => it.id == saved.id);
              if (idx != -1) {
                _items[idx] = saved;
              }
              if (_selectedTicket?.id == saved.id) {
                _selectedTicket = saved;
              }
            });
          }
        } catch (e) {
          debugPrint(
            'No se pudo actualizar rutaDirectorioLocal en el ticket: $e',
          );
        }
      }
    }
  }

  Future<void> _createHotfixBranch(DeployTicket ticket) async {
    final updated = await CreateHotfixBranchDialog.show(
      context,
      ticket: ticket,
    );
    await _refreshGitConfigCache();
    if (updated != null && mounted) {
      setState(() {
        final idx = _items.indexWhere((it) => it.id == updated.id);
        if (idx != -1) {
          _items[idx] = updated;
        }
        if (_selectedTicket?.id == updated.id) {
          _selectedTicket = updated;
        }
      });
      _fetchTickets();
    }
  }

  Future<void> _pushHotfix(DeployTicket ticket) async {
    final updated = await PushHotfixDialog.show(context, ticket: ticket);
    await _refreshGitConfigCache();
    await _refreshLastPublishCache(_items);
    if (updated != null && mounted) {
      setState(() {
        final idx = _items.indexWhere((it) => it.id == updated.id);
        if (idx != -1) {
          _items[idx] = updated;
        }
        if (_selectedTicket?.id == updated.id) {
          _selectedTicket = updated;
        }
      });
      _fetchTickets();
    }
  }

  Future<void> _refreshLastPublishCache(List<DeployTicket> tickets) async {
    final ids = <String>{};
    for (final t in tickets) {
      final id = t.id.trim();
      if (id.isEmpty) continue;
      final snapshot = await DeployTicketExporterService.getLastPublishSnapshot(
        id,
      );
      if (snapshot != null && snapshot.scriptFileNames.isNotEmpty) {
        ids.add(id);
      }
    }
    if (!mounted) return;
    setState(() {
      _ticketIdsWithLastPublish = ids;
    });
  }

  Future<void> _openDirectoryInExplorer(String dirPath) async {
    final resolved = dirPath.trim();
    if (!Directory(resolved).existsSync()) {
      AppToast.warning('El directorio no existe en disco: $resolved');
      return;
    }
    final opened = await BackupService.openFolderInExplorer(resolved);
    if (!opened) {
      AppToast.error('No se pudo abrir el directorio: $resolved');
    }
  }

  Future<void> _openPublishFolder(DeployTicket ticket) async {
    final ticketExportRoot = await DeployTicketExporterService.getExportRootDir(
      ticket: ticket,
      includeGlobalFallback: false,
    );

    String baseRoot = '';
    if (ticketExportRoot != null &&
        ticketExportRoot.trim().isNotEmpty &&
        Directory(ticketExportRoot.trim()).existsSync()) {
      baseRoot = ticketExportRoot.trim();
    } else {
      final resolvedRepo = await GitRepositoryConfigService()
          .resolveEffectiveLocalRepo(ticket);
      baseRoot = resolvedRepo.path.trim();
    }

    if (baseRoot.isEmpty) {
      AppToast.warning(
        'No se ha configurado una carpeta base para la carpeta publish/.',
      );
      return;
    }

    final publishDir = '$baseRoot${Platform.pathSeparator}publish';
    if (!Directory(publishDir).existsSync()) {
      AppToast.warning(
        'La carpeta publish/ aún no existe en disco: $publishDir',
      );
      return;
    }

    await _openDirectoryInExplorer(publishDir);
  }

  Future<void> _regeneratePublishExcel(DeployTicket ticket) async {
    final ticketId = ticket.id.trim();
    if (ticketId.isEmpty) return;
    if (_regeneratingPublishTicketIds.contains(ticketId)) return;

    _regeneratingPublishTicketIds.add(ticketId);
    try {
      final snapshot = await DeployTicketExporterService.getLastPublishSnapshot(
        ticketId,
      );
      if (snapshot == null || snapshot.scriptFileNames.isEmpty) {
        AppToast.warning(
          'Este ticket aún no tiene una publicación previa en publish/. Ejecuta primero Push Hotfix.',
        );
        return;
      }

      final generated = await DeployTicketExporterService()
          .regenerarPublishDesdeUltimo(ticket: ticket);
      if (!mounted) return;
      if (generated == null || generated.isEmpty) {
        AppToast.warning(
          'No se encontró una publicación previa para regenerar.',
        );
        return;
      }

      final excelFile = generated
          .where((f) => f.categoria == 'EXCEL')
          .firstOrNull;
      final publishDir = File(generated.first.rutaCompleta).parent.path;
      final count = snapshot.scriptFileNames.length;
      final fileName =
          excelFile?.nombreArchivo ?? generated.first.nombreArchivo;

      AppToast.successWithAction(
        'Excel regenerado en publish/: $fileName ($count ${count == 1 ? 'script' : 'scripts'})',
        detail: publishDir,
        actionLabel: 'Abrir carpeta',
        onAction: () => _openDirectoryInExplorer(publishDir),
      );
      unawaited(_refreshLastPublishCache(_items));
    } catch (e) {
      AppLog.instance.error(
        'Error al regenerar Excel en publish/ para ticket #${ticket.numeroSolicitud}: $e',
        source: 'DeployTickets',
      );
      if (mounted) {
        AppToast.errorWithDetail(
          'No se pudo regenerar el Excel en publish/',
          e.toString(),
        );
      }
    } finally {
      _regeneratingPublishTicketIds.remove(ticketId);
    }
  }

  void _copyTicketIndexTxt(DeployTicket ticket) {
    final text = ticket.toIndexTxt();
    Clipboard.setData(ClipboardData(text: text));
    AppToast.success('Formato index.txt copiado al portapapeles');
  }

  void _copyTicketNumber(DeployTicket ticket) {
    final numSol = ticket.numeroSolicitud.trim();
    if (numSol.isEmpty) {
      AppToast.warning('El ticket no tiene un número de solicitud');
      return;
    }
    Clipboard.setData(ClipboardData(text: numSol));
    AppToast.success('Número de ticket "$numSol" copiado al portapapeles');
  }

  int? _lastTapId;
  Timer? _singleTapInspectorTimer;

  void _handleTicketTap(DeployTicket ticket) {
    final now = DateTime.now();
    final key = ticket.id.isNotEmpty
        ? ticket.id
        : '${ticket.numeroSolicitud}_${ticket.tipoSolicitud}';
    final isDoubleTap =
        _lastTappedTicketKey == key &&
        _lastTapTime != null &&
        now.difference(_lastTapTime!) <= const Duration(milliseconds: 350);

    _singleTapInspectorTimer?.cancel();
    _singleTapInspectorTimer = null;

    setState(() {
      _selectedTicket = ticket;
      _focusedWorkItemId = _resolveWorkItemId(ticket);
    });

    if (isDoubleTap) {
      _lastTappedTicketKey = null;
      _lastTapTime = null;
      _openEditDialog(ticket);
    } else {
      _lastTappedTicketKey = key;
      _lastTapTime = now;
      final tapSeq = (_lastTapId ?? 0) + 1;
      _lastTapId = tapSeq;
      // Diferir brevemente la apertura del drawer modal para que un doble clic
      // sobre la fila no sea interceptado por el backdrop del modal lateral.
      _singleTapInspectorTimer = Timer(const Duration(milliseconds: 220), () {
        if (!mounted || _lastTapId != tapSeq) return;
        _setInspectorOpen(true, savePref: false);
      });
    }
  }

  Widget _buildCopyableTicketNumber(
    DeployTicket ticket, {
    double fontSize = 13.5,
  }) {
    final hasNumber = ticket.numeroSolicitud.trim().isNotEmpty;
    final label = hasNumber ? ticket.numeroSolicitud : '(Sin número)';
    if (!hasNumber) {
      return Text(
        label,
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: fontSize),
        overflow: TextOverflow.ellipsis,
      );
    }

    return Tooltip(
      message: 'Clic para copiar número de ticket',
      child: InkWell(
        onTap: () => _copyTicketNumber(ticket),
        borderRadius: BorderRadius.circular(4),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: fontSize,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.copy_rounded,
                size: fontSize - 1.5,
                color: Colors.grey.shade500,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _resolveRemoteRepoUrl([DeployTicket? ticket]) {
    final fromTicket = ticket?.rutaRepositorio?.trim() ?? '';
    if (fromTicket.isNotEmpty) {
      return fromTicket;
    }
    return GitRepositoryConfigService().getConfigSync().rutaRepositorio.trim();
  }

  Future<void> _openRemoteRepository([DeployTicket? ticket]) async {
    var remoteUrl = _resolveRemoteRepoUrl(ticket);
    if (remoteUrl.isEmpty) {
      final cfg = await GitRepositoryConfigService().getConfig();
      remoteUrl = cfg.rutaRepositorio.trim();
    }
    if (remoteUrl.isEmpty) {
      AppToast.warning('El enlace al repositorio Git no está configurado');
      return;
    }

    final webUrl = GitService.buildWebRepositoryUrl(remoteUrl: remoteUrl);
    if (webUrl.isEmpty) {
      AppToast.error('La URL del repositorio no es válida: $remoteUrl');
      return;
    }

    final uri = Uri.tryParse(webUrl);
    if (uri == null || !uri.hasScheme) {
      AppToast.error('La URL del repositorio no es válida: $webUrl');
      return;
    }

    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        AppToast.error('No se pudo abrir el repositorio en el navegador');
      }
    } catch (e) {
      AppToast.error('Error al abrir el repositorio: $e');
    }
  }

  Future<void> _openTicketUrl(String? rawUrl) async {
    if (rawUrl == null || rawUrl.trim().isEmpty) {
      AppToast.warning('El ticket no tiene una URL configurada');
      return;
    }
    var urlStr = rawUrl.trim();
    if (urlStr.startsWith('//')) {
      urlStr = 'https:$urlStr';
    } else if (!urlStr.startsWith('http://') &&
        !urlStr.startsWith('https://')) {
      urlStr = 'https://$urlStr';
    }

    final uri = Uri.tryParse(urlStr);
    if (uri == null || !uri.hasScheme) {
      AppToast.error('La URL no tiene un formato válido: $rawUrl');
      return;
    }

    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) {
        AppToast.error('No se pudo abrir el enlace en el navegador');
      }
    } catch (e) {
      AppToast.error('Error al abrir URL: $e');
    }
  }

  bool _isTextInputFocused() {
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus == null) return false;
    final ctx = primaryFocus.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _moveTicketSelection(int delta) {
    final visible = _visibleTicketsOrder;
    if (_minimized ||
        _activeSection != DeployBrowserSection.tickets ||
        visible.isEmpty ||
        _isTextInputFocused()) {
      return;
    }
    final currentIdx = _selectedTicket == null
        ? -1
        : visible.indexWhere((t) => t.id == _selectedTicket!.id);
    final nextIdx = currentIdx < 0
        ? (delta > 0 ? 0 : visible.length - 1)
        : (currentIdx + delta).clamp(0, visible.length - 1);
    final nextTicket = visible[nextIdx];
    setState(() {
      _selectedTicket = nextTicket;
      _focusedWorkItemId = _resolveWorkItemId(nextTicket);
    });
  }

  void _openInspectorForSelectedFromKeyboard() {
    final visible = _visibleTicketsOrder;
    if (_minimized ||
        _activeSection != DeployBrowserSection.tickets ||
        visible.isEmpty ||
        _isTextInputFocused()) {
      return;
    }
    final target = _selectedTicket ?? visible.first;
    _handleTicketTap(target);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final bg = isDark ? const Color(0xFF1E1E22) : Colors.white;
    final divColor = isDark
        ? const Color(0xFF333338)
        : cs.outlineVariant.withValues(alpha: 0.5);

    final screen = MediaQuery.sizeOf(context);

    if (_maximized) {
      _winW = screen.width;
      _winH = screen.height;
    } else {
      final minW = screen.width < 860.0
          ? (screen.width * 0.96).clamp(320.0, 860.0)
          : 860.0;
      _winW ??= (screen.width * 0.92).clamp(minW, 1340.0);
      _winH ??= (screen.height * 0.90).clamp(
        screen.height < 560.0 ? screen.height * 0.95 : 560.0,
        880.0,
      );
    }
    if (_winW! > screen.width) _winW = screen.width;
    if (_winH! > screen.height) _winH = screen.height;

    final double w, h, left, top;
    if (_minimized) {
      w = FloatingWindowSlots.barW;
      h = FloatingWindowSlots.barH;
      final (l, t) = FloatingWindowSlots.offsetFor(_slot ?? 0, screen);
      left = l;
      top = t;
    } else {
      w = _winW!;
      h = _winH!;
      left = ((screen.width - w) / 2 + _position.dx).clamp(
        0.0,
        (screen.width - w).clamp(0.0, double.infinity),
      );
      top = ((screen.height - h) / 2 + _position.dy).clamp(
        0.0,
        (screen.height - h).clamp(0.0, double.infinity),
      );
    }

    final queryText = _searchCtrl.text.trim();
    final badgeText = queryText.isNotEmpty
        ? queryText
        : (_items.isNotEmpty ? '${_items.length} TICKETS' : 'CONSULTA');

    return TourHost(
      scope: TourScope.deployTickets,
      welcomeStep: TourCatalog.welcomeDeployTickets,
      onBeforeStart: _handleTourBeforeStart,
      onStepChanged: _handleTourStepChanged,
      onTourFinished: _restoreSectionAfterTour,
      onTourDismissed: _restoreSectionAfterTour,
      keysProvider: () => [
        _tourTabsKey,
        _tourNewTicketBtnKey,
        _tourHeaderDevOpsGitKey,
        _tourDevOpsSummaryKey,
        _tourFiltersKey,
        _tourViewControlsKey,
        _tourTicketsListKey,
        _tourPaginationKey,
        _tourCandidatesToolbarKey,
        _tourCandidatesQuickFiltersKey,
        _tourCandidatesListKey,
      ],
      builder: (showcaseCtx, startTour) {
        _startWindowTour = startTour;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyN, control: true):
                _openCreateDialog,
            const SingleActivator(LogicalKeyboardKey.keyI, control: true): () {
              _setInspectorOpen(!_inspectorOpen);
            },
            const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
              if (_minimized) _toggleMinimized();
              _searchFocus.requestFocus();
              _searchCtrl.selection = TextSelection(
                baseOffset: 0,
                extentOffset: _searchCtrl.text.length,
              );
            },
            const SingleActivator(LogicalKeyboardKey.f11): _toggleMaximized,
            const SingleActivator(LogicalKeyboardKey.escape): _handleEscapeKey,
            const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                _moveTicketSelection(1),
            const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                _moveTicketSelection(-1),
            const SingleActivator(LogicalKeyboardKey.enter):
                _openInspectorForSelectedFromKeyboard,
          },
          child: Focus(
            autofocus: !_minimized,
            canRequestFocus: !_minimized,
            descendantsAreFocusable: !_minimized,
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: _anim,
                  curve: Curves.easeOutCubic,
                  left: left,
                  top: top,
                  width: w,
                  height: h,
                  child: Material(
                    color: bg,
                    borderRadius: BorderRadius.circular(
                      _maximized ? 0 : (_minimized ? 8 : 16),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: AnimatedContainer(
                      duration: _anim,
                      curve: Curves.easeOutCubic,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          _maximized ? 0 : (_minimized ? 8 : 16),
                        ),
                        border: Border.all(color: divColor, width: 0.8),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDark ? 0.55 : 0.18,
                            ),
                            blurRadius: _minimized ? 16 : 28,
                            offset: Offset(0, _minimized ? 4 : 10),
                          ),
                        ],
                      ),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Offstage(
                            offstage: _minimized,
                            child: TickerMode(
                              enabled: !_minimized,
                              child: OverflowBox(
                                alignment: Alignment.topLeft,
                                minWidth: 0,
                                maxWidth: double.infinity,
                                minHeight: 0,
                                maxHeight: double.infinity,
                                child: SizedBox(
                                  width: _winW,
                                  height: _winH,
                                  child: Stack(
                                    children: [
                                      const Positioned.fill(
                                        child: ConstellationBackground(
                                          density: 0.35,
                                          maxStars: 90,
                                        ),
                                      ),
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          _buildTopBar(cs, divColor, isDark),
                                          _buildSectionSwitcherBar(
                                            cs,
                                            divColor,
                                            isDark,
                                          ),
                                          _buildDevOpsRenewalBanner(cs),
                                          Expanded(
                                            child: IndexedStack(
                                              index:
                                                  _activeSection ==
                                                      DeployBrowserSection
                                                          .tickets
                                                  ? 0
                                                  : 1,
                                              children: [
                                                Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment
                                                          .stretch,
                                                  children: [
                                                    _buildFilterBar(
                                                      cs,
                                                      divColor,
                                                      isDark,
                                                    ),
                                                    _buildActiveFilterChipsBar(
                                                      cs,
                                                      divColor,
                                                      isDark,
                                                    ),
                                                    SizedBox(
                                                      height: 2.5,
                                                      child: _loading
                                                          ? LinearProgressIndicator(
                                                              key: const ValueKey(
                                                                'deploy_tickets_loading_bar',
                                                              ),
                                                              minHeight: 2.5,
                                                              backgroundColor: cs
                                                                  .primary
                                                                  .withValues(
                                                                    alpha: 0.12,
                                                                  ),
                                                            )
                                                          : const SizedBox.shrink(),
                                                    ),
                                                    Expanded(
                                                      child: GuidedShowcase(
                                                        showcaseKey:
                                                            _tourTicketsListKey,
                                                        step: TourCatalog
                                                            .deployTicketsList,
                                                        targetPadding:
                                                            EdgeInsets.zero,
                                                        child: _buildBody(
                                                          cs,
                                                          divColor,
                                                          isDark,
                                                        ),
                                                      ),
                                                    ),
                                                    GuidedShowcase(
                                                      showcaseKey:
                                                          _tourPaginationKey,
                                                      step: TourCatalog
                                                          .deployPagination,
                                                      child:
                                                          _buildPaginationBar(
                                                            cs,
                                                            divColor,
                                                            isDark,
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                                if (_candidatesMounted)
                                                  AzureDevOpsCandidatesView(
                                                    onLocalTicketCreated:
                                                        _fetchTickets,
                                                    tourToolbarKey:
                                                        _tourCandidatesToolbarKey,
                                                    tourQuickFiltersKey:
                                                        _tourCandidatesQuickFiltersKey,
                                                    tourListKey:
                                                        _tourCandidatesListKey,
                                                  )
                                                else
                                                  const SizedBox.shrink(),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          if (_minimized)
                            MinimizedWindowCard(
                              title: 'Tickets de Despliegue',
                              icon: Icons.rocket_launch_rounded,
                              accentColor: cs.primary,
                              badge: badgeText,
                              onRestore: _toggleMinimized,
                              onClose: _close,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAzureDevOpsAuthChip(ColorScheme cs) {
    return ValueListenableBuilder<AzureDevOpsAuthContext?>(
      valueListenable: AzureDevOpsAuthService.instance.authContext,
      builder: (context, authCtx, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: AzureDevOpsAuthService.instance.needsRenewal,
          builder: (context, needsRenewal, _) {
            final Color dotColor;
            final String label;
            if (needsRenewal) {
              dotColor = Colors.redAccent;
              label = 'Renovar DevOps';
            } else if (authCtx != null) {
              dotColor = Colors.green;
              label = authCtx.displayLabel;
            } else {
              dotColor = Colors.orange;
              label = 'Conectar DevOps';
            }
            return OutlinedButton(
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(52, 32),
                side: BorderSide(
                  color: needsRenewal
                      ? Colors.redAccent.withValues(alpha: 0.7)
                      : cs.outlineVariant,
                ),
              ),
              onPressed: _openAzureDevOpsAuthDialog,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      label,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSectionSwitcherBar(ColorScheme cs, Color divColor, bool isDark) {
    final summary = _consolidatedSummary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF212126) : const Color(0xFFF9FAFB),
        border: Border(bottom: BorderSide(color: divColor, width: 0.7)),
      ),
      child: Row(
        children: [
          GuidedShowcase(
            showcaseKey: _tourTabsKey,
            step: TourCatalog.deployTabs,
            child: SegmentedButton<DeployBrowserSection>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              segments: const [
                ButtonSegment(
                  value: DeployBrowserSection.tickets,
                  label: Text(
                    'Tickets y Pases',
                    style: TextStyle(fontSize: 12),
                  ),
                  icon: Icon(Icons.assignment_turned_in_outlined, size: 15),
                ),
                ButtonSegment(
                  value: DeployBrowserSection.devOpsCandidates,
                  label: Text(
                    'Candidatos (WIQL)',
                    style: TextStyle(fontSize: 12),
                  ),
                  icon: Icon(Icons.playlist_add_check_rounded, size: 15),
                ),
              ],
              selected: {_activeSection},
              onSelectionChanged: (sel) {
                setState(() {
                  _activeSection = sel.first;
                  if (_activeSection == DeployBrowserSection.devOpsCandidates) {
                    _candidatesMounted = true;
                  }
                });
              },
            ),
          ),
          if (_activeSection == DeployBrowserSection.tickets) ...[
            const SizedBox(width: 12),
            Expanded(
              child: GuidedShowcase(
                showcaseKey: _tourDevOpsSummaryKey,
                step: TourCatalog.deployDevOpsSummary,
                child: Row(
                  children: [
                    if (summary != null) ...[
                      DevOpsSummaryPill(
                        label: 'Vinculados',
                        value: '${summary.totalVinculadosDevOps}',
                        color: Colors.green,
                      ),
                      const SizedBox(width: 6),
                      DevOpsSummaryPill(
                        label: 'Sin WorkItem',
                        value: '${summary.totalSinWorkItemId}',
                        color: Colors.orange,
                      ),
                    ],
                    const Spacer(),
                    Tooltip(
                      message: 'Sincronizar estado consolidado de Azure DevOps',
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        iconSize: 17,
                        onPressed: _loadingDevOps
                            ? null
                            : () => _fetchDevOpsConsolidation(
                                silent: false,
                                forceRefresh: true,
                              ),
                        icon: _loadingDevOps
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.cloud_sync_rounded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDevOpsRenewalBanner(ColorScheme cs) {
    return ValueListenableBuilder<bool>(
      valueListenable: AzureDevOpsAuthService.instance.needsRenewal,
      builder: (context, needsRenewal, _) {
        if (!needsRenewal) return const SizedBox.shrink();
        final reason =
            AzureDevOpsAuthService.instance.lastAuthError.value ??
            'Tu credencial de Azure DevOps ha expirado o fue rechazada.';
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          color: cs.errorContainer.withValues(alpha: 0.75),
          child: Row(
            children: [
              Icon(Icons.vpn_key_off_rounded, size: 16, color: cs.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  reason,
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onErrorContainer,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: _openAzureDevOpsAuthDialog,
                child: const Text(
                  'Renovar credencial',
                  style: TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTopBar(ColorScheme cs, Color divColor, bool isDark) {
    return ConstellationHeader(
      height: 54,
      onDark: isDark,
      lineColor: cs.primary.withValues(alpha: 0.3),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF26262B) : const Color(0xFFF6F8FA),
        border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) {
                if (!_maximized) {
                  setState(() => _anim = Duration.zero);
                }
              },
              onPanUpdate: (details) {
                if (!_maximized) {
                  setState(() {
                    _position += details.delta;
                  });
                }
              },
              onDoubleTap: _toggleMaximized,
              child: MouseRegion(
                cursor: _maximized
                    ? SystemMouseCursors.basic
                    : SystemMouseCursors.grab,
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.rocket_launch_rounded,
                        color: cs.primary,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  'Mantenimiento de Tickets de Despliegue',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 14.5,
                                    color: isDark
                                        ? Colors.white
                                        : const Color(0xFF1F2328),
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: cs.primary.withValues(alpha: 0.25),
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  '${_items.length} mostrados',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            'Fichas de pase de cambios por Git SIRWEB y archivos index.txt',
                            style: TextStyle(
                              fontSize: 11,
                              color: isDark ? Colors.white54 : Colors.black54,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          GuidedShowcase(
            showcaseKey: _tourNewTicketBtnKey,
            step: TourCatalog.deployBtnNewTicket,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 0,
                ),
                minimumSize: const Size(60, 32),
              ),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Nuevo Ticket', style: TextStyle(fontSize: 12)),
              onPressed: _openCreateDialog,
            ),
          ),
          const SizedBox(width: 8),
          GuidedShowcase(
            showcaseKey: _tourHeaderDevOpsGitKey,
            step: TourCatalog.deployHeaderDevOpsGit,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.04)
                    : cs.surfaceContainerLow,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: divColor, width: 0.8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildAzureDevOpsAuthChip(cs),
                  Container(
                    width: 1,
                    height: 16,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    color: divColor,
                  ),
                  IconButton(
                    tooltip: 'Configurar repositorio Git',
                    icon: Icon(
                      Icons.source_outlined,
                      size: 16.5,
                      color: cs.onSurfaceVariant,
                    ),
                    style: IconButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(28, 28),
                      padding: const EdgeInsets.all(4),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: _openGitRepositoryConfig,
                  ),
                  Builder(
                    builder: (context) {
                      final hasGlobalRepo = _resolveRemoteRepoUrl().isNotEmpty;
                      return IconButton(
                        tooltip: hasGlobalRepo
                            ? 'Ir al repositorio Git remoto'
                            : 'Repositorio Git no configurado',
                        icon: Icon(
                          Icons.public_rounded,
                          size: 16.5,
                          color: hasGlobalRepo
                              ? Colors.indigoAccent
                              : (isDark ? Colors.white38 : Colors.black38),
                        ),
                        style: IconButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          minimumSize: const Size(28, 28),
                          padding: const EdgeInsets.all(4),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _openRemoteRepository(),
                      );
                    },
                  ),
                  if (_activeSection == DeployBrowserSection.tickets)
                    IconButton(
                      key: const ValueKey('deploy_tickets_refresh_btn'),
                      tooltip: _loading ? 'Actualizando...' : 'Refrescar',
                      icon: _loading
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: cs.primary,
                              ),
                            )
                          : Icon(
                              Icons.refresh_rounded,
                              size: 16.5,
                              color: cs.onSurfaceVariant,
                            ),
                      style: IconButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(28, 28),
                        padding: const EdgeInsets.all(4),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: _loading ? null : _handleManualRefresh,
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          TourHelpButton(
            onPressed: () => _startWindowTour?.call(),
            tooltip: 'Ver guía de Tickets de Despliegue',
            style: TourHelpButtonStyle.headerAdaptive,
          ),
          const SizedBox(width: 2),
          WindowButton(
            icon: Icons.remove_rounded,
            tooltip: 'Minimizar',
            onTap: _toggleMinimized,
          ),
          const SizedBox(width: 2),
          WindowButton(
            icon: _maximized
                ? Icons.fullscreen_exit_rounded
                : Icons.fullscreen_rounded,
            tooltip: _maximized ? 'Restaurar (F11)' : 'Maximizar (F11)',
            onTap: _toggleMaximized,
          ),
          const SizedBox(width: 2),
          WindowButton(
            icon: Icons.close_rounded,
            tooltip: 'Cerrar (Esc)',
            isClose: true,
            onTap: _close,
          ),
        ],
      ),
    );
  }

  InputDecoration _buildCompactFilterInputDecoration({
    required ColorScheme cs,
    required Color inputBg,
    required Color inputBorderColor,
    required bool isDark,
    required String hintText,
    required IconData prefixIcon,
    required Color prefixColor,
    required bool showClear,
    required String clearTooltip,
    required VoidCallback onClear,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: inputBorderColor, width: 0.9),
    );
    return InputDecoration(
      filled: true,
      fillColor: inputBg,
      hintText: hintText,
      hintStyle: TextStyle(
        fontSize: 11.5,
        color: cs.onSurfaceVariant.withValues(alpha: 0.6),
      ),
      prefixIcon: Icon(prefixIcon, size: 15, color: prefixColor),
      prefixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      suffixIcon: showClear
          ? IconButton(
              icon: Icon(
                Icons.close_rounded,
                size: 14,
                color: cs.onSurfaceVariant,
              ),
              splashRadius: 12,
              padding: EdgeInsets.zero,
              tooltip: clearTooltip,
              onPressed: onClear,
            )
          : null,
      suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: cs.primary, width: 1.5),
      ),
    );
  }

  void _clearAdvancedFilters() {
    setState(() {
      _autorizaCtrl.clear();
      _tipoSolicitudCtrl.clear();
      _usuarioCreaCtrl.clear();
      _devOpsEstadosCtrl.clear();
      _devOpsWorkItemTypesCtrl.clear();
    });
    unawaited(_saveFilters());
    unawaited(_loadAvailableDevOpsStates());
    _fetchTickets(resetPage: true);
  }

  Widget _buildFilterBar(ColorScheme cs, Color divColor, bool isDark) {
    final inputBg = isDark
        ? cs.surfaceContainerHighest.withValues(alpha: 0.42)
        : cs.surface;
    final inputBorderColor = cs.outlineVariant.withValues(
      alpha: isDark ? 0.5 : 0.85,
    );
    final advancedCount = _advancedActiveFiltersCount;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF191A1E) : const Color(0xFFF6F8FA),
        border: Border(bottom: BorderSide(color: divColor, width: 0.9)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: GuidedShowcase(
              showcaseKey: _tourFiltersKey,
              step: TourCatalog.deployFilters,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  // Botón toggle del menú lateral izquierdo de Filtros Avanzados
                  Tooltip(
                    message: _advancedFiltersExpanded
                        ? 'Ocultar panel lateral de filtros'
                        : 'Abrir panel lateral de filtros avanzados',
                    child: InkWell(
                      key: const ValueKey('deploy_tickets_more_filters_btn'),
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _setAdvancedFiltersExpanded(
                        !_advancedFiltersExpanded,
                      ),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: (_advancedFiltersExpanded || advancedCount > 0)
                              ? cs.primary.withValues(
                                  alpha: isDark ? 0.22 : 0.12,
                                )
                              : inputBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color:
                                (_advancedFiltersExpanded || advancedCount > 0)
                                ? cs.primary.withValues(alpha: 0.55)
                                : inputBorderColor,
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _advancedFiltersExpanded
                                  ? Icons.menu_open_rounded
                                  : Icons.tune_rounded,
                              size: 15,
                              color:
                                  (_advancedFiltersExpanded ||
                                      advancedCount > 0)
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Filtros',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight:
                                    (_advancedFiltersExpanded ||
                                        advancedCount > 0)
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color:
                                    (_advancedFiltersExpanded ||
                                        advancedCount > 0)
                                    ? cs.primary
                                    : cs.onSurface,
                              ),
                            ),
                            if (advancedCount > 0) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: cs.primary,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '$advancedCount',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),

                  // Búsqueda principal
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 220,
                      maxWidth: 320,
                    ),
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocus,
                        onChanged: (_) => _onFilterChanged(),
                        style: const TextStyle(fontSize: 12, height: 1.2),
                        decoration: _buildCompactFilterInputDecoration(
                          cs: cs,
                          inputBg: inputBg,
                          inputBorderColor: inputBorderColor,
                          isDark: isDark,
                          hintText: 'NUSOL, título o URL... (Ctrl+F)',
                          prefixIcon: Icons.search_rounded,
                          prefixColor: cs.primary,
                          showClear: _searchCtrl.text.isNotEmpty,
                          clearTooltip: 'Limpiar búsqueda',
                          onClear: () {
                            _searchCtrl.clear();
                            _fetchTickets(resetPage: true);
                          },
                        ),
                      ),
                    ),
                  ),

                  // Ambientes agrupados (DB Origen → DB Destino)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 122,
                        child: _buildFilterDropdown(
                          label: 'DB Origen',
                          prefixIcon: Icons.storage_rounded,
                          value: _selectedDb,
                          items: [
                            null,
                            ...AmbienteSelector.ambientes.map(
                              (e) => e.toUpperCase(),
                            ),
                          ],
                          cs: cs,
                          divColor: inputBorderColor,
                          inputBg: inputBg,
                          isDark: isDark,
                          isAmbiente: true,
                          onChanged: (val) {
                            setState(() => _selectedDb = val);
                            _fetchTickets(resetPage: true);
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Icon(
                          Icons.arrow_forward_rounded,
                          size: 13,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      SizedBox(
                        width: 122,
                        child: _buildFilterDropdown(
                          label: 'DB Destino',
                          prefixIcon: Icons.send_rounded,
                          value: _selectedDbd,
                          items: [
                            null,
                            ...AmbienteSelector.ambientes.map(
                              (e) => e.toUpperCase(),
                            ),
                          ],
                          cs: cs,
                          divColor: inputBorderColor,
                          inputBg: inputBg,
                          isDark: isDark,
                          isAmbiente: true,
                          onChanged: (val) {
                            setState(() => _selectedDbd = val);
                            _fetchTickets(resetPage: true);
                          },
                        ),
                      ),
                    ],
                  ),

                  // Cápsula compacta de rango de fechas + presets
                  _buildDateRangeFilterRow(
                    cs,
                    inputBg,
                    inputBorderColor,
                    isDark,
                  ),

                  // Atajo "Mis Tickets"
                  Tooltip(
                    message: _isFilteringMyTickets
                        ? 'Viendo solo mis tickets (${_resolveDefaultUser()}). Clic para ver todos'
                        : 'Filtrar por mis tickets (${_resolveDefaultUser()})',
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: _toggleMyTicketsFilter,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: _isFilteringMyTickets
                              ? cs.primary.withValues(
                                  alpha: isDark ? 0.22 : 0.12,
                                )
                              : inputBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _isFilteringMyTickets
                                ? cs.primary.withValues(alpha: 0.65)
                                : inputBorderColor,
                            width: 0.9,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _isFilteringMyTickets
                                  ? Icons.person_rounded
                                  : Icons.person_outline_rounded,
                              size: 15,
                              color: _isFilteringMyTickets
                                  ? cs.primary
                                  : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              'Mis Tickets',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: _isFilteringMyTickets
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _isFilteringMyTickets
                                    ? cs.primary
                                    : cs.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  if (_hasActiveFilters)
                    Tooltip(
                      message:
                          'Restablecer todos los filtros ($_activeFiltersCount activos)',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _clearFilters,
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          decoration: BoxDecoration(
                            color: isDark
                                ? Colors.amber.shade900.withValues(alpha: 0.3)
                                : Colors.amber.shade50,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isDark
                                  ? Colors.amber.shade700.withValues(
                                      alpha: 0.55,
                                    )
                                  : Colors.amber.shade400.withValues(
                                      alpha: 0.8,
                                    ),
                              width: 0.9,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.filter_alt_off_rounded,
                                size: 14,
                                color: isDark
                                    ? Colors.amber.shade300
                                    : Colors.amber.shade900,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Limpiar ($_activeFiltersCount)',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: isDark
                                      ? Colors.amber.shade200
                                      : Colors.amber.shade900,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),

          Container(
            height: 22,
            width: 1,
            margin: const EdgeInsets.symmetric(horizontal: 10),
            color: divColor,
          ),

          // Controles de vista, densidad e inspector (anclados a la derecha sin desplazarse)
          GuidedShowcase(
            showcaseKey: _tourViewControlsKey,
            step: TourCatalog.deployViewControls,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SegmentedButton<DeployTicketViewMode>(
                  segments: const [
                    ButtonSegment(
                      value: DeployTicketViewMode.list,
                      icon: Icon(Icons.view_agenda_outlined, size: 14),
                      tooltip: 'Vista Lista',
                    ),
                    ButtonSegment(
                      value: DeployTicketViewMode.grid,
                      icon: Icon(Icons.grid_view_rounded, size: 14),
                      tooltip: 'Vista Tarjetas',
                    ),
                  ],
                  selected: {_viewMode},
                  showSelectedIcon: false,
                  style: ButtonStyle(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: WidgetStateProperty.all(
                      const EdgeInsets.symmetric(horizontal: 6),
                    ),
                  ),
                  onSelectionChanged: (set) {
                    if (set.isNotEmpty) {
                      setState(() => _viewMode = set.first);
                      _savePreference(_prefKeyViewMode, set.first.name);
                    }
                  },
                ),
                const SizedBox(width: 6),
                Visibility(
                  visible: _viewMode == DeployTicketViewMode.list,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: IgnorePointer(
                    ignoring: _viewMode != DeployTicketViewMode.list,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MenuAnchor(
                          menuChildren: [
                            MenuItemButton(
                              key: const ValueKey(
                                'deploy_tickets_groupby_none',
                              ),
                              leadingIcon: Icon(
                                Icons.format_list_bulleted_rounded,
                                size: 15,
                                color: _groupBy == DeployTicketGroupBy.none
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              trailingIcon: _groupBy == DeployTicketGroupBy.none
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: cs.primary,
                                    )
                                  : null,
                              onPressed: () {
                                setState(
                                  () => _groupBy = DeployTicketGroupBy.none,
                                );
                                _savePreference(
                                  _prefKeyGroupBy,
                                  DeployTicketGroupBy.none.name,
                                );
                              },
                              child: const Text(
                                'Sin agrupar',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            MenuItemButton(
                              key: const ValueKey(
                                'deploy_tickets_groupby_state',
                              ),
                              leadingIcon: Icon(
                                Icons.flag_outlined,
                                size: 15,
                                color:
                                    _groupBy == DeployTicketGroupBy.devOpsState
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              trailingIcon:
                                  _groupBy == DeployTicketGroupBy.devOpsState
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: cs.primary,
                                    )
                                  : null,
                              onPressed: () {
                                setState(
                                  () => _groupBy =
                                      DeployTicketGroupBy.devOpsState,
                                );
                                _savePreference(
                                  _prefKeyGroupBy,
                                  DeployTicketGroupBy.devOpsState.name,
                                );
                              },
                              child: const Text(
                                'Agrupar por estado DevOps',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            MenuItemButton(
                              key: const ValueKey('deploy_tickets_groupby_env'),
                              leadingIcon: Icon(
                                Icons.dns_outlined,
                                size: 15,
                                color:
                                    _groupBy ==
                                        DeployTicketGroupBy.destinationEnv
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              trailingIcon:
                                  _groupBy == DeployTicketGroupBy.destinationEnv
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: cs.primary,
                                    )
                                  : null,
                              onPressed: () {
                                setState(
                                  () => _groupBy =
                                      DeployTicketGroupBy.destinationEnv,
                                );
                                _savePreference(
                                  _prefKeyGroupBy,
                                  DeployTicketGroupBy.destinationEnv.name,
                                );
                              },
                              child: const Text(
                                'Agrupar por ambiente destino',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                            MenuItemButton(
                              key: const ValueKey(
                                'deploy_tickets_groupby_project',
                              ),
                              leadingIcon: Icon(
                                Icons.folder_outlined,
                                size: 15,
                                color: _groupBy == DeployTicketGroupBy.project
                                    ? cs.primary
                                    : cs.onSurfaceVariant,
                              ),
                              trailingIcon:
                                  _groupBy == DeployTicketGroupBy.project
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 14,
                                      color: cs.primary,
                                    )
                                  : null,
                              onPressed: () {
                                setState(
                                  () => _groupBy = DeployTicketGroupBy.project,
                                );
                                _savePreference(
                                  _prefKeyGroupBy,
                                  DeployTicketGroupBy.project.name,
                                );
                              },
                              child: const Text(
                                'Agrupar por proyecto',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ],
                          builder: (context, menu, _) {
                            final isGrouped =
                                _groupBy != DeployTicketGroupBy.none;
                            final tooltip = _groupBy == DeployTicketGroupBy.none
                                ? 'Agrupar tickets'
                                : _groupBy == DeployTicketGroupBy.devOpsState
                                ? 'Agrupado por estado DevOps'
                                : _groupBy == DeployTicketGroupBy.project
                                ? 'Agrupado por proyecto'
                                : 'Agrupado por ambiente destino';
                            if (!isGrouped) {
                              return IconButton(
                                key: const ValueKey(
                                  'deploy_tickets_groupby_btn',
                                ),
                                tooltip: tooltip,
                                icon: Icon(
                                  Icons.workspaces_outline,
                                  size: 16.5,
                                  color: cs.onSurfaceVariant,
                                ),
                                style: IconButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  minimumSize: const Size(32, 32),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                onPressed: () =>
                                    menu.isOpen ? menu.close() : menu.open(),
                              );
                            }
                            final activeIcon =
                                _groupBy == DeployTicketGroupBy.project
                                ? Icons.folder_rounded
                                : _groupBy == DeployTicketGroupBy.devOpsState
                                ? Icons.flag_rounded
                                : Icons.dns_rounded;
                            final activeLabel =
                                _groupBy == DeployTicketGroupBy.project
                                ? 'Proyecto'
                                : _groupBy == DeployTicketGroupBy.devOpsState
                                ? 'Estado'
                                : 'Ambiente';
                            return Tooltip(
                              message: tooltip,
                              child: Material(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.22 : 0.12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                  side: BorderSide(
                                    color: cs.primary.withValues(
                                      alpha: isDark ? 0.55 : 0.45,
                                    ),
                                    width: 1,
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  key: const ValueKey(
                                    'deploy_tickets_groupby_btn',
                                  ),
                                  onTap: () =>
                                      menu.isOpen ? menu.close() : menu.open(),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 9,
                                      vertical: 5,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          activeIcon,
                                          size: 14,
                                          color: cs.primary,
                                        ),
                                        const SizedBox(width: 5),
                                        Text(
                                          activeLabel,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: cs.primary,
                                          ),
                                        ),
                                        const SizedBox(width: 2),
                                        Icon(
                                          Icons.arrow_drop_down_rounded,
                                          size: 16,
                                          color: cs.primary,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: const ValueKey(
                            'deploy_tickets_density_toggle_btn',
                          ),
                          tooltip: _compactRows
                              ? 'Cambiar a vista cómoda'
                              : 'Cambiar a vista compacta (1 línea)',
                          icon: Icon(
                            _compactRows
                                ? Icons.view_headline_rounded
                                : Icons.view_stream_outlined,
                            size: 17,
                            color: _compactRows
                                ? cs.primary
                                : cs.onSurfaceVariant,
                          ),
                          style: IconButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            minimumSize: const Size(32, 32),
                            backgroundColor: _compactRows
                                ? cs.primary.withValues(alpha: 0.12)
                                : null,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: () {
                            final next = !_compactRows;
                            setState(() => _compactRows = next);
                            _savePreference(_prefKeyCompactRows, next);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  key: const ValueKey('deploy_tickets_inspector_toggle_btn'),
                  tooltip: _inspectorOpen
                      ? 'Ocultar Inspector (Ctrl+I)'
                      : 'Mostrar Inspector (Ctrl+I)',
                  icon: Icon(
                    _inspectorOpen
                        ? Icons.view_sidebar_rounded
                        : Icons.view_sidebar_outlined,
                    size: 18,
                    color: _inspectorOpen ? cs.primary : cs.onSurfaceVariant,
                  ),
                  style: IconButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(32, 32),
                    backgroundColor: _inspectorOpen
                        ? cs.primary.withValues(alpha: 0.12)
                        : null,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => _setInspectorOpen(!_inspectorOpen),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Configurar scripts SQL',
                  icon: Icon(
                    Icons.settings_outlined,
                    size: 18,
                    color: cs.onSurfaceVariant,
                  ),
                  style: IconButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(32, 32),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  onPressed: () => DeployScriptConfigDialog.show(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveFilterChipsBar(
    ColorScheme cs,
    Color divColor,
    bool isDark,
  ) {
    final chips = <Widget>[];

    Widget buildChip({
      required Key key,
      required IconData icon,
      required String label,
      required VoidCallback onRemove,
    }) {
      return Container(
        key: key,
        padding: const EdgeInsets.only(left: 7, right: 3, top: 2, bottom: 2),
        decoration: BoxDecoration(
          color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: cs.primary.withValues(alpha: isDark ? 0.38 : 0.25),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: cs.primary),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.9)
                      : cs.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 2),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: onRemove,
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  Icons.close_rounded,
                  size: 12,
                  color: cs.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (_autorizaCtrl.text.trim().isNotEmpty) {
      chips.add(
        buildChip(
          key: const ValueKey('active_filter_chip_autoriza'),
          icon: Icons.verified_user_outlined,
          label: 'Autoriza: ${_autorizaCtrl.text.trim()}',
          onRemove: () {
            setState(() => _autorizaCtrl.clear());
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
      );
    }
    if (_tipoSolicitudCtrl.text.trim().isNotEmpty) {
      chips.add(
        buildChip(
          key: const ValueKey('active_filter_chip_tipo'),
          icon: Icons.category_outlined,
          label: 'Tipo: ${_tipoSolicitudCtrl.text.trim()}',
          onRemove: () {
            setState(() => _tipoSolicitudCtrl.clear());
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
      );
    }
    if (_usuarioCreaCtrl.text.trim().isNotEmpty) {
      chips.add(
        buildChip(
          key: const ValueKey('active_filter_chip_usuario'),
          icon: Icons.person_outline_rounded,
          label: 'Usuario: ${_usuarioCreaCtrl.text.trim()}',
          onRemove: () {
            setState(() => _usuarioCreaCtrl.clear());
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
      );
    }
    if (_devOpsEstadosCtrl.text.trim().isNotEmpty) {
      chips.add(
        buildChip(
          key: const ValueKey('active_filter_chip_estados'),
          icon: Icons.flag_outlined,
          label: 'Estado: ${_devOpsEstadosCtrl.text.trim()}',
          onRemove: () {
            setState(() => _devOpsEstadosCtrl.clear());
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
      );
    }
    if (_devOpsWorkItemTypesCtrl.text.trim().isNotEmpty) {
      chips.add(
        buildChip(
          key: const ValueKey('active_filter_chip_tipos_wi'),
          icon: Icons.work_outline_rounded,
          label: 'Tipo WI: ${_devOpsWorkItemTypesCtrl.text.trim()}',
          onRemove: () {
            setState(() => _devOpsWorkItemTypesCtrl.clear());
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
      );
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Container(
      key: const ValueKey('deploy_tickets_active_filter_chips_bar'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 5, 14, 6),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF1A1C21)
            : cs.surfaceContainerLowest.withValues(alpha: 0.9),
        border: Border(bottom: BorderSide(color: divColor, width: 0.7)),
      ),
      child: Wrap(
        spacing: 6,
        runSpacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Activos:',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: cs.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
          ...chips,
        ],
      ),
    );
  }

  Widget _buildSidebarFieldLabel(String label, ColorScheme cs) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.55,
          color: cs.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildAdvancedFiltersSidebar(
    ColorScheme cs,
    Color divColor,
    bool isDark,
  ) {
    final inputBg = isDark
        ? cs.surfaceContainerHighest.withValues(alpha: 0.42)
        : cs.surface;
    final inputBorderColor = cs.outlineVariant.withValues(
      alpha: isDark ? 0.5 : 0.85,
    );
    final sidebarBg = isDark
        ? const Color(0xFF1A1B20)
        : const Color(0xFFF9FAFC);
    final advancedCount = _advancedActiveFiltersCount;

    return AnimatedBuilder(
      animation: _filtersSidebarAnimCtrl,
      builder: (context, child) {
        if (_filtersSidebarAnimCtrl.isDismissed && !_advancedFiltersExpanded) {
          return const SizedBox.shrink();
        }
        return RepaintBoundary(
          child: SlideTransition(
            position: _filtersSlideAnim,
            child: FadeTransition(opacity: _filtersFadeAnim, child: child),
          ),
        );
      },
      child: Container(
        key: const ValueKey('deploy_tickets_advanced_panel'),
        width: _filtersSidebarWidth,
        decoration: BoxDecoration(
          color: sidebarBg,
          border: Border(right: BorderSide(color: divColor, width: 0.9)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: isDark ? 0.42 : 0.16),
              blurRadius: 24,
              offset: const Offset(6, 0),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Cabecera del menú lateral de filtros
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
              decoration: BoxDecoration(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.025)
                    : cs.surfaceContainerLow,
                border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
              ),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, size: 15, color: cs.primary),
                  const SizedBox(width: 7),
                  const Expanded(
                    child: Text(
                      'Filtros avanzados',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (advancedCount > 0) ...[
                    Tooltip(
                      message: 'Limpiar filtros avanzados ($advancedCount)',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: _clearAdvancedFilters,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.filter_alt_off_rounded,
                                size: 12,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                'Reset ($advancedCount)',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: cs.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],
                  IconButton(
                    tooltip: 'Cerrar panel de filtros',
                    icon: const Icon(Icons.close_rounded, size: 16),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 26,
                      minHeight: 26,
                    ),
                    onPressed: () => _setAdvancedFiltersExpanded(false),
                  ),
                ],
              ),
            ),

            // Contenido desplazable con secciones ordenadas verticalmente
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                children: [
                  Row(
                    children: [
                      Icon(Icons.badge_outlined, size: 13.5, color: cs.primary),
                      const SizedBox(width: 6),
                      Text(
                        'METADATOS DEL TICKET',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.6,
                          color: cs.primary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),

                  // Autoriza + Creado por en fila de 2 columnas
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildSidebarFieldLabel('AUTORIZA (AUT)', cs),
                            SizedBox(
                              height: 32,
                              child: TextField(
                                controller: _autorizaCtrl,
                                onChanged: (_) => _onFilterChanged(),
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.2,
                                ),
                                decoration: _buildCompactFilterInputDecoration(
                                  cs: cs,
                                  inputBg: inputBg,
                                  inputBorderColor: inputBorderColor,
                                  isDark: isDark,
                                  hintText: 'Autoriza (AUT)...',
                                  prefixIcon: Icons.verified_user_outlined,
                                  prefixColor: cs.primary,
                                  showClear: _autorizaCtrl.text.isNotEmpty,
                                  clearTooltip: 'Limpiar autorizador',
                                  onClear: () {
                                    _autorizaCtrl.clear();
                                    _fetchTickets(resetPage: true);
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildSidebarFieldLabel('CREADO POR (USR)', cs),
                            SizedBox(
                              height: 32,
                              child: TextField(
                                controller: _usuarioCreaCtrl,
                                onChanged: (_) => _onFilterChanged(),
                                style: const TextStyle(
                                  fontSize: 12,
                                  height: 1.2,
                                ),
                                decoration: _buildCompactFilterInputDecoration(
                                  cs: cs,
                                  inputBg: inputBg,
                                  inputBorderColor: inputBorderColor,
                                  isDark: isDark,
                                  hintText: 'Creado por (USR)...',
                                  prefixIcon: Icons.person_outline_rounded,
                                  prefixColor: cs.primary,
                                  showClear: _usuarioCreaCtrl.text.isNotEmpty,
                                  clearTooltip: 'Limpiar creador',
                                  onClear: () {
                                    _usuarioCreaCtrl.clear();
                                    _fetchTickets(resetPage: true);
                                  },
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  _buildSidebarFieldLabel('TIPO DE SOLICITUD', cs),
                  SizedBox(
                    height: 32,
                    child: RawAutocomplete<String>(
                      textEditingController: _tipoSolicitudCtrl,
                      focusNode: _tipoSolicitudFocus,
                      optionsBuilder: (textEditingValue) {
                        final text = textEditingValue.text.trim().toLowerCase();
                        if (text.isEmpty) {
                          return _tipoSolicitudSugerencias;
                        }
                        return _tipoSolicitudSugerencias.where(
                          (opt) => opt.toLowerCase().contains(text),
                        );
                      },
                      onSelected: (selection) {
                        _tipoSolicitudCtrl.text = selection;
                        _onFilterChanged();
                      },
                      fieldViewBuilder:
                          (context, controller, focusNode, onFieldSubmitted) {
                            return TextField(
                              controller: controller,
                              focusNode: focusNode,
                              onChanged: (_) => _onFilterChanged(),
                              onSubmitted: (_) => onFieldSubmitted(),
                              style: const TextStyle(fontSize: 12, height: 1.2),
                              decoration: _buildCompactFilterInputDecoration(
                                cs: cs,
                                inputBg: inputBg,
                                inputBorderColor: inputBorderColor,
                                isDark: isDark,
                                hintText: 'Tipo de solicitud...',
                                prefixIcon: Icons.category_outlined,
                                prefixColor: cs.primary,
                                showClear: controller.text.isNotEmpty,
                                clearTooltip: 'Limpiar tipo de solicitud',
                                onClear: () {
                                  controller.clear();
                                  _fetchTickets(resetPage: true);
                                },
                              ),
                            );
                          },
                      optionsViewBuilder: (context, onSelected, options) {
                        return Align(
                          alignment: Alignment.topLeft,
                          child: Material(
                            elevation: 8,
                            color: isDark
                                ? cs.surfaceContainerHigh
                                : cs.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(color: divColor, width: 0.9),
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxHeight: 200,
                                maxWidth: 280,
                              ),
                              child: ListView.builder(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                shrinkWrap: true,
                                itemCount: options.length,
                                itemBuilder: (context, index) {
                                  final option = options.elementAt(index);
                                  return InkWell(
                                    onTap: () => onSelected(option),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 7,
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons
                                                .subdirectory_arrow_right_rounded,
                                            size: 13,
                                            color: cs.primary,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              option,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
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
                          ),
                        );
                      },
                    ),
                  ),

                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Divider(
                      height: 1,
                      thickness: 0.8,
                      color: divColor.withValues(alpha: 0.75),
                    ),
                  ),

                  // Sección 2: Azure DevOps
                  _buildDevOpsStateFilterRow(
                    cs,
                    inputBg,
                    inputBorderColor,
                    isDark,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickDate({required bool isDesde}) async {
    final now = DateTime.now();
    final initial = isDesde
        ? (_fechaDesde ?? _fechaHasta ?? _dateOnly(now))
        : (_fechaHasta ?? _fechaDesde ?? _dateOnly(now));
    final firstDate = DateTime(2015, 1, 1);
    final lastDate = DateTime(now.year + 2, 12, 31);
    final helpText = isDesde
        ? 'Fecha creación desde (YYYY-MM-DD)'
        : 'Fecha creación hasta (YYYY-MM-DD)';

    // Usar showFloatingDialog en lugar de showDatePicker directo porque
    // DeployTicketsBrowserDialog vive en un OverlayEntry (showFloatingWindow),
    // y el Navigator raíz donde monta showDatePicker quedaría por detrás.
    final picked = await showFloatingDialog<DateTime>(context, (ctx, close) {
      return _FloatingDatePickerContent(
        initialDate: initial,
        firstDate: firstDate,
        lastDate: lastDate,
        helpText: helpText,
        onCancel: () => close(null),
        onConfirm: (date) => close(date),
      );
    });
    if (picked == null || !mounted) return;
    final clean = _dateOnly(picked);
    final nextDesde = isDesde ? clean : _fechaDesde;
    final nextHasta = isDesde ? _fechaHasta : clean;
    if (nextDesde != null &&
        nextHasta != null &&
        nextDesde.isAfter(nextHasta)) {
      AppToast.warning(
        'La fecha "Desde" (${_formatIsoDate(nextDesde)}) no puede ser mayor que "Hasta" (${_formatIsoDate(nextHasta)}).',
      );
      return;
    }
    setState(() {
      _fechaDesde = nextDesde;
      _fechaHasta = nextHasta;
      _datePreset = 'custom';
    });
    _fetchTickets(resetPage: true);
  }

  void _applyDatePreset({int? days, int? months, bool clearAll = false}) {
    final today = _dateOnly(DateTime.now());
    setState(() {
      if (clearAll) {
        _fechaDesde = null;
        _fechaHasta = null;
        _datePreset = 'all';
      } else if (months != null) {
        _fechaDesde = DateTime(today.year, today.month - months, today.day);
        _fechaHasta = today;
        _datePreset = months == 3 ? '3m' : 'custom';
      } else if (days != null) {
        _fechaDesde = today.subtract(Duration(days: days));
        _fechaHasta = today;
        _datePreset = days == 30 ? '30d' : 'custom';
      }
    });
    _fetchTickets(resetPage: true);
  }

  Widget _buildDateRangeFilterRow(
    ColorScheme cs,
    Color inputBg,
    Color inputBorderColor,
    bool isDark,
  ) {
    final today = _dateOnly(DateTime.now());
    final isAll = _fechaDesde == null && _fechaHasta == null;
    final is30d =
        _isSameDay(_fechaDesde, today.subtract(const Duration(days: 30))) &&
        _isSameDay(_fechaHasta, today);
    final is3m =
        _isSameDay(
          _fechaDesde,
          DateTime(today.year, today.month - 3, today.day),
        ) &&
        _isSameDay(_fechaHasta, today);

    Widget buildDateSegment({
      required Key key,
      required String label,
      required DateTime? value,
      required VoidCallback onTap,
      required String tooltip,
    }) {
      final hasVal = value != null;
      return Tooltip(
        message: tooltip,
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  hasVal ? _formatIsoDate(value) : label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontFamily: hasVal ? 'monospace' : null,
                    fontWeight: hasVal ? FontWeight.w600 : FontWeight.w400,
                    color: hasVal
                        ? cs.onSurface
                        : cs.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget buildPresetChip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? cs.primary.withValues(alpha: isDark ? 0.25 : 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected
                  ? cs.primary.withValues(alpha: 0.55)
                  : Colors.transparent,
              width: 0.8,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? cs.primary : cs.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Cápsula Desde → Hasta
        Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(
            color: !isAll
                ? cs.primary.withValues(alpha: isDark ? 0.12 : 0.06)
                : inputBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: !isAll
                  ? cs.primary.withValues(alpha: 0.45)
                  : inputBorderColor,
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.date_range_rounded,
                size: 14.5,
                color: !isAll ? cs.primary : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 2),
              buildDateSegment(
                key: const ValueKey('deploy_tickets_fecha_desde_btn'),
                label: 'Desde',
                value: _fechaDesde,
                tooltip: 'Fecha creación desde (YYYY-MM-DD)',
                onTap: () => _pickDate(isDesde: true),
              ),
              Icon(
                Icons.arrow_forward_rounded,
                size: 12,
                color: cs.onSurfaceVariant.withValues(alpha: 0.6),
              ),
              buildDateSegment(
                key: const ValueKey('deploy_tickets_fecha_hasta_btn'),
                label: 'Hasta',
                value: _fechaHasta,
                tooltip: 'Fecha creación hasta (YYYY-MM-DD)',
                onTap: () => _pickDate(isDesde: false),
              ),
              if (!isAll) ...[
                const SizedBox(width: 2),
                Tooltip(
                  message: 'Quitar límite de fechas (ver todo)',
                  child: InkWell(
                    key: const ValueKey('deploy_tickets_fecha_clear_btn'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _applyDatePreset(clearAll: true),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        Icons.close_rounded,
                        size: 13.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),

        // Atajos rápidos de rango
        Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: inputBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: inputBorderColor, width: 0.9),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              buildPresetChip(
                key: const ValueKey('deploy_tickets_date_preset_30d'),
                label: '30 días',
                selected: is30d,
                onTap: () => _applyDatePreset(days: 30),
              ),
              const SizedBox(width: 2),
              buildPresetChip(
                key: const ValueKey('deploy_tickets_date_preset_3m'),
                label: '3 meses',
                selected: is3m,
                onTap: () => _applyDatePreset(months: 3),
              ),
              const SizedBox(width: 2),
              buildPresetChip(
                key: const ValueKey('deploy_tickets_date_preset_all'),
                label: 'Todo',
                selected: isAll,
                onTap: () => _applyDatePreset(clearAll: true),
              ),
            ],
          ),
        ),
      ],
    );
  }

  ({Color color, IconData icon}) _tipoSolicitudStyle(String tipo, bool isDark) {
    final lower = tipo.trim().toLowerCase();
    if (lower.contains('fresh')) {
      return (
        color: isDark ? Colors.lightBlueAccent.shade100 : Colors.blue.shade700,
        icon: Icons.support_agent_rounded,
      );
    }
    if (lower.contains('matriz')) {
      return (
        color: isDark
            ? Colors.deepPurpleAccent.shade100
            : Colors.deepPurple.shade600,
        icon: Icons.grid_on_rounded,
      );
    }
    if (lower.contains('mesa')) {
      return (
        color: isDark ? Colors.tealAccent.shade200 : Colors.teal.shade700,
        icon: Icons.headset_mic_outlined,
      );
    }
    if (lower.contains('sysid')) {
      return (
        color: isDark ? Colors.amber.shade300 : Colors.orange.shade800,
        icon: Icons.dns_outlined,
      );
    }
    if (lower.contains('satel')) {
      return (
        color: isDark ? Colors.pinkAccent.shade100 : Colors.pink.shade700,
        icon: Icons.satellite_alt_rounded,
      );
    }
    if (lower.contains('hotfix')) {
      return (
        color: isDark ? Colors.redAccent.shade100 : Colors.red.shade700,
        icon: Icons.local_fire_department_rounded,
      );
    }
    return (
      color: isDark ? Colors.indigoAccent.shade100 : Colors.indigo.shade600,
      icon: Icons.label_outline_rounded,
    );
  }

  Widget _buildTipoSolicitudBadge(
    String tipo,
    bool isDark, {
    bool compact = false,
  }) {
    final clean = tipo.trim();
    if (clean.isEmpty) return const SizedBox.shrink();
    final style = _tipoSolicitudStyle(clean, isDark);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 5.5 : 6.5,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: isDark ? 0.16 : 0.11),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: style.color.withValues(alpha: isDark ? 0.42 : 0.32),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(style.icon, size: compact ? 10.5 : 11.5, color: style.color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              clean,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10 : 10.5,
                fontWeight: FontWeight.w700,
                color: style.color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<String> _parseEstadoTokens(String raw) {
    return raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
  }

  Widget _buildDevOpsProjectBadge(String project, bool isDark) {
    final clean = project.trim();
    if (clean.isEmpty) return const SizedBox.shrink();
    final color = isDark
        ? Colors.indigoAccent.shade100
        : const Color(0xFF3949AB);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.1),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.42 : 0.3),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_outlined, size: 11, color: color),
          const SizedBox(width: 4),
          Text(
            clean,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDevOpsWorkItemTypeBadge(String workItemType, bool isDark) {
    final clean = workItemType.trim();
    if (clean.isEmpty) return const SizedBox.shrink();
    final lower = clean.toLowerCase();
    final Color color;
    final IconData icon;
    if (lower.contains('bug')) {
      color = isDark ? Colors.redAccent.shade100 : Colors.red.shade700;
      icon = Icons.bug_report_outlined;
    } else if (lower.contains('impediment')) {
      color = isDark
          ? Colors.deepOrangeAccent.shade100
          : Colors.deepOrange.shade700;
      icon = Icons.report_problem_outlined;
    } else if (lower.contains('mesa')) {
      color = isDark ? Colors.tealAccent.shade200 : Colors.teal.shade700;
      icon = Icons.support_agent_outlined;
    } else if (lower.contains('backlog')) {
      color = isDark
          ? Colors.lightBlueAccent.shade100
          : const Color(0xFF0078D4);
      icon = Icons.fact_check_outlined;
    } else {
      color = isDark ? Colors.purpleAccent.shade100 : Colors.purple.shade700;
      icon = Icons.work_outline_rounded;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.16 : 0.11),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: color.withValues(alpha: isDark ? 0.42 : 0.32),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              clean,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDevOpsStateFilterRow(
    ColorScheme cs,
    Color inputBg,
    Color inputBorderColor,
    bool isDark,
  ) {
    final isDefaultSirWeb = _isSingleDefaultSirWeb;
    final seenStates = <String>{};
    final quickStateOptions = <AzureDevOpsWorkItemStateOption>[];
    for (final st in _availableDevOpsStates) {
      final clean = st.name.trim();
      if (clean.isNotEmpty && seenStates.add(clean.toLowerCase())) {
        quickStateOptions.add(st);
      }
    }
    final selectedTypesLower = _devOpsWorkItemTypesCtrl.text
        .split(RegExp(r'[,;]'))
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    for (final typeOpt in _availableDevOpsWorkItemTypes) {
      if (selectedTypesLower.isNotEmpty &&
          !selectedTypesLower.contains(typeOpt.name.trim().toLowerCase())) {
        continue;
      }
      for (final st in typeOpt.states) {
        final clean = st.name.trim();
        if (clean.isNotEmpty && seenStates.add(clean.toLowerCase())) {
          quickStateOptions.add(st);
        }
      }
    }
    if (!_loadingDevOpsStates && quickStateOptions.isEmpty) {
      for (final s in _observedDevOpsStates) {
        final clean = s.trim();
        if (clean.isNotEmpty && seenStates.add(clean.toLowerCase())) {
          quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: clean));
        }
      }
    }
    if (!_loadingDevOpsStates && quickStateOptions.isEmpty && isDefaultSirWeb) {
      for (final fallback in const ['Nuevo', 'Desarrollo', 'Prueba', 'Hecho']) {
        if (seenStates.add(fallback.toLowerCase())) {
          quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: fallback));
        }
      }
    }

    final seenWiTypes = <String>{};
    final quickWiTypeOptions = <AzureDevOpsWorkItemTypeOption>[];
    for (final opt in _availableDevOpsWorkItemTypes) {
      final clean = opt.name.trim();
      if (clean.isNotEmpty && seenWiTypes.add(clean.toLowerCase())) {
        quickWiTypeOptions.add(opt);
      }
    }
    if (!_loadingDevOpsTypes && quickWiTypeOptions.isEmpty && isDefaultSirWeb) {
      for (final t in _defaultWorkItemTypes) {
        final clean = t.trim();
        if (clean.isNotEmpty && seenWiTypes.add(clean.toLowerCase())) {
          quickWiTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: clean));
        }
      }
    }
    if (!_loadingDevOpsTypes && quickWiTypeOptions.isEmpty) {
      for (final t in _observedDevOpsWorkItemTypes) {
        final clean = t.trim();
        if (clean.isNotEmpty && seenWiTypes.add(clean.toLowerCase())) {
          quickWiTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: clean));
        }
      }
    }

    const activePresetStates = ['Nuevo', 'Prueba', 'Desarrollo'];
    final hasActivePreset = quickStateOptions.any(
      (opt) => activePresetStates.any(
        (preset) => preset.toLowerCase() == opt.name.trim().toLowerCase(),
      ),
    );

    final devOpsAccent = isDark ? cs.primary : const Color(0xFF0078D4);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.cloud_outlined, size: 14, color: devOpsAccent),
            const SizedBox(width: 6),
            Text(
              'AZURE DEVOPS',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
                color: devOpsAccent,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _buildSidebarFieldLabel('PROYECTOS DEVOPS', cs),
        DevOpsProjectMultiSelector(
          triggerKey: const ValueKey('devops_project_selector'),
          availableProjects: _availableDevOpsProjects,
          selectedProjects: _selectedDevOpsProjects,
          loading: _loadingDevOpsProjects,
          onRefresh: () => unawaited(_loadAvailableDevOpsProjects()),
          onChanged: (projects) =>
              unawaited(_onDevOpsProjectsChanged(projects)),
        ),
        const SizedBox(height: 10),

        _buildSidebarFieldLabel('ESTADOS DEVOPS', cs),
        DevOpsStateMultiSelector(
          triggerKey: const ValueKey('devops_states_selector'),
          availableStates: quickStateOptions,
          selectedStates: _parseEstadoTokens(_devOpsEstadosCtrl.text),
          loading: _loadingDevOpsStates,
          placeholder: 'Todos los estados',
          presetLabel: hasActivePreset ? 'Activos' : null,
          presetStates: activePresetStates,
          onChanged: (states) {
            setState(() {
              _devOpsEstadosCtrl.text = states.join(', ');
            });
            unawaited(_saveFilters());
            _fetchTickets(resetPage: true);
          },
        ),
        const SizedBox(height: 10),

        _buildSidebarFieldLabel('TIPOS DE WORK ITEM', cs),
        DevOpsWorkItemTypeMultiSelector(
          triggerKey: const ValueKey('devops_work_item_types_selector'),
          availableTypes: quickWiTypeOptions,
          selectedTypes: _parseEstadoTokens(_devOpsWorkItemTypesCtrl.text),
          loading: _loadingDevOpsTypes,
          placeholder: 'Todos los tipos',
          onChanged: (types) => unawaited(_onDevOpsWorkItemTypesChanged(types)),
        ),
      ],
    );
  }

  Widget _buildFilterDropdown({
    required String label,
    required IconData prefixIcon,
    required String? value,
    required List<String?> items,
    required ColorScheme cs,
    required Color divColor,
    required Color inputBg,
    required bool isDark,
    bool isAmbiente = false,
    required ValueChanged<String?> onChanged,
  }) {
    final hasValue = value != null;
    final activeColor = isAmbiente && hasValue
        ? AmbienteSelector.colorForAmbiente(value)
        : (hasValue ? cs.primary : (isDark ? Colors.white60 : Colors.black54));

    return MenuAnchor(
      menuChildren: items.map((item) {
        final selected = item == value;
        if (item == null) {
          return MenuItemButton(
            trailingIcon: selected
                ? Icon(Icons.check_rounded, size: 14, color: cs.primary)
                : null,
            onPressed: () => onChanged(null),
            child: Text(
              'Todos ($label)',
              style: TextStyle(
                fontSize: 11.5,
                fontStyle: FontStyle.italic,
                color: isDark ? Colors.white54 : Colors.black54,
              ),
            ),
          );
        }

        final badgeColor = isAmbiente
            ? AmbienteSelector.colorForAmbiente(item)
            : cs.primary;

        return MenuItemButton(
          leadingIcon: Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: badgeColor,
              shape: BoxShape.circle,
            ),
          ),
          trailingIcon: selected
              ? Icon(Icons.check_rounded, size: 14, color: cs.primary)
              : null,
          onPressed: () => onChanged(item),
          child: Text(
            item,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white : const Color(0xFF1F2328),
            ),
          ),
        );
      }).toList(),
      builder: (context, menu, _) {
        return InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => menu.isOpen ? menu.close() : menu.open(),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: inputBg,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: hasValue ? cs.primary.withValues(alpha: 0.6) : divColor,
                width: 0.8,
              ),
            ),
            child: Row(
              children: [
                if (!hasValue) ...[
                  Icon(
                    prefixIcon,
                    size: 13,
                    color: isDark ? Colors.white38 : Colors.black38,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark ? Colors.white38 : Colors.black38,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ] else ...[
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: activeColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      value,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: activeColor,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 16,
                  color: isDark ? Colors.white54 : Colors.black45,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody(ColorScheme cs, Color divColor, bool isDark) {
    final Widget mainContent;
    final hasAnyVisible = _items.isNotEmpty || _pinnedTickets.isNotEmpty;
    final bool canShowInspector =
        !(_loading && !hasAnyVisible) && _error == null && hasAnyVisible;

    if (_loading && !hasAnyVisible) {
      mainContent = _buildSkeletonLoader(cs, divColor, isDark);
    } else if (_error != null) {
      mainContent = Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                color: Colors.red.shade400,
                size: 40,
              ),
              const SizedBox(height: 12),
              Text(
                'Ocurrió un error al cargar los tickets',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.red.shade400,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Reintentar'),
                onPressed: () => _fetchTickets(),
              ),
            ],
          ),
        ),
      );
    } else if (!hasAnyVisible) {
      mainContent = Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.08),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.inventory_2_outlined,
                  size: 44,
                  color: cs.primary,
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'No se encontraron tickets de despliegue',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Text(
                _hasActiveFilters
                    ? 'No hay registros que coincidan con los filtros aplicados.'
                    : 'Crea tu primera ficha de pase de cambios con el botón inferior.',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 14),
              if (_hasActiveFilters)
                OutlinedButton.icon(
                  icon: const Icon(Icons.filter_alt_off_rounded, size: 16),
                  label: const Text('Limpiar Filtros'),
                  onPressed: _clearFilters,
                )
              else
                FilledButton.icon(
                  icon: const Icon(Icons.add_rounded, size: 16),
                  label: const Text('Crear Ficha de Pase'),
                  onPressed: _openCreateDialog,
                ),
            ],
          ),
        ),
      );
    } else {
      final listOrGrid = _viewMode == DeployTicketViewMode.list
          ? _buildTicketsList(cs, divColor, isDark)
          : _buildGridView(cs, divColor, isDark);
      mainContent = AnimatedOpacity(
        opacity: _loading ? 0.55 : 1.0,
        duration: const Duration(milliseconds: 160),
        child: IgnorePointer(ignoring: _loading, child: listOrGrid),
      );
    }

    final showInspector = canShowInspector && _inspectorOpen;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxByRatio = (constraints.maxWidth * 0.85).clamp(
          _minInspectorWidth.clamp(260.0, constraints.maxWidth),
          _maxInspectorWidth,
        );
        final effectiveMax = (constraints.maxWidth - 24.0) < maxByRatio
            ? (constraints.maxWidth - 24.0)
            : maxByRatio;
        final safeMax = effectiveMax < 260.0 ? 260.0 : effectiveMax;
        final effectiveMin = _minInspectorWidth.clamp(260.0, safeMax);
        final effectiveWidth = _inspectorWidth.clamp(effectiveMin, safeMax);
        final maxAllowed = safeMax.clamp(effectiveMin, _maxInspectorWidth);

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fill(child: mainContent),
            // Backdrop modal semitransparente para cerrar el lateral al hacer clic fuera
            AnimatedBuilder(
              animation: Listenable.merge([
                _filtersSidebarAnimCtrl,
                _inspectorAnimCtrl,
              ]),
              builder: (context, _) {
                final inspectorT = canShowInspector
                    ? _inspectorAnimCtrl.value
                    : 0.0;
                final filtersT = _filtersSidebarAnimCtrl.value;
                final t = inspectorT > filtersT ? inspectorT : filtersT;
                final anyOpen =
                    _advancedFiltersExpanded ||
                    (canShowInspector && _inspectorOpen);
                if (t <= 0.001 && !anyOpen) {
                  return const SizedBox.shrink();
                }
                return Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !anyOpen,
                    child: GestureDetector(
                      key: const ValueKey('deploy_tickets_side_modal_backdrop'),
                      behavior: HitTestBehavior.opaque,
                      onTap: _closeActiveSideModal,
                      child: ColoredBox(
                        color: Colors.black.withValues(
                          alpha: (isDark ? 0.42 : 0.24) * t.clamp(0.0, 1.0),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
            // Drawer modal izquierdo: Filtros avanzados
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: _buildAdvancedFiltersSidebar(cs, divColor, isDark),
            ),
            // Drawer modal derecho: Inspector Ficha Local / Azure DevOps
            if (canShowInspector)
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                child: AnimatedBuilder(
                  animation: _inspectorAnimCtrl,
                  builder: (context, child) {
                    if (_inspectorAnimCtrl.isDismissed && !showInspector) {
                      return const SizedBox.shrink();
                    }
                    return RepaintBoundary(
                      child: SlideTransition(
                        position: _inspectorSlideAnim,
                        child: FadeTransition(
                          opacity: _inspectorFadeAnim,
                          child: child,
                        ),
                      ),
                    );
                  },
                  child: SizedBox(
                    height: constraints.maxHeight,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DevOpsPanelResizeHandle(
                          key: const ValueKey(
                            'deploy_tickets_inspector_resize_handle',
                          ),
                          onDrag: (dx) {
                            setState(() {
                              _inspectorWidth = (_inspectorWidth - dx).clamp(
                                _minInspectorWidth,
                                maxAllowed,
                              );
                            });
                          },
                          onDragEnd: () {
                            _savePreference(
                              _prefKeyInspectorWidth,
                              _inspectorWidth,
                            );
                          },
                          onDoubleTap: () {
                            setState(() {
                              _inspectorWidth = _defaultInspectorWidth;
                            });
                            _savePreference(
                              _prefKeyInspectorWidth,
                              _inspectorWidth,
                            );
                          },
                        ),
                        Container(
                          key: const ValueKey('deploy_tickets_inspector_panel'),
                          width: effectiveWidth,
                          decoration: BoxDecoration(
                            color: isDark
                                ? const Color(0xFF1E1E22)
                                : cs.surface,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: isDark ? 0.45 : 0.18,
                                ),
                                blurRadius: 24,
                                offset: const Offset(-6, 0),
                              ),
                            ],
                          ),
                          child: _buildTicketDetailPanel(cs, divColor, isDark),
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
  }

  Color _accentColorForTicket(DeployTicket ticket, String? devOpsState) {
    if (devOpsState != null && devOpsState.trim().isNotEmpty) {
      final lower = devOpsState.toLowerCase();
      if (lower.contains('hecho') ||
          lower.contains('cerrad') ||
          lower.contains('complet') ||
          lower.contains('done') ||
          lower.contains('closed')) {
        return Colors.green;
      }
      if (lower.contains('curso') ||
          lower.contains('progreso') ||
          lower.contains('activo') ||
          lower.contains('active') ||
          lower.contains('doing') ||
          lower.contains('desarrollo')) {
        return const Color(0xFF0078D4);
      }
      if (lower.contains('bloque') ||
          lower.contains('rechaz') ||
          lower.contains('removed')) {
        return Colors.redAccent;
      }
      return Colors.amber.shade700;
    }
    return AmbienteSelector.colorForAmbiente(ticket.databaseDestino ?? 'PROD');
  }

  DeployTicketCardMenuController _menuControllerForKey(String key) {
    return _ticketMenuControllers.putIfAbsent(
      key,
      () => DeployTicketCardMenuController(),
    );
  }

  Widget _buildSkeletonLoader(ColorScheme cs, Color divColor, bool isDark) {
    final baseColor = isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.06);
    final strongColor = isDark
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.1);

    Widget bar(double width, double height, {bool strong = false}) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: strong ? strongColor : baseColor,
          borderRadius: BorderRadius.circular(4),
        ),
      );
    }

    if (_viewMode == DeployTicketViewMode.grid) {
      return GridView.builder(
        key: const ValueKey('deploy_tickets_skeleton_loader'),
        padding: const EdgeInsets.all(12),
        physics: const NeverScrollableScrollPhysics(),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 400,
          mainAxisExtent: 210,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
        ),
        itemCount: 6,
        itemBuilder: (_, _) => Card(
          elevation: 0.5,
          color: isDark ? const Color(0xFF22242A) : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: divColor, width: 0.8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    bar(26, 26, strong: true),
                    const SizedBox(width: 8),
                    bar(84, 14, strong: true),
                    const Spacer(),
                    bar(74, 18),
                  ],
                ),
                const SizedBox(height: 12),
                bar(110, 18),
                const SizedBox(height: 10),
                bar(double.infinity, 12),
                const SizedBox(height: 6),
                bar(160, 12),
                const Spacer(),
                Row(
                  children: [
                    bar(70, 11),
                    const Spacer(),
                    bar(136, 26, strong: true),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return ListView.separated(
      key: const ValueKey('deploy_tickets_skeleton_loader'),
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 7,
      separatorBuilder: (_, _) =>
          Divider(height: 1, thickness: 0.8, color: divColor),
      itemBuilder: (_, index) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            bar(38, 38, strong: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      bar(72, 14, strong: true),
                      const SizedBox(width: 8),
                      bar(88, 18),
                      const SizedBox(width: 6),
                      bar(64, 18),
                      const SizedBox(width: 6),
                      bar(92, 18),
                    ],
                  ),
                  const SizedBox(height: 8),
                  bar(index.isEven ? 320 : 250, 12),
                  const SizedBox(height: 6),
                  bar(210, 10),
                ],
              ),
            ),
            const SizedBox(width: 12),
            bar(168, 30, strong: true),
          ],
        ),
      ),
    );
  }

  String _groupLabelForTicket(DeployTicket ticket) {
    switch (_groupBy) {
      case DeployTicketGroupBy.none:
        return '';
      case DeployTicketGroupBy.devOpsState:
        final state = _consolidatedFor(ticket)?.workItem?.state.trim();
        return (state != null && state.isNotEmpty)
            ? state
            : 'Sin estado DevOps';
      case DeployTicketGroupBy.destinationEnv:
        final dest = ticket.databaseDestino?.trim();
        return (dest != null && dest.isNotEmpty) ? dest : 'PROD';
      case DeployTicketGroupBy.project:
        final wi = _consolidatedFor(ticket)?.workItem;
        return resolveAzureDevOpsProjectName(
              project: wi?.project,
              areaPath: wi?.areaPath,
              url: wi?.webUrl ?? ticket.url,
            ) ??
            'Sin proyecto';
    }
  }

  Widget _buildEnvFlowPill(String origin, String destination, bool isDark) {
    final originColor = AmbienteSelector.colorForAmbiente(origin);
    final destColor = AmbienteSelector.colorForAmbiente(destination);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.045)
            : Colors.black.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: destColor.withValues(alpha: isDark ? 0.42 : 0.35),
          width: 0.8,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            origin,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: originColor,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Icon(
              Icons.arrow_forward_rounded,
              size: 10,
              color: isDark ? Colors.white54 : Colors.black45,
            ),
          ),
          Text(
            destination,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              color: destColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOutOfFilterBadge(bool isDark) {
    final accent = isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    return Tooltip(
      message:
          'Este ticket está anclado y no coincide con los filtros actuales',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: isDark ? 0.16 : 0.11),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(
            color: accent.withValues(alpha: isDark ? 0.36 : 0.28),
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.push_pin_rounded, size: 10, color: accent),
            const SizedBox(width: 3),
            Text(
              'Fuera de filtro',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                color: accent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPinnedSectionEmptyFilterBanner(
    ColorScheme cs,
    Color divColor,
    bool isDark,
  ) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F222A) : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: divColor, width: 0.9),
      ),
      child: Row(
        children: [
          Icon(Icons.filter_alt_outlined, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _hasActiveFilters
                  ? 'No hay otros tickets que coincidan con los filtros aplicados.'
                  : 'No hay otros tickets en esta página.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
          if (_hasActiveFilters) ...[
            const SizedBox(width: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.filter_alt_off_rounded, size: 14),
              label: const Text('Limpiar Filtros'),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                textStyle: const TextStyle(fontSize: 11.5),
              ),
              onPressed: _clearFilters,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResultsSectionHeader(int count, ColorScheme cs, Color divColor) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
      child: Row(
        children: [
          Icon(
            Icons.list_alt_rounded,
            size: 13,
            color: cs.onSurfaceVariant.withValues(alpha: 0.8),
          ),
          const SizedBox(width: 6),
          Text(
            'Resultados ($count)',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.35,
              color: cs.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Divider(
              height: 1,
              thickness: 0.8,
              color: divColor.withValues(alpha: 0.8),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTicketsList(ColorScheme cs, Color divColor, bool isDark) {
    final pinned = _pinnedTickets;
    final unpinned = _unpinnedItems;
    final pinnedAccent = isDark ? Colors.amber.shade400 : Colors.amber.shade700;
    final canReorderPinned = pinned.length > 1;

    final unpinnedEntries = <Object>[];

    if (unpinned.isEmpty && pinned.isNotEmpty && _items.isEmpty) {
      unpinnedEntries.add('__empty_filtered__');
    } else if (_groupBy != DeployTicketGroupBy.none) {
      final grouped = <String, List<DeployTicket>>{};
      for (final t in unpinned) {
        final label = _groupLabelForTicket(t);
        grouped.putIfAbsent(label, () => []).add(t);
      }
      for (final entry in grouped.entries) {
        final collapseKey = '${_groupBy.name}:${entry.key}';
        final isCollapsed = _collapsedGroups.contains(collapseKey);
        unpinnedEntries.add((entry.key, entry.value.length, entry.value.first));
        if (!isCollapsed) {
          unpinnedEntries.addAll(entry.value);
        }
      }
    } else {
      if (pinned.isNotEmpty && unpinned.isNotEmpty) {
        unpinnedEntries.add('__results_header__');
      }
      unpinnedEntries.addAll(unpinned);
    }

    final categoryIcon = _groupBy == DeployTicketGroupBy.project
        ? Icons.folder_rounded
        : _groupBy == DeployTicketGroupBy.devOpsState
        ? Icons.flag_rounded
        : Icons.dns_rounded;

    return CustomScrollView(
      cacheExtent: 500,
      slivers: [
        if (pinned.isNotEmpty)
          SliverToBoxAdapter(
            child: DeployTicketGroupHeader(
              headerKey: const ValueKey('pinned_tickets_section_header'),
              label: 'Anclados',
              count: pinned.length,
              singularUnit: 'ticket',
              pluralUnit: 'tickets',
              accent: pinnedAccent,
              categoryIcon: Icons.push_pin_rounded,
              collapsed: _pinnedSectionCollapsed,
              isFirst: true,
              rounded: false,
              trailingHint: canReorderPinned ? 'Arrastra para ordenar' : null,
              onToggleCollapsed: () {
                setState(() {
                  _pinnedSectionCollapsed = !_pinnedSectionCollapsed;
                });
              },
            ),
          ),
        if (pinned.isNotEmpty && !_pinnedSectionCollapsed)
          SliverReorderableList(
            itemCount: pinned.length,
            onReorderItem: _onMovePinnedTicket,
            proxyDecorator: (child, index, animation) {
              return AnimatedBuilder(
                animation: animation,
                builder: (context, child) {
                  final t = Curves.easeOutCubic.transform(animation.value);
                  return Material(
                    elevation: 6 * t + 2,
                    color: isDark ? const Color(0xFF252730) : Colors.white,
                    shadowColor: Colors.black.withValues(
                      alpha: isDark ? 0.55 : 0.22,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                      side: BorderSide(
                        color: pinnedAccent.withValues(alpha: 0.75),
                        width: 1.2,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: child,
                  );
                },
                child: child,
              );
            },
            itemBuilder: (context, index) {
              final ticket = pinned[index];
              final rowKey = ValueKey(
                'pinned_ticket_row_${ticket.id.isNotEmpty ? ticket.id : index}',
              );
              return Column(
                key: rowKey,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTicketListRow(
                    ticket,
                    index,
                    cs,
                    divColor,
                    isDark,
                    pinnedIndex: canReorderPinned ? index : null,
                  ),
                  Divider(height: 1, thickness: 0.8, color: divColor),
                ],
              );
            },
          ),
        if (unpinnedEntries.isNotEmpty)
          SliverList(
            delegate: SliverChildBuilderDelegate((context, idx) {
              final item = unpinnedEntries[idx];
              if (item == '__empty_filtered__') {
                return _buildPinnedSectionEmptyFilterBanner(
                  cs,
                  divColor,
                  isDark,
                );
              }
              if (item == '__results_header__') {
                return _buildResultsSectionHeader(
                  unpinned.length,
                  cs,
                  divColor,
                );
              }
              if (item is (String, int, DeployTicket)) {
                final (label, count, sample) = item;
                final accent = _groupBy == DeployTicketGroupBy.devOpsState
                    ? _accentColorForTicket(sample, label)
                    : _groupBy == DeployTicketGroupBy.project
                    ? projectGroupAccentColor(label, isDark: isDark)
                    : AmbienteSelector.colorForAmbiente(label);
                final collapseKey = '${_groupBy.name}:$label';
                final isCollapsed = _collapsedGroups.contains(collapseKey);
                return DeployTicketGroupHeader(
                  headerKey: ValueKey('deploy_tickets_group_header_$label'),
                  label: label,
                  count: count,
                  singularUnit: 'ticket',
                  pluralUnit: 'tickets',
                  accent: accent,
                  categoryIcon: categoryIcon,
                  collapsed: isCollapsed,
                  isFirst: pinned.isEmpty && idx == 0,
                  rounded: false,
                  onToggleCollapsed: () => _toggleCollapsedGroup(collapseKey),
                );
              }
              final ticket = item as DeployTicket;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTicketListRow(ticket, idx, cs, divColor, isDark),
                  Divider(height: 1, thickness: 0.8, color: divColor),
                ],
              );
            }, childCount: unpinnedEntries.length),
          ),
      ],
    );
  }

  Widget _buildPinnedDragHandle({
    required DeployTicket ticket,
    required int pinnedIndex,
    required ColorScheme cs,
    required bool isDark,
    required bool highlighted,
    bool compact = false,
  }) {
    final handleColor = isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    return Tooltip(
      message: 'Arrastrar para reordenar anclado',
      child: ReorderableDragStartListener(
        key: ValueKey('ticket_pin_drag_handle_${ticket.id}'),
        index: pinnedIndex,
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 140),
            opacity: highlighted ? 0.95 : 0.45,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 2 : 3,
                vertical: compact ? 2 : 4,
              ),
              child: Icon(
                Icons.drag_indicator_rounded,
                size: compact ? 16 : 18,
                color: highlighted ? handleColor : cs.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTicketListRow(
    DeployTicket ticket,
    int index,
    ColorScheme cs,
    Color divColor,
    bool isDark, {
    int? pinnedIndex,
  }) {
    final itemKey = ticket.id.isNotEmpty
        ? ticket.id
        : '${ticket.numeroSolicitud}_$index';
    final isSelected = _selectedTicket?.id == ticket.id;
    final consolidated = _consolidatedFor(ticket);
    final wi = consolidated?.workItem;
    final wiId = _resolveWorkItemId(ticket);
    final isSyncing = _syncingTicketId == ticket.id;
    final devOpsUrl = wi?.webUrl ?? ticket.url;
    final accentColor = _accentColorForTicket(ticket, wi?.state);
    final menuController = _menuControllerForKey(itemKey);
    final isPinned = PinnedItemsService.isTicketPinned(ticket.id);
    final isOutOfFilter = isPinned && _isPinnedOutOfFilter(ticket);
    final pinnedAccent = isDark ? Colors.amber.shade400 : Colors.amber.shade700;

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (_hoveredTicketKeyNotifier.value != itemKey) {
            _hoveredTicketKeyNotifier.value = itemKey;
          }
        },
        onExit: (_) {
          if (_hoveredTicketKeyNotifier.value == itemKey) {
            _hoveredTicketKeyNotifier.value = null;
          }
        },
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (event.buttons == kSecondaryMouseButton) {
              menuController.showAt(event.position);
            }
          },
          child: ValueListenableBuilder<String?>(
            valueListenable: _hoveredTicketKeyNotifier,
            builder: (context, hoveredKey, _) {
              final isHovered = hoveredKey == itemKey;
              final leftBorderColor = isSelected
                  ? cs.primary
                  : isPinned
                  ? pinnedAccent.withValues(alpha: isHovered ? 0.95 : 0.72)
                  : accentColor.withValues(alpha: isHovered ? 0.95 : 0.55);
              final rowBgColor = isSelected
                  ? cs.primary.withValues(alpha: isDark ? 0.14 : 0.09)
                  : isHovered
                  ? (isPinned
                        ? pinnedAccent.withValues(alpha: isDark ? 0.09 : 0.06)
                        : cs.primary.withValues(alpha: isDark ? 0.06 : 0.04))
                  : isPinned
                  ? pinnedAccent.withValues(alpha: isDark ? 0.04 : 0.025)
                  : Colors.transparent;

              final actionsBar = _buildTicketActionsBar(
                ticket: ticket,
                wiId: wiId,
                devOpsUrl: devOpsUrl,
                isSyncing: isSyncing,
                cs: cs,
                divColor: divColor,
                isDark: isDark,
                compact: _compactRows,
                highlighted: isHovered || isSelected,
                menuController: menuController,
              );

              return AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                decoration: BoxDecoration(
                  color: rowBgColor,
                  border: Border(
                    left: BorderSide(
                      color: leftBorderColor,
                      width: isSelected ? 3.5 : 3,
                    ),
                  ),
                ),
                child: Material(
                  color: Colors.transparent,
                  child: _compactRows
                      ? InkWell(
                          hoverColor: Colors.transparent,
                          onTap: () => _handleTicketTap(ticket),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              pinnedIndex != null ? 6 : 12,
                              6,
                              12,
                              6,
                            ),
                            child: Row(
                              children: [
                                if (pinnedIndex != null) ...[
                                  _buildPinnedDragHandle(
                                    ticket: ticket,
                                    pinnedIndex: pinnedIndex,
                                    cs: cs,
                                    isDark: isDark,
                                    highlighted: isHovered || isSelected,
                                    compact: true,
                                  ),
                                  const SizedBox(width: 2),
                                ],
                                _buildCopyableTicketNumber(
                                  ticket,
                                  fontSize: 12.5,
                                ),
                                const SizedBox(width: 6),
                                _buildTipoSolicitudBadge(
                                  ticket.tipoSolicitud,
                                  isDark,
                                  compact: true,
                                ),
                                if (consolidated != null) ...[
                                  const SizedBox(width: 6),
                                  DevOpsLinkStatusBadge(
                                    estadoVinculo: consolidated.estadoVinculo,
                                    workItemId: consolidated.workItemId,
                                  ),
                                ] else if (wiId != null) ...[
                                  const SizedBox(width: 6),
                                  DevOpsLinkStatusBadge(
                                    estadoVinculo: 'Vinculado',
                                    workItemId: wiId,
                                  ),
                                ],
                                if (wi != null) ...[
                                  const SizedBox(width: 6),
                                  DevOpsStateBadge(state: wi.state),
                                ],
                                const SizedBox(width: 6),
                                _buildEnvFlowPill(
                                  ticket.database ?? 'DESA',
                                  ticket.databaseDestino ?? 'PROD',
                                  isDark,
                                ),
                                if (isOutOfFilter) ...[
                                  const SizedBox(width: 6),
                                  _buildOutOfFilterBadge(isDark),
                                ],
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    wi != null && wi.title.trim().isNotEmpty
                                        ? wi.title
                                        : 'Autoriza: ${ticket.autoriza.isNotEmpty ? ticket.autoriza : '-'}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: cs.onSurface.withValues(
                                        alpha: 0.85,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                actionsBar,
                              ],
                            ),
                          ),
                        )
                      : ListTile(
                          selected: isSelected,
                          selectedTileColor: Colors.transparent,
                          hoverColor: Colors.transparent,
                          contentPadding: EdgeInsets.fromLTRB(
                            pinnedIndex != null ? 6 : 14,
                            2,
                            12,
                            2,
                          ),
                          leading: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (pinnedIndex != null) ...[
                                _buildPinnedDragHandle(
                                  ticket: ticket,
                                  pinnedIndex: pinnedIndex,
                                  cs: cs,
                                  isDark: isDark,
                                  highlighted: isHovered || isSelected,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? cs.primary
                                      : isPinned
                                      ? pinnedAccent.withValues(
                                          alpha: isDark ? 0.18 : 0.13,
                                        )
                                      : cs.primary.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Icon(
                                  isPinned
                                      ? Icons.push_pin_rounded
                                      : Icons.assignment_turned_in_outlined,
                                  size: isPinned ? 18 : 20,
                                  color: isSelected
                                      ? Colors.white
                                      : isPinned
                                      ? pinnedAccent
                                      : cs.primary,
                                ),
                              ),
                            ],
                          ),
                          title: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _buildCopyableTicketNumber(ticket),
                              _buildTipoSolicitudBadge(
                                ticket.tipoSolicitud,
                                isDark,
                              ),
                              if (consolidated != null)
                                DevOpsLinkStatusBadge(
                                  estadoVinculo: consolidated.estadoVinculo,
                                  workItemId: consolidated.workItemId,
                                )
                              else if (wiId != null)
                                DevOpsLinkStatusBadge(
                                  estadoVinculo: 'Vinculado',
                                  workItemId: wiId,
                                ),
                              if (wi != null) DevOpsStateBadge(state: wi.state),
                              _buildEnvFlowPill(
                                ticket.database ?? 'DESA',
                                ticket.databaseDestino ?? 'PROD',
                                isDark,
                              ),
                              if (isOutOfFilter) _buildOutOfFilterBadge(isDark),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 4.0),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (wi != null && wi.title.trim().isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 3),
                                    child: Text(
                                      wi.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSurface,
                                      ),
                                    ),
                                  ),
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Row(
                                    children: [
                                      if (wi != null &&
                                          (wi.project?.trim().isNotEmpty ??
                                              false)) ...[
                                        _buildDevOpsProjectBadge(
                                          wi.project!,
                                          isDark,
                                        ),
                                        const SizedBox(width: 8),
                                      ],
                                      if (wi != null &&
                                          wi.workItemType
                                              .trim()
                                              .isNotEmpty) ...[
                                        Text(
                                          wi.workItemType,
                                          style: TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w500,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                        const Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: 6,
                                          ),
                                          child: Text(
                                            '·',
                                            style: TextStyle(
                                              color: Colors.grey,
                                            ),
                                          ),
                                        ),
                                      ],
                                      Icon(
                                        Icons.person_outline,
                                        size: 13,
                                        color: Colors.grey.shade500,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Autoriza: ${ticket.autoriza.isNotEmpty ? ticket.autoriza : '-'}',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      const SizedBox(width: 12),
                                      Icon(
                                        Icons.layers_outlined,
                                        size: 13,
                                        color: Colors.grey.shade500,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        '${_countArtifacts(ticket)} artefactos',
                                        style: const TextStyle(fontSize: 11.5),
                                      ),
                                      if (wi?.assignedTo != null &&
                                          wi!.assignedTo!
                                              .trim()
                                              .isNotEmpty) ...[
                                        const SizedBox(width: 12),
                                        Icon(
                                          Icons.engineering_outlined,
                                          size: 12.5,
                                          color: Colors.grey.shade500,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          wi.assignedTo!,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey,
                                          ),
                                        ),
                                      ],
                                      if (ticket.fechaCreacion != null) ...[
                                        const SizedBox(width: 12),
                                        Icon(
                                          Icons.calendar_today_outlined,
                                          size: 12,
                                          color: Colors.grey.shade500,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          ticket.fechaCreacion!
                                              .toLocal()
                                              .toString()
                                              .split(' ')
                                              .first,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (consolidated?.advertencia != null &&
                                    consolidated!.advertencia!
                                        .trim()
                                        .isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 3),
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons.warning_amber_rounded,
                                          size: 13,
                                          color: Colors.orange,
                                        ),
                                        const SizedBox(width: 4),
                                        Expanded(
                                          child: Text(
                                            consolidated.advertencia!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              color: Colors.orange,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          trailing: actionsBar,
                          onTap: () => _handleTicketTap(ticket),
                        ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildTicketActionsBar({
    required DeployTicket ticket,
    required int? wiId,
    required String? devOpsUrl,
    required bool isSyncing,
    required ColorScheme cs,
    required Color divColor,
    required bool isDark,
    bool compact = false,
    bool highlighted = false,
    DeployTicketCardMenuController? menuController,
  }) {
    final hasUrl = devOpsUrl != null && devOpsUrl.trim().isNotEmpty;
    final showCert = wiId != null && _hasCertificationCommentBox(ticket);
    final hasDevOpsGroup = wiId != null || hasUrl;
    final canDelete = _canDeleteTicket(ticket);
    final isPinned =
        ticket.id.isNotEmpty && PinnedItemsService.isTicketPinned(ticket.id);
    final iconSize = compact ? 14.5 : 16.0;
    final btnSize = compact ? 25.0 : 28.0;
    final mutedColor = cs.onSurfaceVariant.withValues(
      alpha: isDark ? 0.68 : 0.65,
    );
    final pinnedColor = isDark ? Colors.amber.shade400 : Colors.amber.shade700;

    Color tone(Color semanticColor) => highlighted ? semanticColor : mutedColor;

    // Slot de ancho/alto fijo para evitar cualquier salto horizontal al
    // mostrarse u ocultarse iconos condicionales o por demanda.
    Widget actionSlot({required bool visible, required Widget child}) {
      return SizedBox(
        width: btnSize,
        height: btnSize,
        child: visible ? Center(child: child) : const SizedBox.shrink(),
      );
    }

    Widget buildDivider({bool visible = true}) {
      return SizedBox(
        width: compact ? 5 : 7,
        height: compact ? 14 : 16,
        child: visible
            ? Center(
                child: Container(
                  width: 1,
                  height: compact ? 14 : 16,
                  color: divColor.withValues(
                    alpha: highlighted
                        ? (isDark ? 0.85 : 1.0)
                        : (isDark ? 0.45 : 0.65),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      );
    }

    final onDemandOpacity = highlighted ? 1.0 : 0.62;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 3 : 4,
        vertical: compact ? 1.5 : 2,
      ),
      decoration: BoxDecoration(
        color: highlighted
            ? (isDark
                  ? Colors.white.withValues(alpha: 0.075)
                  : cs.surfaceContainerLow)
            : (isDark
                  ? Colors.white.withValues(alpha: 0.02)
                  : cs.surfaceContainerLow.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: cs.outlineVariant.withValues(
            alpha: highlighted ? (isDark ? 0.55 : 0.82) : (isDark ? 0.2 : 0.36),
          ),
          width: 0.8,
        ),
        boxShadow: highlighted
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.06),
                  blurRadius: 6,
                  offset: const Offset(0, 1),
                ),
              ]
            : null,
      ),
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.all(compact ? 3 : 4),
            minimumSize: Size(btnSize, btnSize),
            fixedSize: Size(btnSize, btnSize),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Slot fijo de Anclar (mantiene nitidez si el ticket está anclado)
            AnimatedOpacity(
              duration: const Duration(milliseconds: 140),
              opacity: isPinned ? 1.0 : onDemandOpacity,
              child: actionSlot(
                visible: ticket.id.isNotEmpty,
                child: IconButton(
                  key: ValueKey('ticket_pin_btn_${ticket.id}'),
                  tooltip: isPinned ? 'Desanclar ticket' : 'Anclar ticket',
                  icon: Icon(
                    isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                    size: iconSize,
                    color: isPinned ? pinnedColor : tone(pinnedColor),
                  ),
                  onPressed: () => _togglePinTicket(ticket),
                ),
              ),
            ),
            buildDivider(visible: ticket.id.isNotEmpty),
            // Grupo 1 (slots fijos): Azure DevOps y Enlace
            AnimatedOpacity(
              duration: const Duration(milliseconds: 140),
              opacity: onDemandOpacity,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  actionSlot(
                    visible: wiId != null,
                    child: IconButton(
                      tooltip: wiId != null
                          ? 'Analizar Work Item #$wiId con Copilot'
                          : '',
                      icon: Icon(
                        Icons.auto_awesome_rounded,
                        size: iconSize,
                        color: tone(cs.primary),
                      ),
                      onPressed: wiId != null
                          ? () => _openWorkItemCopilot(wiId, ticket: ticket)
                          : null,
                    ),
                  ),
                  actionSlot(
                    visible: wiId != null,
                    child: IconButton(
                      tooltip: wiId != null
                          ? 'Cambiar estado Work Item #$wiId'
                          : '',
                      icon: Icon(
                        Icons.published_with_changes_rounded,
                        size: iconSize,
                        color: tone(const Color(0xFF0078D4)),
                      ),
                      onPressed: wiId != null
                          ? () => _openQuickStateChangeDialog(ticket)
                          : null,
                    ),
                  ),
                  actionSlot(
                    visible: showCert,
                    child: IconButton(
                      tooltip: wiId != null
                          ? 'Certificación Work Item #$wiId'
                          : '',
                      icon: Icon(
                        Icons.verified_outlined,
                        size: iconSize,
                        color: tone(Colors.teal.shade400),
                      ),
                      onPressed: showCert
                          ? () => _openQuickCertificationDialog(ticket)
                          : null,
                    ),
                  ),
                  actionSlot(
                    visible: hasUrl,
                    child: IconButton(
                      tooltip: 'Abrir enlace del ticket (URL)',
                      icon: Icon(
                        Icons.open_in_new_rounded,
                        size: iconSize,
                        color: tone(Colors.cyan),
                      ),
                      onPressed: hasUrl
                          ? () => _openTicketUrl(devOpsUrl)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
            buildDivider(visible: hasDevOpsGroup),
            // Grupo 2 (slots fijos): Rama, Directorio destino y Edición
            AnimatedOpacity(
              duration: const Duration(milliseconds: 140),
              opacity: onDemandOpacity,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  actionSlot(
                    visible: true,
                    child: IconButton(
                      tooltip: 'Crear / Enlazar Hotfix en Git',
                      icon: Icon(
                        Icons.bolt_rounded,
                        size: iconSize,
                        color: tone(Colors.amber.shade700),
                      ),
                      onPressed: () => _createHotfixBranch(ticket),
                    ),
                  ),
                  actionSlot(
                    visible: true,
                    child: IconButton(
                      tooltip: 'Abrir directorio raíz destino',
                      icon: Icon(
                        Icons.folder_open_rounded,
                        size: iconSize,
                        color: tone(Colors.amber.shade600),
                      ),
                      onPressed: () => _openTicketRootDirectory(ticket),
                    ),
                  ),
                  actionSlot(
                    visible: true,
                    child: IconButton(
                      tooltip: 'Editar ticket',
                      icon: Icon(
                        Icons.edit_outlined,
                        size: iconSize,
                        color: highlighted ? cs.onSurface : mutedColor,
                      ),
                      onPressed: () => _openEditDialog(ticket),
                    ),
                  ),
                ],
              ),
            ),
            buildDivider(),
            // Menú contextual de acciones secundarias (siempre accesible)
            SizedBox(
              width: btnSize,
              height: btnSize,
              child: Center(
                child: DeployTicketCardMenu(
                  ticket: ticket,
                  menuController: menuController,
                  canPush: _canPushTicket(ticket),
                  hasRepository: _resolveRemoteRepoUrl(ticket).isNotEmpty,
                  iconSize: iconSize,
                  onAnalyzeWorkItem: wiId != null
                      ? () => _openWorkItemCopilot(wiId, ticket: ticket)
                      : null,
                  onTogglePin: ticket.id.isNotEmpty
                      ? () => _togglePinTicket(ticket)
                      : null,
                  isPinned: isPinned,
                  onCommentWorkItem: wiId != null
                      ? () => _openQuickCommentsDialog(ticket)
                      : null,
                  onUploadFilesToAzure: wiId != null
                      ? () => _uploadTicketFilesToAzure(ticket)
                      : null,
                  onSyncDevOps: ticket.id.isNotEmpty
                      ? () => _syncTicketWithDevOps(ticket)
                      : null,
                  isSyncing: isSyncing,
                  onPushHotfix: () => _pushHotfix(ticket),
                  onOpenRepository: () => _openRemoteRepository(ticket),
                  onExport: () => _exportDeployProduction(ticket),
                  onRegeneratePublishExcel: () =>
                      _regeneratePublishExcel(ticket),
                  onOpenPublishFolder: () => _openPublishFolder(ticket),
                  hasLastPublish: _ticketIdsWithLastPublish.contains(ticket.id),
                  onTransferDatabases: () =>
                      showDeployTicketTransferDialog(context, ticket: ticket),
                  onCreateFolder: () => _createTicketFolder(ticket),
                  onCopyIndex: () => _copyTicketIndexTxt(ticket),
                  onDelete: () => _confirmDelete(ticket),
                  canDelete: canDelete,
                  deleteDisabledReason:
                      'Solo el creador (${ticket.usuarioCrea}) puede eliminarlo',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridView(ColorScheme cs, Color divColor, bool isDark) {
    final pinned = _pinnedTickets;
    final unpinned = _unpinnedItems;
    final pinnedAccent = isDark ? Colors.amber.shade400 : Colors.amber.shade700;
    final canReorderPinned = pinned.length > 1;

    const gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 420,
      mainAxisExtent: 214,
      crossAxisSpacing: 10,
      mainAxisSpacing: 10,
    );

    if (pinned.isEmpty) {
      return GridView.builder(
        cacheExtent: 500,
        padding: const EdgeInsets.all(12),
        gridDelegate: gridDelegate,
        itemCount: unpinned.length,
        itemBuilder: (context, index) =>
            _buildTicketGridCard(unpinned[index], index, cs, divColor, isDark),
      );
    }

    return CustomScrollView(
      cacheExtent: 500,
      slivers: [
        SliverToBoxAdapter(
          child: DeployTicketGroupHeader(
            headerKey: const ValueKey('pinned_tickets_section_header'),
            label: 'Anclados',
            count: pinned.length,
            singularUnit: 'ticket',
            pluralUnit: 'tickets',
            accent: pinnedAccent,
            categoryIcon: Icons.push_pin_rounded,
            collapsed: _pinnedSectionCollapsed,
            isFirst: true,
            rounded: false,
            trailingHint: canReorderPinned ? 'Arrastra para ordenar' : null,
            onToggleCollapsed: () {
              setState(() {
                _pinnedSectionCollapsed = !_pinnedSectionCollapsed;
              });
            },
          ),
        ),
        if (!_pinnedSectionCollapsed)
          SliverPadding(
            padding: const EdgeInsets.all(12),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate((context, index) {
                final ticket = pinned[index];
                if (!canReorderPinned) {
                  return _buildTicketGridCard(
                    ticket,
                    index,
                    cs,
                    divColor,
                    isDark,
                  );
                }
                return DragTarget<int>(
                  key: ValueKey('pinned_ticket_card_drop_${ticket.id}'),
                  onWillAcceptWithDetails: (details) {
                    final accept = details.data != index;
                    if (accept && _hoveredPinnedDropIndex != index) {
                      setState(() => _hoveredPinnedDropIndex = index);
                    }
                    return accept;
                  },
                  onLeave: (_) {
                    if (_hoveredPinnedDropIndex == index) {
                      setState(() => _hoveredPinnedDropIndex = null);
                    }
                  },
                  onAcceptWithDetails: (details) {
                    if (_hoveredPinnedDropIndex != null) {
                      setState(() => _hoveredPinnedDropIndex = null);
                    }
                    unawaited(_onMovePinnedTicket(details.data, index));
                  },
                  builder: (context, candidateData, _) {
                    final isDropTarget =
                        candidateData.isNotEmpty ||
                        _hoveredPinnedDropIndex == index;
                    return _buildTicketGridCard(
                      ticket,
                      index,
                      cs,
                      divColor,
                      isDark,
                      pinnedIndex: index,
                      isDropTarget: isDropTarget,
                    );
                  },
                );
              }, childCount: pinned.length),
            ),
          ),
        if (unpinned.isEmpty && _items.isEmpty)
          SliverToBoxAdapter(
            child: _buildPinnedSectionEmptyFilterBanner(cs, divColor, isDark),
          )
        else if (unpinned.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: _buildResultsSectionHeader(unpinned.length, cs, divColor),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
            sliver: SliverGrid(
              gridDelegate: gridDelegate,
              delegate: SliverChildBuilderDelegate(
                (context, index) => _buildTicketGridCard(
                  unpinned[index],
                  index,
                  cs,
                  divColor,
                  isDark,
                ),
                childCount: unpinned.length,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTicketGridCard(
    DeployTicket ticket,
    int index,
    ColorScheme cs,
    Color divColor,
    bool isDark, {
    int? pinnedIndex,
    bool isDropTarget = false,
  }) {
    final itemKey = ticket.id.isNotEmpty
        ? ticket.id
        : '${ticket.numeroSolicitud}_$index';
    final isSelected = _selectedTicket?.id == ticket.id;
    final consolidated = _consolidatedFor(ticket);
    final wi = consolidated?.workItem;
    final wiId = _resolveWorkItemId(ticket);
    final isSyncing = _syncingTicketId == ticket.id;
    final devOpsUrl = wi?.webUrl ?? ticket.url;
    final accentColor = _accentColorForTicket(ticket, wi?.state);
    final menuController = _menuControllerForKey(itemKey);
    final isPinned = PinnedItemsService.isTicketPinned(ticket.id);
    final isOutOfFilter = isPinned && _isPinnedOutOfFilter(ticket);
    final pinnedAccent = isDark ? Colors.amber.shade400 : Colors.amber.shade700;
    final cardAccent = isPinned ? pinnedAccent : accentColor;

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          if (_hoveredTicketKeyNotifier.value != itemKey) {
            _hoveredTicketKeyNotifier.value = itemKey;
          }
        },
        onExit: (_) {
          if (_hoveredTicketKeyNotifier.value == itemKey) {
            _hoveredTicketKeyNotifier.value = null;
          }
        },
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (event.buttons == kSecondaryMouseButton) {
              menuController.showAt(event.position);
            }
          },
          child: ValueListenableBuilder<String?>(
            valueListenable: _hoveredTicketKeyNotifier,
            builder: (context, hoveredKey, _) {
              final isHovered = hoveredKey == itemKey;
              Widget? gridDragHandle;
              if (pinnedIndex != null) {
                gridDragHandle = Tooltip(
                  message: 'Arrastrar para reordenar anclado',
                  child: Draggable<int>(
                    key: ValueKey('ticket_pin_card_drag_handle_${ticket.id}'),
                    data: pinnedIndex,
                    onDragEnd: (_) {
                      if (_hoveredPinnedDropIndex != null && mounted) {
                        setState(() => _hoveredPinnedDropIndex = null);
                      }
                    },
                    feedback: Material(
                      elevation: 8,
                      borderRadius: BorderRadius.circular(10),
                      color: isDark ? const Color(0xFF282B34) : Colors.white,
                      child: Container(
                        width: 240,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: pinnedAccent.withValues(alpha: 0.85),
                            width: 1.4,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.push_pin_rounded,
                              size: 15,
                              color: pinnedAccent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                ticket.numeroSolicitud.isNotEmpty
                                    ? ticket.numeroSolicitud
                                    : '(Sin número)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    childWhenDragging: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        size: 16,
                        color: pinnedAccent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.grab,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 140),
                        opacity: (isHovered || isSelected) ? 0.95 : 0.45,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(
                            Icons.drag_indicator_rounded,
                            size: 16,
                            color: (isHovered || isSelected)
                                ? pinnedAccent
                                : cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }

              return Card(
                elevation: isDropTarget
                    ? 4
                    : isSelected
                    ? 3
                    : (isHovered ? 2 : 0.5),
                clipBehavior: Clip.antiAlias,
                color: isDropTarget
                    ? pinnedAccent.withValues(alpha: isDark ? 0.14 : 0.08)
                    : isSelected
                    ? cs.primary.withValues(alpha: 0.08)
                    : (isDark ? const Color(0xFF22242A) : Colors.white),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: BorderSide(
                    color: isDropTarget
                        ? pinnedAccent
                        : isSelected
                        ? cs.primary
                        : isHovered
                        ? cardAccent.withValues(alpha: 0.55)
                        : isPinned
                        ? pinnedAccent.withValues(alpha: isDark ? 0.35 : 0.28)
                        : divColor,
                    width: (isDropTarget || isSelected) ? 1.5 : 0.8,
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _handleTicketTap(ticket),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border(
                        left: BorderSide(
                          color: isSelected
                              ? cs.primary
                              : cardAccent.withValues(
                                  alpha: isHovered ? 0.95 : 0.7,
                                ),
                          width: 3,
                        ),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (gridDragHandle != null) ...[
                                gridDragHandle,
                                const SizedBox(width: 2),
                              ],
                              Container(
                                padding: const EdgeInsets.all(5),
                                decoration: BoxDecoration(
                                  color: isPinned
                                      ? pinnedAccent.withValues(
                                          alpha: isDark ? 0.18 : 0.13,
                                        )
                                      : cs.primary.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Icon(
                                  isPinned
                                      ? Icons.push_pin_rounded
                                      : Icons.assignment_outlined,
                                  size: 16,
                                  color: isPinned ? pinnedAccent : cs.primary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: _buildCopyableTicketNumber(ticket),
                                ),
                              ),
                              const SizedBox(width: 6),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 150,
                                ),
                                child: _buildTipoSolicitudBadge(
                                  ticket.tipoSolicitud,
                                  isDark,
                                  compact: true,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              _buildEnvFlowPill(
                                ticket.database ?? 'DESA',
                                ticket.databaseDestino ?? 'PROD',
                                isDark,
                              ),
                              if (isOutOfFilter) ...[
                                const SizedBox(width: 6),
                                _buildOutOfFilterBadge(isDark),
                              ],
                              const Spacer(),
                              Icon(
                                Icons.layers_outlined,
                                size: 11.5,
                                color: Colors.grey.shade500,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '${_countArtifacts(ticket)}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'v${ticket.version}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          if (consolidated != null || wiId != null) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              children: [
                                if (consolidated != null)
                                  DevOpsLinkStatusBadge(
                                    estadoVinculo: consolidated.estadoVinculo,
                                    workItemId: consolidated.workItemId,
                                  )
                                else if (wiId != null)
                                  DevOpsLinkStatusBadge(
                                    estadoVinculo: 'Vinculado',
                                    workItemId: wiId,
                                  ),
                                if (wi != null &&
                                    (wi.project?.trim().isNotEmpty ?? false))
                                  _buildDevOpsProjectBadge(wi.project!, isDark),
                                if (wi != null &&
                                    wi.workItemType.trim().isNotEmpty)
                                  _buildDevOpsWorkItemTypeBadge(
                                    wi.workItemType,
                                    isDark,
                                  ),
                                if (wi != null)
                                  DevOpsStateBadge(state: wi.state),
                              ],
                            ),
                          ],
                          const SizedBox(height: 6),
                          Text(
                            wi != null && wi.title.trim().isNotEmpty
                                ? wi.title
                                : 'Autoriza: ${ticket.autoriza.isNotEmpty ? ticket.autoriza : "-"}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: isDark ? Colors.white70 : Colors.black87,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const Spacer(),
                          Row(
                            children: [
                              if (ticket.fechaCreacion != null)
                                Expanded(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.calendar_today_outlined,
                                        size: 11,
                                        color: Colors.grey.shade500,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          ticket.fechaCreacion!
                                              .toLocal()
                                              .toString()
                                              .split(' ')
                                              .first,
                                          style: const TextStyle(
                                            fontSize: 10.5,
                                            color: Colors.grey,
                                          ),
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                const Spacer(),
                              const SizedBox(width: 6),
                              Flexible(
                                flex: 0,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerRight,
                                  child: _buildTicketActionsBar(
                                    ticket: ticket,
                                    wiId: wiId,
                                    devOpsUrl: devOpsUrl,
                                    isSyncing: isSyncing,
                                    cs: cs,
                                    divColor: divColor,
                                    isDark: isDark,
                                    compact: true,
                                    highlighted: isHovered || isSelected,
                                    menuController: menuController,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  int _countArtifacts(DeployTicket t) {
    return t.reglasNegocio.length +
        t.procedimientos.length +
        t.paquetes.length +
        t.funciones.length +
        t.sql.length +
        t.reverseSql.length +
        t.objetos.length +
        t.triggers.length +
        t.bloqueLogico.length;
  }

  Widget _buildTicketDetailPanel(ColorScheme cs, Color divColor, bool isDark) {
    final t = _selectedTicket;
    final resolvedWorkItemId = _resolveWorkItemId(t) ?? _focusedWorkItemId;

    return Material(
      color: isDark ? const Color(0xFF1B1D22) : Colors.grey.shade50,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Switch superior: Ficha Local / Azure DevOps + botón cerrar
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: isDark
                  ? const Color(0xFF21232A)
                  : cs.surfaceContainerLowest,
              border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: SegmentedButton<_InspectorMode>(
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    segments: [
                      const ButtonSegment(
                        value: _InspectorMode.local,
                        label: Text(
                          'Ficha Local',
                          style: TextStyle(fontSize: 11.5),
                        ),
                        icon: Icon(Icons.description_outlined, size: 14),
                      ),
                      ButtonSegment(
                        value: _InspectorMode.devOps,
                        label: Text(
                          resolvedWorkItemId != null
                              ? 'DevOps #$resolvedWorkItemId'
                              : 'Azure DevOps',
                          style: const TextStyle(fontSize: 11.5),
                          overflow: TextOverflow.ellipsis,
                        ),
                        icon: const Icon(Icons.cloud_outlined, size: 14),
                      ),
                    ],
                    selected: {_inspectorMode},
                    onSelectionChanged: (sel) {
                      setState(() => _inspectorMode = sel.first);
                    },
                  ),
                ),
                if (t != null && t.id.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  Builder(
                    builder: (_) {
                      final pinned = PinnedItemsService.isTicketPinned(t.id);
                      return IconButton(
                        key: const ValueKey('deploy_tickets_inspector_pin_btn'),
                        tooltip: pinned ? 'Desanclar ticket' : 'Anclar ticket',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          pinned
                              ? Icons.push_pin_rounded
                              : Icons.push_pin_outlined,
                          size: 17,
                          color: pinned
                              ? (isDark
                                    ? Colors.amber.shade400
                                    : Colors.amber.shade700)
                              : null,
                        ),
                        onPressed: () => _togglePinTicket(t),
                      );
                    },
                  ),
                ],
                if (resolvedWorkItemId != null) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    key: const ValueKey('deploy_tickets_inspector_expand_btn'),
                    tooltip: 'Abrir ticket Azure en modal amplio',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.open_in_full_rounded, size: 17),
                    onPressed: () =>
                        _openWorkItemInModal(resolvedWorkItemId, ticket: t),
                  ),
                ],
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Cerrar inspector',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 17),
                  onPressed: () => _setInspectorOpen(false),
                ),
              ],
            ),
          ),
          if (resolvedWorkItemId != null)
            _buildInspectorQuickActionsBar(
              ticket: t,
              workItemId: resolvedWorkItemId,
              cs: cs,
              divColor: divColor,
              isDark: isDark,
            ),
          Expanded(
            child: _inspectorMode == _InspectorMode.devOps
                ? _buildDevOpsInspectorContent(
                    t,
                    resolvedWorkItemId,
                    cs,
                    isDark,
                  )
                : _buildLocalInspectorContent(t, cs, divColor, isDark),
          ),
        ],
      ),
    );
  }

  Widget _buildInspectorQuickActionsBar({
    required DeployTicket? ticket,
    required int workItemId,
    required ColorScheme cs,
    required Color divColor,
    required bool isDark,
  }) {
    final showCert = _hasCertificationCommentBox(ticket);
    return Container(
      key: const ValueKey('deploy_tickets_inspector_quick_actions_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.025)
            : cs.surfaceContainerLow.withValues(alpha: 0.7),
        border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _buildInspectorQuickActionChip(
              key: const ValueKey('inspector_quick_state_btn'),
              icon: Icons.published_with_changes_rounded,
              color: const Color(0xFF0078D4),
              label: 'Estado',
              tooltip: 'Cambiar estado del Work Item #$workItemId',
              isDark: isDark,
              onPressed: () =>
                  _openQuickStateChangeForWorkItem(workItemId, ticket: ticket),
            ),
            if (showCert) ...[
              const SizedBox(width: 6),
              _buildInspectorQuickActionChip(
                key: const ValueKey('inspector_quick_cert_btn'),
                icon: Icons.verified_outlined,
                color: Colors.teal.shade400,
                label: 'Certificación',
                tooltip: 'Editar certificación del Work Item #$workItemId',
                isDark: isDark,
                onPressed: () => _openQuickCertificationForWorkItem(
                  workItemId,
                  ticket: ticket,
                ),
              ),
            ],
            const SizedBox(width: 6),
            _buildInspectorQuickActionChip(
              key: const ValueKey('inspector_quick_comments_btn'),
              icon: Icons.forum_outlined,
              color: Colors.amber.shade700,
              label: 'Comentarios',
              tooltip:
                  'Ver histórico y agregar comentarios al Work Item #$workItemId',
              isDark: isDark,
              onPressed: () =>
                  _openQuickCommentsForWorkItem(workItemId, ticket: ticket),
            ),
            const SizedBox(width: 6),
            _buildInspectorQuickActionChip(
              key: const ValueKey('inspector_quick_copilot_btn'),
              icon: Icons.auto_awesome_rounded,
              color: cs.primary,
              label: 'Analizar',
              tooltip: 'Analizar Work Item #$workItemId con Copilot',
              isDark: isDark,
              onPressed: () => _openWorkItemCopilot(workItemId, ticket: ticket),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInspectorQuickActionChip({
    Key? key,
    required IconData icon,
    required Color color,
    required String label,
    required String tooltip,
    required bool isDark,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: OutlinedButton.icon(
        key: key,
        onPressed: onPressed,
        icon: Icon(icon, size: 14, color: color),
        label: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white.withValues(alpha: 0.9) : color,
          ),
        ),
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          backgroundColor: color.withValues(alpha: isDark ? 0.14 : 0.08),
          side: BorderSide(
            color: color.withValues(alpha: isDark ? 0.42 : 0.32),
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    );
  }

  void _openWorkItemInModal(
    int workItemId, {
    DeployTicket? ticket,
    int initialTabIndex = 0,
  }) {
    final consolidated = _consolidatedFor(ticket);
    final rawTitle = consolidated?.workItem?.title.trim();
    final fallbackParts = <String>[
      if (ticket != null && ticket.tipoSolicitud.trim().isNotEmpty)
        ticket.tipoSolicitud.trim(),
      if (ticket != null && ticket.numeroSolicitud.trim().isNotEmpty)
        ticket.numeroSolicitud.trim(),
    ];
    final fallbackTitle = fallbackParts.isNotEmpty
        ? fallbackParts.join(' · ')
        : null;
    final title = (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : fallbackTitle;

    final wiProject = _resolveWorkItemProject(
      ticket != null ? _consolidatedFor(ticket)?.workItem : null,
    );
    _setInspectorOpen(false);
    showAzureDevOpsWorkItemWindow(
      context,
      workItemId: workItemId,
      title: title,
      ticketDespliegueId: ticket?.id,
      knownStates: _observedDevOpsStatesForProject(wiProject),
      initialTabIndex: initialTabIndex,
      onMutated: () {
        if (!mounted) return;
        setState(() => _devOpsInspectorRefreshTick++);
        _fetchDevOpsConsolidation(silent: true, forceRefresh: true);
      },
      onOpenLocalTicket: ticket != null ? () => _openEditDialog(ticket) : null,
    );
  }

  Widget _buildDevOpsInspectorContent(
    DeployTicket? ticket,
    int? workItemId,
    ColorScheme cs,
    bool isDark,
  ) {
    if (workItemId != null) {
      final wiProject = _resolveWorkItemProject(
        ticket != null ? _consolidatedFor(ticket)?.workItem : null,
      );
      return AzureDevOpsWorkItemPanel(
        key: ValueKey(
          'devops_wi_panel_${workItemId}_$_devOpsInspectorRefreshTick',
        ),
        workItemId: workItemId,
        ticketDespliegueId: ticket?.id,
        knownStates: _observedDevOpsStatesForProject(wiProject),
        onMutated: () =>
            _fetchDevOpsConsolidation(silent: true, forceRefresh: true),
        onOpenLocalTicket: ticket != null
            ? () => _openEditDialog(ticket)
            : null,
        onExpandToModal: (tabIndex) => _openWorkItemInModal(
          workItemId,
          ticket: ticket,
          initialTabIndex: tabIndex,
        ),
      );
    }

    final consolidated = _consolidatedFor(ticket);
    final isSyncing = ticket != null && _syncingTicketId == ticket.id;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.cloud_off_rounded, size: 32, color: cs.primary),
            ),
            const SizedBox(height: 12),
            Text(
              ticket == null
                  ? 'Selecciona un ticket para ver su Work Item'
                  : 'Sin Work Item de Azure DevOps vinculado',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              consolidated?.advertencia ??
                  (ticket == null
                      ? 'Al elegir un ticket vinculado podrás ver su estado, comentarios y pipelines aquí.'
                      : 'Sincroniza la ficha o agrega la URL del Work Item en la ficha local para vincularlo.'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
            if (ticket != null) ...[
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (ticket.id.isNotEmpty)
                    FilledButton.tonalIcon(
                      onPressed: isSyncing
                          ? null
                          : () => _syncTicketWithDevOps(ticket),
                      icon: isSyncing
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync_rounded, size: 15),
                      label: const Text('Sincronizar con DevOps'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () => _openEditDialog(ticket),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: const Text('Editar ficha'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            ValueListenableBuilder<AzureDevOpsAuthContext?>(
              valueListenable: AzureDevOpsAuthService.instance.authContext,
              builder: (context, authCtx, _) {
                if (authCtx != null) return const SizedBox.shrink();
                return TextButton.icon(
                  onPressed: _openAzureDevOpsAuthDialog,
                  icon: const Icon(Icons.vpn_key_rounded, size: 15),
                  label: const Text('Conectar Azure DevOps'),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocalInspectorContent(
    DeployTicket? t,
    ColorScheme cs,
    Color divColor,
    bool isDark,
  ) {
    if (t == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.touch_app_outlined, size: 36, color: cs.outlineVariant),
            const SizedBox(height: 8),
            const Text(
              'Selecciona un ticket para ver sus detalles',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCopyableTicketNumber(t, fontSize: 15),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _buildTipoSolicitudBadge(
                          t.tipoSolicitud,
                          isDark,
                          compact: true,
                        ),
                        Text(
                          'v${t.version}',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 0,
                  ),
                ),
                icon: const Icon(Icons.edit_outlined, size: 14),
                label: const Text('Editar', style: TextStyle(fontSize: 11.5)),
                onPressed: () => _openEditDialog(t),
              ),
            ],
          ),
        ),
        Container(
          height: 36,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: divColor, width: 0.8)),
          ),
          child: Row(
            children: [
              _buildInspectorTabButton(
                0,
                'Resumen',
                Icons.info_outline_rounded,
                cs,
              ),
              _buildInspectorTabButton(
                1,
                'Artefactos (${_countArtifacts(t)})',
                Icons.layers_outlined,
                cs,
              ),
              _buildInspectorTabButton(
                2,
                'index.txt',
                Icons.description_outlined,
                cs,
              ),
              _buildInspectorTabButton(
                3,
                'Notas (${t.noteIds.length})',
                Icons.sticky_note_2_outlined,
                cs,
              ),
            ],
          ),
        ),
        Expanded(
          child: _inspectorTab == 0
              ? _buildInspectorOverviewTab(t, divColor, isDark)
              : _inspectorTab == 1
              ? _buildInspectorArtifactsTab(t, cs)
              : _inspectorTab == 2
              ? _buildInspectorIndexTxtTab(t, cs, isDark)
              : _buildInspectorNotesTab(t, cs, isDark),
        ),
      ],
    );
  }

  Widget _buildInspectorTabButton(
    int index,
    String label,
    IconData icon,
    ColorScheme cs,
  ) {
    final active = _inspectorTab == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _inspectorTab = index),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? cs.primary : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: active ? cs.primary : Colors.grey),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: active ? FontWeight.bold : FontWeight.normal,
                    color: active ? cs.primary : Colors.grey,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInspectorOverviewTab(
    DeployTicket t,
    Color divColor,
    bool isDark,
  ) {
    final cs = Theme.of(context).colorScheme;
    final consolidated = _consolidatedFor(t);
    final wi = consolidated?.workItem;
    final totalArtifacts = _countArtifacts(t);
    final artifactEntries = <(String, int, Color)>[
      ('RN', t.reglasNegocio.length, Colors.amber),
      ('PROC', t.procedimientos.length, Colors.deepOrange),
      ('PCK', t.paquetes.length, Colors.blue),
      ('FUN', t.funciones.length, Colors.purple),
      ('SQL', t.sql.length, Colors.teal),
      ('RSQL', t.reverseSql.length, Colors.green),
      ('OBJ', t.objetos.length, Colors.indigo),
      ('TRG', t.triggers.length, Colors.orange),
      ('BLK', t.bloqueLogico.length, Colors.cyan),
    ];
    final nonEmptyArtifacts = artifactEntries.where((e) => e.$2 > 0).toList();
    final displayedArtifacts =
        _showEmptyArtifactCounters || nonEmptyArtifacts.isEmpty
        ? artifactEntries
        : nonEmptyArtifacts;

    return ListView(
      key: const ValueKey('inspector_overview_listview'),
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          key: const ValueKey('inspector_overview_summary_card'),
          padding: const EdgeInsets.all(10),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.white.withValues(alpha: 0.035)
                : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: divColor, width: 0.8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _buildEnvFlowPill(
                    t.database ?? 'DESA',
                    t.databaseDestino ?? 'PROD',
                    isDark,
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(5),
                    ),
                    child: Text(
                      'v${t.version}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: cs.primary,
                      ),
                    ),
                  ),
                  const Spacer(),
                  Icon(
                    Icons.layers_outlined,
                    size: 13,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '$totalArtifacts artefacto${totalArtifacts == 1 ? '' : 's'}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (wi != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    DevOpsStateBadge(state: wi.state),
                    if (wi.workItemType.trim().isNotEmpty)
                      Text(
                        wi.workItemType,
                        style: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (wi.title.trim().isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    wi.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurface,
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        _buildDetailRow(
          'Autoriza (AUT):',
          t.autoriza.isNotEmpty ? t.autoriza : '-',
        ),
        _buildDetailRow(
          'Base de Datos:',
          '${t.database ?? "DESA"} ➔ ${t.databaseDestino ?? "PROD"}',
        ),
        if (t.url != null && t.url!.isNotEmpty)
          _buildDetailRow(
            'URL Ticket:',
            t.url!,
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Abrir enlace en navegador',
                  icon: const Icon(
                    Icons.open_in_new_rounded,
                    size: 15,
                    color: Colors.cyan,
                  ),
                  onPressed: () => _openTicketUrl(t.url),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copiar enlace',
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: t.url!));
                    AppToast.success('URL copiada al portapapeles');
                  },
                ),
              ],
            ),
          ),
        if (t.usuarioCrea.isNotEmpty)
          _buildDetailRow('Creado por:', t.usuarioCrea),
        if (t.usuarioActualiza != null)
          _buildDetailRow('Modificado por:', t.usuarioActualiza!),
        if (t.fechaCreacion != null)
          _buildDetailRow(
            'Fecha Creación:',
            t.fechaCreacion!.toLocal().toString().split('.').first,
          ),
        if (t.rutaRepositorio != null && t.rutaRepositorio!.isNotEmpty)
          _buildDetailRow(
            'Repositorio Git:',
            t.rutaRepositorio!,
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Ir al repositorio en el navegador',
                  icon: const Icon(
                    Icons.public_rounded,
                    size: 15,
                    color: Colors.indigoAccent,
                  ),
                  onPressed: () => _openRemoteRepository(t),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copiar URL del repositorio',
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: t.rutaRepositorio!));
                    AppToast.success('URL del repositorio copiada');
                  },
                ),
              ],
            ),
          )
        else if (GitRepositoryConfigService()
            .getConfigSync()
            .rutaRepositorio
            .trim()
            .isNotEmpty)
          _buildDetailRow(
            'Repositorio Git (Global):',
            GitRepositoryConfigService().getConfigSync().rutaRepositorio,
            action: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Ir al repositorio en el navegador',
                  icon: const Icon(
                    Icons.public_rounded,
                    size: 15,
                    color: Colors.indigoAccent,
                  ),
                  onPressed: () => _openRemoteRepository(t),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Copiar URL del repositorio',
                  icon: const Icon(Icons.copy_rounded, size: 14),
                  onPressed: () {
                    final globalUrl = GitRepositoryConfigService()
                        .getConfigSync()
                        .rutaRepositorio;
                    Clipboard.setData(ClipboardData(text: globalUrl));
                    AppToast.success('URL del repositorio copiada');
                  },
                ),
              ],
            ),
          ),
        if (GitRepositoryConfigService()
            .resolveEffectiveLocalRepoPathSync(t)
            .isNotEmpty)
          _buildDetailRow(
            'Clon Git Local:',
            GitRepositoryConfigService().resolveEffectiveLocalRepoPathSync(t),
          ),
        if (t.rutaDirectorioLocal != null && t.rutaDirectorioLocal!.isNotEmpty)
          _buildDetailRow('Carpeta Archivos Ticket:', t.rutaDirectorioLocal!),
        const SizedBox(height: 14),
        Divider(color: divColor, height: 1),
        const SizedBox(height: 12),
        Row(
          children: [
            const Expanded(
              child: Text(
                'Resumen de Artefactos',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (nonEmptyArtifacts.isNotEmpty &&
                nonEmptyArtifacts.length < artifactEntries.length) ...[
              const SizedBox(width: 6),
              InkWell(
                key: const ValueKey('inspector_toggle_empty_artifacts_btn'),
                borderRadius: BorderRadius.circular(4),
                onTap: () => setState(
                  () =>
                      _showEmptyArtifactCounters = !_showEmptyArtifactCounters,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  child: Text(
                    _showEmptyArtifactCounters
                        ? 'Solo con datos'
                        : 'Mostrar todos',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final entry in displayedArtifacts)
              _buildCountBadge(entry.$1, entry.$2, entry.$3),
          ],
        ),
        const SizedBox(height: 16),
        Divider(color: divColor, height: 1),
        const SizedBox(height: 12),
        Text(
          'DESPLIEGUE GIT',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.7,
            color: cs.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.bolt_rounded, size: 15),
                label: const Text(
                  'Crear Hotfix',
                  style: TextStyle(fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.amber.shade700,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 9,
                  ),
                ),
                onPressed: () => _createHotfixBranch(t),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _canPushTicket(t)
                  ? FilledButton.icon(
                      icon: const Icon(Icons.rocket_launch_rounded, size: 15),
                      label: const Text(
                        'Push Hotfix',
                        style: TextStyle(fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.greenAccent.shade700,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                      ),
                      onPressed: () => _pushHotfix(t),
                    )
                  : OutlinedButton.icon(
                      icon: Icon(
                        Icons.rocket_launch_outlined,
                        size: 15,
                        color: isDark ? Colors.white38 : Colors.black38,
                      ),
                      label: Text(
                        'Push (Config.)',
                        style: TextStyle(
                          fontSize: 12,
                          color: isDark ? Colors.white38 : Colors.black38,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9,
                        ),
                      ),
                      onPressed: () => _createHotfixBranch(t),
                    ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          'HERRAMIENTAS DEL PASE',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.7,
            color: cs.onSurfaceVariant.withValues(alpha: 0.75),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              icon: Icon(
                Icons.public_rounded,
                size: 14,
                color: _resolveRemoteRepoUrl(t).isNotEmpty
                    ? Colors.indigoAccent
                    : (isDark ? Colors.white38 : Colors.black38),
              ),
              label: Text(
                'Ir al Repositorio',
                style: TextStyle(
                  fontSize: 11.5,
                  color: _resolveRemoteRepoUrl(t).isNotEmpty
                      ? null
                      : (isDark ? Colors.white38 : Colors.black38),
                ),
              ),
              onPressed: () => _openRemoteRepository(t),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              icon: const Icon(Icons.file_download_outlined, size: 14),
              label: const Text(
                'Exportar Pase',
                style: TextStyle(fontSize: 11.5),
              ),
              onPressed: () => _exportDeployProduction(t),
            ),
            if (extractAzureDevOpsWorkItemId(url: t.url) != null)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  foregroundColor: const Color(0xFF0078D4),
                  side: BorderSide(
                    color: const Color(0xFF0078D4).withValues(alpha: 0.45),
                  ),
                ),
                icon: const Icon(Icons.cloud_upload_outlined, size: 14),
                label: const Text(
                  'Subir a Azure',
                  style: TextStyle(fontSize: 11.5),
                ),
                onPressed: () => _uploadTicketFilesToAzure(t),
              ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              icon: const Icon(Icons.create_new_folder_outlined, size: 14),
              label: const Text(
                'Crear Directorio',
                style: TextStyle(fontSize: 11.5),
              ),
              onPressed: () => _createTicketFolder(t),
            ),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
              ),
              icon: const Icon(Icons.content_copy_rounded, size: 14),
              label: const Text(
                'Copiar index.txt',
                style: TextStyle(fontSize: 11.5),
              ),
              onPressed: () => _copyTicketIndexTxt(t),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCountBadge(String label, int count, Color color) {
    final isEmpty = count == 0;
    final effectiveColor = isEmpty ? Colors.grey : color;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: effectiveColor.withValues(alpha: isEmpty ? 0.08 : 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: effectiveColor.withValues(alpha: isEmpty ? 0.2 : 0.35),
          width: 0.8,
        ),
      ),
      child: Text(
        '$label: $count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: isEmpty ? FontWeight.w500 : FontWeight.w700,
          color: isEmpty ? Colors.grey : color,
        ),
      ),
    );
  }

  Widget _buildInspectorArtifactsTab(DeployTicket t, ColorScheme cs) {
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        _buildArtifactListTile(
          'Reglas de Negocio (RN)',
          t.reglasNegocio,
          Icons.bolt_outlined,
          Colors.amber,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'RN',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Procedimientos Almacenados (PROC)',
          t.procedimientos,
          Icons.data_usage_rounded,
          Colors.deepOrange,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'PROC',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Paquetes (PCK)',
          t.paquetes,
          Icons.folder_zip_outlined,
          Colors.blue,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'PCK',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Funciones (FUN)',
          t.funciones,
          Icons.functions_rounded,
          Colors.purple,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'FUN',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Scripts (SQL)',
          t.sqlNames,
          Icons.code_rounded,
          Colors.teal,
          onItemTap: (item) {
            ScriptCodeEditorDialog.show(
              context,
              title: 'Visor de Scripts SQL',
              scripts: t.sql,
              initialSelectedName: item,
              language: 'plsql',
              themeColor: Colors.teal.shade600,
              icon: Icons.code_rounded,
            );
          },
        ),
        _buildArtifactListTile(
          'Reverse SQL (RSQL)',
          t.reverseSqlNames,
          Icons.replay_circle_filled_rounded,
          Colors.green,
          onItemTap: (item) {
            final currentTicket = _selectedTicket?.id == t.id
                ? _selectedTicket!
                : t;
            final script = currentTicket.reverseSql.firstWhere(
              (s) => s.nombre == item,
              orElse: () => DeployTicketScript(nombre: item),
            );
            ReverseSqlConfigDialog.show(
              context,
              title: 'Detalle YAML RSQL: $item',
              initialYaml: script.contenido,
              scriptName: script.nombre,
              ambiente: currentTicket.database,
              referenceAmbiente: currentTicket.databaseDestino,
              onSave: (yaml, filePath, scriptName) =>
                  _saveReverseSqlFromArtifact(
                    currentTicket,
                    item,
                    yaml,
                    scriptName,
                  ),
            );
          },
        ),
        _buildArtifactListTile(
          'Objetos BD (OBJ)',
          t.objetos,
          Icons.view_in_ar_rounded,
          Colors.indigo,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'OBJ',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Triggers (TRG)',
          t.triggers,
          Icons.alarm_on_rounded,
          Colors.orange,
          onItemTap: (item) => openDeployTicketArtifact(
            context,
            categoria: 'TRG',
            nombre: item,
            ticketDatabase: t.database,
          ),
        ),
        _buildArtifactListTile(
          'Bloques Lógicos (BLK)',
          t.bloqueLogicoNames,
          Icons.widgets_outlined,
          Colors.cyan,
          onItemTap: (item) {
            ScriptCodeEditorDialog.show(
              context,
              title: 'Visor de Bloques Lógicos (BLK)',
              scripts: t.bloqueLogico,
              initialSelectedName: item,
              language: 'plsql',
              themeColor: Colors.cyan.shade700,
              icon: Icons.widgets_outlined,
            );
          },
        ),
      ],
    );
  }

  Widget _buildInspectorIndexTxtTab(
    DeployTicket t,
    ColorScheme cs,
    bool isDark,
  ) {
    final indexTxt = t.toIndexTxt();
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Text(
                'Previsualización index.txt',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 0,
                  ),
                ),
                icon: const Icon(Icons.copy_rounded, size: 14),
                label: const Text(
                  'Copiar todo',
                  style: TextStyle(fontSize: 11),
                ),
                onPressed: () => _copyTicketIndexTxt(t),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF141518)
                    : const Color(0xFFF0F2F5),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isDark
                      ? const Color(0xFF2C2D32)
                      : Colors.grey.shade300,
                  width: 0.8,
                ),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  indexTxt,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    height: 1.4,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInspectorNotesTab(DeployTicket t, ColorScheme cs, bool isDark) {
    return FutureBuilder<NotePage>(
      future: NoteService.instance.search(
        ticketDespliegueId: t.id,
        requestingUser: NoteService.currentUser,
      ),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }

        final notes = snapshot.data?.items ?? [];

        return Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'Notas vinculadas (${notes.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                  const Spacer(),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 0,
                      ),
                    ),
                    icon: const Icon(Icons.add, size: 14),
                    label: const Text(
                      'Nueva nota',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: () {
                      showNewNoteWindow(
                        context,
                        ticketDespliegueId: t.id,
                        tag: t.numeroSolicitud.isNotEmpty
                            ? 'Ticket-${t.numeroSolicitud}'
                            : null,
                        onSaved: ({silent = false}) {
                          setState(() {});
                          _fetchTickets();
                        },
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (notes.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.sticky_note_2_outlined,
                          size: 38,
                          color: Colors.grey.withValues(alpha: 0.4),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'No hay notas vinculadas a este ticket.',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade500,
                          ),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.post_add_rounded, size: 14),
                          label: const Text('Crear primera nota'),
                          onPressed: () {
                            showNewNoteWindow(
                              context,
                              ticketDespliegueId: t.id,
                              tag: t.numeroSolicitud.isNotEmpty
                                  ? 'Ticket-${t.numeroSolicitud}'
                                  : null,
                              onSaved: ({silent = false}) {
                                setState(() {});
                                _fetchTickets();
                              },
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                )
              else
                Expanded(
                  child: ListView.separated(
                    itemCount: notes.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, index) {
                      final item = notes[index];
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF1E2024)
                              : Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isDark
                                ? const Color(0xFF2C2D32)
                                : Colors.grey.shade300,
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.description_outlined,
                              size: 16,
                              color: Colors.blueAccent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.note.title.isEmpty
                                        ? 'Sin título'
                                        : item.note.title,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  if (item.note.tags.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 2),
                                      child: Text(
                                        item.note.tags
                                            .map((tg) => '#$tg')
                                            .join(' '),
                                        style: TextStyle(
                                          fontSize: 10,
                                          color: Colors.blueGrey.shade400,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Abrir nota en ventana flotante',
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 16,
                              ),
                              onPressed: () {
                                showNoteEditorWindow(
                                  context,
                                  item: item,
                                  onSaved: ({silent = false}) {
                                    setState(() {});
                                  },
                                );
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDetailRow(String label, String value, {Widget? action}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: Colors.grey,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
          ?action,
        ],
      ),
    );
  }

  Widget _buildArtifactListTile(
    String title,
    List<String> items,
    IconData icon,
    Color color, {
    ValueChanged<String>? onItemTap,
  }) {
    if (items.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: ExpansionTile(
        initiallyExpanded: true,
        tilePadding: EdgeInsets.zero,
        leading: Icon(icon, size: 18, color: color),
        title: Row(
          children: [
            Expanded(
              child: Text(
                '$title (${items.length})',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Tooltip(
              message: 'Copiar todos ($title)',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () async {
                  await Clipboard.setData(
                    ClipboardData(text: items.join(', ')),
                  );
                  AppToast.info(
                    '${items.length} elemento${items.length == 1 ? '' : 's'} de $title copiado${items.length == 1 ? '' : 's'}',
                  );
                },
                child: const Padding(
                  padding: EdgeInsets.all(4),
                  child: Icon(Icons.copy_all_rounded, size: 15),
                ),
              ),
            ),
          ],
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: items.map((item) {
                return Container(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: color.withValues(alpha: 0.3)),
                  ),
                  padding: const EdgeInsets.only(
                    left: 8,
                    right: 4,
                    top: 3,
                    bottom: 3,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: onItemTap != null ? () => onItemTap(item) : null,
                        child: Text(
                          item,
                          style: TextStyle(
                            fontSize: 11,
                            decoration: onItemTap != null
                                ? TextDecoration.underline
                                : TextDecoration.none,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      if (onItemTap != null) ...[
                        Tooltip(
                          message: 'Abrir "$item"',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () => onItemTap(item),
                            child: Padding(
                              padding: const EdgeInsets.all(2),
                              child: Icon(
                                Icons.open_in_new_rounded,
                                size: 12,
                                color: color,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                      ],
                      Tooltip(
                        message: 'Copiar "$item"',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () async {
                            await Clipboard.setData(ClipboardData(text: item));
                            AppToast.info('Copiado: $item');
                          },
                          child: const Padding(
                            padding: EdgeInsets.all(2),
                            child: Icon(Icons.content_copy_rounded, size: 12),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  String _formatUpdatedTime(DateTime dt) {
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  Widget _buildPaginationBar(ColorScheme cs, Color divColor, bool isDark) {
    Widget shortcutPill(String keys, String label) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4.5, vertical: 1),
            decoration: BoxDecoration(
              color: isDark
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: divColor.withValues(alpha: 0.9),
                width: 0.7,
              ),
            ),
            child: Text(
              keys,
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              color: cs.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF222328) : const Color(0xFFF6F8FA),
        border: Border(top: BorderSide(color: divColor)),
      ),
      child: Row(
        children: [
          // Zona izquierda: estado y última actualización
          Text(
            _items.isEmpty
                ? '0 registros'
                : 'Página $_page · ${_items.length} mostrados',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
              color: cs.onSurfaceVariant,
            ),
          ),
          if (_loading) ...[
            const SizedBox(width: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 11,
                  height: 11,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 5),
                Text(
                  'Actualizando...',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: cs.primary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ] else if (_lastUpdatedAt != null) ...[
            const SizedBox(width: 10),
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Colors.green,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              'Actualizado ${_formatUpdatedTime(_lastUpdatedAt!)}',
              key: const ValueKey('deploy_tickets_last_updated_label'),
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white54 : Colors.black45,
              ),
            ),
          ],
          // Zona central: leyenda discreta de atajos (solo cuando hay espacio)
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) {
                if (c.maxWidth < 310) return const SizedBox.shrink();
                return Center(
                  child: Wrap(
                    spacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      shortcutPill('↑↓', 'Navegar'),
                      shortcutPill('Enter', 'Inspector'),
                      shortcutPill('Ctrl+F', 'Buscar'),
                      shortcutPill('Click der.', 'Menú'),
                    ],
                  ),
                );
              },
            ),
          ),
          // Zona derecha: filas por página + controles de paginación en cápsula
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Filas:',
                style: TextStyle(
                  fontSize: 11,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
              const SizedBox(width: 4),
              MenuAnchor(
                menuChildren: [
                  for (final option in const [25, 50, 100])
                    MenuItemButton(
                      trailingIcon: option == _pageSize
                          ? Icon(
                              Icons.check_rounded,
                              size: 14,
                              color: cs.primary,
                            )
                          : null,
                      onPressed: () {
                        if (option != _pageSize) {
                          setState(() => _pageSize = option);
                          _fetchTickets(resetPage: true);
                        }
                      },
                      child: Text(
                        '$option',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: option == _pageSize
                              ? FontWeight.bold
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                ],
                builder: (context, menu, _) => InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => menu.isOpen ? menu.close() : menu.open(),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: isDark
                          ? Colors.white.withValues(alpha: 0.04)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: divColor, width: 0.8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '$_pageSize',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.bold,
                            color: isDark ? Colors.white : Colors.black87,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.arrow_drop_down_rounded,
                          size: 16,
                          color: isDark ? Colors.white70 : Colors.black54,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withValues(alpha: 0.04)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: divColor, width: 0.8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'Página anterior',
                      style: IconButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(26, 26),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.chevron_left_rounded, size: 18),
                      onPressed: _hasPrev && !_loading
                          ? () {
                              _page--;
                              _fetchTickets();
                            }
                          : null,
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        '$_page',
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Página siguiente',
                      style: IconButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(26, 26),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: const Icon(Icons.chevron_right_rounded, size: 18),
                      onPressed: _hasMore && !_loading
                          ? () {
                              _page++;
                              _fetchTickets();
                            }
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FloatingDatePickerContent extends StatefulWidget {
  const _FloatingDatePickerContent({
    required this.initialDate,
    required this.firstDate,
    required this.lastDate,
    required this.helpText,
    required this.onCancel,
    required this.onConfirm,
  });

  final DateTime initialDate;
  final DateTime firstDate;
  final DateTime lastDate;
  final String helpText;
  final VoidCallback onCancel;
  final ValueChanged<DateTime> onConfirm;

  @override
  State<_FloatingDatePickerContent> createState() =>
      _FloatingDatePickerContentState();
}

class _FloatingDatePickerContentState
    extends State<_FloatingDatePickerContent> {
  static const List<String> _weekdaysEs = [
    'Lunes',
    'Martes',
    'Miércoles',
    'Jueves',
    'Viernes',
    'Sábado',
    'Domingo',
  ];

  static const List<String> _monthsEs = [
    'ene',
    'feb',
    'mar',
    'abr',
    'may',
    'jun',
    'jul',
    'ago',
    'sep',
    'oct',
    'nov',
    'dic',
  ];

  late DateTime _selectedDate;
  late TextEditingController _isoCtrl;
  String? _inputError;
  int _calendarEpoch = 0;

  @override
  void initState() {
    super.initState();
    _selectedDate = widget.initialDate;
    _isoCtrl = TextEditingController(text: _formatIso(_selectedDate));
  }

  @override
  void dispose() {
    _isoCtrl.dispose();
    super.dispose();
  }

  String _formatIso(DateTime date) {
    final y = date.year.toString().padLeft(4, '0');
    final m = date.month.toString().padLeft(2, '0');
    final d = date.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatHuman(DateTime date) {
    final wd = _weekdaysEs[(date.weekday - 1).clamp(0, 6)];
    final mo = _monthsEs[(date.month - 1).clamp(0, 11)];
    return '$wd, ${date.day} $mo ${date.year}';
  }

  void _selectDate(DateTime date, {bool syncCalendar = false}) {
    final clean = DateTime(date.year, date.month, date.day);
    setState(() {
      _selectedDate = clean;
      _inputError = null;
      _isoCtrl.text = _formatIso(clean);
      if (syncCalendar) _calendarEpoch++;
    });
  }

  void _onManualIsoChanged(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() => _inputError = 'Ingresa una fecha YYYY-MM-DD');
      return;
    }
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(trimmed);
    if (match == null) {
      setState(() => _inputError = 'Formato esperado: YYYY-MM-DD');
      return;
    }
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final candidate = DateTime(year, month, day);
    if (candidate.year != year ||
        candidate.month != month ||
        candidate.day != day) {
      setState(() => _inputError = 'Fecha inválida');
      return;
    }
    if (candidate.isBefore(widget.firstDate) ||
        candidate.isAfter(widget.lastDate)) {
      setState(
        () => _inputError =
            'Fuera de rango (${_formatIso(widget.firstDate)} a ${_formatIso(widget.lastDate)})',
      );
      return;
    }
    setState(() {
      _selectedDate = candidate;
      _inputError = null;
      _calendarEpoch++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final today = DateTime.now();
    final todayClean = DateTime(today.year, today.month, today.day);
    final headerEndColor = Color.lerp(
      cs.primary,
      isDark ? Colors.black : const Color(0xFF003D73),
      0.38,
    )!;

    return Center(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.94, end: 1.0),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        builder: (context, scale, child) => Opacity(
          opacity: ((scale - 0.94) / 0.06).clamp(0.0, 1.0),
          child: Transform.scale(scale: scale, child: child),
        ),
        child: Container(
          key: const ValueKey('floating_date_picker_dialog'),
          width: 368,
          decoration: BoxDecoration(
            color: isDark ? cs.surfaceContainerHigh : cs.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.65),
              width: 1.0,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.45 : 0.14),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            color: Colors.transparent,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Cabecera estilo ConstellationHeader del sistema de diseño
                ConstellationHeader(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                  onDark: true,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(16),
                    topRight: Radius.circular(16),
                  ),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [cs.primary, headerEndColor],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.35),
                            width: 1.4,
                          ),
                        ),
                        child: const Icon(
                          Icons.calendar_month_rounded,
                          size: 20,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.helpText,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.85),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _formatIso(_selectedDate),
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                fontFamily: 'monospace',
                                letterSpacing: 0.4,
                              ),
                            ),
                            Text(
                              _formatHuman(_selectedDate),
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.82),
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: Colors.white70,
                        tooltip: 'Cerrar',
                        splashRadius: 18,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        onPressed: widget.onCancel,
                      ),
                    ],
                  ),
                ),

                // Barra de ingreso rápido YYYY-MM-DD + botón Hoy
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('floating_date_picker_iso_input'),
                          controller: _isoCtrl,
                          onChanged: _onManualIsoChanged,
                          onSubmitted: (_) {
                            if (_inputError == null) {
                              widget.onConfirm(_selectedDate);
                            }
                          },
                          style: TextStyle(
                            fontSize: 13,
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w600,
                            color: cs.onSurface,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'YYYY-MM-DD',
                            errorText: _inputError,
                            errorStyle: const TextStyle(fontSize: 10.5),
                            prefixIcon: Icon(
                              Icons.edit_calendar_outlined,
                              size: 16,
                              color: cs.primary,
                            ),
                            prefixIconConstraints: const BoxConstraints(
                              minWidth: 34,
                              minHeight: 34,
                            ),
                            filled: true,
                            fillColor: isDark
                                ? cs.surfaceContainerHighest.withValues(
                                    alpha: 0.45,
                                  )
                                : cs.surfaceContainerLowest,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(color: cs.outlineVariant),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(
                                color: cs.outlineVariant.withValues(
                                  alpha: isDark ? 0.45 : 0.75,
                                ),
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: BorderSide(
                                color: cs.primary,
                                width: 1.6,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 36,
                        child: FilledButton.tonalIcon(
                          key: const ValueKey('floating_date_picker_today_btn'),
                          onPressed: () =>
                              _selectDate(todayClean, syncCalendar: true),
                          icon: const Icon(Icons.today_rounded, size: 15),
                          label: const Text(
                            'Hoy',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                CalendarDatePicker(
                  key: ValueKey('floating_calendar_$_calendarEpoch'),
                  initialDate: _selectedDate,
                  firstDate: widget.firstDate,
                  lastDate: widget.lastDate,
                  onDateChanged: (date) => _selectDate(date),
                ),

                // Footer estándar del sistema de diseño
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: widget.onCancel,
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            foregroundColor: cs.onSurfaceVariant,
                            side: BorderSide(
                              color: cs.outlineVariant.withValues(
                                alpha: isDark ? 0.5 : 0.8,
                              ),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text(
                            'Cancelar',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          key: const ValueKey(
                            'floating_date_picker_confirm_btn',
                          ),
                          onPressed: _inputError == null
                              ? () => widget.onConfirm(_selectedDate)
                              : null,
                          icon: const Icon(Icons.check_rounded, size: 16),
                          label: const Text(
                            'Aceptar',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          style: FilledButton.styleFrom(
                            backgroundColor: cs.primary,
                            foregroundColor: cs.onPrimary,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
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
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../providers/procedimientos_provider.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../../services/deploy_ticket_service.dart';
import '../../services/git_repository_config_service.dart';
import '../../services/git_service.dart';
import '../../services/note_service.dart';
import '../../services/notification_service.dart';
import '../ambiente_selector.dart';
import '../app_toast.dart';
import '../constellation_background.dart';
import '../floating_window.dart';
import '../git_repository_config_dialog.dart';
import '../notes/note_editor_window.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_pases_views.dart';
import 'azure_devops_quick_action_dialogs.dart';
import 'azure_devops_work_item_panel.dart';
import 'create_hotfix_branch_dialog.dart';
import 'create_ticket_folder_dialog.dart';
import 'deploy_script_config_dialog.dart';
import 'deploy_ticket_card_menu.dart';
import 'deploy_ticket_editor_dialog.dart';
import 'deploy_ticket_export_progress_dialog.dart';
import 'devops_project_selector.dart';
import 'devops_state_multi_selector.dart';
import 'devops_work_item_type_multi_selector.dart';
import 'push_hotfix_dialog.dart';
import 'reverse_sql_config_dialog.dart';
import 'script_code_editor_dialog.dart';

enum DeployTicketViewMode { list, grid }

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
  static const String _prefKeyInspectorWidth =
      'deploy_tickets_browser_inspector_width';
  static const String _prefKeyFilters = 'deploy_tickets_browser_filters_v1';

  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 440.0;
  static const double _maxInspectorWidth = 780.0;
  static const double _filtersSidebarWidth = 312.0;

  // Modos de vista e inspector
  DeployTicketViewMode _viewMode = DeployTicketViewMode.list;
  bool _inspectorOpen = false;
  bool _advancedFiltersExpanded = false;
  double _inspectorWidth = _defaultInspectorWidth;
  _InspectorMode _inspectorMode = _InspectorMode.local;
  late DeployBrowserSection _activeSection;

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
  bool _loading = true;
  String? _error;

  // Enriquecimiento consolidado de Azure DevOps (no bloqueante)
  Map<String, TicketPaseConsolidado> _consolidatedByTicketId = {};
  List<AzureDevOpsProjectOption> _availableDevOpsProjects = const [];
  String _selectedDevOpsProject = 'SirWeb';
  bool _loadingDevOpsProjects = false;
  List<AzureDevOpsWorkItemStateOption> _availableDevOpsStates = const [];
  List<AzureDevOpsWorkItemTypeOption> _availableDevOpsWorkItemTypes = const [];
  PasesConsolidadosResult? _consolidatedSummary;
  bool _loadingDevOps = false;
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
    _refreshGitConfigCache();
    unawaited(_initAsync());
    _devOpsEventsSub = NotificationService
        .instance
        .azureDevOpsEventsController
        .stream
        .listen((_) {
          if (mounted && !_loadingDevOps) {
            unawaited(_fetchDevOpsConsolidation(silent: true));
          }
        });
  }

  Future<void> _initAsync() async {
    await _loadPreferences();
    if (!mounted) return;
    await _fetchTickets();
    if (!mounted) return;
    unawaited(_verifyAndLoadDevOpsSilently());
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
    unawaited(_loadAvailableDevOpsProjects());
    await _loadAvailableDevOpsTypes();
    if (!mounted) return;
    unawaited(_loadAvailableDevOpsStates());
    await _fetchDevOpsConsolidation(silent: true);
  }

  Future<void> _loadAvailableDevOpsProjects() async {
    if (mounted) {
      setState(() => _loadingDevOpsProjects = true);
    }
    try {
      final projects = await AzureDevOpsService.instance.getProjects();
      if (!mounted) return;
      setState(() {
        if (projects.isNotEmpty) {
          _availableDevOpsProjects = projects;
        }
        _loadingDevOpsProjects = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loadingDevOpsProjects = false);
      }
    }
  }

  Future<void> _loadAvailableDevOpsTypes({bool forceRefresh = false}) async {
    try {
      final types = await AzureDevOpsService.instance.getWorkItemTypes(
        project: _selectedDevOpsProject,
        forceRefresh: forceRefresh,
      );
      if (!mounted) return;
      setState(() => _availableDevOpsWorkItemTypes = types);
    } catch (_) {
      // Silencioso: si falla o aún no hay credenciales, usa el respaldo local y observados.
    }
  }

  Future<void> _loadAvailableDevOpsStates() async {
    final selectedTypes = _parseEstadoTokens(_devOpsWorkItemTypesCtrl.text);
    final embeddedStates = AzureDevOpsService.extractStatesFromWorkItemTypes(
      _availableDevOpsWorkItemTypes,
      selectedWorkItemTypes: selectedTypes,
    );
    if (embeddedStates.isNotEmpty) {
      if (mounted) {
        setState(() => _availableDevOpsStates = embeddedStates);
      }
      return;
    }

    try {
      final states = await AzureDevOpsService.instance.getWorkItemStates(
        project: _selectedDevOpsProject,
        workItemTypes: _devOpsWorkItemTypesCtrl.text.trim().isEmpty
            ? null
            : _devOpsWorkItemTypesCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() => _availableDevOpsStates = states);
    } catch (_) {
      // Silencioso: si falla o aún no hay credenciales, usa los estados observados.
    }
  }

  Future<void> _onDevOpsProjectChanged(String project) async {
    final clean = project.trim();
    if (clean.isEmpty) return;
    if (clean.toLowerCase() == _selectedDevOpsProject.trim().toLowerCase()) {
      return;
    }
    setState(() {
      _selectedDevOpsProject = clean;
      _devOpsEstadosCtrl.clear();
      _devOpsWorkItemTypesCtrl.clear();
      _availableDevOpsWorkItemTypes = const [];
      _availableDevOpsStates = const [];
    });
    unawaited(_saveFilters());
    await _loadAvailableDevOpsTypes();
    if (!mounted) return;
    await _loadAvailableDevOpsStates();
    if (!mounted) return;
    _fetchTickets(resetPage: true);
  }

  Future<void> _fetchDevOpsConsolidation({bool silent = true}) async {
    final creds = await AzureDevOpsAuthService.instance.loadCredentials();
    if (creds == null || !creds.isConfigured) return;
    if (_loadingDevOps) return;

    if (!silent && mounted) {
      setState(() => _loadingDevOps = true);
    } else {
      _loadingDevOps = true;
    }

    try {
      final estadosFilter = _devOpsEstadosCtrl.text.trim();
      final workItemTypesFilter = _devOpsWorkItemTypesCtrl.text.trim();
      final res = await AzureDevOpsService.instance.getPasesRegistrados(
        tipoSolicitud: _tipoSolicitudCtrl.text,
        databaseDestino: _selectedDbd,
        fechaDesde: _fechaDesdeParam,
        fechaHasta: _fechaHastaParam,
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

  void _handleQuickWorkItemMutated(int workItemId) {
    if (!mounted) return;
    setState(() {
      if (_resolveWorkItemId(_selectedTicket) == workItemId ||
          _focusedWorkItemId == workItemId) {
        _devOpsInspectorRefreshTick++;
      }
    });
    unawaited(_fetchDevOpsConsolidation(silent: true));
  }

  Future<void> _openQuickStateChangeDialog(DeployTicket ticket) async {
    final wiId = _resolveWorkItemId(ticket);
    if (wiId == null) return;
    await _openQuickStateChangeForWorkItem(wiId, ticket: ticket);
  }

  Future<void> _openQuickStateChangeForWorkItem(
    int workItemId, {
    DeployTicket? ticket,
  }) async {
    final wi = ticket != null ? _consolidatedFor(ticket)?.workItem : null;
    await showAzureDevOpsStateChangeDialog(
      context,
      workItemId: workItemId,
      ticketDespliegueId: ticket != null && ticket.id.isNotEmpty
          ? ticket.id
          : null,
      initialState: wi?.state,
      workItemTitle: wi?.title,
      workItemType: wi?.workItemType,
      knownStates: _observedDevOpsStates,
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
      onMutated: () => _handleQuickWorkItemMutated(workItemId),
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

  void _restoreFiltersFromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      _searchCtrl.text = (decoded['search'] as String?) ?? '';
      _autorizaCtrl.text = (decoded['autoriza'] as String?) ?? '';
      _tipoSolicitudCtrl.text = (decoded['tipoSolicitud'] as String?) ?? '';
      if (decoded.containsKey('usuarioCrea')) {
        _usuarioCreaCtrl.text = (decoded['usuarioCrea'] as String?) ?? '';
      }
      final db = (decoded['selectedDb'] as String?)?.trim();
      final dbd = (decoded['selectedDbd'] as String?)?.trim();
      _selectedDb = (db != null && db.isNotEmpty) ? db : null;
      _selectedDbd = (dbd != null && dbd.isNotEmpty) ? dbd : null;
      final savedProject = (decoded['devOpsProject'] as String?)?.trim();
      if (savedProject != null && savedProject.isNotEmpty) {
        _selectedDevOpsProject = savedProject;
      }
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
      } else {
        if (decoded.containsKey('fechaDesde')) {
          _fechaDesde = _parseIsoDate(decoded['fechaDesde'] as String?);
        }
        if (decoded.containsKey('fechaHasta')) {
          _fechaHasta = _parseIsoDate(decoded['fechaHasta'] as String?);
        }
        if (_fechaDesde != null &&
            _fechaHasta != null &&
            _fechaDesde!.isAfter(_fechaHasta!)) {
          _fechaHasta = _fechaDesde;
        }
        _datePreset = _inferDatePreset(_fechaDesde, _fechaHasta);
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
      final payload = <String, dynamic>{
        'search': _searchCtrl.text,
        'autoriza': _autorizaCtrl.text,
        'tipoSoProject': _selectedDevOpsProject,
        'devOpslicitud': _tipoSolicitudCtrl.text,
        'usuarioCrea': _usuarioCreaCtrl.text,
        'selectedDb': _selectedDb,
        'selectedDbd': _selectedDbd,
        'devOpsEstados': _devOpsEstadosCtrl.text,
        'devOpsWorkItemTypes': _devOpsWorkItemTypesCtrl.text,
        'fechaDesde': _fechaDesdeParam,
        'fechaHasta': _fechaHastaParam,
        'datePreset': _datePreset,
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
    } catch (_) {}
  }

  @override
  void dispose() {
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

      if (_hasDevOpsStateFilter) {
        final estadosFilter = _devOpsEstadosCtrl.text.trim();
        final workItemTypesFilter = _devOpsWorkItemTypesCtrl.text.trim();
        final res = await AzureDevOpsService.instance.getPasesRegistrados(
          tipoSolicitud: tipoSolText.isEmpty ? null : tipoSolText,
          databaseDestino: _selectedDbd,
          estados: estadosFilter.isEmpty ? null : estadosFilter,
          workItemTypes: workItemTypesFilter.isEmpty
              ? null
              : workItemTypesFilter,
          fechaDesde: _fechaDesdeParam,
          fechaHasta: _fechaHastaParam,
          top: _pageSize,
          pagina: _page,
        );

        final consolidatedMap = <String, TicketPaseConsolidado>{};
        for (final item in res.items) {
          if (item.ticketDespliegueId.isNotEmpty) {
            consolidatedMap[item.ticketDespliegueId] = item;
          }
        }

        // Enriquecer con las fichas locales completas disponibles para mantener
        // artefactos, notas e index.txt cuando coinciden por ID.
        final localById = <String, DeployTicket>{};
        try {
          final localRes = await DeployTicketService.instance.search(
            numeroSolicitud: queryText.isEmpty ? null : queryText,
            autoriza: autorizaText.isEmpty ? null : autorizaText,
            tipoSolicitud: tipoSolText.isEmpty ? null : tipoSolText,
            usuarioCrea: usuarioCreaText.isEmpty ? null : usuarioCreaText,
            database: _selectedDb,
            databaseDestino: _selectedDbd,
            fechaDesde: _fechaDesdeParam,
            fechaHasta: _fechaHastaParam,
            top: 200,
            pagina: 1,
          );
          for (final local in localRes.items) {
            if (local.id.isNotEmpty) {
              localById[local.id] = local;
            }
          }
        } catch (_) {
          // Si falla la carga auxiliar local, mostrar los datos del consolidado.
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
          _page = res.pagina;
          _hasMore = res.tieneSiguiente;
          _hasPrev = res.tienePrevio;
          _loading = false;
          _loadingDevOps = false;
          _lastUpdatedAt = DateTime.now();

          if (_selectedTicket != null) {
            final match = _items.where((t) => t.id == _selectedTicket!.id);
            _selectedTicket = match.isNotEmpty
                ? match.first
                : _items.firstOrNull;
          } else if (_focusedWorkItemId != null) {
            final matchByWi = _items
                .where((t) => _resolveWorkItemId(t) == _focusedWorkItemId)
                .firstOrNull;
            _selectedTicket = matchByWi ?? _items.firstOrNull;
          } else {
            _selectedTicket = _items.firstOrNull;
          }
        });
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
        fechaHasta: _fechaHastaParam,
        top: _pageSize,
        pagina: _page,
      );

      if (!mounted) return;
      setState(() {
        _items = result.items;
        _page = result.pagina;
        _hasMore = result.tieneSiguiente;
        _hasPrev = result.tienePrevio;
        _loading = false;
        _lastUpdatedAt = DateTime.now();

        if (_selectedTicket != null) {
          final match = _items.where((t) => t.id == _selectedTicket!.id);
          _selectedTicket = match.isNotEmpty ? match.first : _items.firstOrNull;
        } else {
          if (_focusedWorkItemId != null) {
            final matchByWi = _items
                .where((t) => _resolveWorkItemId(t) == _focusedWorkItemId)
                .firstOrNull;
            _selectedTicket = matchByWi ?? _items.firstOrNull;
          } else {
            _selectedTicket = _items.firstOrNull;
          }
        }
      });
      unawaited(_fetchDevOpsConsolidation(silent: true));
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

    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', [resolved]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [resolved]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [resolved]);
      }
    } catch (e) {
      AppToast.error('No se pudo abrir el directorio: $e');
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
      _winW ??= (screen.width * 0.92).clamp(860.0, 1340.0);
      _winH ??= (screen.height * 0.90).clamp(560.0, 880.0);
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
                  child: _minimized
                      ? MinimizedWindowCard(
                          title: 'Tickets de Despliegue',
                          icon: Icons.rocket_launch_rounded,
                          accentColor: cs.primary,
                          badge: badgeText,
                          onRestore: _toggleMinimized,
                          onClose: _close,
                        )
                      : OverflowBox(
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
                                    intensity: 0.12,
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
                                    if (_activeSection ==
                                        DeployBrowserSection.tickets) ...[
                                      _buildFilterBar(cs, divColor, isDark),
                                      SizedBox(
                                        height: 2.5,
                                        child: _loading
                                            ? LinearProgressIndicator(
                                                key: const ValueKey(
                                                  'deploy_tickets_loading_bar',
                                                ),
                                                minHeight: 2.5,
                                                backgroundColor: cs.primary
                                                    .withValues(alpha: 0.12),
                                              )
                                            : const SizedBox.shrink(),
                                      ),
                                      Expanded(
                                        child: _buildBody(cs, divColor, isDark),
                                      ),
                                      _buildPaginationBar(cs, divColor, isDark),
                                    ] else ...[
                                      Expanded(
                                        child: AzureDevOpsCandidatesView(
                                          onLocalTicketCreated: _fetchTickets,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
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
          SegmentedButton<DeployBrowserSection>(
            showSelectedIcon: false,
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            segments: const [
              ButtonSegment(
                value: DeployBrowserSection.tickets,
                label: Text('Tickets y Pases', style: TextStyle(fontSize: 12)),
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
              setState(() => _activeSection = sel.first);
            },
          ),
          if (_activeSection == DeployBrowserSection.tickets &&
              summary != null) ...[
            const SizedBox(width: 12),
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
          if (_activeSection == DeployBrowserSection.tickets)
            Tooltip(
              message: 'Sincronizar estado consolidado de Azure DevOps',
              child: IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 17,
                onPressed: _loadingDevOps
                    ? null
                    : () => _fetchDevOpsConsolidation(silent: false),
                icon: _loadingDevOps
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.cloud_sync_rounded),
              ),
            ),
          const SizedBox(width: 4),
          ValueListenableBuilder<AzureDevOpsAuthContext?>(
            valueListenable: AzureDevOpsAuthService.instance.authContext,
            builder: (context, authCtx, _) {
              if (authCtx == null) return const SizedBox.shrink();
              return Text(
                'Azure DevOps: ${authCtx.displayLabel} (${authCtx.source})',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
              );
            },
          ),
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
          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
              minimumSize: const Size(60, 32),
            ),
            icon: const Icon(Icons.add_rounded, size: 16),
            label: const Text('Nuevo Ticket', style: TextStyle(fontSize: 12)),
            onPressed: _openCreateDialog,
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
              minimumSize: const Size(52, 32),
            ),
            icon: const Icon(Icons.source_outlined, size: 15),
            label: const Text('Config. Git', style: TextStyle(fontSize: 11.5)),
            onPressed: _openGitRepositoryConfig,
          ),
          const SizedBox(width: 6),
          _buildAzureDevOpsAuthChip(cs),
          const SizedBox(width: 4),
          Builder(
            builder: (context) {
              final hasGlobalRepo = _resolveRemoteRepoUrl().isNotEmpty;
              return IconButton(
                tooltip: hasGlobalRepo
                    ? 'Ir al repositorio Git remoto'
                    : 'Repositorio Git no configurado',
                icon: Icon(
                  Icons.public_rounded,
                  size: 18,
                  color: hasGlobalRepo
                      ? Colors.indigoAccent
                      : (isDark ? Colors.white38 : Colors.black38),
                ),
                onPressed: () => _openRemoteRepository(),
              );
            },
          ),
          if (_activeSection == DeployBrowserSection.tickets) ...[
            const SizedBox(width: 2),
            IconButton(
              key: const ValueKey('deploy_tickets_refresh_btn'),
              tooltip: _loading ? 'Actualizando...' : 'Refrescar',
              icon: _loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: cs.primary,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              onPressed: _loading ? null : _handleManualRefresh,
            ),
          ],
          const SizedBox(width: 4),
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
              onTap: () =>
                  _setAdvancedFiltersExpanded(!_advancedFiltersExpanded),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: (_advancedFiltersExpanded || advancedCount > 0)
                      ? cs.primary.withValues(alpha: isDark ? 0.22 : 0.12)
                      : inputBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: (_advancedFiltersExpanded || advancedCount > 0)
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
                      color: (_advancedFiltersExpanded || advancedCount > 0)
                          ? cs.primary
                          : cs.onSurfaceVariant,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Filtros',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight:
                            (_advancedFiltersExpanded || advancedCount > 0)
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: (_advancedFiltersExpanded || advancedCount > 0)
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
            constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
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
                    ...AmbienteSelector.ambientes.map((e) => e.toUpperCase()),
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
                    ...AmbienteSelector.ambientes.map((e) => e.toUpperCase()),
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
          _buildDateRangeFilterRow(cs, inputBg, inputBorderColor, isDark),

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
                      ? cs.primary.withValues(alpha: isDark ? 0.22 : 0.12)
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
                          ? Colors.amber.shade700.withValues(alpha: 0.55)
                          : Colors.amber.shade400.withValues(alpha: 0.8),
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

          Container(height: 20, width: 1, color: divColor),

          // Controles de vista e inspector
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
    for (final s in _observedDevOpsStates) {
      final clean = s.trim();
      if (clean.isNotEmpty && seenStates.add(clean.toLowerCase())) {
        quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: clean));
      }
    }
    if (quickStateOptions.isEmpty) {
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
    if (quickWiTypeOptions.isEmpty) {
      for (final t in _defaultWorkItemTypes) {
        final clean = t.trim();
        if (clean.isNotEmpty && seenWiTypes.add(clean.toLowerCase())) {
          quickWiTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: clean));
        }
      }
    }
    for (final t in _observedDevOpsWorkItemTypes) {
      final clean = t.trim();
      if (clean.isNotEmpty && seenWiTypes.add(clean.toLowerCase())) {
        quickWiTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: clean));
      }
    }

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
        _buildSidebarFieldLabel('PROYECTO DEVOPS', cs),
        DevOpsProjectSelector(
          triggerKey: const ValueKey('devops_project_selector'),
          availableProjects: _availableDevOpsProjects,
          selectedProject: _selectedDevOpsProject,
          loading: _loadingDevOpsProjects,
          onRefresh: () => unawaited(_loadAvailableDevOpsProjects()),
          onChanged: (project) => unawaited(_onDevOpsProjectChanged(project)),
        ),
        const SizedBox(height: 10),

        _buildSidebarFieldLabel('ESTADOS DEVOPS', cs),
        DevOpsStateMultiSelector(
          triggerKey: const ValueKey('devops_states_selector'),
          availableStates: quickStateOptions,
          selectedStates: _parseEstadoTokens(_devOpsEstadosCtrl.text),
          placeholder: 'Todos los estados',
          presetLabel: 'Activos',
          presetStates: const ['Nuevo', 'Prueba', 'Desarrollo'],
          onChanged: (states) {
            setState(() {
              _devOpsEstadosCtrl.text = states.join(', ');
            });
            _fetchTickets(resetPage: true);
          },
        ),
        const SizedBox(height: 10),

        _buildSidebarFieldLabel('TIPOS DE WORK ITEM', cs),
        DevOpsWorkItemTypeMultiSelector(
          triggerKey: const ValueKey('devops_work_item_types_selector'),
          availableTypes: quickWiTypeOptions,
          selectedTypes: _parseEstadoTokens(_devOpsWorkItemTypesCtrl.text),
          placeholder: 'Todos los tipos',
          onChanged: (types) {
            setState(() {
              _devOpsWorkItemTypesCtrl.text = types.join(', ');
            });
            unawaited(_loadAvailableDevOpsStates());
            _fetchTickets(resetPage: true);
          },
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
    final bool canShowInspector =
        !(_loading && _items.isEmpty) && _error == null && _items.isNotEmpty;

    if (_loading && _items.isEmpty) {
      mainContent = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
            const SizedBox(height: 12),
            Text(
              'Consultando fichas de pase...',
              style: TextStyle(
                fontSize: 12.5,
                color: isDark ? Colors.white60 : Colors.black54,
              ),
            ),
          ],
        ),
      );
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
    } else if (_items.isEmpty) {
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

  Widget _buildTicketsList(ColorScheme cs, Color divColor, bool isDark) {
    return ListView.separated(
      itemCount: _items.length,
      separatorBuilder: (_, _) =>
          Divider(height: 1, thickness: 0.8, color: divColor),
      itemBuilder: (context, index) {
        final ticket = _items[index];
        final isSelected = _selectedTicket?.id == ticket.id;
        final consolidated = _consolidatedFor(ticket);
        final wi = consolidated?.workItem;
        final wiId = _resolveWorkItemId(ticket);
        final isSyncing = _syncingTicketId == ticket.id;
        final devOpsUrl = wi?.webUrl ?? ticket.url;

        return ListTile(
          selected: isSelected,
          selectedTileColor: cs.primary.withValues(alpha: 0.09),
          hoverColor: cs.primary.withValues(alpha: 0.04),
          leading: Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: isSelected
                  ? cs.primary
                  : cs.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              Icons.assignment_turned_in_outlined,
              size: 20,
              color: isSelected ? Colors.white : cs.primary,
            ),
          ),
          title: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _buildCopyableTicketNumber(ticket),
              _buildTipoSolicitudBadge(ticket.tipoSolicitud, isDark),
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
              if (wi != null && wi.workItemType.trim().isNotEmpty)
                _buildDevOpsWorkItemTypeBadge(wi.workItemType, isDark),
              if (wi != null) DevOpsStateBadge(state: wi.state),
              _buildEnvBadge(ticket.database ?? 'DESA', isDark),
              const Icon(
                Icons.arrow_forward_rounded,
                size: 12,
                color: Colors.grey,
              ),
              _buildEnvBadge(ticket.databaseDestino ?? 'PROD', isDark),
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
                      const SizedBox(width: 14),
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
                          wi!.assignedTo!.trim().isNotEmpty) ...[
                        const SizedBox(width: 14),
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
                        const SizedBox(width: 14),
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
                    consolidated!.advertencia!.trim().isNotEmpty)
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
          trailing: IconButtonTheme(
            data: IconButtonThemeData(
              style: IconButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                minimumSize: const Size(28, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (wiId != null)
                  IconButton(
                    tooltip: 'Cambiar estado Work Item #$wiId',
                    icon: const Icon(
                      Icons.published_with_changes_rounded,
                      size: 16,
                      color: Color(0xFF0078D4),
                    ),
                    onPressed: () => _openQuickStateChangeDialog(ticket),
                  ),
                if (wiId != null && _hasCertificationCommentBox(ticket))
                  IconButton(
                    tooltip: 'Certificación Work Item #$wiId',
                    icon: Icon(
                      Icons.verified_outlined,
                      size: 16,
                      color: Colors.teal.shade400,
                    ),
                    onPressed: () => _openQuickCertificationDialog(ticket),
                  ),
                if (wiId != null)
                  IconButton(
                    tooltip: 'Comentarios Work Item #$wiId',
                    icon: Icon(
                      Icons.forum_outlined,
                      size: 16,
                      color: Colors.amber.shade700,
                    ),
                    onPressed: () => _openQuickCommentsDialog(ticket),
                  ),
                if (ticket.id.isNotEmpty)
                  IconButton(
                    tooltip: 'Sincronizar con Azure DevOps',
                    icon: isSyncing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.sync_rounded,
                            size: 16,
                            color: Color(0xFF0078D4),
                          ),
                    onPressed: isSyncing
                        ? null
                        : () => _syncTicketWithDevOps(ticket),
                  ),
                if (devOpsUrl != null && devOpsUrl.trim().isNotEmpty)
                  IconButton(
                    tooltip: 'Abrir enlace del ticket (URL)',
                    icon: const Icon(
                      Icons.open_in_new_rounded,
                      size: 16,
                      color: Colors.cyan,
                    ),
                    onPressed: () => _openTicketUrl(devOpsUrl),
                  ),
                Builder(
                  builder: (context) {
                    final hasRepo = _resolveRemoteRepoUrl(ticket).isNotEmpty;
                    return IconButton(
                      tooltip: hasRepo
                          ? 'Ir al repositorio Git'
                          : 'Repositorio Git no configurado',
                      icon: Icon(
                        Icons.public_rounded,
                        size: 16,
                        color: hasRepo
                            ? Colors.indigoAccent
                            : (isDark ? Colors.white24 : Colors.black26),
                      ),
                      onPressed: () => _openRemoteRepository(ticket),
                    );
                  },
                ),
                IconButton(
                  tooltip: 'Crear / Enlazar Hotfix en Git',
                  icon: Icon(
                    Icons.bolt_rounded,
                    size: 16,
                    color: Colors.amber.shade700,
                  ),
                  onPressed: () => _createHotfixBranch(ticket),
                ),
                if (_canPushTicket(ticket))
                  IconButton(
                    tooltip: 'Generar Scripts y Realizar Push',
                    icon: Icon(
                      Icons.rocket_launch_rounded,
                      size: 16,
                      color: Colors.greenAccent.shade700,
                    ),
                    onPressed: () => _pushHotfix(ticket),
                  )
                else
                  IconButton(
                    tooltip:
                        'Push deshabilitado: configure rutas del repositorio primero',
                    icon: Icon(
                      Icons.rocket_launch_outlined,
                      size: 16,
                      color: isDark ? Colors.white24 : Colors.black26,
                    ),
                    onPressed: () => AppToast.info(
                      'Para hacer push, primero crea o enlaza el hotfix y configura la ruta local y remota.',
                    ),
                  ),
                IconButton(
                  tooltip: 'Exportar pase de producción',
                  icon: const Icon(
                    Icons.file_download_outlined,
                    size: 16,
                    color: Colors.blueAccent,
                  ),
                  onPressed: () => _exportDeployProduction(ticket),
                ),
                IconButton(
                  tooltip: 'Abrir directorio raíz destino',
                  icon: Icon(
                    Icons.folder_open_rounded,
                    size: 16,
                    color: Colors.amber.shade600,
                  ),
                  onPressed: () => _openTicketRootDirectory(ticket),
                ),
                IconButton(
                  tooltip: 'Copiar index.txt',
                  icon: const Icon(Icons.copy_rounded, size: 16),
                  onPressed: () => _copyTicketIndexTxt(ticket),
                ),
                IconButton(
                  tooltip: 'Editar ticket',
                  icon: const Icon(Icons.edit_outlined, size: 16),
                  onPressed: () => _openEditDialog(ticket),
                ),
                Builder(
                  builder: (context) {
                    final canDelete = _canDeleteTicket(ticket);
                    return IconButton(
                      tooltip: canDelete
                          ? 'Eliminar ticket'
                          : 'Solo el creador (${ticket.usuarioCrea}) puede eliminarlo',
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 16,
                        color: canDelete
                            ? Colors.redAccent
                            : Colors.grey.shade500,
                      ),
                      onPressed: () => _confirmDelete(ticket),
                    );
                  },
                ),
              ],
            ),
          ),
          onTap: () => _handleTicketTap(ticket),
        );
      },
    );
  }

  Widget _buildGridView(ColorScheme cs, Color divColor, bool isDark) {
    return GridView.builder(
      padding: const EdgeInsets.all(12),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 380,
        mainAxisExtent: 196,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
      ),
      itemCount: _items.length,
      itemBuilder: (context, index) {
        final ticket = _items[index];
        final isSelected = _selectedTicket?.id == ticket.id;
        final consolidated = _consolidatedFor(ticket);
        final wi = consolidated?.workItem;
        final wiId = _resolveWorkItemId(ticket);
        final isSyncing = _syncingTicketId == ticket.id;
        final devOpsUrl = wi?.webUrl ?? ticket.url;

        return Card(
          elevation: isSelected ? 3 : 0.5,
          color: isSelected
              ? cs.primary.withValues(alpha: 0.08)
              : (isDark ? const Color(0xFF22242A) : Colors.white),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: isSelected ? cs.primary : divColor,
              width: isSelected ? 1.4 : 0.8,
            ),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _handleTicketTap(ticket),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(5),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          Icons.assignment_outlined,
                          size: 16,
                          color: cs.primary,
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
                      Flexible(
                        flex: 0,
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
                      _buildEnvBadge(ticket.database ?? 'DESA', isDark),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(
                          Icons.arrow_forward_rounded,
                          size: 11,
                          color: Colors.grey,
                        ),
                      ),
                      _buildEnvBadge(ticket.databaseDestino ?? 'PROD', isDark),
                      const Spacer(),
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
                        if (wi != null && wi.workItemType.trim().isNotEmpty)
                          _buildDevOpsWorkItemTypeBadge(
                            wi.workItemType,
                            isDark,
                          ),
                        if (wi != null) DevOpsStateBadge(state: wi.state),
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
                      Icon(
                        Icons.layers_outlined,
                        size: 12,
                        color: Colors.grey.shade500,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          '${_countArtifacts(ticket)} artefactos',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Colors.grey,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButtonTheme(
                        data: IconButtonThemeData(
                          style: IconButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.all(4),
                            minimumSize: const Size(26, 26),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            DeployTicketCardMenu(
                              ticket: ticket,
                              canPush: _canPushTicket(ticket),
                              hasRepository: _resolveRemoteRepoUrl(
                                ticket,
                              ).isNotEmpty,
                              onChangeWorkItemState: wiId != null
                                  ? () => _openQuickStateChangeDialog(ticket)
                                  : null,
                              onCertifyWorkItem:
                                  wiId != null &&
                                      _hasCertificationCommentBox(ticket)
                                  ? () => _openQuickCertificationDialog(ticket)
                                  : null,
                              onCommentWorkItem: wiId != null
                                  ? () => _openQuickCommentsDialog(ticket)
                                  : null,
                              onCreateHotfix: () => _createHotfixBranch(ticket),
                              onPushHotfix: () => _pushHotfix(ticket),
                              onOpenRepository: () =>
                                  _openRemoteRepository(ticket),
                              onExport: () => _exportDeployProduction(ticket),
                              onCreateFolder: () => _createTicketFolder(ticket),
                              onOpenRootDir: () =>
                                  _openTicketRootDirectory(ticket),
                              onCopyIndex: () => _copyTicketIndexTxt(ticket),
                            ),
                            if (wiId != null)
                              IconButton(
                                tooltip: 'Cambiar estado Work Item #$wiId',
                                icon: const Icon(
                                  Icons.published_with_changes_rounded,
                                  size: 15,
                                  color: Color(0xFF0078D4),
                                ),
                                onPressed: () =>
                                    _openQuickStateChangeDialog(ticket),
                              ),
                            if (wiId != null &&
                                _hasCertificationCommentBox(ticket))
                              IconButton(
                                tooltip: 'Certificación Work Item #$wiId',
                                icon: Icon(
                                  Icons.verified_outlined,
                                  size: 15,
                                  color: Colors.teal.shade400,
                                ),
                                onPressed: () =>
                                    _openQuickCertificationDialog(ticket),
                              ),
                            if (wiId != null)
                              IconButton(
                                tooltip: 'Comentarios Work Item #$wiId',
                                icon: Icon(
                                  Icons.forum_outlined,
                                  size: 15,
                                  color: Colors.amber.shade700,
                                ),
                                onPressed: () =>
                                    _openQuickCommentsDialog(ticket),
                              ),
                            if (_resolveRemoteRepoUrl(ticket).isNotEmpty)
                              IconButton(
                                tooltip: 'Ir al repositorio Git',
                                icon: const Icon(
                                  Icons.public_rounded,
                                  size: 15,
                                  color: Colors.indigoAccent,
                                ),
                                onPressed: () => _openRemoteRepository(ticket),
                              ),
                            if (ticket.id.isNotEmpty)
                              IconButton(
                                tooltip: 'Sincronizar con Azure DevOps',
                                icon: isSyncing
                                    ? const SizedBox(
                                        width: 13,
                                        height: 13,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.sync_rounded,
                                        size: 15,
                                        color: Color(0xFF0078D4),
                                      ),
                                onPressed: isSyncing
                                    ? null
                                    : () => _syncTicketWithDevOps(ticket),
                              ),
                            if (devOpsUrl != null &&
                                devOpsUrl.trim().isNotEmpty)
                              IconButton(
                                tooltip: 'Abrir enlace del ticket (URL)',
                                icon: const Icon(
                                  Icons.open_in_new_rounded,
                                  size: 15,
                                  color: Colors.cyan,
                                ),
                                onPressed: () => _openTicketUrl(devOpsUrl),
                              ),
                            IconButton(
                              tooltip: 'Editar ticket',
                              icon: const Icon(Icons.edit_outlined, size: 15),
                              onPressed: () => _openEditDialog(ticket),
                            ),
                            Builder(
                              builder: (context) {
                                final canDelete = _canDeleteTicket(ticket);
                                return IconButton(
                                  tooltip: canDelete
                                      ? 'Eliminar ticket'
                                      : 'Solo el creador (${ticket.usuarioCrea}) puede eliminarlo',
                                  icon: Icon(
                                    Icons.delete_outline_rounded,
                                    size: 15,
                                    color: canDelete
                                        ? Colors.redAccent
                                        : Colors.grey.shade500,
                                  ),
                                  onPressed: () => _confirmDelete(ticket),
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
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

  Widget _buildEnvBadge(String env, bool isDark) {
    final color = AmbienteSelector.colorForAmbiente(env);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.8),
      ),
      child: Text(
        env,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: color,
        ),
      ),
    );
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

  Widget _buildDevOpsInspectorContent(
    DeployTicket? ticket,
    int? workItemId,
    ColorScheme cs,
    bool isDark,
  ) {
    if (workItemId != null) {
      return AzureDevOpsWorkItemPanel(
        key: ValueKey(
          'devops_wi_panel_${workItemId}_$_devOpsInspectorRefreshTick',
        ),
        workItemId: workItemId,
        ticketDespliegueId: ticket?.id,
        knownStates: _observedDevOpsStates,
        onMutated: () => _fetchDevOpsConsolidation(silent: true),
        onOpenLocalTicket: ticket != null
            ? () => _openEditDialog(ticket)
            : null,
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
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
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
        const Text(
          'Resumen de Artefactos',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _buildCountBadge('RN', t.reglasNegocio.length, Colors.amber),
            _buildCountBadge(
              'PROC',
              t.procedimientos.length,
              Colors.deepOrange,
            ),
            _buildCountBadge('PCK', t.paquetes.length, Colors.blue),
            _buildCountBadge('FUN', t.funciones.length, Colors.purple),
            _buildCountBadge('SQL', t.sql.length, Colors.teal),
            _buildCountBadge('RSQL', t.reverseSql.length, Colors.green),
            _buildCountBadge('OBJ', t.objetos.length, Colors.indigo),
            _buildCountBadge('TRG', t.triggers.length, Colors.orange),
            _buildCountBadge('BLK', t.bloqueLogico.length, Colors.cyan),
          ],
        ),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.bolt_rounded, size: 15),
              label: const Text('Crear Hotfix', style: TextStyle(fontSize: 12)),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.amber.shade700,
                foregroundColor: Colors.black,
              ),
              onPressed: () => _createHotfixBranch(t),
            ),
            if (_canPushTicket(t))
              FilledButton.icon(
                icon: const Icon(Icons.rocket_launch_rounded, size: 15),
                label: const Text(
                  'Push Hotfix',
                  style: TextStyle(fontSize: 12),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.greenAccent.shade700,
                  foregroundColor: Colors.black,
                ),
                onPressed: () => _pushHotfix(t),
              )
            else
              OutlinedButton.icon(
                icon: Icon(
                  Icons.rocket_launch_outlined,
                  size: 15,
                  color: isDark ? Colors.white38 : Colors.black38,
                ),
                label: Text(
                  'Push (Configurar rutas)',
                  style: TextStyle(
                    fontSize: 12,
                    color: isDark ? Colors.white38 : Colors.black38,
                  ),
                ),
                onPressed: () => _createHotfixBranch(t),
              ),
            OutlinedButton.icon(
              icon: Icon(
                Icons.public_rounded,
                size: 15,
                color: _resolveRemoteRepoUrl(t).isNotEmpty
                    ? Colors.indigoAccent
                    : (isDark ? Colors.white38 : Colors.black38),
              ),
              label: Text(
                'Ir al Repositorio',
                style: TextStyle(
                  fontSize: 12,
                  color: _resolveRemoteRepoUrl(t).isNotEmpty
                      ? null
                      : (isDark ? Colors.white38 : Colors.black38),
                ),
              ),
              onPressed: () => _openRemoteRepository(t),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.file_download_outlined, size: 15),
              label: const Text(
                'Exportar Pase',
                style: TextStyle(fontSize: 12),
              ),
              onPressed: () => _exportDeployProduction(t),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.create_new_folder_outlined, size: 15),
              label: const Text(
                'Crear Directorio',
                style: TextStyle(fontSize: 12),
              ),
              onPressed: () => _createTicketFolder(t),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.content_copy_rounded, size: 15),
              label: const Text(
                'Copiar index.txt',
                style: TextStyle(fontSize: 12),
              ),
              onPressed: () => _copyTicketIndexTxt(t),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildCountBadge(String label, int count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3), width: 0.8),
      ),
      child: Text(
        '$label: $count',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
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
        ),
        _buildArtifactListTile(
          'Procedimientos Almacenados (PROC)',
          t.procedimientos,
          Icons.data_usage_rounded,
          Colors.deepOrange,
        ),
        _buildArtifactListTile(
          'Paquetes (PCK)',
          t.paquetes,
          Icons.folder_zip_outlined,
          Colors.blue,
        ),
        _buildArtifactListTile(
          'Funciones (FUN)',
          t.funciones,
          Icons.functions_rounded,
          Colors.purple,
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
        ),
        _buildArtifactListTile(
          'Triggers (TRG)',
          t.triggers,
          Icons.alarm_on_rounded,
          Colors.orange,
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF222328) : const Color(0xFFF6F8FA),
        border: Border(top: BorderSide(color: divColor)),
      ),
      child: Row(
        children: [
          Text(
            _items.isEmpty
                ? '0 registros'
                : 'Página $_page (${_items.length} elementos mostrados)',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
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
            Text(
              'Actualizado ${_formatUpdatedTime(_lastUpdatedAt!)}',
              key: const ValueKey('deploy_tickets_last_updated_label'),
              style: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white54 : Colors.black45,
              ),
            ),
          ],
          const SizedBox(width: 14),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Filas: ',
                style: TextStyle(fontSize: 11.5, color: Colors.grey),
              ),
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
                  borderRadius: BorderRadius.circular(4),
                  onTap: () => menu.isOpen ? menu.close() : menu.open(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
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
                          size: 18,
                          color: isDark ? Colors.white70 : Colors.black54,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          const Spacer(),
          IconButton(
            tooltip: 'Página anterior',
            icon: const Icon(Icons.chevron_left_rounded, size: 20),
            onPressed: _hasPrev && !_loading
                ? () {
                    _page--;
                    _fetchTickets();
                  }
                : null,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              '$_page',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
          ),
          IconButton(
            tooltip: 'Página siguiente',
            icon: const Icon(Icons.chevron_right_rounded, size: 20),
            onPressed: _hasMore && !_loading
                ? () {
                    _page++;
                    _fetchTickets();
                  }
                : null,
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

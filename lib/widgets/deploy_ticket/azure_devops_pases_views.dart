import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app_navigator.dart';
import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/devops_user_mention_service.dart';
import '../../services/notification_service.dart';
import '../../services/pinned_items_service.dart';
import '../../utils/devops_state_style.dart';
import '../app_toast.dart';
import '../copilot/work_item_copilot_dialog.dart';
import '../guided_tour/tour_catalog.dart';
import '../guided_tour/tour_tooltip_card.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_create_work_item_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart';
import 'azure_devops_work_item_panel.dart';
import 'deploy_ticket_editor_dialog.dart';
import 'deploy_ticket_group_header.dart';
import 'devops_project_selector.dart';
import 'devops_state_multi_selector.dart';
import 'devops_work_item_type_multi_selector.dart';

/// Divisor vertical arrastrable para redimensionar paneles laterales.
class DevOpsPanelResizeHandle extends StatefulWidget {
  final ValueChanged<double> onDrag;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDoubleTap;

  const DevOpsPanelResizeHandle({
    super.key,
    required this.onDrag,
    this.onDragEnd,
    this.onDoubleTap,
  });

  @override
  State<DevOpsPanelResizeHandle> createState() =>
      _DevOpsPanelResizeHandleState();
}

class _DevOpsPanelResizeHandleState extends State<DevOpsPanelResizeHandle> {
  bool _hovering = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final active = _hovering || _dragging;
    return Tooltip(
      message: 'Arrastra para cambiar el ancho (doble clic para restablecer)',
      waitDuration: const Duration(milliseconds: 700),
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: widget.onDoubleTap,
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
          onHorizontalDragEnd: (_) {
            setState(() => _dragging = false);
            widget.onDragEnd?.call();
          },
          onHorizontalDragCancel: () => setState(() => _dragging = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 6,
            color: active
                ? cs.primary.withValues(alpha: 0.14)
                : Colors.transparent,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: active ? 2 : 1,
                color: active
                    ? cs.primary
                    : cs.outlineVariant.withValues(alpha: 0.55),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Criterio de agrupación para la lista de Work Items candidatos.
enum AzureDevOpsCandidatesGroupBy { none, project, state }

/// Sugerencia de usuario para autocompletado `@usuario` en Tickets Candidatos.
class _AssignedUserSuggestion {
  final String value;
  final String displayName;
  final String? email;
  final bool isMacro;

  const _AssignedUserSuggestion({
    required this.value,
    required this.displayName,
    this.email,
    this.isMacro = false,
  });
}

/// Vista de **Work Items Candidatos a Pase (WIQL)**
/// (`GET /tools/azure-devops/workitems-pase`).
class AzureDevOpsCandidatesView extends StatefulWidget {
  final VoidCallback? onLocalTicketCreated;
  final GlobalKey? tourToolbarKey;
  final GlobalKey? tourQuickFiltersKey;
  final GlobalKey? tourListKey;

  const AzureDevOpsCandidatesView({
    super.key,
    this.onLocalTicketCreated,
    this.tourToolbarKey,
    this.tourQuickFiltersKey,
    this.tourListKey,
  });

  /// Parsea uno o varios usuarios separados por `,` o `;`, deduplicando
  /// sin distinguir mayúsculas/minúsculas y normalizando `@me` → `@Me`.
  static List<String> parseAssignedToUsers(String raw) {
    final result = <String>[];
    final seen = <String>{};
    for (final part in raw.split(RegExp(r'[,;]'))) {
      var token = part.trim();
      if (token.isEmpty || token == '@') continue;
      if (token.toLowerCase() == '@me') {
        token = '@Me';
      }
      final key = token.toLowerCase();
      if (seen.add(key)) {
        result.add(token);
      }
    }
    return result;
  }

  /// Formatea el valor del filtro `assignedTo` para enviar al backend
  /// `workitems-pase`: conserva `@Me`, remueve el `@` inicial de menciones
  /// `@alias` y une múltiples usuarios con `,`.
  static String formatAssignedToQuery(String raw) {
    final users = parseAssignedToUsers(raw);
    if (users.isEmpty) return '';
    final formatted = <String>[];
    final seen = <String>{};
    for (final user in users) {
      String clean;
      if (user.toLowerCase() == '@me') {
        clean = '@Me';
      } else if (user.startsWith('@')) {
        clean = user.substring(1).trim();
      } else {
        clean = user;
      }
      if (clean.isEmpty) continue;
      if (seen.add(clean.toLowerCase())) {
        formatted.add(clean);
      }
    }
    return formatted.join(',');
  }

  @override
  State<AzureDevOpsCandidatesView> createState() =>
      _AzureDevOpsCandidatesViewState();
}

class _AzureDevOpsCandidatesViewState extends State<AzureDevOpsCandidatesView>
    with SingleTickerProviderStateMixin {
  static const String _prefKeyInspectorWidth =
      'azure_devops_candidates_inspector_width';
  static const String _prefKeyFilters = 'azure_devops_candidates_filters_v1';
  static const String _prefKeyRecentUsers =
      'azure_devops_candidates_recent_users_v1';
  static const String _prefKeyCompactMode =
      'azure_devops_candidates_compact_mode_v1';
  static const String _prefKeyGroupBy = 'azure_devops_candidates_group_by_v1';
  static const String _prefKeyCollapsedGroups =
      'azure_devops_candidates_collapsed_groups_v1';
  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 470.0;
  static const double _maxInspectorWidth = 780.0;

  late final AnimationController _inspectorAnimCtrl;
  late final Animation<double> _inspectorFadeAnim;
  late final Animation<Offset> _inspectorSlideAnim;
  bool _inspectorOpen = false;
  int _inspectorRefreshTick = 0;
  bool _compactMode = false;
  AzureDevOpsCandidatesGroupBy _groupBy = AzureDevOpsCandidatesGroupBy.none;
  final Set<String> _collapsedGroups = <String>{};
  Timer? _searchDebounce;
  final FocusNode _listFocusNode = FocusNode(
    debugLabel: 'candidates_list_focus',
  );
  int? _focusedIndex;
  final LayerLink _assignedToLayerLink = LayerLink();
  final Object _mentionTapGroupId = Object();
  late final FocusNode _assignedToFocusNode;
  OverlayEntry? _mentionOverlay;
  int _mentionHighlightIndex = 0;
  List<String> _recentAssignedUsers = const [];

  static const List<String> _defaultWorkItemTypes = [
    'Product Backlog Item',
    'Solicitud Mesa Ayuda',
    'Impediment',
    'Bug',
  ];

  static const List<String> _defaultSelectedStateNames = [
    'Nuevo',
    'Prueba',
    'Desarrollo',
  ];

  final TextEditingController _estadosCtrl = TextEditingController();
  final TextEditingController _workItemTypesCtrl = TextEditingController();
  final TextEditingController _assignedToCtrl = TextEditingController();
  final TextEditingController _tagCtrl = TextEditingController();
  final TextEditingController _iterationCtrl = TextEditingController();
  final TextEditingController _areaCtrl = TextEditingController();

  StreamSubscription? _eventsSub;

  List<AzureDevOpsWorkItemSummary> _items = const [];
  List<AzureDevOpsWorkItemSummary> _pinnedItems = const [];
  Set<int> _filteredWorkItemIds = const {};
  bool _pinnedSectionCollapsed = false;
  int _pinnedResolveEpoch = 0;
  bool _skipNextPinnedHydration = false;
  final Map<int, DateTime> _pinnedHydratedAt = {};
  static const Duration _pinnedHydrationTtl = Duration(seconds: 60);
  List<AzureDevOpsProjectOption> _availableProjects = const [];
  List<AzureDevOpsWorkItemStateOption> _availableStates = const [];
  List<AzureDevOpsWorkItemTypeOption> _availableTypes = const [];
  List<String> _selectedProjects = const ['SirWeb'];
  final Map<String, Map<String, dynamic>> _filtersByProject = {};
  bool _loadingProjects = false;
  bool _loadingTypes = false;
  bool _loadingStates = false;
  int _projectEpoch = 0;
  AzureDevOpsWorkItemSummary? _selected;
  double _inspectorWidth = _defaultInspectorWidth;
  bool _loading = true;
  int? _verifyingCreateWorkItemId;
  String? _error;
  bool _showAdvancedFilters = false;
  DateTime? _lastUpdatedAt;
  final ValueNotifier<int?> _hoveredWorkItemIdNotifier = ValueNotifier<int?>(
    null,
  );

  // Caché de opciones de estados rápidos para evitar recomputar O(n+m*k) en cada build
  List<AzureDevOpsWorkItemStateOption> _cachedQuickStateOptions = const [];
  String _cachedQuickStateOptionsSig = '';

  int get _activeAdvancedFiltersCount {
    var count = 0;
    if (_tagCtrl.text.trim().isNotEmpty) count++;
    if (_iterationCtrl.text.trim().isNotEmpty) count++;
    if (_areaCtrl.text.trim().isNotEmpty) count++;
    return count;
  }

  Future<void> _refreshAll() async {
    if (_loading) return;
    _pinnedHydratedAt.clear();
    if (_inspectorOpen && _selected != null) {
      setState(() {
        _inspectorRefreshTick++;
      });
    }
    await Future.wait([
      _loadAvailableProjects(),
      _loadAvailableTypes(forceRefresh: true),
      _loadAvailableStates(forceRefresh: true),
      _fetch(),
    ]);
  }

  void _refreshInspector() {
    if (_selected == null) return;
    setState(() {
      _inspectorRefreshTick++;
    });
  }

  String _formatLastUpdated() {
    final dt = _lastUpdatedAt;
    if (dt == null) return '';
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _resolveDefaultAssignedTo() {
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    final email = authCtx?.email?.trim() ?? '';
    if (email.isNotEmpty) return email;
    final displayName = authCtx?.displayName?.trim() ?? '';
    if (displayName.isNotEmpty) return displayName;
    return AzureDevOpsAuthService.resolveCurrentUser();
  }

  bool get _isFilteringMyWorkItems {
    final def = _resolveDefaultAssignedTo().trim().toLowerCase();
    final users = AzureDevOpsCandidatesView.parseAssignedToUsers(
      _assignedToCtrl.text,
    );
    if (users.length != 1) return false;
    final only = users.first.trim().toLowerCase();
    return (def.isNotEmpty && only == def) || only == '@me';
  }

  void _toggleMyWorkItemsFilter() {
    _removeMentionOverlay();
    final def = _resolveDefaultAssignedTo();
    setState(() {
      if (_isFilteringMyWorkItems) {
        _assignedToCtrl.clear();
      } else if (def.isNotEmpty) {
        _assignedToCtrl.text = def;
      }
    });
    unawaited(_saveFilters());
    _fetch();
  }

  @override
  void initState() {
    super.initState();
    _assignedToFocusNode = FocusNode(
      debugLabel: 'candidates_assigned_to_focus',
      onKeyEvent: _handleAssignedToKeyEvent,
    );
    _assignedToFocusNode.addListener(_onAssignedToFocusChanged);
    _inspectorAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      reverseDuration: const Duration(milliseconds: 200),
      value: 0.0,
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
    PinnedItemsService.workItemIdsListenable.addListener(
      _onPinnedWorkItemsChanged,
    );
    unawaited(_initAsync());
    _eventsSub = NotificationService.instance.azureDevOpsEventsController.stream
        .listen((notif) {
          if (NotificationService.isCommentOnlyAzureDevOpsEvent(notif)) {
            return;
          }
          if (mounted && !_loading) {
            _fetch(silent: true);
          }
        });
  }

  void _openInspectorFor(AzureDevOpsWorkItemSummary wi) {
    setState(() {
      _selected = wi;
      _inspectorOpen = true;
    });
    _inspectorAnimCtrl.forward();
  }

  void _closeInspector() {
    if (!_inspectorOpen) return;
    setState(() {
      _inspectorOpen = false;
    });
    _inspectorAnimCtrl.reverse();
  }

  Future<void> _initAsync() async {
    await PinnedItemsService.load();
    if (!mounted) return;
    // Mostrar inmediatamente anclados desde snapshot local mientras carga la red
    if (PinnedItemsService.pinnedWorkItemIds.isNotEmpty &&
        _pinnedItems.isEmpty) {
      final cached = <AzureDevOpsWorkItemSummary>[];
      for (final id in PinnedItemsService.pinnedWorkItemIds) {
        final snap = PinnedItemsService.getWorkItemSnapshot(id);
        if (snap != null) cached.add(snap);
      }
      if (cached.isNotEmpty && mounted) {
        setState(() => _pinnedItems = cached);
      }
    }
    if (AzureDevOpsAuthService.instance.authContext.value == null) {
      final creds = await AzureDevOpsAuthService.instance.loadCredentials();
      if (creds != null && creds.isConfigured) {
        try {
          await AzureDevOpsService.instance.getAuthStatus(
            updateSharedState: true,
          );
        } catch (_) {}
      }
    }
    if (!mounted) return;
    final hasSavedEstados = await _loadPreferences();
    if (!mounted) return;

    if (hasSavedEstados || !_isSingleDefaultSirWeb) {
      // Ya tenemos los filtros definidos: lanzar la consulta principal en paralelo
      // con el catálogo de proyectos/tipos/estados para evitar waterfall secuencial.
      final metadataFuture =
          Future.wait([_loadAvailableProjects(), _loadAvailableTypes()]).then((
            _,
          ) {
            if (mounted) return _loadAvailableStates();
            return Future<void>.value();
          });
      await Future.wait([_fetch(), metadataFuture]);
      return;
    }

    await Future.wait([_loadAvailableProjects(), _loadAvailableTypes()]);
    if (!mounted) return;
    await _loadAvailableStates();
    if (!mounted) return;
    if (!hasSavedEstados && _isSingleDefaultSirWeb) {
      _applyDefaultSelectedStates();
    }
    await _fetch();
  }

  bool get _isAllProjectsSelected =>
      DevOpsProjectMultiSelector.isAllSelected(_selectedProjects);

  String get _projectsQueryParam =>
      _isAllProjectsSelected ? '*' : _selectedProjects.join(',');

  bool get _isSingleDefaultSirWeb =>
      !_isAllProjectsSelected &&
      _selectedProjects.length == 1 &&
      _selectedProjects.first.trim().toLowerCase() == 'sirweb';

  String get _primaryProjectForCreation {
    if (!_isAllProjectsSelected && _selectedProjects.isNotEmpty) {
      return _selectedProjects.first;
    }
    if (_availableProjects.isNotEmpty) {
      return _availableProjects.first.name;
    }
    return 'SirWeb';
  }

  List<String> _normalizeProjects(List<String> raw) {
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
      final avail = _availableProjects
          .map((e) => e.name.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      return avail.isNotEmpty ? avail : const ['SirWeb'];
    }
    return selected;
  }

  Future<void> _loadAvailableProjects() async {
    if (mounted) {
      setState(() => _loadingProjects = true);
    }
    try {
      final projects = await AzureDevOpsService.instance.getProjects();
      if (!mounted) return;
      final hadEmptyCatalog = _availableProjects.isEmpty;
      setState(() {
        if (projects.isNotEmpty) {
          _availableProjects = projects;
        }
        _loadingProjects = false;
      });
      if (hadEmptyCatalog &&
          _availableProjects.isNotEmpty &&
          _isAllProjectsSelected) {
        final epoch = _projectEpoch;
        await _loadAvailableTypes(epoch: epoch);
        if (!mounted || epoch != _projectEpoch) return;
        await _loadAvailableStates(epoch: epoch);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loadingProjects = false);
      }
    }
  }

  Future<void> _loadAvailableTypes({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _projectEpoch;
    final targetProjects = _resolveMetadataProjectsFor(_selectedProjects);
    if (mounted) {
      setState(() => _loadingTypes = true);
    }
    try {
      final types = await AzureDevOpsService.instance
          .getWorkItemTypesForProjects(
            targetProjects,
            forceRefresh: forceRefresh,
          );
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        _availableTypes = types;
        _loadingTypes = false;
      });
    } catch (_) {
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        _availableTypes = const [];
        _loadingTypes = false;
      });
    }
  }

  Future<void> _loadAvailableStates({
    bool forceRefresh = false,
    int? epoch,
  }) async {
    final targetEpoch = epoch ?? _projectEpoch;
    final targetProjects = _resolveMetadataProjectsFor(_selectedProjects);
    final selectedTypes = _parseCommaTokens(_workItemTypesCtrl.text);
    final embeddedStates = AzureDevOpsService.extractStatesFromWorkItemTypes(
      _availableTypes,
      selectedWorkItemTypes: selectedTypes,
    );
    if (embeddedStates.isNotEmpty) {
      if (mounted && targetEpoch == _projectEpoch) {
        setState(() {
          _availableStates = embeddedStates;
          _loadingStates = false;
        });
      }
      return;
    }

    if (mounted && targetEpoch == _projectEpoch) {
      setState(() => _loadingStates = true);
    }
    try {
      final states = await AzureDevOpsService.instance
          .getWorkItemStatesForProjects(
            targetProjects,
            workItemTypes: _workItemTypesCtrl.text.trim().isEmpty
                ? null
                : _workItemTypesCtrl.text.trim(),
            forceRefresh: forceRefresh,
          );
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        _availableStates = states;
        _loadingStates = false;
      });
    } catch (_) {
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        _availableStates = const [];
        _loadingStates = false;
      });
    }
  }

  String _projectsStorageKey(List<String> projects) {
    final normalized = _normalizeProjects(projects);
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
      'estados': _estadosCtrl.text,
      'workItemTypes': _workItemTypesCtrl.text,
      'assignedTo': _assignedToCtrl.text,
      'tag': _tagCtrl.text,
      'iteration': _iterationCtrl.text,
      'area': _areaCtrl.text,
    };
  }

  void _applyDefaultProjectFilters() {
    _estadosCtrl.clear();
    _workItemTypesCtrl.clear();
    _assignedToCtrl.text = _resolveDefaultAssignedTo();
    _tagCtrl.clear();
    _iterationCtrl.clear();
    _areaCtrl.clear();
  }

  ({bool hasEstados, bool hasAssignedTo}) _applyProjectFiltersMap(
    Map<String, dynamic> decoded,
  ) {
    final hasEstados = decoded.containsKey('estados');
    _estadosCtrl.text = (decoded['estados'] as String?) ?? '';
    _workItemTypesCtrl.text = (decoded['workItemTypes'] as String?) ?? '';
    final hasAssignedTo = decoded.containsKey('assignedTo');
    if (hasAssignedTo) {
      _assignedToCtrl.text = (decoded['assignedTo'] as String?) ?? '';
    } else {
      _assignedToCtrl.text = _resolveDefaultAssignedTo();
    }
    _tagCtrl.text = (decoded['tag'] as String?) ?? '';
    _iterationCtrl.text = (decoded['iteration'] as String?) ?? '';
    _areaCtrl.text = (decoded['area'] as String?) ?? '';
    return (hasEstados: hasEstados, hasAssignedTo: hasAssignedTo);
  }

  Future<void> _onProjectsChanged(List<String> newProjects) async {
    final normalized = _normalizeProjects(newProjects);
    final currentKey = _projectsStorageKey(_selectedProjects);
    final targetKey = _projectsStorageKey(normalized);
    if (targetKey == currentKey) return;

    _filtersByProject[currentKey] = _buildCurrentProjectFiltersMap();
    final savedForTarget = _filtersByProject[targetKey];

    final epoch = ++_projectEpoch;
    setState(() {
      _selectedProjects = normalized;
      if (savedForTarget != null) {
        _applyProjectFiltersMap(savedForTarget);
      } else {
        _applyDefaultProjectFilters();
      }
      _availableTypes = const [];
      _availableStates = const [];
      _items = const [];
      _loadingTypes = true;
      _loadingStates = true;
      _selected = null;
      _inspectorOpen = false;
    });
    _inspectorAnimCtrl.reverse();
    unawaited(_saveFilters());
    await _loadAvailableTypes(forceRefresh: true, epoch: epoch);
    if (!mounted || epoch != _projectEpoch) return;
    await _loadAvailableStates(forceRefresh: true, epoch: epoch);
    if (!mounted || epoch != _projectEpoch) return;
    await _fetch(epoch: epoch);
  }

  void _applyDefaultSelectedStates() {
    final resolved = <String>[];
    if (_availableStates.isNotEmpty) {
      final byLower = {
        for (final st in _availableStates)
          st.name.trim().toLowerCase(): st.name.trim(),
      };
      for (final target in _defaultSelectedStateNames) {
        final match = byLower[target.toLowerCase()];
        if (match != null) {
          resolved.add(match);
        }
      }
    }
    if (resolved.isEmpty) {
      resolved.addAll(_defaultSelectedStateNames);
    }
    setState(() {
      _estadosCtrl.text = resolved.join(', ');
    });
  }

  Future<bool> _loadPreferences() async {
    var hasSavedEstados = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_prefKeyInspectorWidth);
      final savedFiltersRaw = prefs.getString(_prefKeyFilters);
      final savedRecentUsers = prefs.getStringList(_prefKeyRecentUsers);
      final savedCompact = prefs.getBool(_prefKeyCompactMode);
      final savedGroupBy = prefs.getString(_prefKeyGroupBy);
      final savedCollapsedGroups = prefs.getStringList(_prefKeyCollapsedGroups);
      if (!mounted) return false;
      var hasSavedAssignedTo = false;
      setState(() {
        if (savedRecentUsers != null) {
          _recentAssignedUsers = savedRecentUsers
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .take(12)
              .toList();
        }
        if (saved != null) {
          _inspectorWidth = saved.clamp(_minInspectorWidth, _maxInspectorWidth);
        }
        if (savedCompact != null) {
          _compactMode = savedCompact;
        }
        if (savedGroupBy != null) {
          for (final v in AzureDevOpsCandidatesGroupBy.values) {
            if (v.name == savedGroupBy) {
              _groupBy = v;
              break;
            }
          }
        }
        if (savedCollapsedGroups != null) {
          _collapsedGroups
            ..clear()
            ..addAll(
              savedCollapsedGroups
                  .map((e) => e.trim())
                  .where((e) => e.isNotEmpty),
            );
        }
        if (savedFiltersRaw != null && savedFiltersRaw.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(savedFiltersRaw);
            if (decoded is Map<String, dynamic>) {
              final savedProjectsList = decoded['projects'];
              if (savedProjectsList is List) {
                final parsed = savedProjectsList
                    .map((e) => e?.toString().trim() ?? '')
                    .where((e) => e.isNotEmpty)
                    .toList();
                if (parsed.isNotEmpty) {
                  _selectedProjects = _normalizeProjects(parsed);
                }
              } else {
                final savedProject = (decoded['project'] as String?)?.trim();
                if (savedProject != null && savedProject.isNotEmpty) {
                  final parsed = savedProject
                      .split(',')
                      .map((e) => e.trim())
                      .where((e) => e.isNotEmpty)
                      .toList();
                  if (parsed.isNotEmpty) {
                    _selectedProjects = _normalizeProjects(parsed);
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
              final activeKey = _projectsStorageKey(_selectedProjects);
              final activeMap = _filtersByProject[activeKey];
              if (activeMap != null) {
                final restored = _applyProjectFiltersMap(activeMap);
                hasSavedEstados = restored.hasEstados;
                hasSavedAssignedTo = restored.hasAssignedTo;
              } else {
                final restored = _applyProjectFiltersMap(decoded);
                hasSavedEstados = restored.hasEstados;
                hasSavedAssignedTo = restored.hasAssignedTo;
                _filtersByProject[activeKey] = _buildCurrentProjectFiltersMap();
              }
            }
          } catch (_) {}
        }
        if (!hasSavedAssignedTo) {
          _assignedToCtrl.text = _resolveDefaultAssignedTo();
        }
      });
    } catch (_) {
      if (mounted && _assignedToCtrl.text.trim().isEmpty) {
        _assignedToCtrl.text = _resolveDefaultAssignedTo();
      }
    }
    return hasSavedEstados;
  }

  Future<void> _saveFilters() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final currentSnapshot = _buildCurrentProjectFiltersMap();
      _filtersByProject[_projectsStorageKey(_selectedProjects)] =
          currentSnapshot;
      final payload = <String, dynamic>{
        ...currentSnapshot,
        'projects': _selectedProjects,
        'project': _projectsQueryParam,
        'byProject': _filtersByProject,
      };
      await prefs.setString(_prefKeyFilters, jsonEncode(payload));
    } catch (_) {}
  }

  Future<void> _saveInspectorWidth() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefKeyInspectorWidth, _inspectorWidth);
    } catch (_) {}
  }

  Future<void> _toggleCompactMode() async {
    final next = !_compactMode;
    setState(() => _compactMode = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKeyCompactMode, next);
    } catch (_) {}
  }

  Future<void> _setGroupBy(AzureDevOpsCandidatesGroupBy next) async {
    if (_groupBy == next) return;
    setState(() => _groupBy = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefKeyGroupBy, next.name);
    } catch (_) {}
  }

  Future<void> _saveCollapsedGroups() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final sorted = _collapsedGroups.toList()..sort();
      await prefs.setStringList(_prefKeyCollapsedGroups, sorted);
    } catch (_) {}
  }

  String _groupLabelForWorkItem(AzureDevOpsWorkItemSummary wi) {
    switch (_groupBy) {
      case AzureDevOpsCandidatesGroupBy.none:
        return '';
      case AzureDevOpsCandidatesGroupBy.project:
        return resolveAzureDevOpsProjectName(
              project: wi.project,
              areaPath: wi.areaPath,
              url: wi.webUrl,
            ) ??
            'Sin proyecto';
      case AzureDevOpsCandidatesGroupBy.state:
        final st = wi.state.trim();
        return st.isNotEmpty ? st : 'Sin estado DevOps';
    }
  }

  Color _accentColorForGroup(String label, ColorScheme cs, bool isDark) {
    if (_groupBy == AzureDevOpsCandidatesGroupBy.project) {
      return projectGroupAccentColor(label, isDark: isDark);
    }
    if (_groupBy == AzureDevOpsCandidatesGroupBy.state) {
      final lower = label.trim().toLowerCase();
      for (final st in _availableStates) {
        if (st.name.trim().toLowerCase() == lower) {
          final hex = st.color?.replaceAll('#', '').trim() ?? '';
          if (hex.length == 6) {
            final parsed = int.tryParse('FF$hex', radix: 16);
            if (parsed != null) return Color(parsed);
          }
          break;
        }
      }
      if (lower.contains('hecho') ||
          lower.contains('cerrad') ||
          lower.contains('complet') ||
          lower.contains('done') ||
          lower.contains('closed')) {
        return Colors.green;
      }
      if (lower.contains('curso') ||
          lower.contains('progreso') ||
          lower.contains('desarrollo') ||
          lower.contains('activo') ||
          lower.contains('active') ||
          lower.contains('doing')) {
        return const Color(0xFF0078D4);
      }
      if (lower.contains('bloque') ||
          lower.contains('rechaz') ||
          lower.contains('removed')) {
        return Colors.redAccent;
      }
      return Colors.amber.shade700;
    }
    return cs.primary;
  }

  void _scheduleDebouncedFetch() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      _fetch();
    });
  }

  bool get _isEditingText {
    final primaryFocus = FocusManager.instance.primaryFocus;
    final ctx = primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _onPinnedWorkItemsChanged() {
    if (!mounted) return;
    unawaited(_resolvePinnedWorkItems());
  }

  List<AzureDevOpsWorkItemSummary> get _unpinnedItems {
    if (_pinnedItems.isEmpty) return _items;
    final pinnedIds = _pinnedItems.map((e) => e.id).toSet();
    return _items.where((e) => !pinnedIds.contains(e.id)).toList();
  }

  List<AzureDevOpsWorkItemSummary> get _visibleItemsOrder {
    final pinnedVisible = _pinnedSectionCollapsed
        ? const <AzureDevOpsWorkItemSummary>[]
        : _pinnedItems;
    return [...pinnedVisible, ..._unpinnedItems];
  }

  List<AzureDevOpsWorkItemSummary> get _allKnownItems => [
    ..._pinnedItems,
    ..._unpinnedItems,
  ];

  bool _isPinnedOutOfFilter(AzureDevOpsWorkItemSummary wi) {
    if (_loading && _items.isEmpty) return false;
    return !_filteredWorkItemIds.contains(wi.id);
  }

  Future<void> _togglePinWorkItem(AzureDevOpsWorkItemSummary wi) async {
    if (wi.id <= 0) return;
    final nowPinned = await PinnedItemsService.toggleWorkItemPin(wi);
    if (!mounted) return;
    AppToast.info(
      nowPinned
          ? 'Work Item #${wi.id} anclado'
          : 'Work Item #${wi.id} desanclado',
    );
  }

  Future<void> _onMovePinnedWorkItem(int fromIndex, int toIndex) async {
    if (_pinnedItems.length < 2 || fromIndex == toIndex) return;
    _skipNextPinnedHydration = true;
    final moved = await PinnedItemsService.movePinnedWorkItem(
      fromIndex,
      toIndex,
    );
    if (!moved) {
      _skipNextPinnedHydration = false;
    }
  }

  Future<void> _resolvePinnedWorkItems() async {
    final skipHydration = _skipNextPinnedHydration;
    _skipNextPinnedHydration = false;
    final epoch = ++_pinnedResolveEpoch;
    final pinnedIds = PinnedItemsService.pinnedWorkItemIds;
    if (pinnedIds.isEmpty) {
      if (mounted && _pinnedItems.isNotEmpty) {
        setState(() {
          _pinnedItems = const [];
          _syncSelectedAfterListChange();
        });
      }
      return;
    }

    final currentById = <int, AzureDevOpsWorkItemSummary>{
      for (final wi in _items) wi.id: wi,
    };
    final prevPinnedById = <int, AzureDevOpsWorkItemSummary>{
      for (final wi in _pinnedItems) wi.id: wi,
    };

    // Si proviene de un reordenamiento local (drag & drop) con todos los IDs
    // ya resueltos en memoria, actualizar el orden inmediatamente sin refetch HTTP.
    final isPureReorder =
        skipHydration &&
        _pinnedItems.length == pinnedIds.length &&
        pinnedIds.every(
          (id) => currentById.containsKey(id) || prevPinnedById.containsKey(id),
        );
    if (isPureReorder) {
      final reordered = <AzureDevOpsWorkItemSummary>[];
      for (final id in pinnedIds) {
        final wi = currentById[id] ?? prevPinnedById[id];
        if (wi != null) {
          reordered.add(wi);
        }
      }
      if (mounted) {
        setState(() {
          _pinnedItems = reordered;
          _syncSelectedAfterListChange();
        });
      }
      return;
    }

    // 1) Mostrar inmediatamente desde _items, estado previo o snapshot en caché.
    final now = DateTime.now();
    final immediate = <AzureDevOpsWorkItemSummary>[];
    final missingIds = <int>[];
    for (final id in pinnedIds) {
      final fromFiltered = currentById[id];
      if (fromFiltered != null) {
        immediate.add(fromFiltered);
        unawaited(PinnedItemsService.updateWorkItemSnapshot(fromFiltered));
      } else {
        final fallback =
            prevPinnedById[id] ?? PinnedItemsService.getWorkItemSnapshot(id);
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
        _pinnedItems = immediate;
        _syncSelectedAfterListChange();
      });
    }

    if (missingIds.isEmpty) return;

    // 2) Hidratar en paralelo por ID solo los Work Items sin hidratación reciente.
    final fetchedById = <int, AzureDevOpsWorkItemSummary>{};
    await Future.wait(
      missingIds.map((id) async {
        try {
          final detail = await AzureDevOpsService.instance.getWorkItemDetail(
            id,
            incluirComentarios: false,
          );
          fetchedById[id] = detail.summary;
          _pinnedHydratedAt[id] = DateTime.now();
          unawaited(PinnedItemsService.updateWorkItemSnapshot(detail.summary));
        } catch (_) {
          // Conservar snapshot local si la consulta individual falla.
        }
      }),
    );

    if (!mounted || epoch != _pinnedResolveEpoch) return;

    final refreshedIds = PinnedItemsService.pinnedWorkItemIds;
    final resolved = <AzureDevOpsWorkItemSummary>[];
    for (final id in refreshedIds) {
      final wi =
          currentById[id] ??
          fetchedById[id] ??
          prevPinnedById[id] ??
          PinnedItemsService.getWorkItemSnapshot(id);
      if (wi != null) {
        resolved.add(wi);
      }
    }

    setState(() {
      _pinnedItems = resolved;
      _syncSelectedAfterListChange();
    });
    if (fetchedById.isNotEmpty) {
      unawaited(_prefetchWorkItemTypeMetadata(fetchedById.values.toList()));
    }
  }

  void _syncSelectedAfterListChange() {
    if (_selected == null) return;
    final all = _allKnownItems;
    _selected = all.where((e) => e.id == _selected!.id).firstOrNull;
    if (_selected == null) {
      _inspectorOpen = false;
      _inspectorAnimCtrl.reverse();
    }
  }

  void _moveSelectionBy(int delta) {
    final visible = _visibleItemsOrder;
    if (_isEditingText || visible.isEmpty) return;
    final currentIdx =
        _focusedIndex ??
        (_selected != null
            ? visible.indexWhere((e) => e.id == _selected!.id)
            : -1);
    final nextIdx = currentIdx < 0
        ? (delta > 0 ? 0 : visible.length - 1)
        : (currentIdx + delta).clamp(0, visible.length - 1);
    setState(() => _focusedIndex = nextIdx);
  }

  void _openFocusedCandidate() {
    final visible = _visibleItemsOrder;
    if (_isEditingText || visible.isEmpty) return;
    final idx = _focusedIndex;
    if (idx == null || idx < 0 || idx >= visible.length) return;
    _openInspectorFor(visible[idx]);
  }

  void _clearAllActiveFilters() {
    _searchDebounce?.cancel();
    _removeMentionOverlay();
    setState(() {
      _assignedToCtrl.clear();
      _estadosCtrl.clear();
      _workItemTypesCtrl.clear();
      _tagCtrl.clear();
      _iterationCtrl.clear();
      _areaCtrl.clear();
    });
    unawaited(_saveFilters());
    _fetch();
  }

  @override
  void dispose() {
    PinnedItemsService.workItemIdsListenable.removeListener(
      _onPinnedWorkItemsChanged,
    );
    _removeMentionOverlay();
    _assignedToFocusNode.removeListener(_onAssignedToFocusChanged);
    _assignedToFocusNode.dispose();
    _hoveredWorkItemIdNotifier.dispose();
    _searchDebounce?.cancel();
    _listFocusNode.dispose();
    _inspectorAnimCtrl.dispose();
    _eventsSub?.cancel();
    _estadosCtrl.dispose();
    _workItemTypesCtrl.dispose();
    _assignedToCtrl.dispose();
    _tagCtrl.dispose();
    _iterationCtrl.dispose();
    _areaCtrl.dispose();
    super.dispose();
  }

  // ── Autocompletado @usuario para el filtro Asignado a ──────────────────────

  ({int start, int end, String query})? _activeMentionSegment() {
    final text = _assignedToCtrl.text;
    final sel = _assignedToCtrl.selection;
    final cursor =
        sel.isValid && sel.baseOffset >= 0 && sel.baseOffset <= text.length
        ? sel.baseOffset
        : text.length;
    final beforeCursor = text.substring(0, cursor);
    final lastSep = beforeCursor.lastIndexOf(RegExp(r'[,;]'));
    final segStart = lastSep + 1;
    final rawSeg = beforeCursor.substring(segStart);
    final leadingSpaces = rawSeg.length - rawSeg.trimLeft().length;
    final tokenStart = segStart + leadingSpaces;
    final token = text.substring(tokenStart, cursor);
    if (!token.startsWith('@')) return null;
    return (start: tokenStart, end: cursor, query: token.substring(1));
  }

  List<_AssignedUserSuggestion> _buildAssignedUserSuggestions(String query) {
    final q = query.trim().toLowerCase();
    final suggestions = <_AssignedUserSuggestion>[];
    final seenValues = <String>{};

    void addCandidate({
      required String value,
      required String displayName,
      String? email,
      bool isMacro = false,
    }) {
      final cleanVal = value.trim();
      if (cleanVal.isEmpty) return;
      final key = cleanVal.toLowerCase();
      if (!seenValues.add(key)) return;
      suggestions.add(
        _AssignedUserSuggestion(
          value: cleanVal,
          displayName: displayName.trim().isNotEmpty
              ? displayName.trim()
              : cleanVal,
          email: email != null && email.trim().isNotEmpty ? email.trim() : null,
          isMacro: isMacro,
        ),
      );
    }

    // 1. Macro @Me
    final defaultAssigned = _resolveDefaultAssignedTo();
    addCandidate(
      value: '@Me',
      displayName: '@Me (Usuario actual)',
      email: defaultAssigned.isNotEmpty ? defaultAssigned : null,
      isMacro: true,
    );

    // 2. Usuario autenticado
    final authCtx = AzureDevOpsAuthService.instance.authContext.value;
    final authEmail = authCtx?.email?.trim() ?? '';
    final authName = authCtx?.displayName?.trim() ?? '';
    if (authEmail.isNotEmpty || authName.isNotEmpty) {
      addCandidate(
        value: authEmail.isNotEmpty ? authEmail : authName,
        displayName: authName.isNotEmpty ? authName : authEmail,
        email: authEmail.isNotEmpty ? authEmail : null,
      );
    }

    // 3. Usuarios conocidos de Work Items cargados o fijados
    for (final wi in _allKnownItems) {
      final aName = wi.assignedTo?.trim() ?? '';
      final aEmail = wi.assignedToEmail?.trim() ?? '';
      if (aEmail.isNotEmpty || aName.isNotEmpty) {
        addCandidate(
          value: aEmail.isNotEmpty ? aEmail : aName,
          displayName: aName.isNotEmpty ? aName : aEmail,
          email: aEmail.isNotEmpty ? aEmail : null,
        );
      }
      final cName = wi.createdBy?.trim() ?? '';
      final cEmail = wi.createdByEmail?.trim() ?? '';
      if (cEmail.isNotEmpty || cName.isNotEmpty) {
        addCandidate(
          value: cEmail.isNotEmpty ? cEmail : cName,
          displayName: cName.isNotEmpty ? cName : cEmail,
          email: cEmail.isNotEmpty ? cEmail : null,
        );
      }
    }

    // 4. Historial reciente persistido
    for (final recent in _recentAssignedUsers) {
      addCandidate(
        value: recent,
        displayName: recent,
        email: recent.contains('@') && recent.toLowerCase() != '@me'
            ? recent
            : null,
      );
    }

    if (q.isEmpty) {
      return suggestions.take(10).toList();
    }

    return suggestions
        .where((s) {
          if (s.isMacro && ('me'.startsWith(q) || 'yo'.startsWith(q))) {
            return true;
          }
          final valLow = s.value.toLowerCase();
          final nameLow = s.displayName.toLowerCase();
          final emailLow = s.email?.toLowerCase() ?? '';
          return valLow.contains(q) ||
              nameLow.contains(q) ||
              emailLow.contains(q);
        })
        .take(10)
        .toList();
  }

  Future<void> _rememberAssignedUsers(Iterable<String> users) async {
    final additions = <String>[];
    for (final raw in users) {
      var clean = raw.trim();
      if (clean.isEmpty || clean.toLowerCase() == '@me') continue;
      if (clean.startsWith('@')) {
        clean = clean.substring(1).trim();
      }
      if (clean.isNotEmpty) additions.add(clean);
    }
    if (additions.isEmpty) return;

    final merged = <String>[];
    final seen = <String>{};
    for (final item in [...additions, ..._recentAssignedUsers]) {
      final key = item.toLowerCase();
      if (seen.add(key)) {
        merged.add(item);
        if (merged.length >= 12) break;
      }
    }
    _recentAssignedUsers = merged;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefKeyRecentUsers, merged);
    } catch (_) {}
  }

  void _onAssignedToFocusChanged() {
    if (!_assignedToFocusNode.hasFocus) {
      _removeMentionOverlay();
    } else {
      _syncMentionOverlay();
    }
  }

  KeyEventResult _handleAssignedToKeyEvent(FocusNode node, KeyEvent event) {
    if (_mentionOverlay == null || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final seg = _activeMentionSegment();
    final suggestions = seg != null
        ? _buildAssignedUserSuggestions(seg.query)
        : const <_AssignedUserSuggestion>[];

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _removeMentionOverlay();
      return KeyEventResult.handled;
    }
    if (suggestions.isEmpty) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _mentionHighlightIndex =
          (_mentionHighlightIndex + 1) % suggestions.length;
      _mentionOverlay?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _mentionHighlightIndex =
          (_mentionHighlightIndex - 1 + suggestions.length) %
          suggestions.length;
      _mentionOverlay?.markNeedsBuild();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.tab) {
      final idx = _mentionHighlightIndex.clamp(0, suggestions.length - 1);
      _applyMentionSuggestion(suggestions[idx]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _removeMentionOverlay() {
    _mentionOverlay?.remove();
    _mentionOverlay = null;
    _mentionHighlightIndex = 0;
  }

  void _syncMentionOverlay() {
    if (!mounted) return;
    final seg = _activeMentionSegment();
    if (seg == null) {
      _removeMentionOverlay();
      return;
    }
    final suggestions = _buildAssignedUserSuggestions(seg.query);
    if (suggestions.isEmpty) {
      _removeMentionOverlay();
      return;
    }
    if (_mentionHighlightIndex >= suggestions.length) {
      _mentionHighlightIndex = 0;
    }
    if (_mentionOverlay != null) {
      _mentionOverlay!.markNeedsBuild();
      return;
    }

    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    _mentionOverlay = OverlayEntry(
      builder: (overlayContext) {
        final activeSeg = _activeMentionSegment();
        if (activeSeg == null) return const SizedBox.shrink();
        final currentSuggestions = _buildAssignedUserSuggestions(
          activeSeg.query,
        );
        if (currentSuggestions.isEmpty) return const SizedBox.shrink();

        final cs = Theme.of(overlayContext).colorScheme;
        final isDark = Theme.of(overlayContext).brightness == Brightness.dark;
        final safeHighlight = _mentionHighlightIndex.clamp(
          0,
          currentSuggestions.length - 1,
        );

        return Positioned(
          width: 300,
          child: CompositedTransformFollower(
            link: _assignedToLayerLink,
            showWhenUnlinked: false,
            offset: const Offset(0, 38),
            child: TextFieldTapRegion(
              child: TapRegion(
                groupId: _mentionTapGroupId,
                onTapOutside: (_) => _removeMentionOverlay(),
                child: Material(
                  key: const ValueKey('candidates_assigned_mention_popover'),
                  elevation: 8,
                  color: isDark ? cs.surfaceContainerHigh : cs.surface,
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: Container(
                    constraints: const BoxConstraints(maxHeight: 260),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 7, 10, 5),
                          child: Row(
                            children: [
                              Icon(
                                Icons.alternate_email_rounded,
                                size: 13,
                                color: cs.primary,
                              ),
                              const SizedBox(width: 5),
                              Expanded(
                                child: Text(
                                  'Seleccionar usuario (Enter o clic)',
                                  maxLines: 1,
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
                          color: cs.outlineVariant.withValues(alpha: 0.4),
                        ),
                        Flexible(
                          child: ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            shrinkWrap: true,
                            itemCount: currentSuggestions.length,
                            itemBuilder: (_, idx) {
                              final item = currentSuggestions[idx];
                              final isHighlighted = idx == safeHighlight;
                              return InkWell(
                                key: ValueKey(
                                  'candidates_mention_option_${item.value}',
                                ),
                                onTap: () => _applyMentionSuggestion(item),
                                onHover: (hovered) {
                                  if (hovered &&
                                      _mentionHighlightIndex != idx) {
                                    _mentionHighlightIndex = idx;
                                    WidgetsBinding.instance
                                        .addPostFrameCallback((_) {
                                          if (mounted) {
                                            _mentionOverlay?.markNeedsBuild();
                                          }
                                        });
                                  }
                                },
                                child: Container(
                                  color: isHighlighted
                                      ? cs.primary.withValues(
                                          alpha: isDark ? 0.18 : 0.10,
                                        )
                                      : Colors.transparent,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 7,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        item.isMacro
                                            ? Icons.bolt_rounded
                                            : Icons.person_outline_rounded,
                                        size: 15,
                                        color: item.isMacro
                                            ? cs.primary
                                            : cs.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(
                                              item.displayName,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                                color: cs.onSurface,
                                              ),
                                            ),
                                            if (item.email != null &&
                                                item.email != item.displayName)
                                              Text(
                                                item.email!,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: cs.onSurfaceVariant,
                                                ),
                                              ),
                                          ],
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
            ),
          ),
        );
      },
    );
    overlay.insert(_mentionOverlay!);
  }

  void _applyMentionSuggestion(_AssignedUserSuggestion suggestion) {
    final seg = _activeMentionSegment();
    final text = _assignedToCtrl.text;
    final replaced = seg != null
        ? text.replaceRange(seg.start, seg.end, suggestion.value)
        : (text.trim().isEmpty
              ? suggestion.value
              : '${text.trim()}, ${suggestion.value}');
    final normalizedUsers = AzureDevOpsCandidatesView.parseAssignedToUsers(
      replaced,
    );
    final nextText = normalizedUsers.join(', ');

    _removeMentionOverlay();
    _searchDebounce?.cancel();
    setState(() {
      _assignedToCtrl.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
    });
    unawaited(_rememberAssignedUsers([suggestion.value]));
    unawaited(_saveFilters());
    _fetch();
  }

  void _removeAssignedUser(String userToRemove) {
    final targetLower = userToRemove.trim().toLowerCase();
    final remaining = AzureDevOpsCandidatesView.parseAssignedToUsers(
      _assignedToCtrl.text,
    ).where((u) => u.trim().toLowerCase() != targetLower).toList();
    _removeMentionOverlay();
    _searchDebounce?.cancel();
    final nextText = remaining.join(', ');
    setState(() {
      _assignedToCtrl.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: nextText.length),
      );
    });
    unawaited(_saveFilters());
    _fetch();
  }

  List<String> _parseCommaTokens(String raw) =>
      raw.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

  void _setSelectedStates(List<String> states) {
    setState(() {
      _estadosCtrl.text = states.join(', ');
    });
    unawaited(_saveFilters());
    _fetch();
  }

  Future<void> _setSelectedWorkItemTypes(List<String> types) async {
    final epoch = _projectEpoch;
    setState(() {
      _workItemTypesCtrl.text = types.join(', ');
    });
    unawaited(_saveFilters());
    await _loadAvailableStates(epoch: epoch);
    if (!mounted || epoch != _projectEpoch) return;

    if (_availableStates.isNotEmpty) {
      final validLower = {
        for (final s in _availableStates) s.name.trim().toLowerCase(),
      };
      final currentStates = _parseCommaTokens(_estadosCtrl.text);
      final pruned = currentStates
          .where((s) => validLower.contains(s.trim().toLowerCase()))
          .toList();
      if (pruned.length != currentStates.length) {
        setState(() {
          _estadosCtrl.text = pruned.join(', ');
        });
        unawaited(_saveFilters());
      }
    }
    await _fetch(epoch: epoch);
  }

  Future<void> _fetch({bool silent = false, int? epoch}) async {
    final targetEpoch = epoch ?? _projectEpoch;
    final targetProjects = _projectsQueryParam;
    if (!silent) {
      unawaited(_saveFilters());
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final assignedToQuery = AzureDevOpsCandidatesView.formatAssignedToQuery(
        _assignedToCtrl.text,
      );
      final parsedAssignedUsers =
          AzureDevOpsCandidatesView.parseAssignedToUsers(_assignedToCtrl.text);
      if (parsedAssignedUsers.isNotEmpty) {
        unawaited(_rememberAssignedUsers(parsedAssignedUsers));
      }
      final list = await AzureDevOpsService.instance.getWorkItemsPase(
        projects: targetProjects,
        estados: _estadosCtrl.text,
        workItemTypes: _workItemTypesCtrl.text,
        assignedTo: assignedToQuery,
        tag: _tagCtrl.text,
        iterationPath: _iterationCtrl.text,
        areaPath: _areaCtrl.text,
        top: 50,
      );
      if (!mounted || targetEpoch != _projectEpoch) return;
      DevOpsUserMentionService.instance.registerFromSummaries(list);
      setState(() {
        _items = list;
        _filteredWorkItemIds = {for (final wi in list) wi.id};
        _loading = false;
        _error = null;
        _lastUpdatedAt = DateTime.now();
        _syncSelectedAfterListChange();
      });
      unawaited(_resolvePinnedWorkItems());
      unawaited(_prefetchWorkItemTypeMetadata(list));
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) _fetch();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _createLocalTicketFromWorkItem(
    AzureDevOpsWorkItemSummary wi,
  ) async {
    if (_verifyingCreateWorkItemId != null) return;
    setState(() => _verifyingCreateWorkItemId = wi.id);

    AzureDevOpsWorkItemSummary? verified;
    bool retryAfterAuth = false;
    try {
      final detail = await AzureDevOpsService.instance.getWorkItemDetail(
        wi.id,
        incluirComentarios: false,
      );
      if (!mounted) return;
      final fresh = detail.summary;

      if (fresh.tieneTicketDespliegueLocal) {
        AppToast.warning(
          'El Work Item #${wi.id} ya tiene una ficha de pase registrada.',
        );
        unawaited(_fetch(silent: true));
        return;
      }

      verified = fresh;
    } on AzureDevOpsApiException catch (e) {
      if (!mounted) return;
      if (e.isAuthError) {
        final renewed = await AzureDevOpsAuthDialog.show(
          context,
          renewalReason: e.message,
        );
        if (renewed && mounted) {
          retryAfterAuth = true;
        }
      } else if (e.isNotFound) {
        AppToast.error(
          'No se puede crear la ficha: el Work Item #${wi.id} fue eliminado o ya no existe en Azure DevOps.',
        );
        setState(() {
          _items = _items.where((item) => item.id != wi.id).toList();
          if (_selected?.id == wi.id) {
            _selected = null;
            _inspectorOpen = false;
            _inspectorAnimCtrl.reverse();
          }
        });
        unawaited(_fetch(silent: true));
        return;
      } else {
        AppToast.error(
          'No se pudo verificar el estado del Work Item #${wi.id} en Azure DevOps: ${e.message}',
        );
        return;
      }
    } catch (e) {
      if (!mounted) return;
      final cleanMsg = e.toString().replaceFirst('Exception: ', '');
      AppToast.error(
        'No se pudo verificar el estado del Work Item #${wi.id} en Azure DevOps: $cleanMsg',
      );
      return;
    } finally {
      if (mounted && _verifyingCreateWorkItemId == wi.id) {
        setState(() => _verifyingCreateWorkItemId = null);
      }
    }

    if (retryAfterAuth && mounted) {
      await _createLocalTicketFromWorkItem(wi);
      return;
    }

    if (verified == null || !mounted) return;

    _openLocalTicketEditorForWorkItem(verified, fallbackUrl: wi.webUrl);
  }

  void _openLocalTicketEditorForWorkItem(
    AzureDevOpsWorkItemSummary wi, {
    String? fallbackUrl,
    VoidCallback? onLocalTicketCreated,
  }) {
    final editorContext = rootDialogContext ?? (mounted ? context : null);
    if (editorContext == null) return;

    final draft = DeployTicket(
      numeroSolicitud: wi.id.toString(),
      url: wi.webUrl ?? fallbackUrl ?? buildAzureDevOpsWorkItemUrl(wi.id),
      tipoSolicitud: 'Freshserver',
      database: 'DESA',
      databaseDestino: 'PROD',
      usuarioCrea: AzureDevOpsAuthService.resolveCurrentUser().toUpperCase(),
    );
    final notifyLocalTicketCreated =
        onLocalTicketCreated ?? widget.onLocalTicketCreated;
    showDeployTicketEditorWindow(
      editorContext,
      initialTicket: draft,
      onSaved: (_) {
        notifyLocalTicketCreated?.call();
        if (mounted) {
          _fetch(silent: true);
        }
      },
    );
  }

  Future<void> _openCreateWorkItemWizard() async {
    final onLocalTicketCreated = widget.onLocalTicketCreated;
    final selectedTypes = _workItemTypesCtrl.text
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final initialType = selectedTypes.length == 1 ? selectedTypes.first : null;

    final result = await showAzureDevOpsCreateWorkItemDialog(
      context,
      initialProject: _primaryProjectForCreation,
      availableProjects: _availableProjects,
      initialWorkItemType: initialType,
      initialAssignedTo: _assignedToCtrl.text.trim().isEmpty
          ? null
          : _assignedToCtrl.text.trim(),
      initialIterationPath: _iterationCtrl.text.trim().isEmpty
          ? null
          : _iterationCtrl.text.trim(),
      initialAreaPath: _areaCtrl.text.trim().isEmpty
          ? null
          : _areaCtrl.text.trim(),
      initialTag: _tagCtrl.text.trim().isEmpty ? null : _tagCtrl.text.trim(),
      availableWorkItemTypes: _availableTypes.isNotEmpty
          ? _availableTypes.map((e) => e.name).toList()
          : _defaultWorkItemTypes,
    );

    if (result == null) return;

    final created = result.workItem;
    AppToast.success(
      'Work Item #${created.id} (${created.workItemType}) creado en Azure DevOps.',
    );

    if (mounted) {
      // Insertar en la parte superior si no existe aún y abrirlo en el inspector
      setState(() {
        final exists = _items.any((e) => e.id == created.id);
        if (!exists) {
          _items = [created, ..._items];
        }
        _selected = created;
        _inspectorOpen = true;
        _inspectorRefreshTick++;
      });
      _inspectorAnimCtrl.forward();

      unawaited(_fetch(silent: true));
    }

    if (result.createLocalTicket) {
      _openLocalTicketEditorForWorkItem(
        created,
        onLocalTicketCreated: onLocalTicketCreated,
      );
    }
  }

  /// Precarga los metadatos de cada `workItemType` distinto (1 solicitud por tipo)
  /// para saber cuáles tipos disponen de caja de comentarios de Certificación.
  Future<void> _prefetchWorkItemTypeMetadata(
    Iterable<AzureDevOpsWorkItemSummary> items,
  ) async {
    final samples = <String, int>{};
    for (final wi in items) {
      final type = wi.workItemType.trim();
      if (wi.id > 0 && type.isNotEmpty) {
        samples.putIfAbsent(type, () => wi.id);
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

  String? _resolveProjectForCandidate(AzureDevOpsWorkItemSummary wi) {
    return resolveAzureDevOpsProjectName(
      project: wi.project,
      areaPath: wi.areaPath,
      url: wi.webUrl,
    );
  }

  bool _hasCertificationCommentBox(AzureDevOpsWorkItemSummary wi) {
    final project = _resolveProjectForCandidate(wi);
    final meta = project != null
        ? AzureDevOpsService.instance.getCachedMetadataForProjectAndType(
            project: project,
            workItemType: wi.workItemType,
          )
        : AzureDevOpsService.instance.getCachedMetadataForType(wi.workItemType);
    return meta?.hasCertificationCommentBox ?? false;
  }

  List<String> _knownStateNamesForProject(String? project) {
    final target = project?.trim().toLowerCase() ?? '';
    final seen = <String>{};
    final result = <String>[];

    // Solo reutilizar _availableStates si corresponde a un único proyecto igual
    // al del Work Item (evitando mezclar estados de otros proyectos).
    final isSameSingleProject =
        target.isNotEmpty &&
        !_isAllProjectsSelected &&
        _selectedProjects.length == 1 &&
        _selectedProjects.first.trim().toLowerCase() == target;
    if (isSameSingleProject) {
      for (final opt in _availableStates) {
        final clean = opt.name.trim();
        if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
          result.add(clean);
        }
      }
    }

    for (final item in _allKnownItems) {
      final clean = item.state.trim();
      if (clean.isEmpty) continue;
      if (target.isNotEmpty) {
        final itemProj = _resolveProjectForCandidate(item)?.toLowerCase() ?? '';
        if (itemProj != target) continue;
      }
      if (seen.add(clean.toLowerCase())) {
        result.add(clean);
      }
    }
    return result;
  }

  void _handleQuickWorkItemMutated(int workItemId, {bool refreshList = true}) {
    if (!mounted) return;
    setState(() {
      if (_selected?.id == workItemId) {
        _inspectorRefreshTick++;
      }
    });
    if (refreshList) {
      unawaited(_fetch(silent: true));
    }
  }

  Future<void> _openQuickStateChange(AzureDevOpsWorkItemSummary wi) async {
    final project = _resolveProjectForCandidate(wi);
    await showAzureDevOpsStateChangeDialog(
      context,
      workItemId: wi.id,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
      project: project,
      initialState: wi.state,
      workItemTitle: wi.title,
      workItemType: wi.workItemType,
      knownStates: _knownStateNamesForProject(project),
      onMutated: () => _handleQuickWorkItemMutated(wi.id),
    );
  }

  Future<void> _openQuickCertification(AzureDevOpsWorkItemSummary wi) async {
    final project = _resolveProjectForCandidate(wi);
    await showAzureDevOpsCertificationDialog(
      context,
      workItemId: wi.id,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
      project: project,
      workItemTitle: wi.title,
      workItemType: wi.workItemType,
      onMutated: () => _handleQuickWorkItemMutated(wi.id),
    );
  }

  Future<void> _openQuickComments(
    AzureDevOpsWorkItemSummary wi, {
    int initialTabIndex = 0,
  }) async {
    await showAzureDevOpsCommentsDialog(
      context,
      workItemId: wi.id,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
      workItemTitle: wi.title,
      workItemType: wi.workItemType,
      initialTabIndex: initialTabIndex,
      onMutated: () => _handleQuickWorkItemMutated(wi.id, refreshList: false),
    );
  }

  void _openWorkItemCopilot(AzureDevOpsWorkItemSummary wi) {
    WorkItemCopilotDialog.showForWorkItemId(
      context,
      workItemId: wi.id,
      initialTitle: wi.title,
      initialWorkItemType: wi.workItemType,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
    );
  }

  Widget _buildInspectorQuickActionsBar({
    required AzureDevOpsWorkItemSummary wi,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final showCert = _hasCertificationCommentBox(wi);
    return Container(
      key: const ValueKey('candidates_inspector_quick_actions_bar'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.025)
            : cs.surfaceContainerLow.withValues(alpha: 0.7),
        border: Border(
          bottom: BorderSide(
            color: cs.outlineVariant.withValues(alpha: 0.45),
            width: 0.8,
          ),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _buildInspectorQuickActionChip(
              key: const ValueKey('candidates_inspector_quick_state_btn'),
              icon: Icons.published_with_changes_rounded,
              color: const Color(0xFF0078D4),
              label: 'Estado',
              tooltip: 'Cambiar estado del Work Item #${wi.id}',
              isDark: isDark,
              onPressed: () => _openQuickStateChange(wi),
            ),
            if (showCert) ...[
              const SizedBox(width: 6),
              _buildInspectorQuickActionChip(
                key: const ValueKey('candidates_inspector_quick_cert_btn'),
                icon: Icons.verified_outlined,
                color: Colors.teal.shade400,
                label: 'Certificación',
                tooltip: 'Editar certificación del Work Item #${wi.id}',
                isDark: isDark,
                onPressed: () => _openQuickCertification(wi),
              ),
            ],
            const SizedBox(width: 6),
            _buildInspectorQuickActionChip(
              key: const ValueKey('candidates_inspector_quick_comments_btn'),
              icon: Icons.forum_outlined,
              color: Colors.amber.shade700,
              label: 'Comentarios',
              tooltip:
                  'Ver histórico y agregar comentarios al Work Item #${wi.id}',
              isDark: isDark,
              onPressed: () => _openQuickComments(wi),
            ),
            const SizedBox(width: 6),
            _buildInspectorQuickActionChip(
              key: const ValueKey('candidates_inspector_quick_copilot_btn'),
              icon: Icons.auto_awesome_rounded,
              color: cs.primary,
              label: 'Analizar',
              tooltip: 'Analizar Work Item #${wi.id} con Copilot',
              isDark: isDark,
              onPressed: () => _openWorkItemCopilot(wi),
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

  String _formatShortDate(String? rawIso) {
    if (rawIso == null || rawIso.trim().isEmpty) return '';
    final dt = DateTime.tryParse(rawIso.trim());
    if (dt == null) return rawIso.trim();
    final local = dt.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mm = local.month.toString().padLeft(2, '0');
    final yyyy = local.year.toString();
    final hh = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$dd/$mm/$yyyy $hh:$min';
  }

  Color _workItemTypeAccent(String workItemType, ColorScheme cs) {
    final lower = workItemType.trim().toLowerCase();
    if (lower.contains('bug') || lower.contains('impediment')) {
      return Colors.deepOrange;
    }
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return Colors.indigo;
    }
    if (lower.contains('backlog') || lower.contains('user story')) {
      return const Color(0xFF0078D4);
    }
    return cs.tertiary;
  }

  IconData _workItemTypeIcon(String workItemType) {
    final lower = workItemType.trim().toLowerCase();
    if (lower.contains('bug')) return Icons.bug_report_outlined;
    if (lower.contains('impediment')) return Icons.block_rounded;
    if (lower.contains('solicitud') || lower.contains('mesa')) {
      return Icons.support_agent_rounded;
    }
    if (lower.contains('backlog') || lower.contains('user story')) {
      return Icons.bookmark_border_rounded;
    }
    return Icons.work_outline_rounded;
  }

  InputDecoration _buildFilterInputDecoration({
    required ColorScheme cs,
    required bool isDark,
    required String labelText,
    String? hintText,
    IconData? prefixIcon,
    Widget? suffixIcon,
  }) {
    return InputDecoration(
      labelText: labelText,
      labelStyle: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
      hintText: hintText,
      hintStyle: TextStyle(
        fontSize: 11.5,
        color: cs.onSurfaceVariant.withValues(alpha: 0.55),
      ),
      isDense: true,
      filled: true,
      fillColor: isDark
          ? cs.surfaceContainerHighest.withValues(alpha: 0.38)
          : cs.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      prefixIcon: prefixIcon != null
          ? Icon(prefixIcon, size: 15, color: cs.onSurfaceVariant)
          : null,
      prefixIconConstraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      suffixIcon: suffixIcon,
      suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.7),
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.4 : 0.65),
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: cs.primary, width: 1.4),
      ),
    );
  }

  Widget _buildSummaryToolbar({required ColorScheme cs, required bool isDark}) {
    final withLocalTicket = _items
        .where((e) => e.tieneTicketDespliegueLocal)
        .length;
    final advCount = _activeAdvancedFiltersCount;
    final lastUpdated = _formatLastUpdated();

    return Row(
      children: [
        DevOpsSummaryPill(
          label: 'Candidatos',
          value: '${_items.length}',
          color: cs.primary,
        ),
        if (withLocalTicket > 0) ...[
          const SizedBox(width: 6),
          DevOpsSummaryPill(
            label: 'Con ficha',
            value: '$withLocalTicket',
            color: Colors.green,
          ),
        ],
        if (lastUpdated.isNotEmpty) ...[
          const SizedBox(width: 10),
          Icon(
            Icons.schedule_rounded,
            size: 13,
            color: cs.onSurfaceVariant.withValues(alpha: 0.7),
          ),
          const SizedBox(width: 4),
          Text(
            'Actualizado $lastUpdated',
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ],
        const Spacer(),
        Tooltip(
          message:
              'Crear un nuevo Work Item en Azure DevOps (asistente guiado)',
          child: FilledButton.tonalIcon(
            key: const ValueKey('candidates_create_wi_btn'),
            onPressed: _openCreateWorkItemWizard,
            icon: Icon(
              Icons.add_circle_outline_rounded,
              size: 15,
              color: cs.primary,
            ),
            label: Text(
              'Nuevo WI',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: cs.primary,
              ),
            ),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              backgroundColor: cs.primary.withValues(
                alpha: isDark ? 0.2 : 0.12,
              ),
              side: BorderSide(color: cs.primary.withValues(alpha: 0.4)),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: 'Refrescar candidatos WI, estados disponibles e inspector',
          child: OutlinedButton.icon(
            key: const ValueKey('candidates_refresh_btn'),
            onPressed: _loading ? null : _refreshAll,
            icon: _loading
                ? SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: cs.primary,
                    ),
                  )
                : Icon(Icons.refresh_rounded, size: 15, color: cs.primary),
            label: const Text(
              'Refrescar',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              foregroundColor: cs.onSurface,
              backgroundColor: isDark
                  ? Colors.white.withValues(alpha: 0.04)
                  : cs.surface,
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.75),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: _showAdvancedFilters
              ? 'Ocultar filtros avanzados'
              : 'Mostrar filtros avanzados (Estados texto, Tipos, Tag, Iteration, Area)',
          child: OutlinedButton.icon(
            key: const ValueKey('candidates_advanced_filters_btn'),
            onPressed: () {
              setState(() => _showAdvancedFilters = !_showAdvancedFilters);
            },
            icon: Icon(
              _showAdvancedFilters
                  ? Icons.expand_less_rounded
                  : Icons.tune_rounded,
              size: 15,
              color: (_showAdvancedFilters || advCount > 0)
                  ? cs.primary
                  : cs.onSurface,
            ),
            label: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Filtros',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: (_showAdvancedFilters || advCount > 0)
                        ? cs.primary
                        : cs.onSurface,
                  ),
                ),
                if (advCount > 0) ...[
                  const SizedBox(width: 5),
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
                      '$advCount',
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
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              foregroundColor: (_showAdvancedFilters || advCount > 0)
                  ? cs.primary
                  : cs.onSurface,
              backgroundColor: _showAdvancedFilters
                  ? cs.primary.withValues(alpha: isDark ? 0.18 : 0.1)
                  : (isDark
                        ? Colors.white.withValues(alpha: 0.04)
                        : cs.surface),
              side: BorderSide(
                color: (_showAdvancedFilters || advCount > 0)
                    ? cs.primary.withValues(alpha: 0.6)
                    : cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.75),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Tooltip(
          message: _compactMode
              ? 'Cambiar a vista cómoda (tarjetas completas)'
              : 'Cambiar a vista compacta (1 línea por Work Item)',
          child: OutlinedButton.icon(
            key: const ValueKey('candidates_density_toggle_btn'),
            onPressed: _toggleCompactMode,
            icon: Icon(
              _compactMode
                  ? Icons.view_agenda_outlined
                  : Icons.view_headline_rounded,
              size: 15,
              color: _compactMode ? cs.primary : cs.onSurface,
            ),
            label: Text(
              _compactMode ? 'Compacta' : 'Cómoda',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _compactMode ? cs.primary : cs.onSurface,
              ),
            ),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              backgroundColor: _compactMode
                  ? cs.primary.withValues(alpha: isDark ? 0.18 : 0.1)
                  : (isDark
                        ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                        : cs.surface),
              side: BorderSide(
                color: _compactMode
                    ? cs.primary.withValues(alpha: 0.6)
                    : cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.75),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        MenuAnchor(
          menuChildren: [
            MenuItemButton(
              key: const ValueKey('candidates_groupby_none'),
              leadingIcon: Icon(
                Icons.format_list_bulleted_rounded,
                size: 15,
                color: _groupBy == AzureDevOpsCandidatesGroupBy.none
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
              trailingIcon: _groupBy == AzureDevOpsCandidatesGroupBy.none
                  ? Icon(Icons.check_rounded, size: 14, color: cs.primary)
                  : null,
              onPressed: () => _setGroupBy(AzureDevOpsCandidatesGroupBy.none),
              child: const Text('Sin agrupar', style: TextStyle(fontSize: 12)),
            ),
            MenuItemButton(
              key: const ValueKey('candidates_groupby_project'),
              leadingIcon: Icon(
                Icons.folder_outlined,
                size: 15,
                color: _groupBy == AzureDevOpsCandidatesGroupBy.project
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
              trailingIcon: _groupBy == AzureDevOpsCandidatesGroupBy.project
                  ? Icon(Icons.check_rounded, size: 14, color: cs.primary)
                  : null,
              onPressed: () =>
                  _setGroupBy(AzureDevOpsCandidatesGroupBy.project),
              child: const Text(
                'Agrupar por proyecto',
                style: TextStyle(fontSize: 12),
              ),
            ),
            MenuItemButton(
              key: const ValueKey('candidates_groupby_state'),
              leadingIcon: Icon(
                Icons.flag_outlined,
                size: 15,
                color: _groupBy == AzureDevOpsCandidatesGroupBy.state
                    ? cs.primary
                    : cs.onSurfaceVariant,
              ),
              trailingIcon: _groupBy == AzureDevOpsCandidatesGroupBy.state
                  ? Icon(Icons.check_rounded, size: 14, color: cs.primary)
                  : null,
              onPressed: () => _setGroupBy(AzureDevOpsCandidatesGroupBy.state),
              child: const Text(
                'Agrupar por estado DevOps',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
          builder: (context, menu, _) {
            final isGrouped = _groupBy != AzureDevOpsCandidatesGroupBy.none;
            final activeIcon = _groupBy == AzureDevOpsCandidatesGroupBy.project
                ? Icons.folder_rounded
                : _groupBy == AzureDevOpsCandidatesGroupBy.state
                ? Icons.flag_rounded
                : Icons.workspaces_outline;
            final activeLabel = _groupBy == AzureDevOpsCandidatesGroupBy.none
                ? 'Agrupar'
                : _groupBy == AzureDevOpsCandidatesGroupBy.project
                ? 'Agrupado: Proyecto'
                : 'Agrupado: Estado';
            return Tooltip(
              message: _groupBy == AzureDevOpsCandidatesGroupBy.none
                  ? 'Agrupar candidatos'
                  : _groupBy == AzureDevOpsCandidatesGroupBy.project
                  ? 'Agrupado por proyecto'
                  : 'Agrupado por estado DevOps',
              child: OutlinedButton(
                key: const ValueKey('candidates_groupby_btn'),
                onPressed: () {
                  if (menu.isOpen) {
                    menu.close();
                  } else {
                    menu.open();
                  }
                },
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  backgroundColor: isGrouped
                      ? cs.primary.withValues(alpha: isDark ? 0.24 : 0.13)
                      : (isDark
                            ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                            : cs.surface),
                  side: BorderSide(
                    color: isGrouped
                        ? cs.primary.withValues(alpha: isDark ? 0.7 : 0.6)
                        : cs.outlineVariant.withValues(
                            alpha: isDark ? 0.5 : 0.75,
                          ),
                    width: isGrouped ? 1.2 : 1,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      activeIcon,
                      size: 15,
                      color: isGrouped ? cs.primary : cs.onSurface,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      activeLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isGrouped
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: isGrouped ? cs.primary : cs.onSurface,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.arrow_drop_down_rounded,
                      size: 16,
                      color: isGrouped ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          onPressed: _loading ? null : () => _fetch(),
          icon: const Icon(Icons.search_rounded, size: 15),
          label: const Text(
            'Buscar',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          style: FilledButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            backgroundColor: cs.primary,
            foregroundColor: cs.onPrimary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuickFiltersRow({
    required ColorScheme cs,
    required bool isDark,
    required List<AzureDevOpsWorkItemStateOption> quickStateOptions,
    required List<AzureDevOpsWorkItemTypeOption> quickWorkItemTypeOptions,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 165, maxWidth: 195),
          child: DevOpsProjectMultiSelector(
            triggerKey: const ValueKey('candidates_project_selector'),
            availableProjects: _availableProjects,
            selectedProjects: _selectedProjects,
            loading: _loadingProjects,
            onRefresh: () => unawaited(_loadAvailableProjects()),
            onChanged: (projects) => unawaited(_onProjectsChanged(projects)),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 205, maxWidth: 280),
          child: CompositedTransformTarget(
            link: _assignedToLayerLink,
            child: TapRegion(
              groupId: _mentionTapGroupId,
              child: TextField(
                key: const ValueKey('candidates_assigned_to_field'),
                controller: _assignedToCtrl,
                focusNode: _assignedToFocusNode,
                style: const TextStyle(fontSize: 12),
                onChanged: (_) {
                  setState(() {});
                  _syncMentionOverlay();
                  if (_mentionOverlay == null) {
                    _scheduleDebouncedFetch();
                  } else {
                    _searchDebounce?.cancel();
                  }
                },
                onSubmitted: (_) {
                  _removeMentionOverlay();
                  _searchDebounce?.cancel();
                  _fetch();
                },
                decoration: _buildFilterInputDecoration(
                  cs: cs,
                  isDark: isDark,
                  labelText: 'Asignado a',
                  hintText: '@usuario, correo o varios (,)',
                  prefixIcon: Icons.person_search_outlined,
                  suffixIcon: _assignedToCtrl.text.trim().isNotEmpty
                      ? IconButton(
                          key: const ValueKey(
                            'candidates_assigned_to_clear_btn',
                          ),
                          tooltip: 'Limpiar Asignado a (ver todos)',
                          padding: EdgeInsets.zero,
                          icon: const Icon(Icons.close_rounded, size: 14),
                          onPressed: () {
                            _removeMentionOverlay();
                            _searchDebounce?.cancel();
                            setState(() => _assignedToCtrl.clear());
                            unawaited(_saveFilters());
                            _fetch();
                          },
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
        FilterChip(
          key: const ValueKey('candidates_my_wi_chip'),
          avatar: Icon(
            Icons.person_outline_rounded,
            size: 14,
            color: _isFilteringMyWorkItems
                ? cs.onSecondaryContainer
                : cs.onSurface,
          ),
          label: Text(
            'Mis WI',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: _isFilteringMyWorkItems
                  ? cs.onSecondaryContainer
                  : cs.onSurface,
            ),
          ),
          selected: _isFilteringMyWorkItems,
          backgroundColor: isDark
              ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
              : cs.surface,
          selectedColor: cs.secondaryContainer,
          side: BorderSide(
            color: _isFilteringMyWorkItems
                ? cs.primary.withValues(alpha: 0.55)
                : cs.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.7),
          ),
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          labelPadding: const EdgeInsets.symmetric(horizontal: 2),
          showCheckmark: false,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          onSelected: (_) => _toggleMyWorkItemsFilter(),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 185, maxWidth: 230),
          child: DevOpsStateMultiSelector(
            triggerKey: const ValueKey('candidates_states_selector'),
            availableStates: quickStateOptions,
            selectedStates: _parseCommaTokens(_estadosCtrl.text),
            loading: _loadingStates,
            onChanged: _setSelectedStates,
            placeholder: 'Todos los estados',
            presetLabel:
                quickStateOptions.any(
                  (opt) => _defaultSelectedStateNames.any(
                    (preset) =>
                        preset.toLowerCase() == opt.name.trim().toLowerCase(),
                  ),
                )
                ? 'Activos'
                : null,
            presetStates: _defaultSelectedStateNames,
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 185, maxWidth: 240),
          child: DevOpsWorkItemTypeMultiSelector(
            triggerKey: const ValueKey('candidates_types_selector'),
            availableTypes: quickWorkItemTypeOptions,
            selectedTypes: _parseCommaTokens(_workItemTypesCtrl.text),
            loading: _loadingTypes,
            onChanged: _setSelectedWorkItemTypes,
            placeholder: 'Todos los tipos',
          ),
        ),
      ],
    );
  }

  Widget _buildActiveFiltersChipsBar({
    required ColorScheme cs,
    required bool isDark,
  }) {
    final chips = <Widget>[];

    void addRemovableChip({
      required String keyName,
      required IconData icon,
      required String label,
      required VoidCallback onRemove,
    }) {
      chips.add(
        InputChip(
          key: ValueKey(keyName),
          avatar: Icon(icon, size: 13, color: cs.primary),
          label: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: cs.onSurface,
            ),
          ),
          deleteIcon: Icon(
            Icons.close_rounded,
            size: 13,
            color: cs.onSurfaceVariant,
          ),
          onDeleted: onRemove,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          labelPadding: const EdgeInsets.symmetric(horizontal: 2),
          backgroundColor: cs.primaryContainer.withValues(
            alpha: isDark ? 0.22 : 0.32,
          ),
          side: BorderSide(color: cs.primary.withValues(alpha: 0.35)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
      );
    }

    final assignedUsers = AzureDevOpsCandidatesView.parseAssignedToUsers(
      _assignedToCtrl.text,
    );
    if (assignedUsers.length == 1) {
      final onlyUser = assignedUsers.first;
      addRemovableChip(
        keyName: 'candidates_active_chip_assigned',
        icon: Icons.person_outline_rounded,
        label: 'Asignado: $onlyUser',
        onRemove: () => _removeAssignedUser(onlyUser),
      );
    } else if (assignedUsers.length > 1) {
      for (var i = 0; i < assignedUsers.length; i++) {
        final user = assignedUsers[i];
        addRemovableChip(
          keyName: 'candidates_active_chip_assigned_$i',
          icon: Icons.person_outline_rounded,
          label: 'Asignado: $user',
          onRemove: () => _removeAssignedUser(user),
        );
      }
    }
    final states = _parseCommaTokens(_estadosCtrl.text);
    if (states.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_states',
        icon: Icons.flag_outlined,
        label: states.length <= 2
            ? 'Estado: ${states.join(", ")}'
            : 'Estados (${states.length})',
        onRemove: () => _setSelectedStates(const []),
      );
    }
    final types = _parseCommaTokens(_workItemTypesCtrl.text);
    if (types.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_types',
        icon: Icons.category_outlined,
        label: types.length <= 2
            ? 'Tipo: ${types.join(", ")}'
            : 'Tipos (${types.length})',
        onRemove: () => unawaited(_setSelectedWorkItemTypes(const [])),
      );
    }
    final tag = _tagCtrl.text.trim();
    if (tag.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_tag',
        icon: Icons.sell_outlined,
        label: 'Tag: $tag',
        onRemove: () {
          setState(() => _tagCtrl.clear());
          unawaited(_saveFilters());
          _fetch();
        },
      );
    }
    final iter = _iterationCtrl.text.trim();
    if (iter.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_iteration',
        icon: Icons.loop_rounded,
        label: 'Iteration: $iter',
        onRemove: () {
          setState(() => _iterationCtrl.clear());
          unawaited(_saveFilters());
          _fetch();
        },
      );
    }
    final area = _areaCtrl.text.trim();
    if (area.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_area',
        icon: Icons.account_tree_outlined,
        label: 'Area: $area',
        onRemove: () {
          setState(() => _areaCtrl.clear());
          unawaited(_saveFilters());
          _fetch();
        },
      );
    }

    if (chips.isEmpty) return const SizedBox.shrink();

    return Padding(
      key: const ValueKey('candidates_active_filters_bar'),
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          ...chips,
          TextButton.icon(
            key: const ValueKey('candidates_clear_all_filters_btn'),
            onPressed: _clearAllActiveFilters,
            icon: const Icon(Icons.filter_alt_off_rounded, size: 13),
            label: const Text(
              'Limpiar todo',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            ),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              foregroundColor: cs.error,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedFiltersPanel({
    required ColorScheme cs,
    required bool isDark,
  }) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: _showAdvancedFilters
          ? Container(
              key: const ValueKey('candidates_advanced_filters_panel'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: isDark
                    ? cs.surfaceContainerHighest.withValues(alpha: 0.22)
                    : cs.surfaceContainerHighest.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.35 : 0.55,
                  ),
                ),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final useWrap = constraints.maxWidth < 760;
                  final fields = <Widget>[
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 160,
                        maxWidth: 230,
                      ),
                      child: TextField(
                        key: const ValueKey('candidates_estados_field'),
                        controller: _estadosCtrl,
                        style: const TextStyle(fontSize: 12),
                        onChanged: (_) {
                          setState(() {});
                          _scheduleDebouncedFetch();
                        },
                        onSubmitted: (_) {
                          _searchDebounce?.cancel();
                          _fetch();
                        },
                        decoration: _buildFilterInputDecoration(
                          cs: cs,
                          isDark: isDark,
                          labelText: 'Estados (coma)',
                          hintText: 'Ej. Prueba,En Curso',
                          prefixIcon: Icons.flag_outlined,
                          suffixIcon: _estadosCtrl.text.trim().isNotEmpty
                              ? IconButton(
                                  key: const ValueKey(
                                    'candidates_estados_clear_btn',
                                  ),
                                  tooltip: 'Limpiar filtro de estados',
                                  padding: EdgeInsets.zero,
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 14,
                                  ),
                                  onPressed: () {
                                    _searchDebounce?.cancel();
                                    setState(() => _estadosCtrl.clear());
                                    unawaited(_saveFilters());
                                    _fetch();
                                  },
                                )
                              : null,
                        ),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 160,
                        maxWidth: 230,
                      ),
                      child: TextField(
                        key: const ValueKey('candidates_work_item_types_field'),
                        controller: _workItemTypesCtrl,
                        style: const TextStyle(fontSize: 12),
                        onChanged: (_) {
                          setState(() {});
                          _scheduleDebouncedFetch();
                        },
                        onSubmitted: (_) {
                          _searchDebounce?.cancel();
                          _fetch();
                        },
                        decoration: _buildFilterInputDecoration(
                          cs: cs,
                          isDark: isDark,
                          labelText: 'Tipos WI (coma)',
                          hintText: 'Ej. Product Backlog Item,Bug',
                          prefixIcon: Icons.category_outlined,
                        ),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 125,
                        maxWidth: 160,
                      ),
                      child: TextField(
                        controller: _tagCtrl,
                        style: const TextStyle(fontSize: 12),
                        onChanged: (_) {
                          setState(() {});
                          _scheduleDebouncedFetch();
                        },
                        onSubmitted: (_) {
                          _searchDebounce?.cancel();
                          _fetch();
                        },
                        decoration: _buildFilterInputDecoration(
                          cs: cs,
                          isDark: isDark,
                          labelText: 'Tag',
                          prefixIcon: Icons.local_offer_outlined,
                        ),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 150,
                        maxWidth: 190,
                      ),
                      child: TextField(
                        controller: _iterationCtrl,
                        style: const TextStyle(fontSize: 12),
                        onChanged: (_) {
                          setState(() {});
                          _scheduleDebouncedFetch();
                        },
                        onSubmitted: (_) {
                          _searchDebounce?.cancel();
                          _fetch();
                        },
                        decoration: _buildFilterInputDecoration(
                          cs: cs,
                          isDark: isDark,
                          labelText: 'Iteration Path',
                          prefixIcon: Icons.repeat_rounded,
                        ),
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 145,
                        maxWidth: 185,
                      ),
                      child: TextField(
                        controller: _areaCtrl,
                        style: const TextStyle(fontSize: 12),
                        onChanged: (_) {
                          setState(() {});
                          _scheduleDebouncedFetch();
                        },
                        onSubmitted: (_) {
                          _searchDebounce?.cancel();
                          _fetch();
                        },
                        decoration: _buildFilterInputDecoration(
                          cs: cs,
                          isDark: isDark,
                          labelText: 'Area Path',
                          prefixIcon: Icons.account_tree_outlined,
                        ),
                      ),
                    ),
                  ];

                  if (useWrap) {
                    return Wrap(spacing: 8, runSpacing: 8, children: fields);
                  }
                  return Row(
                    children: [
                      Expanded(flex: 2, child: fields[0]),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: fields[1]),
                      const SizedBox(width: 8),
                      Expanded(child: fields[2]),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: fields[3]),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: fields[4]),
                    ],
                  );
                },
              ),
            )
          : const SizedBox.shrink(),
    );
  }

  Widget _buildOutOfFilterBadge(bool isDark) {
    final accent = isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    return Tooltip(
      message:
          'Este Work Item está anclado y no coincide con los filtros actuales',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: isDark ? 0.16 : 0.11),
          borderRadius: BorderRadius.circular(6),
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

  Widget _buildPinnedCandidatesEmptyFilterBanner({
    required ColorScheme cs,
    required bool isDark,
  }) {
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1F222A) : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: 0.5),
          width: 0.9,
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.filter_alt_outlined, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'No hay otros Work Items candidatos que coincidan con los filtros aplicados.',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.filter_alt_off_rounded, size: 14),
            label: const Text('Limpiar filtros'),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              textStyle: const TextStyle(fontSize: 11.5),
            ),
            onPressed: _clearAllActiveFilters,
          ),
        ],
      ),
    );
  }

  Widget _buildCandidatesListView({
    required ColorScheme cs,
    required bool isDark,
  }) {
    final pinned = _pinnedItems;
    final unpinned = _unpinnedItems;
    final pinnedAccent = isDark ? Colors.amber.shade400 : Colors.amber.shade700;
    final canReorderPinned = pinned.length > 1;

    if (pinned.isEmpty && _groupBy == AzureDevOpsCandidatesGroupBy.none) {
      return ListView.separated(
        cacheExtent: 500,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        itemCount: unpinned.length,
        separatorBuilder: (_, _) => SizedBox(height: _compactMode ? 5 : 8),
        itemBuilder: (context, index) => _buildCandidateCard(
          wi: unpinned[index],
          index: index,
          cs: cs,
          isDark: isDark,
        ),
      );
    }

    final pinnedOffset = _pinnedSectionCollapsed ? 0 : pinned.length;
    var focusIndexCounter = pinnedOffset;
    final unpinnedEntries = <Object>[];

    if (unpinned.isEmpty && pinned.isNotEmpty && _items.isEmpty) {
      unpinnedEntries.add('__empty_filtered__');
    } else if (_groupBy == AzureDevOpsCandidatesGroupBy.none) {
      if (pinned.isNotEmpty && unpinned.isNotEmpty) {
        unpinnedEntries.add('__results_header__');
      }
      for (final wi in unpinned) {
        unpinnedEntries.add((focusIndexCounter++, wi));
      }
    } else {
      final grouped = <String, List<(int, AzureDevOpsWorkItemSummary)>>{};
      for (final wi in unpinned) {
        final label = _groupLabelForWorkItem(wi);
        grouped.putIfAbsent(label, () => []).add((focusIndexCounter++, wi));
      }

      final sortedEntries = grouped.entries.toList();
      if (_groupBy == AzureDevOpsCandidatesGroupBy.project) {
        sortedEntries.sort((a, b) {
          final aSin = a.key.trim().toLowerCase() == 'sin proyecto';
          final bSin = b.key.trim().toLowerCase() == 'sin proyecto';
          if (aSin != bSin) return aSin ? 1 : -1;
          return a.key.toLowerCase().compareTo(b.key.toLowerCase());
        });
      }

      for (final entry in sortedEntries) {
        final collapseKey = '${_groupBy.name}:${entry.key}';
        final isCollapsed = _collapsedGroups.contains(collapseKey);
        unpinnedEntries.add((entry.key, entry.value.length));
        if (!isCollapsed) {
          unpinnedEntries.addAll(entry.value);
        }
      }
    }

    final categoryIcon = _groupBy == AzureDevOpsCandidatesGroupBy.project
        ? Icons.folder_rounded
        : Icons.flag_rounded;

    return CustomScrollView(
      cacheExtent: 500,
      slivers: [
        if (pinned.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
            sliver: SliverToBoxAdapter(
              child: DeployTicketGroupHeader(
                headerKey: const ValueKey('pinned_candidates_section_header'),
                label: 'Anclados',
                count: pinned.length,
                singularUnit: 'work item',
                pluralUnit: 'work items',
                accent: pinnedAccent,
                categoryIcon: Icons.push_pin_rounded,
                collapsed: _pinnedSectionCollapsed,
                isFirst: true,
                bottomSpacing: _pinnedSectionCollapsed
                    ? 0
                    : (_compactMode ? 6 : 8),
                rounded: true,
                trailingHint: canReorderPinned ? 'Arrastra para ordenar' : null,
                onToggleCollapsed: () {
                  setState(() {
                    _pinnedSectionCollapsed = !_pinnedSectionCollapsed;
                  });
                },
              ),
            ),
          ),
        if (pinned.isNotEmpty && !_pinnedSectionCollapsed)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            sliver: SliverReorderableList(
              itemCount: pinned.length,
              onReorderItem: _onMovePinnedWorkItem,
              proxyDecorator: (child, index, animation) {
                return AnimatedBuilder(
                  animation: animation,
                  builder: (context, child) {
                    final t = Curves.easeOutCubic.transform(animation.value);
                    return Material(
                      elevation: 6 * t + 2,
                      color: Colors.transparent,
                      shadowColor: Colors.black.withValues(
                        alpha: isDark ? 0.55 : 0.22,
                      ),
                      borderRadius: BorderRadius.circular(
                        _compactMode ? 10 : 12,
                      ),
                      child: child,
                    );
                  },
                  child: child,
                );
              },
              itemBuilder: (context, index) {
                final wi = pinned[index];
                return Padding(
                  key: ValueKey('pinned_candidate_row_${wi.id}'),
                  padding: EdgeInsets.only(bottom: _compactMode ? 5 : 8),
                  child: _buildCandidateCard(
                    wi: wi,
                    index: index,
                    cs: cs,
                    isDark: isDark,
                    pinnedIndex: canReorderPinned ? index : null,
                  ),
                );
              },
            ),
          ),
        if (unpinnedEntries.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(14, pinned.isEmpty ? 12 : 4, 14, 14),
            sliver: SliverList(
              delegate: SliverChildBuilderDelegate((context, idx) {
                final item = unpinnedEntries[idx];
                if (item == '__empty_filtered__') {
                  return _buildPinnedCandidatesEmptyFilterBanner(
                    cs: cs,
                    isDark: isDark,
                  );
                }
                if (item == '__results_header__') {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
                    child: Row(
                      children: [
                        Icon(
                          Icons.list_alt_rounded,
                          size: 13,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Resultados (${unpinned.length})',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.35,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Divider(
                            height: 1,
                            thickness: 0.8,
                            color: cs.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                      ],
                    ),
                  );
                }
                if (item is (String, int)) {
                  final (label, count) = item;
                  final accent = _accentColorForGroup(label, cs, isDark);
                  final collapseKey = '${_groupBy.name}:$label';
                  final isCollapsed = _collapsedGroups.contains(collapseKey);
                  return DeployTicketGroupHeader(
                    headerKey: ValueKey('candidates_group_header_$label'),
                    label: label,
                    count: count,
                    singularUnit: 'candidato',
                    pluralUnit: 'candidatos',
                    accent: accent,
                    categoryIcon: categoryIcon,
                    collapsed: isCollapsed,
                    isFirst: pinned.isEmpty && idx == 0,
                    bottomSpacing: isCollapsed ? 0 : (_compactMode ? 6 : 8),
                    rounded: true,
                    onToggleCollapsed: () {
                      setState(() {
                        if (isCollapsed) {
                          _collapsedGroups.remove(collapseKey);
                        } else {
                          _collapsedGroups.add(collapseKey);
                        }
                      });
                      unawaited(_saveCollapsedGroups());
                    },
                  );
                }

                final (originalIndex, wi) =
                    item as (int, AzureDevOpsWorkItemSummary);
                return Padding(
                  padding: EdgeInsets.only(bottom: _compactMode ? 5 : 8),
                  child: _buildCandidateCard(
                    wi: wi,
                    index: originalIndex,
                    cs: cs,
                    isDark: isDark,
                  ),
                );
              }, childCount: unpinnedEntries.length),
            ),
          ),
      ],
    );
  }

  Widget _buildEmptyOrErrorState({
    required ColorScheme cs,
    required bool isDark,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF21232A) : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: isDark ? 0.16 : 0.1),
                  shape: BoxShape.circle,
                  border: Border.all(color: iconColor.withValues(alpha: 0.3)),
                ),
                child: Icon(icon, size: 22, color: iconColor),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  color: cs.onSurfaceVariant,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                onPressed: onAction,
                icon: const Icon(Icons.refresh_rounded, size: 15),
                label: Text(
                  actionLabel,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: isDark
                      ? cs.primary.withValues(alpha: 0.22)
                      : cs.secondaryContainer,
                  foregroundColor: isDark
                      ? cs.onSurface
                      : cs.onSecondaryContainer,
                  side: isDark
                      ? BorderSide(color: cs.primary.withValues(alpha: 0.45))
                      : null,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSkeletonCard({required ColorScheme cs, required bool isDark}) {
    final shimmerBase = isDark
        ? cs.surfaceContainerHighest.withValues(alpha: 0.45)
        : cs.surfaceContainerHigh.withValues(alpha: 0.8);
    return Container(
      key: const ValueKey('candidates_skeleton_card'),
      padding: EdgeInsets.symmetric(
        horizontal: 14,
        vertical: _compactMode ? 9 : 13,
      ),
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerLow : cs.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: cs.outlineVariant.withValues(alpha: isDark ? 0.3 : 0.5),
        ),
      ),
      child: _compactMode
          ? Row(
              children: [
                Container(
                  width: 48,
                  height: 18,
                  decoration: BoxDecoration(
                    color: shimmerBase,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Container(
                    height: 14,
                    decoration: BoxDecoration(
                      color: shimmerBase,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  width: 72,
                  height: 18,
                  decoration: BoxDecoration(
                    color: shimmerBase,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 18,
                      decoration: BoxDecoration(
                        color: shimmerBase,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 86,
                      height: 18,
                      decoration: BoxDecoration(
                        color: shimmerBase,
                        borderRadius: BorderRadius.circular(5),
                      ),
                    ),
                    const Spacer(),
                    Container(
                      width: 90,
                      height: 24,
                      decoration: BoxDecoration(
                        color: shimmerBase,
                        borderRadius: BorderRadius.circular(7),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                FractionallySizedBox(
                  widthFactor: 0.72,
                  child: Container(
                    height: 14,
                    decoration: BoxDecoration(
                      color: shimmerBase,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                FractionallySizedBox(
                  widthFactor: 0.45,
                  child: Container(
                    height: 11,
                    decoration: BoxDecoration(
                      color: shimmerBase.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildCopyableWorkItemIdBadge(
    int id,
    ColorScheme cs,
    bool isDark, {
    required double fontSize,
    double horizontalPadding = 6,
    double borderRadius = 5,
  }) {
    final idText = id.toString();
    return Tooltip(
      message: 'Clic para copiar ID de Work Item ($idText)',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('candidate_copy_wi_id_$idText'),
          borderRadius: BorderRadius.circular(borderRadius),
          onTap: () {
            Clipboard.setData(ClipboardData(text: idText));
            AppToast.success('Work Item #$idText copiado al portapapeles');
          },
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: horizontalPadding,
              vertical: 2,
            ),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.09),
              borderRadius: BorderRadius.circular(borderRadius),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '#$id',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: fontSize,
                    color: cs.primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.copy_rounded,
                  size: fontSize - 1.5,
                  color: cs.primary.withValues(alpha: 0.78),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProjectChip(
    int workItemId,
    String projectName,
    bool isDark, {
    bool compact = false,
  }) {
    final color = projectGroupAccentColor(projectName, isDark: isDark);
    final chip = Container(
      key: ValueKey('candidate_project_chip_$workItemId'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 7,
        vertical: compact ? 2 : 2.5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: isDark ? 0.18 : 0.10),
        borderRadius: BorderRadius.circular(compact ? 5 : 6),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.folder_outlined,
            size: compact ? 10.5 : 11.5,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              projectName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: compact ? 10 : 10.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );

    if (compact) {
      return Tooltip(
        message: 'Proyecto: $projectName',
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 120),
          child: chip,
        ),
      );
    }
    return Tooltip(message: 'Proyecto: $projectName', child: chip);
  }

  Widget _buildCandidateCard({
    required AzureDevOpsWorkItemSummary wi,
    required int index,
    required ColorScheme cs,
    required bool isDark,
    int? pinnedIndex,
  }) {
    final isSelected = _inspectorOpen && _selected?.id == wi.id;
    final isFocused = _focusedIndex == index;
    final isHovered = _hoveredWorkItemIdNotifier.value == wi.id;
    final isPinned = PinnedItemsService.isWorkItemPinned(wi.id);
    final isOutOfFilter = isPinned && _isPinnedOutOfFilter(wi);
    final projectName =
        resolveAzureDevOpsProjectName(
          project: wi.project,
          areaPath: wi.areaPath,
          url: wi.webUrl,
        ) ??
        'Sin proyecto';
    final pinColor = isPinned
        ? (isDark ? Colors.amber.shade400 : Colors.amber.shade700)
        : cs.onSurfaceVariant;
    final typeColor = _workItemTypeAccent(wi.workItemType, cs);
    final accentColor = wi.tieneTicketDespliegueLocal
        ? Colors.green
        : typeColor;

    final Color bgColor;
    if (isSelected) {
      bgColor = cs.primaryContainer.withValues(alpha: isDark ? 0.30 : 0.35);
    } else if (isHovered || isFocused) {
      bgColor = isDark
          ? cs.surfaceContainerHigh
          : cs.surfaceContainerLow.withValues(alpha: 0.95);
    } else {
      bgColor = isDark ? cs.surfaceContainerLow : cs.surfaceContainerLowest;
    }

    final Color borderColor;
    if (isSelected || isFocused) {
      borderColor = cs.primary;
    } else if (isHovered) {
      borderColor = cs.primary.withValues(alpha: isDark ? 0.45 : 0.4);
    } else {
      borderColor = cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.55);
    }

    final localTicketAction = wi.tieneTicketDespliegueLocal
        ? Tooltip(
            message:
                'Este Work Item ya tiene ficha local — clic para ver detalles',
            child: OutlinedButton.icon(
              key: ValueKey('candidate_card_open_ticket_btn_${wi.id}'),
              onPressed: () => _openInspectorFor(wi),
              icon: const Icon(
                Icons.check_circle_outline_rounded,
                size: 14,
                color: Colors.green,
              ),
              label: const Text(
                'Con ficha',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: Colors.green,
                ),
              ),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                backgroundColor: Colors.green.withValues(
                  alpha: isDark ? 0.14 : 0.08,
                ),
                side: BorderSide(color: Colors.green.withValues(alpha: 0.42)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          )
        : FilledButton.tonalIcon(
            key: ValueKey('candidate_card_create_ticket_btn_${wi.id}'),
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
              backgroundColor: isDark
                  ? cs.primary.withValues(alpha: 0.22)
                  : cs.secondaryContainer,
              foregroundColor: isDark ? cs.onSurface : cs.onSecondaryContainer,
              side: isDark
                  ? BorderSide(color: cs.primary.withValues(alpha: 0.45))
                  : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onPressed: _verifyingCreateWorkItemId != null
                ? null
                : () => _createLocalTicketFromWorkItem(wi),
            icon: _verifyingCreateWorkItemId == wi.id
                ? const SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.add_rounded, size: 15),
            label: Text(
              _verifyingCreateWorkItemId == wi.id
                  ? 'Verificando...'
                  : 'Crear ficha',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          );

    final quickActionsInline = IconButtonTheme(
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
          IconButton(
            key: ValueKey('candidate_card_quick_copilot_btn_${wi.id}'),
            tooltip: 'Analizar Work Item #${wi.id} con Copilot',
            icon: Icon(Icons.auto_awesome_rounded, size: 16, color: cs.primary),
            onPressed: () => _openWorkItemCopilot(wi),
          ),
          IconButton(
            key: ValueKey('candidate_card_quick_state_btn_${wi.id}'),
            tooltip: 'Cambiar estado Work Item #${wi.id}',
            icon: const Icon(
              Icons.published_with_changes_rounded,
              size: 16,
              color: Color(0xFF0078D4),
            ),
            onPressed: () => _openQuickStateChange(wi),
          ),
          if (_hasCertificationCommentBox(wi))
            IconButton(
              key: ValueKey('candidate_card_quick_cert_btn_${wi.id}'),
              tooltip: 'Certificación Work Item #${wi.id}',
              icon: Icon(
                Icons.verified_outlined,
                size: 16,
                color: Colors.teal.shade400,
              ),
              onPressed: () => _openQuickCertification(wi),
            ),
          IconButton(
            key: ValueKey('candidate_card_quick_comments_btn_${wi.id}'),
            tooltip: 'Comentarios Work Item #${wi.id}',
            icon: Icon(
              Icons.forum_outlined,
              size: 16,
              color: Colors.amber.shade700,
            ),
            onPressed: () => _openQuickComments(wi),
          ),
          IconButton(
            key: ValueKey('candidate_pin_btn_${wi.id}'),
            tooltip: isPinned
                ? 'Desanclar Work Item #${wi.id}'
                : 'Anclar Work Item #${wi.id}',
            icon: Icon(
              isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              size: 16,
              color: pinColor,
            ),
            onPressed: () => _togglePinWorkItem(wi),
          ),
        ],
      ),
    );

    final quickActionsMenu = MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: Icon(
            isPinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
            size: 16,
            color: pinColor,
          ),
          onPressed: () => _togglePinWorkItem(wi),
          child: Text(
            isPinned ? 'Desanclar Work Item' : 'Anclar Work Item',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        MenuItemButton(
          leadingIcon: Icon(
            Icons.auto_awesome_rounded,
            size: 16,
            color: cs.primary,
          ),
          onPressed: () => _openWorkItemCopilot(wi),
          child: const Text(
            'Analizar Work Item con Copilot',
            style: TextStyle(fontSize: 12),
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(
            Icons.published_with_changes_rounded,
            size: 16,
            color: Color(0xFF0078D4),
          ),
          onPressed: () => _openQuickStateChange(wi),
          child: const Text('Cambiar estado', style: TextStyle(fontSize: 12)),
        ),
        if (_hasCertificationCommentBox(wi))
          MenuItemButton(
            leadingIcon: Icon(
              Icons.verified_outlined,
              size: 16,
              color: Colors.teal.shade400,
            ),
            onPressed: () => _openQuickCertification(wi),
            child: const Text('Certificación', style: TextStyle(fontSize: 12)),
          ),
        MenuItemButton(
          leadingIcon: Icon(
            Icons.forum_outlined,
            size: 16,
            color: Colors.amber.shade700,
          ),
          onPressed: () => _openQuickComments(wi),
          child: const Text('Comentarios', style: TextStyle(fontSize: 12)),
        ),
      ],
      builder: (context, controller, child) {
        return Tooltip(
          message: 'Acciones rápidas (#${wi.id})',
          child: IconButton(
            key: ValueKey('candidate_card_actions_menu_btn_${wi.id}'),
            icon: Icon(
              Icons.more_vert_rounded,
              size: 17,
              color: cs.onSurfaceVariant,
            ),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(4),
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: () {
              if (controller.isOpen) {
                controller.close();
              } else {
                controller.open();
              }
            },
          ),
        );
      },
    );

    if (_compactMode) {
      return MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) =>
            setState(() => _hoveredWorkItemIdNotifier.value = wi.id),
        onExit: (_) {
          if (_hoveredWorkItemIdNotifier.value == wi.id) {
            setState(() => _hoveredWorkItemIdNotifier.value = null);
          }
        },
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () {
              setState(() => _focusedIndex = index);
              _openInspectorFor(wi);
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              decoration: BoxDecoration(
                color: bgColor,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: borderColor,
                  width: (isSelected || isFocused) ? 1.4 : 1.0,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      width: 3,
                      color: isSelected
                          ? cs.primary
                          : accentColor.withValues(
                              alpha: isHovered ? 0.95 : 0.72,
                            ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        child: Row(
                          children: [
                            if (pinnedIndex != null)
                              ReorderableDragStartListener(
                                key: ValueKey(
                                  'candidate_pin_drag_handle_${wi.id}',
                                ),
                                index: pinnedIndex,
                                child: const Icon(
                                  Icons.drag_indicator,
                                  size: 18,
                                ),
                              ),
                            _buildCopyableWorkItemIdBadge(
                              wi.id,
                              cs,
                              isDark,
                              fontSize: 11.5,
                            ),
                            ...[
                              const SizedBox(width: 6),
                              _buildProjectChip(
                                wi.id,
                                projectName,
                                isDark,
                                compact: true,
                              ),
                            ],
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                wi.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: cs.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            DevOpsStateBadge(
                              state: wi.state,
                              stateOptions: _availableStates,
                              project: _resolveProjectForCandidate(wi),
                              workItemType: wi.workItemType,
                            ),
                            if (isOutOfFilter) ...[
                              const SizedBox(width: 6),
                              _buildOutOfFilterBadge(isDark),
                            ],
                            if (wi.assignedTo != null) ...[
                              const SizedBox(width: 8),
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 120,
                                ),
                                child: Text(
                                  wi.assignedTo!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            localTicketAction,
                            const SizedBox(width: 2),
                            IconButton(
                              key: ValueKey('candidate_pin_btn_${wi.id}'),
                              tooltip: isPinned
                                  ? 'Desanclar Work Item #${wi.id}'
                                  : 'Anclar Work Item #${wi.id}',
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.all(4),
                              constraints: const BoxConstraints(
                                minWidth: 26,
                                minHeight: 26,
                              ),
                              icon: Icon(
                                isPinned
                                    ? Icons.push_pin_rounded
                                    : Icons.push_pin_outlined,
                                size: 15,
                                color: pinColor,
                              ),
                              onPressed: () => _togglePinWorkItem(wi),
                            ),
                            quickActionsMenu,
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hoveredWorkItemIdNotifier.value = wi.id),
      onExit: (_) {
        if (_hoveredWorkItemIdNotifier.value == wi.id) {
          setState(() => _hoveredWorkItemIdNotifier.value = null);
        }
      },
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () {
            setState(() => _focusedIndex = index);
            _openInspectorFor(wi);
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: borderColor,
                width: (isSelected || isFocused) ? 1.4 : 1.0,
              ),
              boxShadow: (isHovered || isSelected)
                  ? [
                      BoxShadow(
                        color: cs.shadow.withValues(
                          alpha: isDark ? 0.24 : 0.06,
                        ),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            clipBehavior: Clip.antiAlias,
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 3,
                    color: isSelected
                        ? cs.primary
                        : accentColor.withValues(
                            alpha: isHovered ? 0.95 : 0.72,
                          ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 10,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (pinnedIndex != null)
                                      ReorderableDragStartListener(
                                        key: ValueKey(
                                          'candidate_pin_drag_handle_${wi.id}',
                                        ),
                                        index: pinnedIndex,
                                        child: const Icon(
                                          Icons.drag_indicator,
                                          size: 18,
                                        ),
                                      ),
                                    _buildCopyableWorkItemIdBadge(
                                      wi.id,
                                      cs,
                                      isDark,
                                      fontSize: 12.5,
                                      horizontalPadding: 7,
                                      borderRadius: 6,
                                    ),
                                    _buildProjectChip(
                                      wi.id,
                                      projectName,
                                      isDark,
                                    ),
                                    DevOpsStateBadge(
                                      state: wi.state,
                                      stateOptions: _availableStates,
                                      project: projectName,
                                      workItemType: wi.workItemType,
                                    ),
                                    if (isOutOfFilter)
                                      _buildOutOfFilterBadge(isDark),
                                    if (wi.tieneTicketDespliegueLocal)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.green.withValues(
                                            alpha: isDark ? 0.18 : 0.12,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            6,
                                          ),
                                          border: Border.all(
                                            color: Colors.green.withValues(
                                              alpha: 0.38,
                                            ),
                                            width: 0.8,
                                          ),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons
                                                  .check_circle_outline_rounded,
                                              size: 11,
                                              color: Colors.green,
                                            ),
                                            SizedBox(width: 4),
                                            Text(
                                              'Con ficha local',
                                              style: TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w700,
                                                color: Colors.green,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  wi.title,
                                  style: TextStyle(
                                    fontSize: 13.2,
                                    fontWeight: FontWeight.w600,
                                    height: 1.3,
                                    color: cs.onSurface,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 10,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    if (wi.workItemType.trim().isNotEmpty)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            _workItemTypeIcon(wi.workItemType),
                                            size: 12,
                                            color: typeColor,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            wi.workItemType,
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (wi.assignedTo != null)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.person_outline_rounded,
                                            size: 12.5,
                                            color: cs.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            wi.assignedTo!,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (wi.createdBy != null &&
                                        wi.createdBy!.trim().isNotEmpty)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.assignment_ind_outlined,
                                            size: 12.5,
                                            color: cs.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'Asignó: ${wi.createdBy!.trim()}',
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (wi.createdDate != null &&
                                        wi.createdDate!.trim().isNotEmpty)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.schedule_rounded,
                                            size: 12.5,
                                            color: cs.onSurfaceVariant,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            _formatShortDate(wi.createdDate),
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: cs.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ...wi.tags.map(
                                      (t) => Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6.5,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: cs.secondaryContainer
                                              .withValues(
                                                alpha: isDark ? 0.55 : 0.72,
                                              ),
                                          borderRadius: BorderRadius.circular(
                                            5,
                                          ),
                                        ),
                                        child: Text(
                                          t,
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w600,
                                            color: cs.onSecondaryContainer,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          quickActionsInline,
                          const SizedBox(width: 6),
                          localTicketAction,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<AzureDevOpsWorkItemStateOption> _resolveQuickStateOptions() {
    final sig =
        '${identityHashCode(_items)}|${_items.length}|${identityHashCode(_availableStates)}|${_availableStates.length}|${identityHashCode(_availableTypes)}|${_availableTypes.length}|${_workItemTypesCtrl.text}|$_loadingStates';
    if (_cachedQuickStateOptionsSig == sig) {
      return _cachedQuickStateOptions;
    }
    final seenStates = <String>{};
    final quickStateOptions = <AzureDevOpsWorkItemStateOption>[];
    for (final opt in _availableStates) {
      final trimmed = opt.name.trim();
      if (trimmed.isNotEmpty && seenStates.add(trimmed.toLowerCase())) {
        quickStateOptions.add(opt);
      }
    }
    final selectedTypesLower = _workItemTypesCtrl.text
        .split(RegExp(r'[,;]'))
        .map((e) => e.trim().toLowerCase())
        .where((e) => e.isNotEmpty)
        .toSet();
    for (final typeOpt in _availableTypes) {
      if (selectedTypesLower.isNotEmpty &&
          !selectedTypesLower.contains(typeOpt.name.trim().toLowerCase())) {
        continue;
      }
      for (final st in typeOpt.states) {
        final trimmed = st.name.trim();
        if (trimmed.isNotEmpty && seenStates.add(trimmed.toLowerCase())) {
          quickStateOptions.add(st);
        }
      }
    }
    if (!_loadingStates && quickStateOptions.isEmpty) {
      for (final item in _items) {
        final trimmed = item.state.trim();
        if (trimmed.isNotEmpty && seenStates.add(trimmed.toLowerCase())) {
          quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: trimmed));
        }
      }
    }
    _cachedQuickStateOptionsSig = sig;
    _cachedQuickStateOptions = quickStateOptions;
    return quickStateOptions;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isDefaultSirWeb = _isSingleDefaultSirWeb;
    final quickStateOptions = _resolveQuickStateOptions();
    final observedTypes = _items
        .map((e) => e.workItemType.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    final seenTypes = <String>{};
    final quickWorkItemTypeOptions = <AzureDevOpsWorkItemTypeOption>[];
    for (final opt in _availableTypes) {
      final trimmed = opt.name.trim();
      if (trimmed.isNotEmpty && seenTypes.add(trimmed.toLowerCase())) {
        quickWorkItemTypeOptions.add(opt);
      }
    }
    if (!_loadingTypes && quickWorkItemTypeOptions.isEmpty && isDefaultSirWeb) {
      for (final t in _defaultWorkItemTypes) {
        if (seenTypes.add(t.toLowerCase())) {
          quickWorkItemTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: t));
        }
      }
    }
    if (!_loadingTypes && quickWorkItemTypeOptions.isEmpty) {
      for (final t in observedTypes) {
        if (seenTypes.add(t.toLowerCase())) {
          quickWorkItemTypeOptions.add(AzureDevOpsWorkItemTypeOption(name: t));
        }
      }
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelectionBy(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelectionBy(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _openFocusedCandidate,
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_inspectorOpen) {
            _closeInspector();
          }
        },
      },
      child: Focus(
        focusNode: _listFocusNode,
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
              decoration: BoxDecoration(
                color: isDark ? cs.surfaceContainer : cs.surfaceContainerLow,
                border: Border(
                  bottom: BorderSide(
                    color: cs.outlineVariant.withValues(
                      alpha: isDark ? 0.35 : 0.5,
                    ),
                  ),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _wrapTour(
                    key: widget.tourToolbarKey,
                    step: TourCatalog.deployCandidatesToolbar,
                    child: _buildSummaryToolbar(cs: cs, isDark: isDark),
                  ),
                  const SizedBox(height: 8),
                  _wrapTour(
                    key: widget.tourQuickFiltersKey,
                    step: TourCatalog.deployCandidatesQuickFilters,
                    child: _buildQuickFiltersRow(
                      cs: cs,
                      isDark: isDark,
                      quickStateOptions: quickStateOptions,
                      quickWorkItemTypeOptions: quickWorkItemTypeOptions,
                    ),
                  ),
                  _buildActiveFiltersChipsBar(cs: cs, isDark: isDark),
                  _buildAdvancedFiltersPanel(cs: cs, isDark: isDark),
                ],
              ),
            ),
            SizedBox(
              height: 2.5,
              child: _loading
                  ? LinearProgressIndicator(
                      key: const ValueKey('candidates_loading_bar'),
                      minHeight: 2.5,
                      backgroundColor: cs.primary.withValues(alpha: 0.12),
                    )
                  : const SizedBox.shrink(),
            ),
            Expanded(
              child: _wrapTour(
                key: widget.tourListKey,
                step: TourCatalog.deployCandidatesList,
                targetPadding: EdgeInsets.zero,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final maxByRatio = (constraints.maxWidth * 0.85).clamp(
                      _minInspectorWidth.clamp(260.0, constraints.maxWidth),
                      _maxInspectorWidth,
                    );
                    final effectiveMax =
                        (constraints.maxWidth - 24.0) < maxByRatio
                        ? (constraints.maxWidth - 24.0)
                        : maxByRatio;
                    final safeMax = effectiveMax < 260.0 ? 260.0 : effectiveMax;
                    final effectiveMin = _minInspectorWidth.clamp(
                      260.0,
                      safeMax,
                    );
                    final effectiveWidth = _inspectorWidth.clamp(
                      effectiveMin,
                      safeMax,
                    );
                    final maxAllowed = safeMax.clamp(
                      effectiveMin,
                      _maxInspectorWidth,
                    );
                    final showInspector = _inspectorOpen && _selected != null;
                    final hasAnyVisible =
                        _items.isNotEmpty || _pinnedItems.isNotEmpty;

                    final Widget innerListContent;
                    if (_loading && !hasAnyVisible) {
                      innerListContent = ListView.separated(
                        key: const ValueKey('candidates_skeleton_list'),
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                        itemCount: _compactMode ? 8 : 5,
                        separatorBuilder: (_, _) =>
                            SizedBox(height: _compactMode ? 6 : 8),
                        itemBuilder: (_, _) =>
                            _buildSkeletonCard(cs: cs, isDark: isDark),
                      );
                    } else if (_error != null) {
                      innerListContent = _buildEmptyOrErrorState(
                        cs: cs,
                        isDark: isDark,
                        icon: Icons.cloud_off_rounded,
                        iconColor: cs.error,
                        title: 'No se pudieron cargar los candidatos',
                        subtitle: _error!,
                        actionLabel: 'Reintentar',
                        onAction: _refreshAll,
                      );
                    } else if (!hasAnyVisible) {
                      innerListContent = _buildEmptyOrErrorState(
                        cs: cs,
                        isDark: isDark,
                        icon: Icons.inbox_outlined,
                        iconColor: cs.primary,
                        title: 'No se encontraron Work Items candidatos.',
                        subtitle:
                            'Ajusta los filtros de estado, tipo o asignado y vuelve a consultar.',
                        actionLabel: 'Refrescar',
                        onAction: _refreshAll,
                      );
                    } else {
                      innerListContent = AnimatedOpacity(
                        key: ValueKey(
                          'candidates_list_${_compactMode}_${_groupBy.name}',
                        ),
                        duration: const Duration(milliseconds: 160),
                        opacity: _loading ? 0.55 : 1.0,
                        child: _buildCandidatesListView(cs: cs, isDark: isDark),
                      );
                    }

                    final listContent = AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: innerListContent,
                    );

                    return Stack(
                      fit: StackFit.expand,
                      clipBehavior: Clip.hardEdge,
                      children: [
                        Positioned.fill(child: listContent),
                        // Backdrop modal semitransparente para cerrar el panel al hacer clic fuera
                        AnimatedBuilder(
                          animation: _inspectorAnimCtrl,
                          builder: (context, _) {
                            final t = _selected != null
                                ? _inspectorAnimCtrl.value
                                : 0.0;
                            if (t <= 0.001 && !showInspector) {
                              return const SizedBox.shrink();
                            }
                            return Positioned.fill(
                              child: IgnorePointer(
                                ignoring: !showInspector,
                                child: GestureDetector(
                                  key: const ValueKey(
                                    'candidates_inspector_backdrop',
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _closeInspector,
                                  child: ColoredBox(
                                    color: Colors.black.withValues(
                                      alpha:
                                          (isDark ? 0.42 : 0.24) *
                                          t.clamp(0.0, 1.0),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        // Drawer modal derecho: Inspector del Work Item candidato
                        if (_selected != null)
                          Positioned(
                            right: 0,
                            top: 0,
                            bottom: 0,
                            child: AnimatedBuilder(
                              animation: _inspectorAnimCtrl,
                              builder: (context, child) {
                                if (_inspectorAnimCtrl.isDismissed &&
                                    !showInspector) {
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
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    DevOpsPanelResizeHandle(
                                      key: const ValueKey(
                                        'candidates_inspector_resize_handle',
                                      ),
                                      onDrag: (dx) {
                                        setState(() {
                                          _inspectorWidth =
                                              (_inspectorWidth - dx).clamp(
                                                _minInspectorWidth,
                                                maxAllowed,
                                              );
                                        });
                                      },
                                      onDragEnd: _saveInspectorWidth,
                                      onDoubleTap: () {
                                        setState(
                                          () => _inspectorWidth =
                                              _defaultInspectorWidth,
                                        );
                                        _saveInspectorWidth();
                                      },
                                    ),
                                    Container(
                                      key: const ValueKey(
                                        'candidates_inspector_panel',
                                      ),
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
                                      child: Column(
                                        children: [
                                          Container(
                                            height: 40,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isDark
                                                  ? const Color(0xFF25262E)
                                                  : cs.surfaceContainerLow,
                                              border: Border(
                                                bottom: BorderSide(
                                                  color: cs.outlineVariant
                                                      .withValues(alpha: 0.45),
                                                ),
                                              ),
                                            ),
                                            child: Row(
                                              children: [
                                                Icon(
                                                  _workItemTypeIcon(
                                                    _selected!.workItemType,
                                                  ),
                                                  size: 16,
                                                  color: _workItemTypeAccent(
                                                    _selected!.workItemType,
                                                    cs,
                                                  ),
                                                ),
                                                const SizedBox(width: 7),
                                                Expanded(
                                                  child: Row(
                                                    children: [
                                                      Flexible(
                                                        child: Text(
                                                          'Work Item #${_selected!.id}',
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                                fontSize: 12.5,
                                                                fontWeight:
                                                                    FontWeight
                                                                        .w700,
                                                              ),
                                                        ),
                                                      ),
                                                      if (_selected!.state
                                                          .trim()
                                                          .isNotEmpty) ...[
                                                        const SizedBox(
                                                          width: 8,
                                                        ),
                                                        DevOpsStateBadge(
                                                          state:
                                                              _selected!.state,
                                                          stateOptions:
                                                              _availableStates,
                                                          project:
                                                              _resolveProjectForCandidate(
                                                                _selected!,
                                                              ),
                                                          workItemType:
                                                              _selected!
                                                                  .workItemType,
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                Builder(
                                                  builder: (_) {
                                                    final wi = _selected!;
                                                    final pinned =
                                                        PinnedItemsService.isWorkItemPinned(
                                                          wi.id,
                                                        );
                                                    return IconButton(
                                                      key: const ValueKey(
                                                        'candidates_inspector_pin_btn',
                                                      ),
                                                      tooltip: pinned
                                                          ? 'Desanclar Work Item'
                                                          : 'Anclar Work Item',
                                                      padding: EdgeInsets.zero,
                                                      constraints:
                                                          const BoxConstraints(
                                                            minWidth: 28,
                                                            minHeight: 28,
                                                          ),
                                                      icon: Icon(
                                                        pinned
                                                            ? Icons
                                                                  .push_pin_rounded
                                                            : Icons
                                                                  .push_pin_outlined,
                                                        size: 16,
                                                        color: pinned
                                                            ? (isDark
                                                                  ? Colors
                                                                        .amber
                                                                        .shade400
                                                                  : Colors
                                                                        .amber
                                                                        .shade700)
                                                            : null,
                                                      ),
                                                      onPressed: () =>
                                                          _togglePinWorkItem(
                                                            wi,
                                                          ),
                                                    );
                                                  },
                                                ),
                                                IconButton(
                                                  key: const ValueKey(
                                                    'candidates_inspector_refresh_btn',
                                                  ),
                                                  tooltip:
                                                      'Refrescar detalle del Work Item',
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      const BoxConstraints(
                                                        minWidth: 28,
                                                        minHeight: 28,
                                                      ),
                                                  icon: const Icon(
                                                    Icons.refresh_rounded,
                                                    size: 16,
                                                  ),
                                                  onPressed: _refreshInspector,
                                                ),
                                                IconButton(
                                                  key: const ValueKey(
                                                    'candidates_inspector_close_btn',
                                                  ),
                                                  tooltip:
                                                      'Cerrar panel lateral',
                                                  padding: EdgeInsets.zero,
                                                  constraints:
                                                      const BoxConstraints(
                                                        minWidth: 28,
                                                        minHeight: 28,
                                                      ),
                                                  icon: const Icon(
                                                    Icons.close_rounded,
                                                    size: 16,
                                                  ),
                                                  onPressed: _closeInspector,
                                                ),
                                              ],
                                            ),
                                          ),
                                          _buildInspectorQuickActionsBar(
                                            wi: _selected!,
                                            cs: cs,
                                            isDark: isDark,
                                          ),
                                          Expanded(
                                            child: AzureDevOpsWorkItemPanel(
                                              key: ValueKey(
                                                'candidates_wi_panel_${_selected!.id}_$_inspectorRefreshTick',
                                              ),
                                              workItemId: _selected!.id,
                                              ticketDespliegueId: _selected!
                                                  .ticketsDespliegueIds
                                                  .firstOrNull,
                                              knownStates:
                                                  _knownStateNamesForProject(
                                                    _resolveProjectForCandidate(
                                                      _selected!,
                                                    ),
                                                  ),
                                              onMutated: () =>
                                                  _fetch(silent: true),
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
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _wrapTour({
    required GlobalKey? key,
    required TourStepContent step,
    required Widget child,
    EdgeInsets targetPadding = const EdgeInsets.all(4),
  }) {
    if (key == null) return child;
    return GuidedShowcase(
      showcaseKey: key,
      step: step,
      targetPadding: targetPadding,
      child: child,
    );
  }
}

class DevOpsSummaryPill extends StatelessWidget {
  final String label;
  final String value;
  final Color color;

  const DevOpsSummaryPill({
    super.key,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(
            '$label: $value',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class DevOpsLinkStatusBadge extends StatelessWidget {
  final String estadoVinculo;
  final int? workItemId;
  const DevOpsLinkStatusBadge({
    super.key,
    required this.estadoVinculo,
    this.workItemId,
  });

  @override
  Widget build(BuildContext context) {
    final lower = estadoVinculo.toLowerCase();
    final Color color;
    final String label;
    final IconData icon;
    if (lower == 'vinculado') {
      color = Colors.green;
      label = workItemId != null ? 'WI #$workItemId' : 'Vinculado';
      icon = Icons.link_rounded;
    } else if (lower == 'noencontradoendevops') {
      color = Colors.redAccent;
      label = 'No encontrado';
      icon = Icons.link_off_rounded;
    } else {
      color = Colors.orange;
      label = 'Sin WorkItem';
      icon = Icons.warning_amber_rounded;
    }
    final isCopyable = lower == 'vinculado' && workItemId != null;
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
          if (isCopyable) ...[
            const SizedBox(width: 4),
            Icon(
              Icons.copy_rounded,
              size: 10.5,
              color: color.withValues(alpha: 0.85),
            ),
          ],
        ],
      ),
    );

    if (!isCopyable) return badge;

    final idText = workItemId.toString();
    return Tooltip(
      message: 'Clic para copiar ID de Work Item ($idText)',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('copy_wi_id_$idText'),
          borderRadius: BorderRadius.circular(6),
          onTap: () {
            Clipboard.setData(ClipboardData(text: idText));
            AppToast.success('Work Item #$idText copiado al portapapeles');
          },
          child: badge,
        ),
      ),
    );
  }
}

class DevOpsStateBadge extends StatelessWidget {
  final String state;
  final List<AzureDevOpsWorkItemStateOption>? stateOptions;
  final String? project;
  final String? workItemType;
  final Color? colorOverride;

  const DevOpsStateBadge({
    super.key,
    required this.state,
    this.stateOptions,
    this.project,
    this.workItemType,
    this.colorOverride,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final style = resolveDevOpsStateStyle(
      state,
      stateOptions: stateOptions,
      project: project,
      workItemType: workItemType,
      brightness: brightness,
      colorOverride: colorOverride,
    );
    final color = style.color;
    final icon = style.icon;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              state,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

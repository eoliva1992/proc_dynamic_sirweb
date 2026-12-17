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
import '../../services/notification_service.dart';
import '../app_toast.dart';
import '../guided_tour/tour_catalog.dart';
import '../guided_tour/tour_tooltip_card.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_create_work_item_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart';
import 'azure_devops_work_item_panel.dart';
import 'deploy_ticket_editor_dialog.dart';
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

  @override
  State<AzureDevOpsCandidatesView> createState() =>
      _AzureDevOpsCandidatesViewState();
}

class _AzureDevOpsCandidatesViewState extends State<AzureDevOpsCandidatesView>
    with SingleTickerProviderStateMixin {
  static const String _prefKeyInspectorWidth =
      'azure_devops_candidates_inspector_width';
  static const String _prefKeyFilters = 'azure_devops_candidates_filters_v1';
  static const String _prefKeyCompactMode =
      'azure_devops_candidates_compact_mode_v1';
  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 470.0;
  static const double _maxInspectorWidth = 780.0;

  late final AnimationController _inspectorAnimCtrl;
  late final Animation<double> _inspectorFadeAnim;
  late final Animation<Offset> _inspectorSlideAnim;
  bool _inspectorOpen = false;
  int _inspectorRefreshTick = 0;
  bool _compactMode = false;
  Timer? _searchDebounce;
  final FocusNode _listFocusNode = FocusNode(
    debugLabel: 'candidates_list_focus',
  );
  int? _focusedIndex;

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
  int? _hoveredWorkItemId;

  int get _activeAdvancedFiltersCount {
    var count = 0;
    if (_tagCtrl.text.trim().isNotEmpty) count++;
    if (_iterationCtrl.text.trim().isNotEmpty) count++;
    if (_areaCtrl.text.trim().isNotEmpty) count++;
    return count;
  }

  Future<void> _refreshAll() async {
    if (_loading) return;
    if (_inspectorOpen && _selected != null) {
      setState(() {
        _inspectorRefreshTick++;
      });
    }
    await Future.wait([
      _loadAvailableProjects(),
      _loadAvailableTypes(forceRefresh: true),
      _loadAvailableStates(forceRefresh: true),
    ]);
    if (!mounted) return;
    await _fetch();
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
    final cur = _assignedToCtrl.text.trim().toLowerCase();
    return def.isNotEmpty && cur == def;
  }

  void _toggleMyWorkItemsFilter() {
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
      final savedCompact = prefs.getBool(_prefKeyCompactMode);
      if (!mounted) return false;
      var hasSavedAssignedTo = false;
      setState(() {
        if (saved != null) {
          _inspectorWidth = saved.clamp(_minInspectorWidth, _maxInspectorWidth);
        }
        if (savedCompact != null) {
          _compactMode = savedCompact;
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

  void _moveSelectionBy(int delta) {
    if (_isEditingText || _items.isEmpty) return;
    final currentIdx =
        _focusedIndex ??
        (_selected != null
            ? _items.indexWhere((e) => e.id == _selected!.id)
            : -1);
    final nextIdx = currentIdx < 0
        ? (delta > 0 ? 0 : _items.length - 1)
        : (currentIdx + delta).clamp(0, _items.length - 1);
    setState(() => _focusedIndex = nextIdx);
  }

  void _openFocusedCandidate() {
    if (_isEditingText || _items.isEmpty) return;
    final idx = _focusedIndex;
    if (idx == null || idx < 0 || idx >= _items.length) return;
    _openInspectorFor(_items[idx]);
  }

  void _clearAllActiveFilters() {
    _searchDebounce?.cancel();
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
      final list = await AzureDevOpsService.instance.getWorkItemsPase(
        projects: targetProjects,
        estados: _estadosCtrl.text,
        workItemTypes: _workItemTypesCtrl.text,
        assignedTo: _assignedToCtrl.text,
        tag: _tagCtrl.text,
        iterationPath: _iterationCtrl.text,
        areaPath: _areaCtrl.text,
        top: 50,
      );
      if (!mounted || targetEpoch != _projectEpoch) return;
      setState(() {
        _items = list;
        _loading = false;
        _error = null;
        _lastUpdatedAt = DateTime.now();
        if (_selected != null) {
          _selected = list.where((e) => e.id == _selected!.id).firstOrNull;
          if (_selected == null) {
            _inspectorOpen = false;
            _inspectorAnimCtrl.reverse();
          }
        }
      });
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

  bool _hasCertificationCommentBox(AzureDevOpsWorkItemSummary wi) {
    final meta = AzureDevOpsService.instance.getCachedMetadataForType(
      wi.workItemType,
    );
    return meta?.hasCertificationCommentBox ?? false;
  }

  List<String> get _knownStateNames {
    final seen = <String>{};
    final result = <String>[];
    for (final opt in _availableStates) {
      final clean = opt.name.trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
        result.add(clean);
      }
    }
    for (final item in _items) {
      final clean = item.state.trim();
      if (clean.isNotEmpty && seen.add(clean.toLowerCase())) {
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
    await showAzureDevOpsStateChangeDialog(
      context,
      workItemId: wi.id,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
      initialState: wi.state,
      workItemTitle: wi.title,
      workItemType: wi.workItemType,
      knownStates: _knownStateNames,
      onMutated: () => _handleQuickWorkItemMutated(wi.id),
    );
  }

  Future<void> _openQuickCertification(AzureDevOpsWorkItemSummary wi) async {
    await showAzureDevOpsCertificationDialog(
      context,
      workItemId: wi.id,
      ticketDespliegueId: wi.ticketsDespliegueIds.firstOrNull,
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
          constraints: const BoxConstraints(minWidth: 175, maxWidth: 215),
          child: TextField(
            key: const ValueKey('candidates_assigned_to_field'),
            controller: _assignedToCtrl,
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
              labelText: 'Asignado a',
              hintText: 'Nombre, correo o @Me',
              prefixIcon: Icons.person_search_outlined,
              suffixIcon: _assignedToCtrl.text.trim().isNotEmpty
                  ? IconButton(
                      key: const ValueKey('candidates_assigned_to_clear_btn'),
                      tooltip: 'Limpiar Asignado a (ver todos)',
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.close_rounded, size: 14),
                      onPressed: () {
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

    final assigned = _assignedToCtrl.text.trim();
    if (assigned.isNotEmpty) {
      addRemovableChip(
        keyName: 'candidates_active_chip_assigned',
        icon: Icons.person_outline_rounded,
        label: 'Asignado: $assigned',
        onRemove: () {
          setState(() => _assignedToCtrl.clear());
          unawaited(_saveFilters());
          _fetch();
        },
      );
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

  Widget _buildCandidateCard({
    required AzureDevOpsWorkItemSummary wi,
    required int index,
    required ColorScheme cs,
    required bool isDark,
  }) {
    final isSelected = _inspectorOpen && _selected?.id == wi.id;
    final isFocused = _focusedIndex == index;
    final isHovered = _hoveredWorkItemId == wi.id;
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
        ],
      ),
    );

    final quickActionsMenu = MenuAnchor(
      menuChildren: [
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
        onEnter: (_) => setState(() => _hoveredWorkItemId = wi.id),
        onExit: (_) {
          if (_hoveredWorkItemId == wi.id) {
            setState(() => _hoveredWorkItemId = null);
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
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(
                                  alpha: isDark ? 0.16 : 0.09,
                                ),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                '#${wi.id}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 11.5,
                                  color: cs.primary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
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
                            DevOpsStateBadge(state: wi.state),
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
      onEnter: (_) => setState(() => _hoveredWorkItemId = wi.id),
      onExit: (_) {
        if (_hoveredWorkItemId == wi.id) {
          setState(() => _hoveredWorkItemId = null);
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
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: cs.primary.withValues(
                                          alpha: isDark ? 0.16 : 0.09,
                                        ),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '#${wi.id}',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 12.5,
                                          color: cs.primary,
                                          fontFeatures: const [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                    DevOpsStateBadge(state: wi.state),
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
                                    if (wi.project != null &&
                                        wi.project!.trim().isNotEmpty)
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.folder_outlined,
                                            size: 12,
                                            color: cs.tertiary,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            wi.project!.trim(),
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: cs.tertiary,
                                            ),
                                          ),
                                        ],
                                      ),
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isDefaultSirWeb = _isSingleDefaultSirWeb;
    final observedStates = _items
        .map((e) => e.state)
        .where((s) => s.trim().isNotEmpty)
        .toSet()
        .toList();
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
      for (final s in observedStates) {
        final trimmed = s.trim();
        if (trimmed.isNotEmpty && seenStates.add(trimmed.toLowerCase())) {
          quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: trimmed));
        }
      }
    }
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

                    final Widget innerListContent;
                    if (_loading && _items.isEmpty) {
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
                    } else if (_items.isEmpty) {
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
                        key: ValueKey('candidates_list_$_compactMode'),
                        duration: const Duration(milliseconds: 160),
                        opacity: _loading ? 0.55 : 1.0,
                        child: ListView.separated(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                          itemCount: _items.length,
                          separatorBuilder: (_, _) =>
                              SizedBox(height: _compactMode ? 5 : 8),
                          itemBuilder: (context, index) => _buildCandidateCard(
                            wi: _items[index],
                            index: index,
                            cs: cs,
                            isDark: isDark,
                          ),
                        ),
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
                                                        ),
                                                      ],
                                                    ],
                                                  ),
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
                                              knownStates: _knownStateNames,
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
  const DevOpsStateBadge({super.key, required this.state});

  @override
  Widget build(BuildContext context) {
    final lower = state.toLowerCase();
    final Color color;
    final IconData icon;
    if (lower.contains('hecho') ||
        lower.contains('cerrad') ||
        lower.contains('complet') ||
        lower.contains('done') ||
        lower.contains('closed')) {
      color = Colors.green;
      icon = Icons.check_circle_rounded;
    } else if (lower.contains('curso') ||
        lower.contains('progreso') ||
        lower.contains('activo') ||
        lower.contains('active') ||
        lower.contains('doing')) {
      color = const Color(0xFF0078D4);
      icon = Icons.play_circle_filled_rounded;
    } else if (lower.contains('bloque') ||
        lower.contains('rechaz') ||
        lower.contains('removed')) {
      color = Colors.redAccent;
      icon = Icons.block_rounded;
    } else {
      color = Colors.amber.shade700;
      icon = Icons.radio_button_checked_rounded;
    }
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

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/azure_devops_models.dart';
import '../../models/deploy_ticket.dart';
import '../../services/azure_devops_auth_service.dart';
import '../../services/azure_devops_service.dart';
import '../../services/notification_service.dart';
import 'azure_devops_auth_dialog.dart';
import 'azure_devops_quick_action_dialogs.dart';
import 'azure_devops_work_item_panel.dart';
import 'deploy_ticket_editor_dialog.dart';
import 'devops_state_multi_selector.dart';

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

  const AzureDevOpsCandidatesView({super.key, this.onLocalTicketCreated});

  @override
  State<AzureDevOpsCandidatesView> createState() =>
      _AzureDevOpsCandidatesViewState();
}

class _AzureDevOpsCandidatesViewState extends State<AzureDevOpsCandidatesView>
    with SingleTickerProviderStateMixin {
  static const String _prefKeyInspectorWidth =
      'azure_devops_candidates_inspector_width';
  static const String _prefKeyFilters = 'azure_devops_candidates_filters_v1';
  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 470.0;
  static const double _maxInspectorWidth = 780.0;

  late final AnimationController _inspectorAnimCtrl;
  late final Animation<double> _inspectorFadeAnim;
  late final Animation<Offset> _inspectorSlideAnim;
  bool _inspectorOpen = false;
  int _inspectorRefreshTick = 0;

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
  List<AzureDevOpsWorkItemStateOption> _availableStates = const [];
  AzureDevOpsWorkItemSummary? _selected;
  double _inspectorWidth = _defaultInspectorWidth;
  bool _loading = true;
  String? _error;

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
        .listen((_) {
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
    await _loadAvailableStates();
    if (!mounted) return;
    if (!hasSavedEstados) {
      _applyDefaultSelectedStates();
    }
    await _fetch();
  }

  Future<void> _loadAvailableStates() async {
    try {
      final states = await AzureDevOpsService.instance.getWorkItemStates(
        workItemTypes: _workItemTypesCtrl.text.trim().isEmpty
            ? null
            : _workItemTypesCtrl.text.trim(),
      );
      if (!mounted) return;
      if (states.isNotEmpty) {
        setState(() => _availableStates = states);
      }
    } catch (_) {
      // Si el endpoint no está disponible o no hay credenciales aún,
      // los chips se completan con los estados observados en los resultados.
    }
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
      if (!mounted) return false;
      var hasSavedAssignedTo = false;
      setState(() {
        if (saved != null) {
          _inspectorWidth = saved.clamp(_minInspectorWidth, _maxInspectorWidth);
        }
        if (savedFiltersRaw != null && savedFiltersRaw.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(savedFiltersRaw);
            if (decoded is Map<String, dynamic>) {
              if (decoded.containsKey('estados')) {
                hasSavedEstados = true;
                _estadosCtrl.text = (decoded['estados'] as String?) ?? '';
              }
              _workItemTypesCtrl.text =
                  (decoded['workItemTypes'] as String?) ?? '';
              if (decoded.containsKey('assignedTo')) {
                hasSavedAssignedTo = true;
                _assignedToCtrl.text = (decoded['assignedTo'] as String?) ?? '';
              }
              _tagCtrl.text = (decoded['tag'] as String?) ?? '';
              _iterationCtrl.text = (decoded['iteration'] as String?) ?? '';
              _areaCtrl.text = (decoded['area'] as String?) ?? '';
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
      final payload = <String, dynamic>{
        'estados': _estadosCtrl.text,
        'workItemTypes': _workItemTypesCtrl.text,
        'assignedTo': _assignedToCtrl.text,
        'tag': _tagCtrl.text,
        'iteration': _iterationCtrl.text,
        'area': _areaCtrl.text,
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

  @override
  void dispose() {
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

  bool _isWorkItemTypeSelected(String type) {
    final lower = type.toLowerCase();
    return _parseCommaTokens(
      _workItemTypesCtrl.text,
    ).any((t) => t.toLowerCase() == lower);
  }

  void _toggleWorkItemType(String type) {
    final current = _parseCommaTokens(_workItemTypesCtrl.text);
    final lower = type.toLowerCase();
    final idx = current.indexWhere((t) => t.toLowerCase() == lower);
    if (idx >= 0) {
      current.removeAt(idx);
    } else {
      current.add(type);
    }
    setState(() {
      _workItemTypesCtrl.text = current.join(', ');
    });
    unawaited(_saveFilters());
    unawaited(_loadAvailableStates());
    _fetch();
  }

  Future<void> _fetch({bool silent = false}) async {
    if (!silent) {
      unawaited(_saveFilters());
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await AzureDevOpsService.instance.getWorkItemsPase(
        estados: _estadosCtrl.text,
        workItemTypes: _workItemTypesCtrl.text,
        assignedTo: _assignedToCtrl.text,
        tag: _tagCtrl.text,
        iterationPath: _iterationCtrl.text,
        areaPath: _areaCtrl.text,
        top: 50,
      );
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
        _error = null;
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

  void _createLocalTicketFromWorkItem(AzureDevOpsWorkItemSummary wi) {
    final draft = DeployTicket(
      numeroSolicitud: wi.id.toString(),
      url: wi.webUrl ?? buildAzureDevOpsWorkItemUrl(wi.id),
      tipoSolicitud: 'Freshserver',
      database: 'DESA',
      databaseDestino: 'PROD',
      usuarioCrea: AzureDevOpsAuthService.resolveCurrentUser().toUpperCase(),
    );
    showDeployTicketEditorWindow(
      context,
      initialTicket: draft,
      onSaved: (_) {
        widget.onLocalTicketCreated?.call();
        _fetch(silent: true);
      },
    );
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

  void _handleQuickWorkItemMutated(int workItemId) {
    if (!mounted) return;
    setState(() {
      if (_selected?.id == workItemId) {
        _inspectorRefreshTick++;
      }
    });
    unawaited(_fetch(silent: true));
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
      onMutated: () => _handleQuickWorkItemMutated(wi.id),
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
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
    for (final s in observedStates) {
      final trimmed = s.trim();
      if (trimmed.isNotEmpty && seenStates.add(trimmed.toLowerCase())) {
        quickStateOptions.add(AzureDevOpsWorkItemStateOption(name: trimmed));
      }
    }
    final observedTypes = _items
        .map((e) => e.workItemType.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    final seenTypes = <String>{};
    final quickWorkItemTypes = <String>[];
    for (final t in [..._defaultWorkItemTypes, ...observedTypes]) {
      if (seenTypes.add(t.toLowerCase())) {
        quickWorkItemTypes.add(t);
      }
    }

    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            border: Border(
              bottom: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('candidates_estados_field'),
                      controller: _estadosCtrl,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Estados (coma)',
                        hintText: 'Ej. Prueba,En Curso',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        suffixIcon: _estadosCtrl.text.trim().isNotEmpty
                            ? IconButton(
                                key: const ValueKey(
                                  'candidates_estados_clear_btn',
                                ),
                                tooltip: 'Limpiar filtro de estados',
                                icon: const Icon(Icons.close_rounded, size: 15),
                                onPressed: () {
                                  setState(() => _estadosCtrl.clear());
                                  unawaited(_saveFilters());
                                  _fetch();
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('candidates_work_item_types_field'),
                      controller: _workItemTypesCtrl,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Tipos WI (coma)',
                        hintText: 'Ej. Product Backlog Item,Bug',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('candidates_assigned_to_field'),
                      controller: _assignedToCtrl,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Asignado a',
                        hintText: 'Nombre, correo o @Me',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        suffixIcon: _assignedToCtrl.text.trim().isNotEmpty
                            ? IconButton(
                                key: const ValueKey(
                                  'candidates_assigned_to_clear_btn',
                                ),
                                tooltip: 'Limpiar Asignado a (ver todos)',
                                icon: const Icon(Icons.close_rounded, size: 15),
                                onPressed: () {
                                  setState(() => _assignedToCtrl.clear());
                                  unawaited(_saveFilters());
                                  _fetch();
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 110,
                    child: TextField(
                      controller: _tagCtrl,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Tag',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 150,
                    child: TextField(
                      controller: _iterationCtrl,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Iteration Path',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 130,
                    child: TextField(
                      controller: _areaCtrl,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Area Path',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _loading ? null : () => _fetch(),
                    icon: const Icon(Icons.search_rounded, size: 16),
                    label: const Text('Buscar'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  FilterChip(
                    key: const ValueKey('candidates_my_wi_chip'),
                    avatar: Icon(
                      Icons.person_outline_rounded,
                      size: 14,
                      color: _isFilteringMyWorkItems
                          ? cs.onSecondaryContainer
                          : cs.onSurfaceVariant,
                    ),
                    label: const Text(
                      'Mis WI',
                      style: TextStyle(fontSize: 10.5),
                    ),
                    selected: _isFilteringMyWorkItems,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                    showCheckmark: false,
                    onSelected: (_) => _toggleMyWorkItemsFilter(),
                  ),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: 240,
                    child: DevOpsStateMultiSelector(
                      triggerKey: const ValueKey('candidates_states_selector'),
                      availableStates: quickStateOptions,
                      selectedStates: _parseCommaTokens(_estadosCtrl.text),
                      onChanged: _setSelectedStates,
                      placeholder: 'Todos los estados',
                      presetLabel: 'Activos',
                      presetStates: _defaultSelectedStateNames,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          Text(
                            'Tipos WI:',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(width: 6),
                          for (final type in quickWorkItemTypes) ...[
                            Padding(
                              padding: const EdgeInsets.only(right: 5),
                              child: FilterChip(
                                label: Text(
                                  type,
                                  style: const TextStyle(fontSize: 10.5),
                                ),
                                selected: _isWorkItemTypeSelected(type),
                                visualDensity: VisualDensity.compact,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                labelPadding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                showCheckmark: false,
                                onSelected: (_) => _toggleWorkItemType(type),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isDark = Theme.of(context).brightness == Brightness.dark;
              final maxByRatio = (constraints.maxWidth * 0.85).clamp(
                _minInspectorWidth.clamp(260.0, constraints.maxWidth),
                _maxInspectorWidth,
              );
              final effectiveMax = (constraints.maxWidth - 24.0) < maxByRatio
                  ? (constraints.maxWidth - 24.0)
                  : maxByRatio;
              final safeMax = effectiveMax < 260.0 ? 260.0 : effectiveMax;
              final effectiveMin = _minInspectorWidth.clamp(260.0, safeMax);
              final effectiveWidth = _inspectorWidth.clamp(
                effectiveMin,
                safeMax,
              );
              final maxAllowed = safeMax.clamp(
                effectiveMin,
                _maxInspectorWidth,
              );
              final showInspector = _inspectorOpen && _selected != null;

              final listContent = _loading
                  ? const Center(
                      child: CircularProgressIndicator(strokeWidth: 2.2),
                    )
                  : _error != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(color: cs.error),
                            ),
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: _fetch,
                              icon: const Icon(Icons.refresh_rounded, size: 16),
                              label: const Text('Reintentar'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _items.isEmpty
                  ? Center(
                      child: Text(
                        'No se encontraron Work Items candidatos.',
                        style: TextStyle(color: cs.onSurfaceVariant),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.all(10),
                      itemCount: _items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (context, index) {
                        final wi = _items[index];
                        final isSelected = _inspectorOpen && _selected?.id == wi.id;
                        final accentColor = wi.tieneTicketDespliegueLocal
                            ? Colors.green
                            : const Color(0xFF0078D4);
                        return InkWell(
                          borderRadius: BorderRadius.circular(11),
                          onTap: () => _openInspectorFor(wi),
                          child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 140),
                                  decoration: BoxDecoration(
                                    color: isSelected
                                        ? cs.primaryContainer.withValues(
                                            alpha: isDark ? 0.30 : 0.35,
                                          )
                                        : (isDark
                                              ? const Color(0xFF21232A)
                                              : cs.surfaceContainerLowest),
                                    borderRadius: BorderRadius.circular(11),
                                    border: Border.all(
                                      color: isSelected
                                          ? cs.primary
                                          : cs.outlineVariant.withValues(
                                              alpha: isDark ? 0.35 : 0.55,
                                            ),
                                      width: isSelected ? 1.4 : 1.0,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: IntrinsicHeight(
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Container(
                                          width: 4,
                                          color: isSelected
                                              ? cs.primary
                                              : accentColor.withValues(
                                                  alpha: 0.75,
                                                ),
                                        ),
                                        Expanded(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                            child: Row(
                                              children: [
                                                Expanded(
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      Wrap(
                                                        spacing: 6,
                                                        runSpacing: 4,
                                                        crossAxisAlignment:
                                                            WrapCrossAlignment
                                                                .center,
                                                        children: [
                                                          Text(
                                                            '#${wi.id}',
                                                            style:
                                                                const TextStyle(
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w800,
                                                                  fontSize:
                                                                      13.5,
                                                                ),
                                                          ),
                                                          if (wi.workItemType
                                                              .trim()
                                                              .isNotEmpty)
                                                            Builder(
                                                              builder: (_) {
                                                                final typeColor =
                                                                    _workItemTypeAccent(
                                                                      wi.workItemType,
                                                                      cs,
                                                                    );
                                                                return Container(
                                                                  padding:
                                                                      const EdgeInsets.symmetric(
                                                                        horizontal:
                                                                            6.5,
                                                                        vertical:
                                                                            2,
                                                                      ),
                                                                  decoration: BoxDecoration(
                                                                    color: typeColor.withValues(
                                                                      alpha:
                                                                          isDark
                                                                          ? 0.22
                                                                          : 0.12,
                                                                    ),
                                                                    borderRadius:
                                                                        BorderRadius.circular(
                                                                          6,
                                                                        ),
                                                                    border: Border.all(
                                                                      color: typeColor.withValues(
                                                                        alpha:
                                                                            0.4,
                                                                      ),
                                                                      width:
                                                                          0.8,
                                                                    ),
                                                                  ),
                                                                  child: Text(
                                                                    wi.workItemType,
                                                                    style: TextStyle(
                                                                      fontSize:
                                                                          10,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w700,
                                                                      color:
                                                                          isDark
                                                                          ? typeColor.withValues(
                                                                              alpha: 0.95,
                                                                            )
                                                                          : typeColor,
                                                                    ),
                                                                  ),
                                                                );
                                                              },
                                                            ),
                                                          DevOpsStateBadge(
                                                            state: wi.state,
                                                          ),
                                                          if (wi
                                                              .tieneTicketDespliegueLocal)
                                                            Container(
                                                              padding:
                                                                  const EdgeInsets.symmetric(
                                                                    horizontal:
                                                                        7,
                                                                    vertical:
                                                                        2.5,
                                                                  ),
                                                              decoration: BoxDecoration(
                                                                color: Colors
                                                                    .green
                                                                    .withValues(
                                                                      alpha:
                                                                          0.14,
                                                                    ),
                                                                borderRadius:
                                                                    BorderRadius.circular(
                                                                      6,
                                                                    ),
                                                                border: Border.all(
                                                                  color: Colors
                                                                      .green
                                                                      .withValues(
                                                                        alpha:
                                                                            0.35,
                                                                      ),
                                                                  width: 0.8,
                                                                ),
                                                              ),
                                                              child: const Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Icon(
                                                                    Icons
                                                                        .check_circle_outline_rounded,
                                                                    size: 11,
                                                                    color: Colors
                                                                        .green,
                                                                  ),
                                                                  SizedBox(
                                                                    width: 4,
                                                                  ),
                                                                  Text(
                                                                    'Con ficha local',
                                                                    style: TextStyle(
                                                                      fontSize:
                                                                          10,
                                                                      fontWeight:
                                                                          FontWeight
                                                                              .w700,
                                                                      color: Colors
                                                                          .green,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            ),
                                                        ],
                                                      ),
                                                      const SizedBox(height: 5),
                                                      Text(
                                                        wi.title,
                                                        style: const TextStyle(
                                                          fontSize: 12.8,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                      ),
                                                      if (wi.assignedTo !=
                                                              null ||
                                                          (wi.createdBy !=
                                                                  null &&
                                                              wi.createdBy!
                                                                  .trim()
                                                                  .isNotEmpty) ||
                                                          (wi.createdDate !=
                                                                  null &&
                                                              wi.createdDate!
                                                                  .trim()
                                                                  .isNotEmpty) ||
                                                          wi
                                                              .tags
                                                              .isNotEmpty) ...[
                                                        const SizedBox(
                                                          height: 5,
                                                        ),
                                                        Wrap(
                                                          spacing: 8,
                                                          runSpacing: 4,
                                                          crossAxisAlignment:
                                                              WrapCrossAlignment
                                                                  .center,
                                                          children: [
                                                            if (wi.assignedTo !=
                                                                null)
                                                              Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Icon(
                                                                    Icons
                                                                        .person_outline_rounded,
                                                                    size: 12,
                                                                    color: cs
                                                                        .onSurfaceVariant,
                                                                  ),
                                                                  const SizedBox(
                                                                    width: 3,
                                                                  ),
                                                                  Text(
                                                                    wi.assignedTo!,
                                                                    style: TextStyle(
                                                                      fontSize:
                                                                          11,
                                                                      color: cs
                                                                          .onSurfaceVariant,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            if (wi.createdBy !=
                                                                    null &&
                                                                wi.createdBy!
                                                                    .trim()
                                                                    .isNotEmpty)
                                                              Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Icon(
                                                                    Icons
                                                                        .assignment_ind_outlined,
                                                                    size: 12,
                                                                    color: cs
                                                                        .onSurfaceVariant,
                                                                  ),
                                                                  const SizedBox(
                                                                    width: 3,
                                                                  ),
                                                                  Text(
                                                                    'Asignó: ${wi.createdBy!.trim()}',
                                                                    style: TextStyle(
                                                                      fontSize:
                                                                          11,
                                                                      color: cs
                                                                          .onSurfaceVariant,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            if (wi.createdDate !=
                                                                    null &&
                                                                wi.createdDate!
                                                                    .trim()
                                                                    .isNotEmpty)
                                                              Row(
                                                                mainAxisSize:
                                                                    MainAxisSize
                                                                        .min,
                                                                children: [
                                                                  Icon(
                                                                    Icons
                                                                        .schedule_rounded,
                                                                    size: 12,
                                                                    color: cs
                                                                        .onSurfaceVariant,
                                                                  ),
                                                                  const SizedBox(
                                                                    width: 3,
                                                                  ),
                                                                  Text(
                                                                    _formatShortDate(
                                                                      wi.createdDate,
                                                                    ),
                                                                    style: TextStyle(
                                                                      fontSize:
                                                                          11,
                                                                      color: cs
                                                                          .onSurfaceVariant,
                                                                    ),
                                                                  ),
                                                                ],
                                                              ),
                                                            ...wi.tags.map(
                                                              (t) => Container(
                                                                padding:
                                                                    const EdgeInsets.symmetric(
                                                                      horizontal:
                                                                          6,
                                                                      vertical:
                                                                          1.5,
                                                                    ),
                                                                decoration: BoxDecoration(
                                                                  color: cs
                                                                      .secondaryContainer
                                                                      .withValues(
                                                                        alpha:
                                                                            isDark
                                                                            ? 0.55
                                                                            : 0.7,
                                                                      ),
                                                                  borderRadius:
                                                                      BorderRadius.circular(
                                                                        5,
                                                                      ),
                                                                ),
                                                                child: Text(
                                                                  t,
                                                                  style: TextStyle(
                                                                    fontSize:
                                                                        10,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w600,
                                                                    color: cs
                                                                        .onSecondaryContainer,
                                                                  ),
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                IconButtonTheme(
                                                  data: IconButtonThemeData(
                                                    style: IconButton.styleFrom(
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      padding:
                                                          const EdgeInsets.all(
                                                            4,
                                                          ),
                                                      minimumSize: const Size(
                                                        28,
                                                        28,
                                                      ),
                                                      tapTargetSize:
                                                          MaterialTapTargetSize
                                                              .shrinkWrap,
                                                    ),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      IconButton(
                                                        key: ValueKey(
                                                          'candidate_card_quick_state_btn_${wi.id}',
                                                        ),
                                                        tooltip:
                                                            'Cambiar estado Work Item #${wi.id}',
                                                        icon: const Icon(
                                                          Icons
                                                              .published_with_changes_rounded,
                                                          size: 16,
                                                          color: Color(
                                                            0xFF0078D4,
                                                          ),
                                                        ),
                                                        onPressed: () =>
                                                            _openQuickStateChange(
                                                              wi,
                                                            ),
                                                      ),
                                                      if (_hasCertificationCommentBox(
                                                        wi,
                                                      ))
                                                        IconButton(
                                                          key: ValueKey(
                                                            'candidate_card_quick_cert_btn_${wi.id}',
                                                          ),
                                                          tooltip:
                                                              'Certificación Work Item #${wi.id}',
                                                          icon: Icon(
                                                            Icons
                                                                .verified_outlined,
                                                            size: 16,
                                                            color: Colors
                                                                .teal
                                                                .shade400,
                                                          ),
                                                          onPressed: () =>
                                                              _openQuickCertification(
                                                                wi,
                                                              ),
                                                        ),
                                                      IconButton(
                                                        key: ValueKey(
                                                          'candidate_card_quick_comments_btn_${wi.id}',
                                                        ),
                                                        tooltip:
                                                            'Comentarios Work Item #${wi.id}',
                                                        icon: Icon(
                                                          Icons.forum_outlined,
                                                          size: 16,
                                                          color: Colors
                                                              .amber
                                                              .shade700,
                                                        ),
                                                        onPressed: () =>
                                                            _openQuickComments(
                                                              wi,
                                                            ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                                if (!wi
                                                    .tieneTicketDespliegueLocal) ...[
                                                  const SizedBox(width: 6),
                                                  FilledButton.tonalIcon(
                                                    style: FilledButton.styleFrom(
                                                      shape: RoundedRectangleBorder(
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              8,
                                                            ),
                                                      ),
                                                    ),
                                                    onPressed: () =>
                                                        _createLocalTicketFromWorkItem(
                                                          wi,
                                                        ),
                                                    icon: const Icon(
                                                      Icons.add_rounded,
                                                      size: 15,
                                                    ),
                                                    label: const Text(
                                                      'Crear ficha',
                                                      style: TextStyle(
                                                        fontSize: 11.5,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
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
                                    (isDark ? 0.42 : 0.24) * t.clamp(0.0, 1.0),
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
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              DevOpsPanelResizeHandle(
                                key: const ValueKey(
                                  'candidates_inspector_resize_handle',
                                ),
                                onDrag: (dx) {
                                  setState(() {
                                    _inspectorWidth = (_inspectorWidth - dx)
                                        .clamp(_minInspectorWidth, maxAllowed);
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
                                      height: 36,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? const Color(0xFF25252A)
                                            : cs.surfaceContainerLow,
                                        border: Border(
                                          bottom: BorderSide(
                                            color: cs.outlineVariant.withValues(
                                              alpha: 0.45,
                                            ),
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Icon(
                                            Icons.work_outline_rounded,
                                            size: 15,
                                            color: cs.primary,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              'Work Item #${_selected!.id}',
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            key: const ValueKey(
                                              'candidates_inspector_close_btn',
                                            ),
                                            tooltip: 'Cerrar panel lateral',
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 26,
                                              minHeight: 26,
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
                                        onMutated: () => _fetch(silent: true),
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
      ],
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
    return Container(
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

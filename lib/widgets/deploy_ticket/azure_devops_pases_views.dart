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
import 'azure_devops_work_item_panel.dart';
import 'deploy_ticket_editor_dialog.dart';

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

class _AzureDevOpsCandidatesViewState extends State<AzureDevOpsCandidatesView> {
  static const String _prefKeyInspectorWidth =
      'azure_devops_candidates_inspector_width';
  static const String _prefKeyFilters = 'azure_devops_candidates_filters_v1';
  static const double _minInspectorWidth = 320.0;
  static const double _defaultInspectorWidth = 470.0;
  static const double _maxInspectorWidth = 780.0;

  static const List<String> _defaultWorkItemTypes = [
    'Product Backlog Item',
    'Solicitud Mesa Ayuda',
    'Impediment',
    'Bug',
  ];

  final TextEditingController _estadosCtrl = TextEditingController();
  final TextEditingController _workItemTypesCtrl = TextEditingController();
  final TextEditingController _tagCtrl = TextEditingController();
  final TextEditingController _iterationCtrl = TextEditingController();
  final TextEditingController _areaCtrl = TextEditingController();

  StreamSubscription? _eventsSub;

  List<AzureDevOpsWorkItemSummary> _items = const [];
  AzureDevOpsWorkItemSummary? _selected;
  double _inspectorWidth = _defaultInspectorWidth;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_initAsync());
    _eventsSub = NotificationService.instance.azureDevOpsEventsController.stream
        .listen((_) {
          if (mounted && !_loading) {
            _fetch(silent: true);
          }
        });
  }

  Future<void> _initAsync() async {
    await _loadPreferences();
    if (!mounted) return;
    await _fetch();
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_prefKeyInspectorWidth);
      final savedFiltersRaw = prefs.getString(_prefKeyFilters);
      if (!mounted) return;
      setState(() {
        if (saved != null) {
          _inspectorWidth = saved.clamp(_minInspectorWidth, _maxInspectorWidth);
        }
        if (savedFiltersRaw != null && savedFiltersRaw.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(savedFiltersRaw);
            if (decoded is Map<String, dynamic>) {
              _estadosCtrl.text = (decoded['estados'] as String?) ?? '';
              _workItemTypesCtrl.text =
                  (decoded['workItemTypes'] as String?) ?? '';
              _tagCtrl.text = (decoded['tag'] as String?) ?? '';
              _iterationCtrl.text = (decoded['iteration'] as String?) ?? '';
              _areaCtrl.text = (decoded['area'] as String?) ?? '';
            }
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  Future<void> _saveFilters() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{
        'estados': _estadosCtrl.text,
        'workItemTypes': _workItemTypesCtrl.text,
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
    _eventsSub?.cancel();
    _estadosCtrl.dispose();
    _workItemTypesCtrl.dispose();
    _tagCtrl.dispose();
    _iterationCtrl.dispose();
    _areaCtrl.dispose();
    super.dispose();
  }

  List<String> _parseCommaTokens(String raw) {
    return raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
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
        }
      });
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

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final observedStates = _items
        .map((e) => e.state)
        .where((s) => s.trim().isNotEmpty)
        .toSet()
        .toList();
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
                      controller: _estadosCtrl,
                      onSubmitted: (_) => _fetch(),
                      decoration: InputDecoration(
                        labelText: 'Estados (coma)',
                        hintText: 'Ej. Prueba,En Curso',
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
                  SizedBox(
                    width: 120,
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
                  FilledButton.tonalIcon(
                    onPressed: _loading ? null : () => _fetch(),
                    icon: const Icon(Icons.search_rounded, size: 16),
                    label: const Text('Buscar WIQL'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    'Tipos WI:',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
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
              final maxAllowed = (constraints.maxWidth * 0.65).clamp(
                _minInspectorWidth,
                _maxInspectorWidth,
              );
              final effectiveWidth = _inspectorWidth.clamp(
                _minInspectorWidth,
                maxAllowed,
              );
              return Row(
                children: [
                  Expanded(
                    child: _loading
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
                                    icon: const Icon(
                                      Icons.refresh_rounded,
                                      size: 16,
                                    ),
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
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 6),
                            itemBuilder: (context, index) {
                              final wi = _items[index];
                              final isSelected = _selected?.id == wi.id;
                              final isDark =
                                  Theme.of(context).brightness ==
                                  Brightness.dark;
                              final accentColor = wi.tieneTicketDespliegueLocal
                                  ? Colors.green
                                  : const Color(0xFF0078D4);
                              return InkWell(
                                borderRadius: BorderRadius.circular(11),
                                onTap: () => setState(() => _selected = wi),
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
                                                      Row(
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
                                                          const SizedBox(
                                                            width: 6,
                                                          ),
                                                          DevOpsStateBadge(
                                                            state: wi.state,
                                                          ),
                                                          const SizedBox(
                                                            width: 6,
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
                                                              Text(
                                                                wi.assignedTo!,
                                                                style: TextStyle(
                                                                  fontSize: 11,
                                                                  color: cs
                                                                      .onSurfaceVariant,
                                                                ),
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
                                                if (!wi
                                                    .tieneTicketDespliegueLocal)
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
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                  if (_selected != null) ...[
                    DevOpsPanelResizeHandle(
                      onDrag: (dx) {
                        setState(() {
                          _inspectorWidth = (_inspectorWidth - dx).clamp(
                            _minInspectorWidth,
                            maxAllowed,
                          );
                        });
                      },
                      onDragEnd: _saveInspectorWidth,
                      onDoubleTap: () {
                        setState(
                          () => _inspectorWidth = _defaultInspectorWidth,
                        );
                        _saveInspectorWidth();
                      },
                    ),
                    SizedBox(
                      width: effectiveWidth,
                      child: AzureDevOpsWorkItemPanel(
                        workItemId: _selected!.id,
                        knownStates: observedStates,
                        onMutated: () => _fetch(silent: true),
                      ),
                    ),
                  ],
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

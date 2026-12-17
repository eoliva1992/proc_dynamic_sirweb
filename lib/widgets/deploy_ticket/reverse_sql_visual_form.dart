import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import '../../models/reverse_sql_config.dart';
import '../../services/deploy_ticket_exporter_service.dart';
import '../../services/schema_service.dart';
import '../app_toast.dart';
import '../guided_tour/tour_catalog.dart';
import '../guided_tour/tour_tooltip_card.dart';

/// Claves de recorrido guiado para cada control individual de la primera
/// tarjeta de tabla en [ReverseSqlVisualForm].
class ReverseSqlTableTourKeys {
  final GlobalKey header = GlobalKey();
  final GlobalKey dml = GlobalKey();
  final GlobalKey tableName = GlobalKey();
  final GlobalKey pkAdd = GlobalKey();
  final GlobalKey splitFile = GlobalKey();
  final GlobalKey filters = GlobalKey();
  final GlobalKey ins = GlobalKey();
  final GlobalKey notIns = GlobalKey();
  final GlobalKey setColumns = GlobalKey();
  final GlobalKey exists = GlobalKey();
  final GlobalKey sql = GlobalKey();
  final GlobalKey ignorePk = GlobalKey();
  final GlobalKey columns = GlobalKey();
  final GlobalKey orderBy = GlobalKey();
  final GlobalKey limit = GlobalKey();

  /// Orden canónico de los pasos de configuración de tabla.
  List<GlobalKey> get orderedKeys => <GlobalKey>[
    header,
    dml,
    tableName,
    pkAdd,
    splitFile,
    filters,
    ins,
    notIns,
    setColumns,
    exists,
    sql,
    ignorePk,
    columns,
    orderBy,
    limit,
  ];

  /// Retorna el índice de sub-pestaña (0, 1 o 2) al que pertenece [key],
  /// o `null` si corresponde a la cabecera o fila superior de identidad.
  int? tabIndexForKey(GlobalKey key) {
    if (key == filters || key == ins || key == notIns || key == setColumns) {
      return 0;
    }
    if (key == exists || key == sql || key == ignorePk || key == columns) {
      return 1;
    }
    if (key == orderBy || key == limit) {
      return 2;
    }
    return null;
  }
}

/// Estado previo de la primera tabla capturado antes de iniciar la guía.
typedef ReverseSqlFirstTableTourSnapshot = ({
  bool expanded,
  int activeTab,
  String searchQuery,
});

/// Envuelve cada opción de `RawAutocomplete` para pintarla resaltada cuando el
/// usuario navega con las teclas ↑ / ↓ y asegurar el auto-scroll a la vista.
class _AutocompleteOptionTile extends StatelessWidget {
  final int index;
  final bool isDark;
  final Color highlightColor;
  final VoidCallback onTap;
  final EdgeInsetsGeometry padding;
  final Widget child;

  const _AutocompleteOptionTile({
    required this.index,
    required this.isDark,
    required this.highlightColor,
    required this.onTap,
    required this.padding,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final highlighted = AutocompleteHighlightedOption.of(context) == index;
    if (highlighted) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          Scrollable.ensureVisible(context, alignment: 0.5);
        }
      });
    }
    return InkWell(
      onTap: onTap,
      child: ColoredBox(
        color: highlighted
            ? highlightColor.withValues(alpha: isDark ? 0.24 : 0.14)
            : Colors.transparent,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Formulario visual estructurado para configurar tablas de extracción YAML (Reverse SQL).
class ReverseSqlVisualForm extends StatefulWidget {
  final ReverseSqlConfig config;
  final String ambiente;
  final String referenceAmbiente;
  final ValueChanged<ReverseSqlConfig> onChanged;
  final Future<void> Function(ReverseSqlTableConfig table)? onCopyTableDml;
  final Future<void> Function(ReverseSqlTableConfig table)?
  onCopyTableVerificationSelect;
  final Future<DetectedUpdatedColumnsResult> Function(
    ReverseSqlTableConfig table,
  )?
  onDetectUpdatedColumns;
  final Future<EventoValorEffectiveDateLookupResult> Function(
    ReverseSqlTableConfig table,
  )?
  onLookupEventoValorEffectiveDate;
  final ReverseSqlTableTourKeys? firstTableTourKeys;

  const ReverseSqlVisualForm({
    super.key,
    required this.config,
    this.ambiente = 'Desa',
    this.referenceAmbiente = 'Prod',
    required this.onChanged,
    this.onCopyTableDml,
    this.onCopyTableVerificationSelect,
    this.onDetectUpdatedColumns,
    this.onLookupEventoValorEffectiveDate,
    this.firstTableTourKeys,
  });

  @override
  State<ReverseSqlVisualForm> createState() => ReverseSqlVisualFormState();
}

class ReverseSqlVisualFormState extends State<ReverseSqlVisualForm> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  // Mapa para controlar la expansión individual de cada tabla por su índice.
  // Cuando se pulsa "Expandir todo" o "Colapsar todo", actualiza este mapa.
  final Map<int, bool> _expandedMap = {};

  // Control de la primera tabla durante el recorrido guiado
  bool _tourActiveOnFirstTable = false;
  int _firstTableActiveTab = 0;
  int _firstTableTourPrepareNonce = 0;

  ReverseSqlFirstTableTourSnapshot captureFirstTableTourState() {
    return (
      expanded: _expandedMap[0] ?? false,
      activeTab: _firstTableActiveTab,
      searchQuery: _searchQuery,
    );
  }

  void prepareFirstTableForTour() {
    if (widget.config.tables.isEmpty) return;
    setState(() {
      if (_searchQuery.isNotEmpty) {
        _searchCtrl.clear();
        _searchQuery = '';
      }
      _expandedMap[0] = true;
      _firstTableActiveTab = 0;
      _tourActiveOnFirstTable = true;
      _firstTableTourPrepareNonce++;
    });
  }

  void setFirstTableActiveTab(int tabIndex) {
    if (_firstTableActiveTab == tabIndex) return;
    setState(() {
      _firstTableActiveTab = tabIndex;
    });
  }

  void restoreFirstTableTourState(ReverseSqlFirstTableTourSnapshot snapshot) {
    setState(() {
      _tourActiveOnFirstTable = false;
      _expandedMap[0] = snapshot.expanded;
      _firstTableActiveTab = snapshot.activeTab;
      if (_searchQuery != snapshot.searchQuery) {
        _searchCtrl.text = snapshot.searchQuery;
        _searchQuery = snapshot.searchQuery;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _preloadSchemaMetadata();
  }

  @override
  void didUpdateWidget(ReverseSqlVisualForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ambiente != oldWidget.ambiente) {
      _preloadSchemaMetadata();
    }
  }

  void _preloadSchemaMetadata() {
    if (SchemaService.instance.peekMetadata(ambiente: widget.ambiente) !=
        null) {
      return;
    }
    SchemaService.instance
        .getMetadata(ambiente: widget.ambiente)
        .then((_) {}, onError: (_) {});
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _addTable() {
    final updated = List<ReverseSqlTableConfig>.from(widget.config.tables)
      ..add(
        const ReverseSqlTableConfig(
          dml: ReverseSqlDml.merge,
          name: '',
          pkAdd: true,
        ),
      );
    // La nueva tabla creada la abrimos automáticamente para que el usuario pueda editarla de inmediato
    _expandedMap[updated.length - 1] = true;
    widget.onChanged(widget.config.copyWith(tables: updated));
  }

  void _removeTable(int index) {
    if (index < 0 || index >= widget.config.tables.length) return;
    final updated = List<ReverseSqlTableConfig>.from(widget.config.tables)
      ..removeAt(index);
    _expandedMap.remove(index);
    widget.onChanged(widget.config.copyWith(tables: updated));
  }

  void _duplicateTable(int index) {
    if (index < 0 || index >= widget.config.tables.length) return;
    final item = widget.config.tables[index];
    final copy = item.copyWith(
      name: item.name.isNotEmpty ? '${item.name}_copy' : '',
    );
    final updated = List<ReverseSqlTableConfig>.from(widget.config.tables)
      ..insert(index + 1, copy);
    _expandedMap[index + 1] = false;
    widget.onChanged(widget.config.copyWith(tables: updated));
  }

  void _onReorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= widget.config.tables.length) return;
    final prevExpanded = Map<int, bool>.from(_expandedMap);
    final newConfig = widget.config.reorderTable(oldIndex, newIndex);

    var targetIndex = newIndex;
    if (targetIndex > oldIndex) {
      targetIndex -= 1;
    }

    final newExpanded = <int, bool>{};
    final indices = List.generate(widget.config.tables.length, (i) => i);
    final movedItem = indices.removeAt(oldIndex);
    indices.insert(targetIndex, movedItem);

    for (var i = 0; i < indices.length; i++) {
      final oldIdx = indices[i];
      if (prevExpanded.containsKey(oldIdx)) {
        newExpanded[i] = prevExpanded[oldIdx]!;
      }
    }

    _expandedMap
      ..clear()
      ..addAll(newExpanded);
    widget.onChanged(newConfig);
  }

  void _moveTableUp(int index) {
    if (index <= 0 || index >= widget.config.tables.length) return;
    final expCurrent = _expandedMap[index] ?? false;
    final expAbove = _expandedMap[index - 1] ?? false;
    _expandedMap[index - 1] = expCurrent;
    _expandedMap[index] = expAbove;

    widget.onChanged(widget.config.moveTableUp(index));
  }

  void _moveTableDown(int index) {
    if (index < 0 || index >= widget.config.tables.length - 1) return;
    final expCurrent = _expandedMap[index] ?? false;
    final expBelow = _expandedMap[index + 1] ?? false;
    _expandedMap[index + 1] = expCurrent;
    _expandedMap[index] = expBelow;

    widget.onChanged(widget.config.moveTableDown(index));
  }

  void _updateTable(int index, ReverseSqlTableConfig updatedItem) {
    final oldTable = widget.config.tables[index];
    final updated = List<ReverseSqlTableConfig>.from(widget.config.tables);

    // Si se desactivó split_file (pasó de true a false), mover automáticamente
    // la tabla junto al bloque de tablas sin split_file existente (o al final si no hay)
    final uncheckSplit =
        (oldTable.splitFile == true) && (updatedItem.splitFile != true);
    if (uncheckSplit && widget.config.tables.length > 1) {
      // Buscar la última posición de tabla con splitFile != true diferente a la actual
      var lastNonSplitIndex = -1;
      for (var i = 0; i < widget.config.tables.length; i++) {
        if (i != index && widget.config.tables[i].splitFile != true) {
          lastNonSplitIndex = i;
        }
      }

      int targetIndex;
      if (lastNonSplitIndex != -1) {
        if (lastNonSplitIndex < index) {
          targetIndex = lastNonSplitIndex + 1;
        } else {
          targetIndex = lastNonSplitIndex;
        }
      } else {
        targetIndex = widget.config.tables.length - 1;
      }

      if (targetIndex != index) {
        final prevExpanded = Map<int, bool>.from(_expandedMap);
        final indices = List.generate(widget.config.tables.length, (i) => i);
        final movedItem = indices.removeAt(index);
        indices.insert(targetIndex, movedItem);

        final newExpanded = <int, bool>{};
        for (var i = 0; i < indices.length; i++) {
          final oldIdx = indices[i];
          if (prevExpanded.containsKey(oldIdx)) {
            newExpanded[i] = prevExpanded[oldIdx]!;
          }
        }
        _expandedMap
          ..clear()
          ..addAll(newExpanded);

        updated.removeAt(index);
        updated.insert(targetIndex, updatedItem);
        widget.onChanged(widget.config.copyWith(tables: updated));
        return;
      }
    }

    updated[index] = updatedItem;
    widget.onChanged(widget.config.copyWith(tables: updated));
  }

  void _setAllExpanded(bool expand) {
    setState(() {
      for (var i = 0; i < widget.config.tables.length; i++) {
        _expandedMap[i] = expand;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (widget.config.tables.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.table_chart_outlined,
                size: 56,
                color: cs.outlineVariant,
              ),
              const SizedBox(height: 14),
              const Text(
                'No hay tablas configuradas',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              const Text(
                'Agrega una tabla para configurar el DML, columnas y filtros de extracción.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Agregar Primera Tabla'),
                onPressed: _addTable,
              ),
            ],
          ),
        ),
      );
    }

    // Filtrar índices de tablas según la búsqueda
    final query = _searchQuery.trim().toLowerCase();
    final matchingIndices = <int>[];
    for (var i = 0; i < widget.config.tables.length; i++) {
      final t = widget.config.tables[i];
      if (query.isEmpty ||
          t.name.toLowerCase().contains(query) ||
          t.dml.value.toLowerCase().contains(query) ||
          (t.columns?.toLowerCase().contains(query) ?? false)) {
        matchingIndices.add(i);
      }
    }

    final searchFill = isDark ? const Color(0xFF16181D) : Colors.white;
    final searchBorder = isDark
        ? const Color(0xFF33353F)
        : Colors.grey.shade300;

    return Column(
      children: [
        // Barra superior con contador, buscador y controles globales
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            children: [
              // Buscador de tablas
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: TextField(
                    controller: _searchCtrl,
                    style: const TextStyle(fontSize: 12),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Buscar por tabla o DML...',
                      hintStyle: TextStyle(
                        fontSize: 11.5,
                        color: isDark ? Colors.white54 : Colors.black45,
                      ),
                      prefixIcon: const Icon(Icons.search, size: 16),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      suffixIcon: _searchQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 14),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 28,
                                minHeight: 28,
                              ),
                              tooltip: 'Limpiar búsqueda',
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() {
                                  _searchQuery = '';
                                });
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: searchFill,
                      contentPadding: const EdgeInsets.symmetric(
                        vertical: 6,
                        horizontal: 8,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: searchBorder, width: 0.8),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: searchBorder, width: 0.8),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                        borderSide: BorderSide(color: cs.primary, width: 1.2),
                      ),
                    ),
                    onChanged: (val) {
                      setState(() {
                        _searchQuery = val;
                      });
                    },
                  ),
                ),
              ),
              const SizedBox(width: 8),

              // Botones globales de Expandir todo y Colapsar todo
              Tooltip(
                message: 'Expandir todas las tablas',
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    side: BorderSide(color: searchBorder, width: 0.8),
                  ),
                  icon: const Icon(Icons.unfold_more_rounded, size: 15),
                  label: const Text(
                    'Expandir todo',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: () => _setAllExpanded(true),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Colapsar todas las tablas',
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    side: BorderSide(color: searchBorder, width: 0.8),
                  ),
                  icon: const Icon(Icons.unfold_less_rounded, size: 15),
                  label: const Text(
                    'Colapsar todo',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: () => _setAllExpanded(false),
                ),
              ),
              const SizedBox(width: 6),

              // Botón Agregar Tabla
              FilledButton.tonalIcon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.add, size: 16),
                label: const Text(
                  'Agregar Tabla',
                  style: TextStyle(fontSize: 11.5),
                ),
                onPressed: _addTable,
              ),
            ],
          ),
        ),

        // Subtítulo con contador de tablas
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: Row(
            children: [
              Text(
                query.isEmpty
                    ? 'Tablas configuradas (${widget.config.tables.length})'
                    : 'Mostrando ${matchingIndices.length} de ${widget.config.tables.length} tablas',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 12,
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
            ],
          ),
        ),

        // Lista de tarjetas o estado vacío de búsqueda
        Expanded(
          child: matchingIndices.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          size: 44,
                          color: cs.outlineVariant,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'No se encontraron tablas para "$_searchQuery"',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextButton.icon(
                          icon: const Icon(Icons.clear, size: 14),
                          label: const Text('Limpiar búsqueda'),
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {
                              _searchQuery = '';
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                )
              : ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  itemCount: matchingIndices.length,
                  // ignore: deprecated_member_use
                  onReorder: (oldIdx, newIdx) {
                    if (query.isNotEmpty) {
                      final originalOld = matchingIndices[oldIdx];
                      var effectiveNew = newIdx;
                      if (effectiveNew > oldIdx) effectiveNew -= 1;
                      final originalTarget =
                          effectiveNew < matchingIndices.length
                          ? matchingIndices[effectiveNew]
                          : widget.config.tables.length - 1;
                      _onReorder(
                        originalOld,
                        originalTarget > originalOld
                            ? originalTarget + 1
                            : originalTarget,
                      );
                    } else {
                      _onReorder(oldIdx, newIdx);
                    }
                  },
                  itemBuilder: (context, i) {
                    final originalIdx = matchingIndices[i];
                    final table = widget.config.tables[originalIdx];
                    final isExpanded = _expandedMap[originalIdx] ?? false;
                    final isFirstTable = originalIdx == 0;

                    return Padding(
                      key: ValueKey('table_card_$originalIdx'),
                      padding: const EdgeInsets.only(bottom: 12),
                      child: _TableCard(
                        key: ValueKey('table_card_inner_$originalIdx'),
                        index: originalIdx,
                        dragIndex: i,
                        table: table,
                        isDark: isDark,
                        ambiente: widget.ambiente,
                        initiallyExpanded: isExpanded,
                        onToggleExpanded: (exp) {
                          setState(() {
                            _expandedMap[originalIdx] = exp;
                          });
                        },
                        tourKeys: isFirstTable
                            ? widget.firstTableTourKeys
                            : null,
                        tourMountAllTabs:
                            isFirstTable && _tourActiveOnFirstTable,
                        forcedActiveTabIndex: isFirstTable
                            ? _firstTableActiveTab
                            : null,
                        tourPrepareNonce: isFirstTable
                            ? _firstTableTourPrepareNonce
                            : 0,
                        onActiveTabChanged: isFirstTable
                            ? (tabIdx) {
                                _firstTableActiveTab = tabIdx;
                              }
                            : null,
                        onChanged: (updated) =>
                            _updateTable(originalIdx, updated),
                        onDelete: () => _removeTable(originalIdx),
                        onDuplicate: () => _duplicateTable(originalIdx),
                        onCopyDml: widget.onCopyTableDml != null
                            ? () => widget.onCopyTableDml!(table)
                            : null,
                        onCopyVerificationSelect:
                            widget.onCopyTableVerificationSelect != null
                            ? () => widget.onCopyTableVerificationSelect!(table)
                            : null,
                        referenceAmbiente: widget.referenceAmbiente,
                        onDetectUpdatedColumns:
                            widget.onDetectUpdatedColumns != null
                            ? (targetTable) =>
                                  widget.onDetectUpdatedColumns!(targetTable)
                            : null,
                        onLookupEventoValorEffectiveDate:
                            widget.onLookupEventoValorEffectiveDate != null
                            ? (targetTable) =>
                                  widget.onLookupEventoValorEffectiveDate!(
                                    targetTable,
                                  )
                            : null,
                        onMoveUp: originalIdx > 0
                            ? () => _moveTableUp(originalIdx)
                            : null,
                        onMoveDown:
                            originalIdx < widget.config.tables.length - 1
                            ? () => _moveTableDown(originalIdx)
                            : null,
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _TableCard extends StatefulWidget {
  final int index;
  final int dragIndex;
  final ReverseSqlTableConfig table;
  final bool isDark;
  final String ambiente;
  final String referenceAmbiente;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onToggleExpanded;
  final ValueChanged<ReverseSqlTableConfig> onChanged;
  final VoidCallback onDelete;
  final VoidCallback onDuplicate;
  final Future<void> Function()? onCopyDml;
  final Future<void> Function()? onCopyVerificationSelect;
  final Future<DetectedUpdatedColumnsResult> Function(
    ReverseSqlTableConfig table,
  )?
  onDetectUpdatedColumns;
  final Future<EventoValorEffectiveDateLookupResult> Function(
    ReverseSqlTableConfig table,
  )?
  onLookupEventoValorEffectiveDate;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final ReverseSqlTableTourKeys? tourKeys;
  final bool tourMountAllTabs;
  final int? forcedActiveTabIndex;
  final int tourPrepareNonce;
  final ValueChanged<int>? onActiveTabChanged;

  const _TableCard({
    super.key,
    required this.index,
    this.dragIndex = 0,
    required this.table,
    required this.isDark,
    this.ambiente = 'Desa',
    this.referenceAmbiente = 'Prod',
    this.initiallyExpanded = false,
    this.onToggleExpanded,
    required this.onChanged,
    required this.onDelete,
    required this.onDuplicate,
    this.onCopyDml,
    this.onCopyVerificationSelect,
    this.onDetectUpdatedColumns,
    this.onLookupEventoValorEffectiveDate,
    this.onMoveUp,
    this.onMoveDown,
    this.tourKeys,
    this.tourMountAllTabs = false,
    this.forcedActiveTabIndex,
    this.tourPrepareNonce = 0,
    this.onActiveTabChanged,
  });

  @override
  State<_TableCard> createState() => _TableCardState();
}

class _TableCardState extends State<_TableCard> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _colsCtrl;
  late final TextEditingController _sqlCtrl;
  late final TextEditingController _ignorePkCtrl;
  late final TextEditingController _customPkColsCtrl;
  late final TextEditingController _orderByCtrl;
  late final TextEditingController _limitCtrl;

  late final FocusNode _nameFocusNode;
  late final FocusNode _colsFocusNode;
  late final FocusNode _customPkColsFocusNode;

  late bool _expanded;
  int _activeTabIndex =
      0; // 0: Filtros e IN/NOT IN, 1: Subconsultas y SQL, 2: Orden y Límite

  // Cache reactivo de columnas cargadas para la tabla actual con su tipo de dato
  List<({String name, String dataType})> _tableColumns = [];
  bool _isLoadingColumns = false;
  // Cache reactivo de Primary Keys para el selector de pk_columns cuando pk_add == false
  List<String> _tablePrimaryKeys = [];
  bool _isLoadingPrimaryKeys = false;
  bool _pkLoadAttempted = false;
  String _lastFetchedPkTableName = '';
  bool _isCopyingDml = false;
  bool _isDetectingColumns = false;
  bool _isDetectingAllScopes = false;
  final Set<String> _detectingScopeKeys = <String>{};
  final Map<String, TextEditingController> _scopeColsCtrls = {};
  final Map<String, FocusNode> _scopeColsFocusNodes = {};
  String _lastFetchedTableName = '';

  // Estados de expansión/colapso para secciones internas de los tabs
  bool _filtersExpanded = true;
  bool _insExpanded = true;
  bool _notInsExpanded = true;
  bool _setColumnsExpanded = true;
  bool _existsExpanded = true;
  bool _sqlExpanded = true;

  // Estado específico para tabla EVENTOVALOR (selector UI de columnas y FE_EFECTIVA_EVENTO)
  bool _eventoValorColsExpanded = true;
  bool _isLookingUpFeEfectiva = false;
  EventoValorEffectiveDateLookupResult? _feEfectivaLookupResult;
  late final TextEditingController _feEfectivaCtrl;
  late final FocusNode _feEfectivaFocusNode;

  // Lista mutable de filtros para desacoplar el estado de edición interactivo
  // del Map de la entidad y evitar que borrar la clave destruya la fila.
  late List<_FilterItem> _filterItems;
  int _nextFilterId = 1;

  // Lista mutable de operadores IN (ins)
  late List<_FilterItem> _insItems;
  int _nextInsId = 1;

  // Lista mutable de operadores NOT IN (not_ins)
  late List<_FilterItem> _notInsItems;
  int _nextNotInsId = 1;

  // Lista mutable de columnas con valor fijo (set_columns)
  late List<_FilterItem> _setColumnsItems;
  int _nextSetColumnsId = 1;

  // Lista mutable de condiciones EXISTS
  late List<_FilterItem> _existsItems;
  int _nextExistsId = 1;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
    if (widget.forcedActiveTabIndex != null) {
      _activeTabIndex = widget.forcedActiveTabIndex!;
    }
    _nameCtrl = TextEditingController(text: widget.table.name);
    _colsCtrl = TextEditingController(text: widget.table.columns ?? '');
    _sqlCtrl = TextEditingController(text: widget.table.sql ?? '');
    _ignorePkCtrl = TextEditingController(text: widget.table.ignorePk ?? '');
    _customPkColsCtrl = TextEditingController(
      text: _extractCustomPkColumnsText(widget.table),
    );
    _orderByCtrl = TextEditingController(text: widget.table.orderBy ?? '');
    _limitCtrl = TextEditingController(
      text: widget.table.limit != null ? widget.table.limit.toString() : '',
    );
    _feEfectivaCtrl = TextEditingController(
      text: _extractFeEfectivaDisplayText(
        _findFeEfectivaSetColumnValue(widget.table.setColumns),
      ),
    );

    _nameFocusNode = FocusNode();
    _colsFocusNode = FocusNode();
    _customPkColsFocusNode = FocusNode();
    _feEfectivaFocusNode = FocusNode();

    _filterItems = widget.table.filters.entries.map((e) {
      return _FilterItem(id: _nextFilterId++, key: e.key, value: e.value);
    }).toList();

    _insItems = widget.table.ins.entries.map((e) {
      return _FilterItem(id: _nextInsId++, key: e.key, value: e.value);
    }).toList();

    _notInsItems = widget.table.notIns.entries.map((e) {
      return _FilterItem(id: _nextNotInsId++, key: e.key, value: e.value);
    }).toList();

    _setColumnsItems = widget.table.setColumns.entries.map((e) {
      return _FilterItem(id: _nextSetColumnsId++, key: e.key, value: e.value);
    }).toList();

    var exId = 1;
    _existsItems = widget.table.exists.map((e) {
      return _FilterItem(
        id: _nextExistsId++,
        key: 'EXISTS ${exId++}',
        value: e,
      );
    }).toList();

    _syncScopeControllers(widget.table);
    _loadColumnsForCurrentTable();
    if (widget.table.supportsPkSelection && widget.table.pkAdd == false) {
      _loadPrimaryKeysForCurrentTable();
    }
  }

  /// Sincroniza los TextEditingController y FocusNode de `columnsByScope`
  /// con los alcances activos (y cualquier clave ya presente en `columnsByScope`).
  void _syncScopeControllers(ReverseSqlTableConfig table) {
    final activeScopes = table.resolveColumnScopes();
    final neededKeys = <String>{
      for (final s in activeScopes) s.scopeKey,
      ...table.columnsByScope.keys.map(ReverseSqlTableConfig.normalizeScopeKey),
    };

    // Eliminar controladores que ya no corresponden a ningún alcance
    final staleKeys = _scopeColsCtrls.keys
        .where((k) => !neededKeys.contains(k))
        .toList();
    for (final k in staleKeys) {
      _scopeColsCtrls.remove(k)?.dispose();
      _scopeColsFocusNodes.remove(k)?.dispose();
      _detectingScopeKeys.remove(k);
    }

    // Crear o actualizar controladores para las claves vigentes
    final legacyFallbackCols = table.columnsByScope.isEmpty
        ? (table.columns?.trim() ?? '')
        : '';
    for (final key in neededKeys) {
      final expectedText = table.columnsForScope(key) ?? legacyFallbackCols;
      final existingCtrl = _scopeColsCtrls[key];
      final existingFocus = _scopeColsFocusNodes[key];
      if (existingCtrl == null) {
        _scopeColsCtrls[key] = TextEditingController(text: expectedText);
        _scopeColsFocusNodes[key] = FocusNode();
      } else if (!(existingFocus?.hasFocus ?? false) &&
          existingCtrl.text != expectedText) {
        existingCtrl.text = expectedText;
      }
    }
  }

  ReverseSqlTableConfig _buildUpdatedTableWithScopeColumns(
    ReverseSqlTableConfig baseTable,
    String scopeKey,
    String rawValue,
  ) {
    final nextMap = Map<String, String>.from(baseTable.columnsByScope);
    final normalizedTarget = ReverseSqlTableConfig.normalizeScopeKey(scopeKey);
    // Eliminar posibles duplicados con distinto casing
    nextMap.removeWhere(
      (k, _) => ReverseSqlTableConfig.normalizeScopeKey(k) == normalizedTarget,
    );
    final trimmed = rawValue.trim();
    if (trimmed.isNotEmpty) {
      nextMap[normalizedTarget] = trimmed;
    }
    return baseTable.copyWith(columnsByScope: nextMap);
  }

  void _updateScopeColumns(String scopeKey, String rawValue) {
    final updated = _buildUpdatedTableWithScopeColumns(
      widget.table,
      scopeKey,
      rawValue,
    );
    widget.onChanged(updated);
  }

  Future<ReverseSqlTableConfig?> _detectUpdatedColumnsForScope(
    ReverseSqlColumnScope scope, {
    ReverseSqlTableConfig? targetTable,
    bool silentIfEmpty = false,
  }) async {
    final detector = widget.onDetectUpdatedColumns;
    if (detector == null || _detectingScopeKeys.contains(scope.scopeKey)) {
      return null;
    }

    final baseTable = targetTable ?? widget.table;
    final tableName = baseTable.name.trim();
    final hasCustomSql =
        baseTable.sql != null && baseTable.sql!.trim().isNotEmpty;
    if (tableName.isEmpty && !hasCustomSql) {
      if (!silentIfEmpty) {
        AppToast.warning(
          'Indica el nombre de la tabla antes de detectar columnas.',
        );
      }
      return null;
    }

    setState(() => _detectingScopeKeys.add(scope.scopeKey));
    try {
      final scopedTable = scope.buildScopedTable(baseTable);
      final result = await detector(scopedTable);
      if (!mounted) return null;

      if (_nameCtrl.text.trim().toUpperCase() != tableName.toUpperCase()) {
        return null;
      }

      if (result.updatedColumns.isEmpty) {
        if (!silentIfEmpty) {
          AppToast.info(
            result.infoMessage ??
                'Sin columnas modificadas para [${scope.kind.badge}] ${scope.label} vs ${result.referenceLabel}.',
          );
        }
        return baseTable;
      }

      final ctrl = _scopeColsCtrls[scope.scopeKey];
      final currentText =
          (ctrl?.text ?? baseTable.columnsForScope(scope.scopeKey) ?? '')
              .trim();
      final existingCols = currentText.isEmpty
          ? <String>[]
          : currentText
                .split(',')
                .map((c) => c.trim())
                .where((c) => c.isNotEmpty)
                .toList();
      final seenUpper = existingCols.map((c) => c.toUpperCase()).toSet();
      final mergedCols = <String>[...existingCols];
      var addedCount = 0;

      for (final col in result.updatedColumns) {
        final upper = col.toUpperCase();
        if (seenUpper.add(upper)) {
          mergedCols.add(col.toLowerCase());
          addedCount++;
        }
      }

      final newText = mergedCols.join(', ');
      if (ctrl != null) {
        ctrl.text = newText;
        ctrl.selection = TextSelection.collapsed(offset: newText.length);
      }
      final updatedTable = _buildUpdatedTableWithScopeColumns(
        baseTable,
        scope.scopeKey,
        newText,
      );
      widget.onChanged(updatedTable);

      if (!silentIfEmpty) {
        if (addedCount == 0) {
          AppToast.info(
            'Todas las columnas modificadas para ${scope.label} ya estaban incluidas.',
          );
        } else {
          AppToast.success(
            'Detectadas ${result.updatedColumns.length} columna(s) para [${scope.kind.badge}] ${scope.label}.',
          );
        }
      }
      return updatedTable;
    } catch (e) {
      if (!mounted) return null;
      if (!silentIfEmpty) {
        AppToast.error('Error al detectar columnas para ${scope.label}: $e');
      }
      return null;
    } finally {
      if (mounted) {
        setState(() => _detectingScopeKeys.remove(scope.scopeKey));
      }
    }
  }

  Future<void> _detectAllScopes(
    List<ReverseSqlColumnScope> scopes, {
    ReverseSqlTableConfig? targetTable,
    bool isAuto = false,
  }) async {
    if (_isDetectingAllScopes || scopes.isEmpty) return;
    setState(() => _isDetectingAllScopes = true);
    var detectedScopesCount = 0;
    var workingTable = targetTable ?? widget.table;
    try {
      for (final scope in scopes) {
        if (!mounted) return;
        final before =
            (_scopeColsCtrls[scope.scopeKey]?.text ??
                    workingTable.columnsForScope(scope.scopeKey) ??
                    '')
                .trim();
        final updated = await _detectUpdatedColumnsForScope(
          scope,
          targetTable: workingTable,
          silentIfEmpty: true,
        );
        if (updated != null) {
          workingTable = updated;
        }
        final after =
            (_scopeColsCtrls[scope.scopeKey]?.text ??
                    workingTable.columnsForScope(scope.scopeKey) ??
                    '')
                .trim();
        if (after.isNotEmpty && after != before) {
          detectedScopesCount++;
        }
      }
      if (!mounted) return;
      if (detectedScopesCount > 0) {
        AppToast.success(
          'Columnas detectadas en $detectedScopesCount de ${scopes.length} condición(es).',
        );
      } else if (!isAuto) {
        AppToast.info(
          'No se detectaron nuevas columnas modificadas en las ${scopes.length} condición(es).',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDetectingAllScopes = false);
      }
    }
  }

  void _loadColumnsForCurrentTable({bool force = false}) {
    final rawName = _nameCtrl.text.trim();
    if (rawName.isEmpty) {
      if (_tableColumns.isNotEmpty) {
        setState(() {
          _tableColumns = [];
          _lastFetchedTableName = '';
        });
      }
      return;
    }

    final upper = rawName.toUpperCase();
    if (!force && upper == _lastFetchedTableName && _tableColumns.isNotEmpty) {
      return;
    }

    _lastFetchedTableName = upper;
    _isLoadingColumns = true;

    SchemaService.instance
        .getColumns(upper, ambiente: widget.ambiente)
        .then((cols) {
          if (!mounted) return;
          if (_nameCtrl.text.trim().toUpperCase() == upper) {
            setState(() {
              _tableColumns = cols;
              _isLoadingColumns = false;
            });
          }
        })
        .catchError((_) {
          if (!mounted) return;
          setState(() {
            _isLoadingColumns = false;
          });
        });
  }

  /// Devuelve el texto de columnas adicionales (que NO son PK conocidas de la tabla)
  /// presentes en `table.pkColumns` para mostrarlas en el campo libre CSV.
  String _extractCustomPkColumnsText(ReverseSqlTableConfig table) {
    final pkSetUpper = _tablePrimaryKeys.map((e) => e.toUpperCase()).toSet();
    final custom = table.parsedPkColumns
        .where((c) => !pkSetUpper.contains(c.toUpperCase()))
        .toList();
    return custom.join(', ');
  }

  void _syncCustomPkColsController(ReverseSqlTableConfig table) {
    if (_customPkColsFocusNode.hasFocus) return;
    final expected = _extractCustomPkColumnsText(table);
    if (_customPkColsCtrl.text != expected) {
      _customPkColsCtrl.text = expected;
    }
  }

  /// Combina las PKs marcadas con checkbox y las columnas adicionales del campo libre
  /// en un único string CSV normalizado para `pk_columns`.
  String _buildCombinedPkColumns({
    required Set<String> selectedPksUpper,
    required String customCsv,
  }) {
    final seen = <String>{};
    final ordered = <String>[];
    for (final pk in _tablePrimaryKeys) {
      final upper = pk.toUpperCase();
      if (selectedPksUpper.contains(upper) && seen.add(upper)) {
        ordered.add(pk);
      }
    }
    for (final part in customCsv.split(',')) {
      final clean = part.trim();
      if (clean.isEmpty) continue;
      final upper = clean.toUpperCase();
      if (seen.add(upper)) {
        ordered.add(clean);
      }
    }
    return ordered.join(', ');
  }

  void _togglePkColumn(String pkName, bool selected) {
    final pkSetUpper = _tablePrimaryKeys.map((e) => e.toUpperCase()).toSet();
    final currentSelectedPks = widget.table.parsedPkColumns
        .map((c) => c.toUpperCase())
        .where(pkSetUpper.contains)
        .toSet();
    if (selected) {
      currentSelectedPks.add(pkName.toUpperCase());
    } else {
      currentSelectedPks.remove(pkName.toUpperCase());
    }
    final combined = _buildCombinedPkColumns(
      selectedPksUpper: currentSelectedPks,
      customCsv: _customPkColsCtrl.text,
    );
    widget.onChanged(widget.table.copyWith(pkColumns: combined));
  }

  void _onCustomPkColumnsChanged(String rawVal) {
    final pkSetUpper = _tablePrimaryKeys.map((e) => e.toUpperCase()).toSet();
    final currentSelectedPks = widget.table.parsedPkColumns
        .map((c) => c.toUpperCase())
        .where(pkSetUpper.contains)
        .toSet();
    final combined = _buildCombinedPkColumns(
      selectedPksUpper: currentSelectedPks,
      customCsv: rawVal,
    );
    widget.onChanged(widget.table.copyWith(pkColumns: combined));
  }

  void _loadPrimaryKeysForCurrentTable({bool force = false}) {
    final rawName = _nameCtrl.text.trim();
    if (rawName.isEmpty) {
      if (_tablePrimaryKeys.isNotEmpty ||
          _isLoadingPrimaryKeys ||
          _pkLoadAttempted) {
        setState(() {
          _tablePrimaryKeys = [];
          _isLoadingPrimaryKeys = false;
          _pkLoadAttempted = false;
          _lastFetchedPkTableName = '';
        });
      }
      return;
    }

    final upper = rawName.toUpperCase();
    if (!force && upper == _lastFetchedPkTableName && _pkLoadAttempted) {
      return;
    }

    _lastFetchedPkTableName = upper;

    if (!force) {
      final cached = SchemaService.instance.peekPrimaryKeyColumns(
        upper,
        ambiente: widget.ambiente,
      );
      if (cached != null) {
        setState(() {
          _tablePrimaryKeys = List<String>.from(cached);
          _isLoadingPrimaryKeys = false;
          _pkLoadAttempted = true;
        });
        _syncCustomPkColsController(widget.table);
        return;
      }
    }

    setState(() {
      _isLoadingPrimaryKeys = true;
      _pkLoadAttempted = false;
    });

    SchemaService.instance
        .getPrimaryKeyColumns(
          upper,
          ambiente: widget.ambiente,
          forceRefresh: force,
        )
        .then((pks) {
          if (!mounted) return;
          if (_nameCtrl.text.trim().toUpperCase() != upper) return;
          setState(() {
            _tablePrimaryKeys = List<String>.from(pks);
            _isLoadingPrimaryKeys = false;
            _pkLoadAttempted = true;
          });
          _syncCustomPkColsController(widget.table);
        })
        .catchError((_) {
          if (!mounted) return;
          if (_nameCtrl.text.trim().toUpperCase() != upper) return;
          setState(() {
            _tablePrimaryKeys = [];
            _isLoadingPrimaryKeys = false;
            _pkLoadAttempted = true;
          });
          _syncCustomPkColsController(widget.table);
        });
  }

  bool _hasFilterConditions(ReverseSqlTableConfig table) {
    final hasFilters = table.filters.entries.any(
      (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
    );
    final hasIns = table.ins.entries.any(
      (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
    );
    final hasNotIns = table.notIns.entries.any(
      (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
    );
    final hasBetweens = table.betweens.entries.any(
      (e) => e.key.trim().isNotEmpty && e.value.trim().isNotEmpty,
    );
    final hasExists = table.exists.any((e) => e.trim().isNotEmpty);
    final hasSql = table.sql != null && table.sql!.trim().isNotEmpty;
    return hasFilters ||
        hasIns ||
        hasNotIns ||
        hasBetweens ||
        hasExists ||
        hasSql;
  }

  Future<void> _detectUpdatedColumns({
    required ReverseSqlTableConfig targetTable,
    required bool isAuto,
  }) async {
    final detector = widget.onDetectUpdatedColumns;
    if (detector == null || _isDetectingColumns) return;

    final tableName = targetTable.name.trim();
    final hasCustomSql =
        targetTable.sql != null && targetTable.sql!.trim().isNotEmpty;
    if (tableName.isEmpty && !hasCustomSql) {
      if (!isAuto) {
        AppToast.warning(
          'Indica el nombre de la tabla antes de detectar columnas.',
        );
      }
      return;
    }

    setState(() => _isDetectingColumns = true);
    try {
      final result = await detector(targetTable);
      if (!mounted) return;

      // Si cambió la tabla mientras consultábamos, descartar el resultado
      if (_nameCtrl.text.trim().toUpperCase() != tableName.toUpperCase()) {
        return;
      }

      if (result.updatedColumns.isEmpty) {
        if (!isAuto) {
          AppToast.info(
            result.infoMessage ??
                'No se detectaron columnas modificadas frente a ${result.referenceLabel}.',
          );
        }
        return;
      }

      final currentText = _colsCtrl.text.trim();

      // Combinar columnas existentes con las detectadas sin duplicados
      final existingCols = currentText.isEmpty
          ? <String>[]
          : currentText
                .split(',')
                .map((c) => c.trim())
                .where((c) => c.isNotEmpty)
                .toList();
      final seenUpper = existingCols.map((c) => c.toUpperCase()).toSet();
      final mergedCols = <String>[...existingCols];
      var addedCount = 0;

      for (final col in result.updatedColumns) {
        final upper = col.toUpperCase();
        if (seenUpper.add(upper)) {
          mergedCols.add(col.toLowerCase());
          addedCount++;
        }
      }

      final newText = mergedCols.join(', ');
      _colsCtrl.text = newText;
      _colsCtrl.selection = TextSelection.collapsed(offset: newText.length);
      widget.onChanged(targetTable.copyWith(columns: newText));

      if (isAuto) {
        AppToast.success(
          '${result.updatedColumns.length} columna(s) modificada(s) autocompletadas vs ${result.referenceLabel}.',
        );
      } else if (addedCount == 0) {
        AppToast.info(
          'Todas las columnas modificadas (${result.updatedColumns.length}) ya estaban incluidas.',
        );
      } else {
        AppToast.success(
          'Detectadas ${result.updatedColumns.length} columna(s) modificada(s) vs ${result.referenceLabel}.',
        );
      }
    } catch (e) {
      if (!mounted) return;
      if (!isAuto) {
        AppToast.error('Error al detectar columnas modificadas: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isDetectingColumns = false);
      }
    }
  }

  @override
  void didUpdateWidget(_TableCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.ambiente != oldWidget.ambiente) {
      _loadColumnsForCurrentTable(force: true);
      if (widget.table.supportsPkSelection && widget.table.pkAdd == false) {
        _loadPrimaryKeysForCurrentTable(force: true);
      }
    }
    if (widget.initiallyExpanded != oldWidget.initiallyExpanded) {
      _expanded = widget.initiallyExpanded;
    }
    if (widget.forcedActiveTabIndex != null &&
        widget.forcedActiveTabIndex != oldWidget.forcedActiveTabIndex) {
      _activeTabIndex = widget.forcedActiveTabIndex!;
    }
    if (widget.tourPrepareNonce != oldWidget.tourPrepareNonce) {
      _filtersExpanded = true;
      _insExpanded = true;
      _notInsExpanded = true;
      _setColumnsExpanded = true;
      _existsExpanded = true;
      _sqlExpanded = true;
    }
    if (!_nameFocusNode.hasFocus && widget.table.name != _nameCtrl.text) {
      _nameCtrl.text = widget.table.name;
      _loadColumnsForCurrentTable();
      if (widget.table.supportsPkSelection && widget.table.pkAdd == false) {
        _loadPrimaryKeysForCurrentTable();
      }
    }
    if (widget.table.supportsPkSelection &&
        widget.table.pkAdd == false &&
        (oldWidget.table.pkAdd != false ||
            !oldWidget.table.supportsPkSelection)) {
      _loadPrimaryKeysForCurrentTable();
    }
    _syncCustomPkColsController(widget.table);
    if ((widget.table.columns ?? '') != _colsCtrl.text) {
      _colsCtrl.text = widget.table.columns ?? '';
    }
    if ((widget.table.sql ?? '') != _sqlCtrl.text) {
      _sqlCtrl.text = widget.table.sql ?? '';
    }
    if ((widget.table.ignorePk ?? '') != _ignorePkCtrl.text) {
      _ignorePkCtrl.text = widget.table.ignorePk ?? '';
    }
    if ((widget.table.orderBy ?? '') != _orderByCtrl.text) {
      _orderByCtrl.text = widget.table.orderBy ?? '';
    }
    final currentLimitText = widget.table.limit != null
        ? widget.table.limit.toString()
        : '';
    if (currentLimitText != _limitCtrl.text) {
      _limitCtrl.text = currentLimitText;
    }

    // Si los filtros cambiaron externamente (por ej. carga de archivo YAML o reseteo),
    // resincronizar si la cantidad o contenido de claves es distinta.
    final currentFiltersMap = _buildFiltersMap(filterEmptyKeys: false);
    if (!_mapsEqual(currentFiltersMap, widget.table.filters)) {
      _filterItems = widget.table.filters.entries.map((e) {
        return _FilterItem(id: _nextFilterId++, key: e.key, value: e.value);
      }).toList();
    }

    final currentInsMap = _buildInsMap(filterEmptyKeys: false);
    if (!_mapsEqual(currentInsMap, widget.table.ins)) {
      _insItems = widget.table.ins.entries.map((e) {
        return _FilterItem(id: _nextInsId++, key: e.key, value: e.value);
      }).toList();
    }

    final currentNotInsMap = _buildNotInsMap(filterEmptyKeys: false);
    if (!_mapsEqual(currentNotInsMap, widget.table.notIns)) {
      _notInsItems = widget.table.notIns.entries.map((e) {
        return _FilterItem(id: _nextNotInsId++, key: e.key, value: e.value);
      }).toList();
    }

    final currentSetColumnsMap = _buildSetColumnsMap(filterEmptyKeys: false);
    if (!_mapsEqual(currentSetColumnsMap, widget.table.setColumns)) {
      _setColumnsItems = widget.table.setColumns.entries.map((e) {
        return _FilterItem(id: _nextSetColumnsId++, key: e.key, value: e.value);
      }).toList();
    }
    final incomingFeEfectiva = _extractFeEfectivaDisplayText(
      _findFeEfectivaSetColumnValue(widget.table.setColumns),
    );
    if (!_feEfectivaFocusNode.hasFocus &&
        _feEfectivaCtrl.text != incomingFeEfectiva) {
      _feEfectivaCtrl.text = incomingFeEfectiva;
    }

    final currentExistsList = _buildExistsList(filterEmpty: false);
    if (!_listsEqual(currentExistsList, widget.table.exists)) {
      var exId = 1;
      _existsItems = widget.table.exists.map((e) {
        return _FilterItem(
          id: _nextExistsId++,
          key: 'EXISTS ${exId++}',
          value: e,
        );
      }).toList();
    }

    _syncScopeControllers(widget.table);
  }

  bool _listsEqual(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _mapsEqual(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  Map<String, String> _buildFiltersMap({bool filterEmptyKeys = true}) {
    final map = <String, String>{};
    for (final item in _filterItems) {
      final k = item.key.trim();
      if (!filterEmptyKeys || k.isNotEmpty) {
        map[k] = item.value;
      }
    }
    return map;
  }

  Map<String, String> _buildInsMap({bool filterEmptyKeys = true}) {
    final map = <String, String>{};
    for (final item in _insItems) {
      final k = item.key.trim();
      if (!filterEmptyKeys || k.isNotEmpty) {
        map[k] = item.value;
      }
    }
    return map;
  }

  Map<String, String> _buildNotInsMap({bool filterEmptyKeys = true}) {
    final map = <String, String>{};
    for (final item in _notInsItems) {
      final k = item.key.trim();
      if (!filterEmptyKeys || k.isNotEmpty) {
        map[k] = item.value;
      }
    }
    return map;
  }

  Map<String, String> _buildSetColumnsMap({bool filterEmptyKeys = true}) {
    final map = <String, String>{};
    for (final item in _setColumnsItems) {
      final k = item.key.trim();
      if (!filterEmptyKeys || k.isNotEmpty) {
        map[k] = item.value;
      }
    }
    return map;
  }

  List<String> _buildExistsList({bool filterEmpty = true}) {
    final list = <String>[];
    for (final item in _existsItems) {
      final v = item.value.trim();
      if (!filterEmpty || v.isNotEmpty) {
        list.add(item.value);
      }
    }
    return list;
  }

  Map<String, String> _pruneOrphanScopeColumns(
    ReverseSqlTableConfig candidate,
  ) {
    if (candidate.columnsByScope.isEmpty) return candidate.columnsByScope;
    final activeKeys = candidate
        .resolveColumnScopes()
        .map((s) => s.scopeKey)
        .toSet();
    final next = <String, String>{};
    candidate.columnsByScope.forEach((k, v) {
      final norm = ReverseSqlTableConfig.normalizeScopeKey(k);
      if (activeKeys.contains(norm) && v.trim().isNotEmpty) {
        next[norm] = v;
      }
    });
    return next;
  }

  void _notifyFiltersChanged() {
    final next = widget.table.copyWith(
      filters: _buildFiltersMap(filterEmptyKeys: false),
    );
    widget.onChanged(
      next.copyWith(columnsByScope: _pruneOrphanScopeColumns(next)),
    );
  }

  void _notifyInsChanged() {
    final next = widget.table.copyWith(
      ins: _buildInsMap(filterEmptyKeys: false),
    );
    widget.onChanged(
      next.copyWith(columnsByScope: _pruneOrphanScopeColumns(next)),
    );
  }

  void _notifyNotInsChanged() {
    final next = widget.table.copyWith(
      notIns: _buildNotInsMap(filterEmptyKeys: false),
    );
    widget.onChanged(
      next.copyWith(columnsByScope: _pruneOrphanScopeColumns(next)),
    );
  }

  void _notifySetColumnsChanged() {
    widget.onChanged(
      widget.table.copyWith(
        setColumns: _buildSetColumnsMap(filterEmptyKeys: false),
      ),
    );
  }

  void _notifyExistsChanged() {
    final next = widget.table.copyWith(
      exists: _buildExistsList(filterEmpty: false),
    );
    widget.onChanged(
      next.copyWith(columnsByScope: _pruneOrphanScopeColumns(next)),
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _colsCtrl.dispose();
    _sqlCtrl.dispose();
    _ignorePkCtrl.dispose();
    _feEfectivaCtrl.dispose();
    _feEfectivaFocusNode.dispose();
    _customPkColsCtrl.dispose();
    _orderByCtrl.dispose();
    _limitCtrl.dispose();
    _nameFocusNode.dispose();
    _colsFocusNode.dispose();
    _customPkColsFocusNode.dispose();
    for (final ctrl in _scopeColsCtrls.values) {
      ctrl.dispose();
    }
    for (final fn in _scopeColsFocusNodes.values) {
      fn.dispose();
    }
    super.dispose();
  }

  Widget _buildSubTabButton({
    required int index,
    required IconData icon,
    required String label,
    required int count,
    required Color color,
  }) {
    final isSelected = _activeTabIndex == index;
    final activeBg = widget.isDark ? const Color(0xFF262831) : Colors.white;
    final inactiveText = widget.isDark ? Colors.white60 : Colors.black54;

    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () {
          setState(() {
            _activeTabIndex = index;
          });
          widget.onActiveTabChanged?.call(index);
        },
        child: Container(
          height: 30,
          decoration: BoxDecoration(
            color: isSelected ? activeBg : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            boxShadow: isSelected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 3,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14, color: isSelected ? color : inactiveText),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected
                        ? (widget.isDark ? Colors.white : Colors.black87)
                        : inactiveText,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 5),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? color.withValues(alpha: 0.2)
                        : (widget.isDark
                              ? Colors.white.withValues(alpha: 0.1)
                              : Colors.black.withValues(alpha: 0.06)),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: isSelected ? color : inactiveText,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Color _dmlColor(ReverseSqlDml dml) {
    switch (dml) {
      case ReverseSqlDml.merge:
        return Colors.blue.shade600;
      case ReverseSqlDml.insert:
        return Colors.green.shade600;
      case ReverseSqlDml.update:
        return Colors.orange.shade700;
      case ReverseSqlDml.delete:
        return Colors.red.shade600;
    }
  }

  void _addFilterRow() {
    setState(() {
      _filtersExpanded = true;
      _filterItems.add(
        _FilterItem(
          id: _nextFilterId++,
          key: 'campo_${_filterItems.length + 1}',
          value: "= 'VALOR'",
        ),
      );
    });
    _notifyFiltersChanged();
  }

  void _removeFilter(int id) {
    setState(() {
      _filterItems.removeWhere((item) => item.id == id);
    });
    _notifyFiltersChanged();
  }

  void _updateFilter(int id, String newKey, String newValue) {
    final idx = _filterItems.indexWhere((item) => item.id == id);
    if (idx != -1) {
      _filterItems[idx].key = newKey;
      _filterItems[idx].value = newValue;
      _notifyFiltersChanged();
    }
  }

  void _addInsRow() {
    setState(() {
      _insExpanded = true;
      _insItems.add(
        _FilterItem(
          id: _nextInsId++,
          key: 'campo_${_insItems.length + 1}',
          value: '1, 2, 3, 4',
        ),
      );
    });
    _notifyInsChanged();
  }

  void _removeIns(int id) {
    setState(() {
      _insItems.removeWhere((item) => item.id == id);
    });
    _notifyInsChanged();
  }

  void _updateIns(int id, String newKey, String newValue) {
    final idx = _insItems.indexWhere((item) => item.id == id);
    if (idx != -1) {
      _insItems[idx].key = newKey;
      _insItems[idx].value = newValue;
      _notifyInsChanged();
    }
  }

  void _addNotInsRow() {
    setState(() {
      _notInsExpanded = true;
      _notInsItems.add(
        _FilterItem(
          id: _nextNotInsId++,
          key: 'campo_${_notInsItems.length + 1}',
          value: '1, 2, 3, 4',
        ),
      );
    });
    _notifyNotInsChanged();
  }

  void _removeNotIns(int id) {
    setState(() {
      _notInsItems.removeWhere((item) => item.id == id);
    });
    _notifyNotInsChanged();
  }

  void _updateNotIns(int id, String newKey, String newValue) {
    final idx = _notInsItems.indexWhere((item) => item.id == id);
    if (idx != -1) {
      _notInsItems[idx].key = newKey;
      _notInsItems[idx].value = newValue;
      _notifyNotInsChanged();
    }
  }

  void _addSetColumnRow() {
    setState(() {
      _setColumnsExpanded = true;
      _setColumnsItems.add(
        _FilterItem(
          id: _nextSetColumnsId++,
          key: 'columna_${_setColumnsItems.length + 1}',
          value: "'VALOR'",
        ),
      );
    });
    _notifySetColumnsChanged();
  }

  void _removeSetColumn(int id) {
    setState(() {
      _setColumnsItems.removeWhere((item) => item.id == id);
    });
    _notifySetColumnsChanged();
  }

  void _updateSetColumn(int id, String newKey, String newValue) {
    final idx = _setColumnsItems.indexWhere((item) => item.id == id);
    if (idx != -1) {
      _setColumnsItems[idx].key = newKey;
      _setColumnsItems[idx].value = newValue;
      _notifySetColumnsChanged();
    }
  }

  void _addExistsRow() {
    setState(() {
      _existsExpanded = true;
      _existsItems.add(
        _FilterItem(
          id: _nextExistsId++,
          key: 'EXISTS ${_existsItems.length + 1}',
          value:
              'SELECT 1 FROM otra_tabla WHERE campo = ${widget.table.name.isEmpty ? 'tabla' : widget.table.name}.campo',
        ),
      );
    });
    _notifyExistsChanged();
  }

  void _removeExists(int id) {
    setState(() {
      _existsItems.removeWhere((item) => item.id == id);
    });
    _notifyExistsChanged();
  }

  void _updateExists(int id, String newValue) {
    final idx = _existsItems.indexWhere((item) => item.id == id);
    if (idx != -1) {
      _existsItems[idx].value = newValue;
      _notifyExistsChanged();
    }
  }

  Widget _maybeTour(
    GlobalKey? key,
    TourStepContent step,
    Widget child, {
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

  @override
  Widget build(BuildContext context) {
    final dmlColor = _dmlColor(widget.table.dml);
    final tk = widget.tourKeys;

    final cardBg = widget.isDark
        ? const Color(0xFF22242B)
        : const Color(0xFFFAFAFC);
    final borderColor = widget.isDark
        ? const Color(0xFF33353F)
        : Colors.grey.shade300;
    final inputFill = widget.isDark ? const Color(0xFF16181D) : Colors.white;

    OutlineInputBorder makeInputBorder({Color? color, double width = 1.0}) {
      return OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: color ?? borderColor, width: width),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Cabecera de la tarjeta
          _maybeTour(
            tk?.header,
            TourCatalog.reverseSqlTableHeader,
            targetPadding: EdgeInsets.zero,
            InkWell(
              borderRadius: BorderRadius.vertical(
                top: const Radius.circular(10),
                bottom: Radius.circular(_expanded ? 0 : 10),
              ),
              onTap: () {
                final next = !_expanded;
                setState(() => _expanded = next);
                widget.onToggleExpanded?.call(next);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    // Agarrador para Reorderable Drag & Drop
                    ReorderableDragStartListener(
                      index: widget.dragIndex,
                      child: Tooltip(
                        message:
                            'Arrastrar para reordenar posición de ejecución',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Icon(
                              Icons.drag_indicator_rounded,
                              size: 18,
                              color: widget.isDark
                                  ? Colors.white38
                                  : Colors.black38,
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Badge de posición / orden de ejecución (#1, #2, ...)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                        color: widget.isDark
                            ? const Color(0xFF16181D)
                            : Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: widget.isDark
                              ? const Color(0xFF33353F)
                              : Colors.grey.shade300,
                        ),
                      ),
                      child: Text(
                        '#${widget.index + 1}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: widget.isDark
                              ? Colors.white70
                              : Colors.grey.shade700,
                        ),
                      ),
                    ),

                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: dmlColor.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(
                          color: dmlColor.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        widget.table.dml.value.toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: dmlColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),

                    // Badge distintivo: Archivo Individual (split_file) vs Agrupada / En lote
                    if (widget.table.splitFile == true)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: Colors.amber.shade700.withValues(alpha: 0.5),
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.call_split_rounded,
                              size: 11,
                              color: Colors.amber.shade800,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Individual (split_file)',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Colors.amber.shade800,
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        margin: const EdgeInsets.only(right: 8),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(
                            color: Colors.blue.shade600.withValues(alpha: 0.45),
                            width: 0.8,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.layers_rounded,
                              size: 11,
                              color: Colors.blue.shade600,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Agrupada / Lote',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: Colors.blue.shade600,
                              ),
                            ),
                          ],
                        ),
                      ),

                    const SizedBox(width: 2),
                    Expanded(
                      child: Text(
                        widget.table.name.isNotEmpty
                            ? widget.table.name
                            : '(Nombre de tabla pendiente)',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13,
                          fontStyle: widget.table.name.isEmpty
                              ? FontStyle.italic
                              : FontStyle.normal,
                          color: widget.table.name.isEmpty ? Colors.grey : null,
                        ),
                      ),
                    ),

                    // Botón para copiar SELECT de verificación de esta tabla
                    if (widget.onCopyVerificationSelect != null)
                      IconButton(
                        tooltip:
                            widget.table.name.trim().isEmpty &&
                                (widget.table.sql?.trim().isEmpty ?? true)
                            ? 'Indica el nombre de la tabla para copiar su SELECT de verificación'
                            : 'Copiar SELECT de verificación de ${widget.table.name.trim().isNotEmpty ? widget.table.name.trim().toUpperCase() : 'SQL'}',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.fact_check_outlined,
                          size: 16,
                          color: Colors.blueAccent,
                        ),
                        onPressed:
                            (widget.table.name.trim().isEmpty &&
                                (widget.table.sql?.trim().isEmpty ?? true))
                            ? null
                            : () => widget.onCopyVerificationSelect!(),
                      ),

                    // Botón para generar y copiar el DML real de esta tabla
                    if (widget.onCopyDml != null)
                      IconButton(
                        tooltip: widget.table.name.trim().isEmpty
                            ? 'Indica el nombre de la tabla para copiar su DML'
                            : 'Copiar DML de ${widget.table.name.trim().toUpperCase()} (${widget.ambiente})',
                        visualDensity: VisualDensity.compact,
                        icon: _isCopyingDml
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(
                                Icons.data_object_rounded,
                                size: 16,
                                color: Color(0xFF0F766E),
                              ),
                        onPressed:
                            (_isCopyingDml || widget.table.name.trim().isEmpty)
                            ? null
                            : () async {
                                setState(() => _isCopyingDml = true);
                                try {
                                  await widget.onCopyDml!();
                                } finally {
                                  if (mounted) {
                                    setState(() => _isCopyingDml = false);
                                  }
                                }
                              },
                      ),

                    // Botones de Mover Arriba / Abajo
                    IconButton(
                      tooltip: widget.onMoveUp != null
                          ? 'Mover hacia arriba (ejecutar antes)'
                          : 'Ya está en la primera posición',
                      icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onMoveUp,
                    ),
                    IconButton(
                      tooltip: widget.onMoveDown != null
                          ? 'Mover hacia abajo (ejecutar después)'
                          : 'Ya está en la última posición',
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onMoveDown,
                    ),

                    IconButton(
                      tooltip: 'Duplicar configuración',
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      onPressed: widget.onDuplicate,
                    ),
                    IconButton(
                      tooltip: 'Eliminar tabla',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        size: 16,
                        color: Colors.redAccent,
                      ),
                      onPressed: widget.onDelete,
                    ),
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: Colors.grey,
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (_expanded) ...[
            Divider(height: 1, color: borderColor),
            Padding(
              padding: const EdgeInsets.all(14.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // DML y Nombre de Tabla
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      // Selector de Operación DML
                      _maybeTour(
                        tk?.dml,
                        TourCatalog.reverseSqlTableDml,
                        SizedBox(
                          width: 160,
                          height: 34,
                          child: MenuAnchor(
                            alignmentOffset: const Offset(0, 4),
                            menuChildren: ReverseSqlDml.values.map((d) {
                              final isSelected = d == widget.table.dml;
                              final color = _dmlColor(d);
                              return MenuItemButton(
                                onPressed: () {
                                  final updatedTable = widget.table.copyWith(
                                    dml: d,
                                  );
                                  widget.onChanged(updatedTable);
                                  final hasTableOrSql =
                                      updatedTable.name.trim().isNotEmpty ||
                                      (updatedTable.sql != null &&
                                          updatedTable.sql!.trim().isNotEmpty);
                                  final shouldAutoDetect =
                                      (d == ReverseSqlDml.merge ||
                                          d == ReverseSqlDml.update) &&
                                      d != widget.table.dml &&
                                      hasTableOrSql &&
                                      _hasFilterConditions(updatedTable);
                                  if (shouldAutoDetect) {
                                    final scopes = updatedTable
                                        .resolveColumnScopes();
                                    if (scopes.isNotEmpty) {
                                      _detectAllScopes(
                                        scopes,
                                        targetTable: updatedTable,
                                        isAuto: true,
                                      );
                                    } else {
                                      _detectUpdatedColumns(
                                        targetTable: updatedTable,
                                        isAuto: true,
                                      );
                                    }
                                  }
                                },
                                leadingIcon: Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: color,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                trailingIcon: isSelected
                                    ? const Icon(Icons.check, size: 16)
                                    : null,
                                child: Text(
                                  d.value.toUpperCase(),
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: color,
                                  ),
                                ),
                              );
                            }).toList(),
                            builder: (context, controller, child) {
                              return InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: () {
                                  if (controller.isOpen) {
                                    controller.close();
                                  } else {
                                    controller.open();
                                  }
                                },
                                child: InputDecorator(
                                  decoration: InputDecoration(
                                    isDense: true,
                                    labelText: 'Operación DML',
                                    labelStyle: const TextStyle(fontSize: 11),
                                    floatingLabelBehavior:
                                        FloatingLabelBehavior.always,
                                    prefixIcon: Icon(
                                      Icons.sync_alt_rounded,
                                      size: 15,
                                      color: dmlColor,
                                    ),
                                    prefixIconConstraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 34,
                                    ),
                                    suffixIcon: Icon(
                                      controller.isOpen
                                          ? Icons.arrow_drop_up_rounded
                                          : Icons.arrow_drop_down_rounded,
                                      size: 20,
                                      color: dmlColor,
                                    ),
                                    suffixIconConstraints: const BoxConstraints(
                                      minWidth: 24,
                                      minHeight: 34,
                                    ),
                                    filled: true,
                                    fillColor: inputFill,
                                    contentPadding: const EdgeInsets.fromLTRB(
                                      0,
                                      7,
                                      6,
                                      7,
                                    ),
                                    border: makeInputBorder(),
                                    enabledBorder: makeInputBorder(),
                                    focusedBorder: makeInputBorder(
                                      color: dmlColor,
                                      width: 1.2,
                                    ),
                                  ),
                                  child: Text(
                                    widget.table.dml.value.toUpperCase(),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: dmlColor,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      // Nombre de la tabla con Autocompletado desde el Esquema
                      Expanded(
                        child: _maybeTour(
                          tk?.tableName,
                          TourCatalog.reverseSqlTableName,
                          SizedBox(
                            height: 34,
                            child: RawAutocomplete<String>(
                              textEditingController: _nameCtrl,
                              focusNode: _nameFocusNode,
                              optionsBuilder:
                                  (TextEditingValue textEditingValue) async {
                                    var metadata = SchemaService.instance
                                        .peekMetadata(
                                          ambiente: widget.ambiente,
                                        );
                                    if (metadata == null) {
                                      try {
                                        metadata = await SchemaService.instance
                                            .getMetadata(
                                              ambiente: widget.ambiente,
                                            );
                                      } catch (_) {
                                        return const Iterable<String>.empty();
                                      }
                                    }
                                    final tables = metadata.tables;
                                    if (tables.isEmpty) {
                                      return const Iterable<String>.empty();
                                    }
                                    final query = textEditingValue.text
                                        .trim()
                                        .toUpperCase();
                                    if (query.isEmpty) {
                                      return tables.take(30);
                                    }
                                    final matches = tables
                                        .where(
                                          (t) =>
                                              t.toUpperCase().contains(query),
                                        )
                                        .toList();
                                    int rank(String upper) {
                                      if (upper == query) return 0;
                                      if (upper.startsWith(query)) return 1;
                                      if (upper.contains('_$query')) return 2;
                                      return 3;
                                    }

                                    matches.sort((a, b) {
                                      final ua = a.toUpperCase();
                                      final ub = b.toUpperCase();
                                      final ra = rank(ua);
                                      final rb = rank(ub);
                                      if (ra != rb) return ra.compareTo(rb);
                                      final lenCmp = ua.length.compareTo(
                                        ub.length,
                                      );
                                      if (lenCmp != 0) return lenCmp;
                                      return ua.compareTo(ub);
                                    });
                                    return matches.take(30);
                                  },
                              onSelected: (selection) {
                                _nameCtrl.text = selection;
                                widget.onChanged(
                                  widget.table.copyWith(name: selection),
                                );
                                _loadColumnsForCurrentTable();
                                if (widget.table.supportsPkSelection &&
                                    widget.table.pkAdd == false) {
                                  _loadPrimaryKeysForCurrentTable();
                                }
                              },
                              optionsViewBuilder: (context, onSelected, options) {
                                return Align(
                                  alignment: Alignment.topLeft,
                                  child: Material(
                                    elevation: 6,
                                    borderRadius: BorderRadius.circular(8),
                                    color: widget.isDark
                                        ? const Color(0xFF25262E)
                                        : Colors.white,
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxHeight: 220,
                                        maxWidth: 340,
                                      ),
                                      child: ListView.separated(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 4,
                                        ),
                                        shrinkWrap: true,
                                        itemCount: options.length,
                                        separatorBuilder: (_, _) => Divider(
                                          height: 1,
                                          color: widget.isDark
                                              ? Colors.white10
                                              : Colors.black12,
                                        ),
                                        itemBuilder: (context, index) {
                                          final opt = options.elementAt(index);
                                          return _AutocompleteOptionTile(
                                            index: index,
                                            isDark: widget.isDark,
                                            highlightColor: Colors.blueAccent,
                                            onTap: () => onSelected(opt),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 7,
                                            ),
                                            child: Row(
                                              children: [
                                                const Icon(
                                                  Icons.table_chart_outlined,
                                                  size: 14,
                                                  color: Colors.blueAccent,
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: Text(
                                                    opt,
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontFamily:
                                                          'Consolas, monospace',
                                                    ),
                                                  ),
                                                ),
                                                Container(
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                        horizontal: 5,
                                                        vertical: 1,
                                                      ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.blueAccent
                                                        .withValues(
                                                          alpha: widget.isDark
                                                              ? 0.2
                                                              : 0.1,
                                                        ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          4,
                                                        ),
                                                  ),
                                                  child: const Text(
                                                    'TABLE',
                                                    style: TextStyle(
                                                      fontSize: 9.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      color: Colors.blueAccent,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                );
                              },
                              fieldViewBuilder:
                                  (
                                    context,
                                    controller,
                                    focusNode,
                                    onFieldSubmitted,
                                  ) {
                                    return TextField(
                                      controller: controller,
                                      focusNode: focusNode,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        fontFamily: 'Consolas, monospace',
                                      ),
                                      decoration: InputDecoration(
                                        isDense: true,
                                        labelText: 'Nombre de Tabla (name) *',
                                        labelStyle: const TextStyle(
                                          fontSize: 11,
                                        ),
                                        floatingLabelBehavior:
                                            FloatingLabelBehavior.always,
                                        hintText:
                                            'Ej. productobiendato, cotizacion',
                                        hintStyle: TextStyle(
                                          fontSize: 11,
                                          color: widget.isDark
                                              ? Colors.white38
                                              : Colors.black38,
                                        ),
                                        prefixIcon: const Icon(
                                          Icons.table_chart_outlined,
                                          size: 15,
                                          color: Colors.blueAccent,
                                        ),
                                        prefixIconConstraints:
                                            const BoxConstraints(
                                              minWidth: 32,
                                              minHeight: 34,
                                            ),
                                        suffixIcon: _isLoadingColumns
                                            ? const Padding(
                                                padding: EdgeInsets.all(8.0),
                                                child: SizedBox(
                                                  width: 14,
                                                  height: 14,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                      ),
                                                ),
                                              )
                                            : null,
                                        filled: true,
                                        fillColor: inputFill,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 8,
                                            ),
                                        border: makeInputBorder(),
                                        enabledBorder: makeInputBorder(),
                                        focusedBorder: makeInputBorder(
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                          width: 1.2,
                                        ),
                                      ),
                                      onSubmitted: (_) => onFieldSubmitted(),
                                      onChanged: (val) {
                                        widget.onChanged(
                                          widget.table.copyWith(
                                            name: val.trim(),
                                          ),
                                        );
                                        _loadColumnsForCurrentTable();
                                        if (widget.table.supportsPkSelection &&
                                            widget.table.pkAdd == false) {
                                          _loadPrimaryKeysForCurrentTable();
                                        }
                                      },
                                    );
                                  },
                            ),
                          ),
                        ),
                      ),
                      // Checkbox pk_add compacto al lado (solo para MERGE, UPDATE y DELETE)
                      if (widget.table.supportsPkSelection) ...[
                        const SizedBox(width: 8),
                        _maybeTour(
                          tk?.pkAdd,
                          TourCatalog.reverseSqlTablePkAdd,
                          Tooltip(
                            message:
                                'Completar Primary Key automáticamente. Si se desmarca, permite seleccionar Primary Keys específicas o columnas personalizadas.',
                            child: InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                final nextPkAdd = !(widget.table.pkAdd ?? true);
                                widget.onChanged(
                                  widget.table.copyWith(pkAdd: nextPkAdd),
                                );
                                if (!nextPkAdd) {
                                  _loadPrimaryKeysForCurrentTable();
                                }
                              },
                              child: Container(
                                height: 34,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: (widget.table.pkAdd ?? true)
                                      ? Theme.of(context).colorScheme.primary
                                            .withValues(alpha: 0.1)
                                      : inputFill,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: (widget.table.pkAdd ?? true)
                                        ? Theme.of(context).colorScheme.primary
                                              .withValues(alpha: 0.4)
                                        : borderColor,
                                    width: 0.8,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: Checkbox(
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        visualDensity: VisualDensity.compact,
                                        value: widget.table.pkAdd ?? true,
                                        onChanged: (val) {
                                          final nextPkAdd = val ?? false;
                                          widget.onChanged(
                                            widget.table.copyWith(
                                              pkAdd: nextPkAdd,
                                            ),
                                          );
                                          if (!nextPkAdd) {
                                            _loadPrimaryKeysForCurrentTable();
                                          }
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    const Text(
                                      'pk_add',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        fontFamily: 'Consolas, monospace',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      // Checkbox split_file compacto al lado (para separar tabla en script P2, P3...)
                      const SizedBox(width: 8),
                      _maybeTour(
                        tk?.splitFile,
                        TourCatalog.reverseSqlTableSplitFile,
                        Tooltip(
                          message: (widget.table.splitFile ?? false)
                              ? 'Genera esta tabla en un archivo SQL individual respetando estrictamente esta posición'
                              : 'Esta tabla se agrupará en un archivo conjunto con las tablas contiguas sin split',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: () => widget.onChanged(
                              widget.table.copyWith(
                                splitFile: !(widget.table.splitFile ?? false),
                              ),
                            ),
                            child: Container(
                              height: 34,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: (widget.table.splitFile ?? false)
                                    ? Colors.amber.withValues(alpha: 0.15)
                                    : Colors.blue.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: (widget.table.splitFile ?? false)
                                      ? Colors.amber.shade700
                                      : Colors.blue.shade400.withValues(
                                          alpha: 0.5,
                                        ),
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: Checkbox(
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                      activeColor: Colors.amber.shade800,
                                      value: widget.table.splitFile ?? false,
                                      onChanged: (val) => widget.onChanged(
                                        widget.table.copyWith(splitFile: val),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    (widget.table.splitFile ?? false)
                                        ? 'split_file (Archivo individual)'
                                        : 'Agrupada (Archivo conjunto)',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      fontFamily: 'Consolas, monospace',
                                      color: (widget.table.splitFile ?? false)
                                          ? Colors.amber.shade800
                                          : Colors.blue.shade700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // Selector de Primary Keys y columnas de búsqueda (solo si MERGE/UPDATE/DELETE y pk_add == false)
                  if (widget.table.supportsPkSelection &&
                      widget.table.pkAdd == false)
                    _buildPkColumnsSelectorPanel(
                      context: context,
                      inputFill: inputFill,
                      borderColor: borderColor,
                      makeInputBorder: makeInputBorder,
                    ),

                  // Panel especializado para tabla EVENTOVALOR (detección automática)
                  if (_isEventoValorTable)
                    _buildEventoValorAssistantSection(
                      context: context,
                      inputFill: inputFill,
                      borderColor: borderColor,
                      makeInputBorder: makeInputBorder,
                    ),

                  // Nota informativa según DML
                  if (widget.table.dml == ReverseSqlDml.delete)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.red.withValues(alpha: 0.25),
                        ),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 15,
                            color: Colors.redAccent,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Operación DELETE: los filtros definen las condiciones WHERE para la eliminación. Las columnas y llaves primarias no aplican.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.redAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (widget.table.dml == ReverseSqlDml.merge)
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.blue.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.blue.withValues(alpha: 0.2),
                        ),
                      ),
                      child: const Row(
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 15,
                            color: Colors.blueAccent,
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'En MERGE, puedes especificar las columnas a actualizar si el registro ya existe en destino.',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.blueAccent,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),

                  // Barra de sub-pestañas internas compactas
                  Container(
                    margin: const EdgeInsets.only(top: 2, bottom: 12),
                    decoration: BoxDecoration(
                      color: widget.isDark
                          ? const Color(0xFF16181D)
                          : Colors.grey.shade200,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    padding: const EdgeInsets.all(3),
                    child: Row(
                      children: [
                        _buildSubTabButton(
                          index: 0,
                          icon: Icons.filter_alt_rounded,
                          label: 'Filtros & Valores',
                          count:
                              _filterItems.length +
                              _insItems.length +
                              _notInsItems.length +
                              _setColumnsItems.length,
                          color: Colors.blueAccent,
                        ),
                        const SizedBox(width: 4),
                        _buildSubTabButton(
                          index: 1,
                          icon: Icons.code_rounded,
                          label: 'SQL & Subconsultas',
                          count:
                              _existsItems.length +
                              ((widget.table.sql != null &&
                                      widget.table.sql!.trim().isNotEmpty)
                                  ? 1
                                  : 0),
                          color: Colors.purpleAccent,
                        ),
                        const SizedBox(width: 4),
                        _buildSubTabButton(
                          index: 2,
                          icon: Icons.sort_rounded,
                          label: 'Orden & Límite',
                          count:
                              ((widget.table.orderBy != null &&
                                      widget.table.orderBy!.trim().isNotEmpty)
                                  ? 1
                                  : 0) +
                              (widget.table.limit != null ? 1 : 0),
                          color: Colors.teal,
                        ),
                      ],
                    ),
                  ),

                  // Contenido de la pestaña activa
                  if (widget.tourMountAllTabs)
                    IndexedStack(
                      index: _activeTabIndex,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: _buildTab0Children(tk: tk),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: _buildTab1Children(
                            tk: tk,
                            inputFill: inputFill,
                            borderColor: borderColor,
                            makeInputBorder: makeInputBorder,
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: _buildTab2Children(
                            tk: tk,
                            dmlColor: dmlColor,
                            inputFill: inputFill,
                            makeInputBorder: makeInputBorder,
                          ),
                        ),
                      ],
                    )
                  else if (_activeTabIndex == 0)
                    ..._buildTab0Children(tk: tk)
                  else if (_activeTabIndex == 1)
                    ..._buildTab1Children(
                      tk: tk,
                      inputFill: inputFill,
                      borderColor: borderColor,
                      makeInputBorder: makeInputBorder,
                    )
                  else if (_activeTabIndex == 2)
                    ..._buildTab2Children(
                      tk: tk,
                      dmlColor: dmlColor,
                      inputFill: inputFill,
                      makeInputBorder: makeInputBorder,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  bool get _isEventoValorTable =>
      EventoValorReverseSqlRules.isEventoValorTable(_nameCtrl.text) ||
      EventoValorReverseSqlRules.isEventoValorTable(widget.table.name);

  List<String> get _eventoValorAvailableColumns =>
      EventoValorReverseSqlRules.resolveAvailableColumns(
        _tableColumns.map((c) => c.name),
      );

  String? _findFeEfectivaSetColumnValue(Map<String, String> setColumns) {
    for (final entry in setColumns.entries) {
      if (entry.key.trim().toUpperCase() == 'FE_EFECTIVA_EVENTO') {
        return entry.value;
      }
    }
    return null;
  }

  /// Devuelve el texto editable a mostrar en `_feEfectivaCtrl` según el valor
  /// guardado en `set_columns['FE_EFECTIVA_EVENTO']`:
  /// - En modo subquery: la expresión base dentro de `SUBQUERY_VIGENCIA(...)` o `''`.
  /// - En modo fijo: la expresión SQL literal tal cual.
  String _extractFeEfectivaDisplayText(String? rawSetColumnValue) {
    if (rawSetColumnValue == null) return '';
    final trimmed = rawSetColumnValue.trim();
    if (trimmed.isEmpty) return '';
    if (EventoValorReverseSqlRules.isDynamicSubqueryToken(trimmed)) {
      return EventoValorReverseSqlRules.extractSubqueryBaseExpr(trimmed) ?? '';
    }
    return rawSetColumnValue;
  }

  bool get _isFeEfectivaSubqueryMode =>
      EventoValorReverseSqlRules.isDynamicSubqueryMode(
        _findFeEfectivaSetColumnValue(widget.table.setColumns),
      );

  void _updateFeEfectivaOverride(String rawExpr, {required bool subqueryMode}) {
    final trimmed = rawExpr.trim();
    final updated = Map<String, String>.from(widget.table.setColumns);
    updated.removeWhere(
      (key, _) => key.trim().toUpperCase() == 'FE_EFECTIVA_EVENTO',
    );
    if (subqueryMode) {
      final token = EventoValorReverseSqlRules.formatDynamicSubqueryToken(
        trimmed,
      );
      if (token.isNotEmpty) {
        updated['FE_EFECTIVA_EVENTO'] = token;
      }
    } else if (trimmed.isNotEmpty) {
      updated['FE_EFECTIVA_EVENTO'] = trimmed;
    }
    _setColumnsItems = updated.entries
        .map(
          (e) =>
              _FilterItem(id: _nextSetColumnsId++, key: e.key, value: e.value),
        )
        .toList();
    if (_feEfectivaCtrl.text != rawExpr) {
      _feEfectivaCtrl.text = rawExpr;
      _feEfectivaCtrl.selection = TextSelection.collapsed(
        offset: rawExpr.length,
      );
    }
    widget.onChanged(widget.table.copyWith(setColumns: updated));
  }

  void _switchFeEfectivaMode(bool toSubqueryMode) {
    if (toSubqueryMode == _isFeEfectivaSubqueryMode) return;
    final currentText = _feEfectivaCtrl.text.trim();
    if (toSubqueryMode) {
      // Si el usuario tenía un subquery manual (SELECT ...), limpiamos para usar la fecha origen por fila.
      final nextBase = currentText.toUpperCase().contains('SELECT ')
          ? ''
          : currentText;
      _updateFeEfectivaOverride(nextBase, subqueryMode: true);
    } else {
      // Al pasar a fecha fija, precargamos la fecha base o TRUNC(SYSDATE) para fijar el modo.
      final nextFixed = currentText.isNotEmpty ? currentText : 'TRUNC(SYSDATE)';
      _updateFeEfectivaOverride(nextFixed, subqueryMode: false);
    }
  }

  void _applyEventoValorPreset() {
    final preset = EventoValorReverseSqlRules.buildRecommendedPreset(
      widget.table,
      availableColumns: _eventoValorAvailableColumns,
    );
    _colsCtrl.text = preset.columns ?? '';
    _setColumnsItems = preset.setColumns.entries
        .map(
          (e) =>
              _FilterItem(id: _nextSetColumnsId++, key: e.key, value: e.value),
        )
        .toList();
    widget.onChanged(preset);
  }

  void _applyEventoValorColumnsSelection(Set<String> nextSelected) {
    final csv = EventoValorReverseSqlRules.formatSelectedColumnsCsv(
      nextSelected,
      availableColumns: _eventoValorAvailableColumns,
    );
    _colsCtrl.text = csv;
    widget.onChanged(widget.table.copyWith(columns: csv));
  }

  void _toggleEventoValorColumn(String columnName) {
    final upper = columnName.trim().toUpperCase();
    final current = EventoValorReverseSqlRules.resolveSelectedInsertColumns(
      widget.table,
      availableColumns: _eventoValorAvailableColumns,
    );
    if (current.contains(upper)) {
      current.remove(upper);
    } else {
      current.add(upper);
    }
    _applyEventoValorColumnsSelection(current);
  }

  void _toggleEventoValorGroup(EventoValorColumnGroup group, bool includeAll) {
    final current = EventoValorReverseSqlRules.resolveSelectedInsertColumns(
      widget.table,
      availableColumns: _eventoValorAvailableColumns,
    );
    if (includeAll) {
      current.addAll(group.columns);
    } else {
      current.removeAll(group.columns);
    }
    _applyEventoValorColumnsSelection(current);
  }

  Future<void> _lookupEventoValorFeEfectiva() async {
    final lookup = widget.onLookupEventoValorEffectiveDate;
    if (lookup == null || _isLookingUpFeEfectiva) return;
    setState(() => _isLookingUpFeEfectiva = true);
    try {
      final result = await lookup(widget.table);
      if (!mounted) return;
      setState(() {
        _feEfectivaLookupResult = result;
      });
    } finally {
      if (mounted) {
        setState(() => _isLookingUpFeEfectiva = false);
      }
    }
  }

  Future<void> _pickEventoValorEffectiveDate(BuildContext context) async {
    final lookupMax = _feEfectivaLookupResult?.maxFeEfectiva;
    final currentParsed = EventoValorReverseSqlRules.tryParseOracleDateExpr(
      _feEfectivaCtrl.text,
    );
    final initialDate =
        currentParsed ??
        (lookupMax != null
            ? EventoValorReverseSqlRules.suggestNextEffectiveDate(lookupMax)
            : DateTime.now());
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(1990, 1, 1),
      lastDate: DateTime(2100, 12, 31),
      helpText: 'Seleccionar FE_EFECTIVA_EVENTO',
    );
    if (picked == null || !mounted) return;
    final expr = EventoValorReverseSqlRules.formatOracleDateExpr(picked);
    _updateFeEfectivaOverride(expr, subqueryMode: _isFeEfectivaSubqueryMode);
  }

  Widget _buildEventoValorAssistantSection({
    required BuildContext context,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    final supportsEventoValorControls =
        widget.table.dml == ReverseSqlDml.merge ||
        widget.table.dml == ReverseSqlDml.insert;
    final issues = EventoValorReverseSqlRules.detectIssues(widget.table);
    final availableCols = _eventoValorAvailableColumns;
    final selectedCols =
        EventoValorReverseSqlRules.resolveSelectedInsertColumns(
          widget.table,
          availableColumns: availableCols,
        );
    final groups = EventoValorReverseSqlRules.buildColumnGroups(
      availableColumns: availableCols,
    );
    final includedCount = availableCols.where(selectedCols.contains).length;
    final excludedCount = availableCols.length - includedCount;

    final accentColor = widget.isDark
        ? Colors.amber.shade300
        : Colors.amber.shade900;
    final bannerBg = widget.isDark
        ? Colors.amber.withValues(alpha: 0.08)
        : Colors.amber.withValues(alpha: 0.07);
    final bannerBorder = widget.isDark
        ? Colors.amber.shade400.withValues(alpha: 0.35)
        : Colors.amber.shade700.withValues(alpha: 0.4);

    return Container(
      key: const ValueKey('eventovalor_assistant_banner'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bannerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: bannerBorder, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Encabezado + botón de preset
          Row(
            children: [
              Icon(Icons.bolt_rounded, size: 16, color: accentColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Tabla EVENTOVALOR detectada — Reglas de vigencia y trigger',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accentColor,
                  ),
                ),
              ),
              FilledButton.tonalIcon(
                key: const ValueKey('eventovalor_apply_preset_btn'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                icon: const Icon(Icons.auto_fix_high_rounded, size: 14),
                label: const Text('Aplicar preset EVENTOVALOR'),
                onPressed: _applyEventoValorPreset,
              ),
            ],
          ),
          const SizedBox(height: 6),

          // Reglas clave del trigger
          Text(
            '• DML MERGE (recomendado): si ya existe registro del mismo día (TRUNC(FE_EFECTIVA_EVENTO)) actualiza los campos (UPDATE); si es otro día o no existe inserta (INSERT) disparando el trigger.\n'
            '• FE_INICIO_REGISTRO: omitir (NULL) en el INSERT para que el trigger ejecute PROC_ACT_EVENTOVAL_FE_TERMINO y cierre la vigencia anterior.\n'
            '• FE_TERMINO_EVENTO y FE_TERMINO_REGISTRO: dejar NULL para que el nuevo registro quede vigente.\n'
            '• DE_INDICE_EVENTO: omitir en INSERT/UPDATE porque el trigger lo recalcula desde VA_DATO1..10 (e intervalos/baremo).',
            style: TextStyle(
              fontSize: 11,
              height: 1.38,
              color: widget.isDark ? Colors.white70 : Colors.black87,
            ),
          ),

          // Advertencias dinámicas en vivo
          if (issues.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...issues.map(
              (issue) => Container(
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(
                    alpha: widget.isDark ? 0.16 : 0.08,
                  ),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.45),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.warning_amber_rounded,
                        size: 14,
                        color: Colors.redAccent,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        issue.message,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: widget.isDark
                              ? Colors.red.shade200
                              : Colors.red.shade800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Control de FE_EFECTIVA_EVENTO y selector UI de columnas (para MERGE e INSERT)
          if (supportsEventoValorControls) ...[
            const SizedBox(height: 8),
            _buildEventoValorFeEfectivaPanel(
              context: context,
              inputFill: inputFill,
              borderColor: borderColor,
              makeInputBorder: makeInputBorder,
            ),
            const SizedBox(height: 8),
            _buildEventoValorColumnsPanel(
              groups: groups,
              selectedCols: selectedCols,
              includedCount: includedCount,
              excludedCount: excludedCount,
              inputFill: inputFill,
              borderColor: borderColor,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEventoValorFeEfectivaPanel({
    required BuildContext context,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    final isSubqueryMode = _isFeEfectivaSubqueryMode;
    final lookup = _feEfectivaLookupResult;
    final currentExpr = _feEfectivaCtrl.text.trim();
    final parsedCurrent = EventoValorReverseSqlRules.tryParseOracleDateExpr(
      currentExpr,
    );
    final prevVigente = lookup?.maxFeEfectiva;
    final suggestedDate = prevVigente != null
        ? EventoValorReverseSqlRules.suggestNextEffectiveDate(prevVigente)
        : null;

    bool? isValidAfterPrev;
    if (!isSubqueryMode && prevVigente != null && parsedCurrent != null) {
      isValidAfterPrev = parsedCurrent.isAfter(prevVigente);
    }

    final effectiveTableName = _nameCtrl.text.trim().isNotEmpty
        ? _nameCtrl.text.trim()
        : (widget.table.name.trim().isNotEmpty
              ? widget.table.name.trim()
              : 'EVENTOVALOR');
    final previewBase = currentExpr.isNotEmpty
        ? currentExpr
        : '<FE_EFECTIVA_FILA>';
    final isMergeMode = widget.table.dml == ReverseSqlDml.merge;
    final subqueryPreview =
        EventoValorReverseSqlRules.buildRuntimeEffectiveDateSubquery(
          tableName: effectiveTableName,
          baseDateExpr: previewBase,
          cdEventoSql: '<CD_EVENTO>',
          deIndiceEventoSql: '<DE_INDICE_EVENTO>',
          reuseSameDayForMerge: isMergeMode,
        );

    return Container(
      key: const ValueKey('eventovalor_fe_efectiva_panel'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: widget.isDark
            ? const Color(0xFF1A1C23)
            : Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: borderColor, width: 0.9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.event_available_rounded,
                size: 15,
                color: Colors.teal,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'FE_EFECTIVA_EVENTO (vigencia por registro)',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (!isSubqueryMode &&
                  widget.onLookupEventoValorEffectiveDate != null)
                OutlinedButton.icon(
                  key: const ValueKey('eventovalor_lookup_fe_efectiva_btn'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  icon: _isLookingUpFeEfectiva
                      ? const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.search_rounded, size: 14),
                  label: Text(
                    'Consultar vigente (${widget.referenceAmbiente})',
                  ),
                  onPressed: _isLookingUpFeEfectiva
                      ? null
                      : _lookupEventoValorFeEfectiva,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              ChoiceChip(
                key: const ValueKey('eventovalor_mode_subquery_chip'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selected: isSubqueryMode,
                label: const Text(
                  'Subquery por fila (en ejecución)',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
                avatar: Icon(
                  Icons.auto_awesome_rounded,
                  size: 14,
                  color: isSubqueryMode ? Colors.teal : null,
                ),
                onSelected: (selected) {
                  if (selected) _switchFeEfectivaMode(true);
                },
              ),
              ChoiceChip(
                key: const ValueKey('eventovalor_mode_fixed_chip'),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                selected: !isSubqueryMode,
                label: const Text(
                  'Fecha fija / expresión (set_columns)',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                ),
                avatar: Icon(
                  Icons.edit_calendar_rounded,
                  size: 14,
                  color: !isSubqueryMode ? Colors.teal : null,
                ),
                onSelected: (selected) {
                  if (selected) _switchFeEfectivaMode(false);
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 34,
                  child: TextField(
                    key: const ValueKey('eventovalor_fe_efectiva_input'),
                    controller: _feEfectivaCtrl,
                    focusNode: _feEfectivaFocusNode,
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: 'Consolas, monospace',
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: isSubqueryMode
                          ? 'Fecha base del subquery (opcional)'
                          : 'Override FE_EFECTIVA_EVENTO (set_columns)',
                      labelStyle: const TextStyle(fontSize: 10.5),
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      hintText: isSubqueryMode
                          ? "Vacío = fecha de cada fila origen | Ej. TRUNC(SYSDATE) o TO_DATE('2026-12-18', 'YYYY-MM-DD')"
                          : "Ej. TO_DATE('2026-12-18', 'YYYY-MM-DD') o TRUNC(SYSDATE)",
                      hintStyle: TextStyle(
                        fontSize: 10.5,
                        color: widget.isDark ? Colors.white38 : Colors.black38,
                      ),
                      filled: true,
                      fillColor: inputFill,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 8,
                      ),
                      border: makeInputBorder(),
                      enabledBorder: makeInputBorder(),
                      focusedBorder: makeInputBorder(
                        color: Colors.teal,
                        width: 1.2,
                      ),
                      suffixIcon: currentExpr.isNotEmpty
                          ? IconButton(
                              tooltip: isSubqueryMode
                                  ? 'Limpiar fecha base (usar fecha de cada fila origen)'
                                  : 'Volver a modo subquery por fila',
                              icon: const Icon(Icons.clear_rounded, size: 15),
                              onPressed: () => _updateFeEfectivaOverride(
                                '',
                                subqueryMode: true,
                              ),
                            )
                          : null,
                    ),
                    onChanged: (val) => _updateFeEfectivaOverride(
                      val,
                      subqueryMode: isSubqueryMode,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: 'Elegir fecha desde calendario',
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 8,
                    ),
                  ),
                  icon: const Icon(Icons.calendar_month_rounded, size: 15),
                  label: const Text('Fecha', style: TextStyle(fontSize: 11)),
                  onPressed: () => _pickEventoValorEffectiveDate(context),
                ),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: isSubqueryMode
                    ? 'Usar TRUNC(SYSDATE) como fecha base del subquery'
                    : 'Asignar TRUNC(SYSDATE)',
                child: ActionChip(
                  key: const ValueKey('eventovalor_trunc_sysdate_chip'),
                  visualDensity: VisualDensity.compact,
                  label: const Text(
                    'TRUNC(SYSDATE)',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontFamily: 'Consolas, monospace',
                    ),
                  ),
                  onPressed: () => _updateFeEfectivaOverride(
                    'TRUNC(SYSDATE)',
                    subqueryMode: isSubqueryMode,
                  ),
                ),
              ),
            ],
          ),
          if (isSubqueryMode) ...[
            const SizedBox(height: 6),
            Container(
              key: const ValueKey('eventovalor_subquery_preview'),
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: widget.isDark
                    ? Colors.teal.withValues(alpha: 0.08)
                    : Colors.teal.shade50.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.teal.withValues(alpha: 0.35),
                  width: 0.8,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMergeMode
                        ? 'Cada MERGE comparará por día (TRUNC): si coincide el mismo día hace UPDATE; si es otro día o no existe hace INSERT con trigger:'
                        : 'Cada INSERT calculará FE_EFECTIVA_EVENTO en destino según la máxima registrada (CD_EVENTO + DE_INDICE_EVENTO, igual que PROC_ACT_EVENTOVAL_FE_TERMINO):',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: widget.isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 3),
                  SelectableText(
                    subqueryPreview,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontFamily: 'Consolas, monospace',
                      color: widget.isDark
                          ? Colors.tealAccent.shade100
                          : Colors.teal.shade900,
                    ),
                  ),
                ],
              ),
            ),
          ] else if (lookup != null) ...[
            const SizedBox(height: 6),
            if (lookup.hasError)
              Text(
                lookup.error!,
                style: TextStyle(
                  fontSize: 11,
                  color: widget.isDark
                      ? Colors.orange.shade300
                      : Colors.orange.shade900,
                ),
              )
            else if (lookup.hasExistingRecord && prevVigente != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Vigente en ${lookup.referenceAmbiente}: '
                    '${EventoValorReverseSqlRules.formatDisplayDate(prevVigente)} '
                    '(${lookup.matchingRows} fila${lookup.matchingRows == 1 ? '' : 's'})',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: widget.isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  if (suggestedDate != null)
                    TextButton.icon(
                      key: const ValueKey(
                        'eventovalor_apply_suggested_date_btn',
                      ),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                      ),
                      icon: const Icon(Icons.bolt_rounded, size: 14),
                      label: Text(
                        'Aplicar sugerida (${EventoValorReverseSqlRules.formatDisplayDate(suggestedDate)})',
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: () => _updateFeEfectivaOverride(
                        EventoValorReverseSqlRules.formatOracleDateExpr(
                          suggestedDate,
                        ),
                        subqueryMode: false,
                      ),
                    ),
                ],
              ),
              if (isValidAfterPrev == false)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: Colors.redAccent,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          'La FE_EFECTIVA_EVENTO configurada debe ser estrictamente posterior a la vigente (${EventoValorReverseSqlRules.formatDisplayDate(prevVigente)}).',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: widget.isDark
                                ? Colors.red.shade200
                                : Colors.red.shade800,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else if (isValidAfterPrev == true)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Icon(
                        Icons.check_circle_outline_rounded,
                        size: 14,
                        color: Colors.green.shade600,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Fecha válida: posterior a la vigente (${EventoValorReverseSqlRules.formatDisplayDate(prevVigente)}).',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: widget.isDark
                              ? Colors.green.shade300
                              : Colors.green.shade800,
                        ),
                      ),
                    ],
                  ),
                ),
            ] else
              Text(
                'No se encontraron registros vigentes previos en ${lookup.referenceAmbiente} para los filtros actuales.',
                style: TextStyle(
                  fontSize: 11,
                  color: widget.isDark ? Colors.white60 : Colors.black54,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildEventoValorColumnsPanel({
    required List<EventoValorColumnGroup> groups,
    required Set<String> selectedCols,
    required int includedCount,
    required int excludedCount,
    required Color inputFill,
    required Color borderColor,
  }) {
    return Container(
      key: const ValueKey('eventovalor_columns_panel'),
      decoration: BoxDecoration(
        color: widget.isDark
            ? const Color(0xFF1A1C23)
            : Colors.white.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: borderColor, width: 0.9),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(7),
            onTap: () => setState(
              () => _eventoValorColsExpanded = !_eventoValorColsExpanded,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    _eventoValorColsExpanded
                        ? Icons.expand_more_rounded
                        : Icons.chevron_right_rounded,
                    size: 18,
                    color: Colors.teal,
                  ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.view_column_rounded,
                    size: 15,
                    color: Colors.teal,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      'Columnas del INSERT (incluir / excluir desde UI)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.teal.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '$includedCount incluidas · $excludedCount excluidas',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: widget.isDark
                            ? Colors.tealAccent.shade200
                            : Colors.teal.shade800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TextButton(
                    key: const ValueKey('eventovalor_reset_cols_btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                    ),
                    onPressed: () {
                      final defaultCols =
                          EventoValorReverseSqlRules.buildDefaultIncludedColumns(
                            availableColumns: _eventoValorAvailableColumns,
                          ).toSet();
                      _applyEventoValorColumnsSelection(defaultCols);
                    },
                    child: const Text(
                      'Todas menos excluidas',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_eventoValorColsExpanded) ...[
            Divider(height: 1, color: borderColor),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: groups.map((group) {
                  final activeInGroup = group.columns
                      .where(selectedCols.contains)
                      .length;
                  final allSelected = activeInGroup == group.columns.length;
                  final groupColor = group.isRecommendedExcluded
                      ? Colors.redAccent
                      : (group.isRequiredGroup
                            ? Colors.indigoAccent
                            : Colors.teal);

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${group.title} ($activeInGroup/${group.columns.length})',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: group.isRecommendedExcluded
                                          ? (widget.isDark
                                                ? Colors.red.shade200
                                                : Colors.red.shade800)
                                          : null,
                                    ),
                                  ),
                                  if (group.subtitle != null)
                                    Text(
                                      group.subtitle!,
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: widget.isDark
                                            ? Colors.white54
                                            : Colors.black54,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            TextButton(
                              key: ValueKey('ev_group_toggle_${group.id}'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 2,
                                ),
                              ),
                              onPressed: () =>
                                  _toggleEventoValorGroup(group, !allSelected),
                              child: Text(
                                allSelected ? 'Excluir grupo' : 'Incluir grupo',
                                style: const TextStyle(fontSize: 10.5),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 5,
                          runSpacing: 5,
                          children: group.columns.map((col) {
                            final isIncluded = selectedCols.contains(col);
                            final chipBorderColor = isIncluded
                                ? groupColor.withValues(alpha: 0.65)
                                : borderColor;
                            final chipBg = isIncluded
                                ? groupColor.withValues(
                                    alpha: widget.isDark ? 0.22 : 0.12,
                                  )
                                : inputFill;
                            return InkWell(
                              key: ValueKey('ev_col_chip_$col'),
                              borderRadius: BorderRadius.circular(6),
                              onTap: () => _toggleEventoValorColumn(col),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: chipBg,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: chipBorderColor,
                                    width: 0.9,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isIncluded
                                          ? Icons.check_box_rounded
                                          : Icons
                                                .check_box_outline_blank_rounded,
                                      size: 13.5,
                                      color: isIncluded
                                          ? groupColor
                                          : (widget.isDark
                                                ? Colors.white38
                                                : Colors.black38),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      col,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontFamily: 'Consolas, monospace',
                                        fontWeight: isIncluded
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        decoration: isIncluded
                                            ? TextDecoration.none
                                            : TextDecoration.lineThrough,
                                        color: isIncluded
                                            ? (widget.isDark
                                                  ? Colors.white
                                                  : Colors.black87)
                                            : (widget.isDark
                                                  ? Colors.white38
                                                  : Colors.black45),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPkColumnsSelectorPanel({
    required BuildContext context,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    final theme = Theme.of(context);
    final selectedUpper = widget.table.parsedPkColumns
        .map((c) => c.toUpperCase())
        .toSet();
    final tableNameTrimmed = _nameCtrl.text.trim();
    final accentColor = theme.colorScheme.primary;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: widget.isDark ? 0.08 : 0.045),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: accentColor.withValues(alpha: 0.28),
          width: 0.9,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.vpn_key_rounded, size: 15, color: accentColor),
              const SizedBox(width: 6),
              const Text(
                'Llaves de búsqueda (pk_columns)',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
              const SizedBox(width: 8),
              if (selectedUpper.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${selectedUpper.length} seleccionada${selectedUpper.length == 1 ? '' : 's'}',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: accentColor,
                    ),
                  ),
                ),
              const Spacer(),
              if (tableNameTrimmed.isNotEmpty && !_isLoadingPrimaryKeys)
                Tooltip(
                  message: 'Recargar Primary Keys de la tabla',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () => _loadPrimaryKeysForCurrentTable(force: true),
                    child: Padding(
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        Icons.refresh_rounded,
                        size: 15,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          if (tableNameTrimmed.isEmpty)
            Text(
              'Indica el nombre de la tabla para cargar sus Primary Keys, o escribe las columnas manualmente abajo.',
              style: TextStyle(
                fontSize: 11,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          else if (_isLoadingPrimaryKeys)
            Row(
              children: [
                const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(
                  'Cargando Primary Keys de ${tableNameTrimmed.toUpperCase()}...',
                  style: TextStyle(
                    fontSize: 11,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          else if (_tablePrimaryKeys.isNotEmpty)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _tablePrimaryKeys.map((pk) {
                final isChecked = selectedUpper.contains(pk.toUpperCase());
                return InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => _togglePkColumn(pk, !isChecked),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: isChecked
                          ? accentColor.withValues(alpha: 0.14)
                          : inputFill,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: isChecked
                            ? accentColor.withValues(alpha: 0.5)
                            : borderColor,
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: Checkbox(
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            visualDensity: VisualDensity.compact,
                            value: isChecked,
                            onChanged: (val) =>
                                _togglePkColumn(pk, val ?? false),
                          ),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          pk,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: isChecked
                                ? FontWeight.w700
                                : FontWeight.w500,
                            fontFamily: 'Consolas, monospace',
                            color: isChecked ? accentColor : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            )
          else
            Text(
              'No se detectaron Primary Keys para ${tableNameTrimmed.toUpperCase()}; puedes ingresar columnas manualmente abajo.',
              style: TextStyle(
                fontSize: 11,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 8),
          SizedBox(
            height: 34,
            child: TextField(
              controller: _customPkColsCtrl,
              focusNode: _customPkColsFocusNode,
              style: const TextStyle(
                fontSize: 12,
                fontFamily: 'Consolas, monospace',
              ),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Columnas adicionales (separadas por coma)',
                labelStyle: const TextStyle(fontSize: 11),
                floatingLabelBehavior: FloatingLabelBehavior.always,
                hintText: 'Ej. CD_EMPRESA, NU_SECUENCIA (sean o no PK)',
                hintStyle: TextStyle(
                  fontSize: 11,
                  color: widget.isDark ? Colors.white38 : Colors.black38,
                ),
                prefixIcon: Icon(
                  Icons.add_circle_outline_rounded,
                  size: 15,
                  color: accentColor,
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 32,
                  minHeight: 34,
                ),
                filled: true,
                fillColor: inputFill,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: makeInputBorder(),
                enabledBorder: makeInputBorder(),
                focusedBorder: makeInputBorder(color: accentColor, width: 1.2),
              ),
              onChanged: _onCustomPkColumnsChanged,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildTab0Children({required ReverseSqlTableTourKeys? tk}) {
    return [
      // PESTAÑA 0: Filtros WHERE/AND, IN y NOT IN
      // --- SECCIÓN 1: Filtros de Extracción ---
      _maybeTour(
        tk?.filters,
        TourCatalog.reverseSqlTableFilters,
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _filtersExpanded = !_filtersExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _filtersExpanded
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 18,
                  color: Colors.blueAccent,
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.filter_alt_outlined,
                  size: 15,
                  color: Colors.blueAccent,
                ),
                const SizedBox(width: 6),
                const Text(
                  'Filtros de Extracción (filters):',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                if (_filterItems.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.blueAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_filterItems.length}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.blueAccent,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                MenuAnchor(
                  style: MenuStyle(
                    shape: WidgetStatePropertyAll(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                  menuChildren: [
                    for (final entry in const [
                      ('IS NULL', 'IS NULL'),
                      ('IS NOT NULL', 'IS NOT NULL'),
                      (
                        "BETWEEN 'VAL_DESDE' AND 'VAL_HASTA'",
                        'BETWEEN ... AND ...',
                      ),
                      ("LIKE '%PATRON%'", 'LIKE %...%'),
                    ])
                      MenuItemButton(
                        onPressed: () {
                          setState(() {
                            _filtersExpanded = true;
                            _filterItems.add(
                              _FilterItem(
                                id: _nextFilterId++,
                                key: 'campo_${_filterItems.length + 1}',
                                value: entry.$1,
                              ),
                            );
                          });
                          _notifyFiltersChanged();
                        },
                        child: Text(
                          entry.$2,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                  ],
                  builder: (context, controller, child) {
                    return IconButton(
                      tooltip: 'Insertar filtro común',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      icon: const Icon(
                        Icons.flash_on_rounded,
                        size: 16,
                        color: Colors.amber,
                      ),
                      onPressed: () {
                        if (controller.isOpen) {
                          controller.close();
                        } else {
                          controller.open();
                        }
                      },
                    );
                  },
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text(
                    'Agregar Filtro',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: _addFilterRow,
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),

      if (_filtersExpanded) ...[
        if (_filterItems.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            decoration: BoxDecoration(
              color: widget.isDark ? Colors.black12 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Sin filtros (extraerá toda la tabla o según SQL)',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: Colors.grey,
              ),
            ),
          )
        else
          ..._filterItems.map((item) {
            return Padding(
              key: ValueKey('filter_${item.id}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: _FilterRow(
                filterKey: item.key,
                filterValue: item.value,
                isDark: widget.isDark,
                availableColumns: _tableColumns,
                onUpdate: (k, v) => _updateFilter(item.id, k, v),
                onDelete: () => _removeFilter(item.id),
              ),
            );
          }),
      ],

      const SizedBox(height: 10),

      // --- SECCIÓN 2: Cláusula IN (ins) ---
      _maybeTour(
        tk?.ins,
        TourCatalog.reverseSqlTableIns,
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _insExpanded = !_insExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _insExpanded
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 18,
                  color: Colors.teal,
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.format_list_bulleted_rounded,
                  size: 15,
                  color: Colors.teal,
                ),
                const SizedBox(width: 6),
                const Text(
                  'Valores IN (ins):',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                if (_insItems.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.teal.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_insItems.length}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.teal,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '(WHERE col IN (...))',
                    style: TextStyle(
                      fontSize: 11,
                      color: widget.isDark ? Colors.white38 : Colors.black45,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text(
                    'Agregar IN',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: _addInsRow,
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),

      if (_insExpanded) ...[
        if (_insItems.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            decoration: BoxDecoration(
              color: widget.isDark ? Colors.black12 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Sin cláusulas IN configuradas',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: Colors.grey,
              ),
            ),
          )
        else
          ..._insItems.map((item) {
            return Padding(
              key: ValueKey('ins_${item.id}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: _FilterRow(
                filterKey: item.key,
                filterValue: item.value,
                isDark: widget.isDark,
                availableColumns: _tableColumns,
                hintValue: '1, 2, 3, 4 ó \'A\', \'B\'',
                labelValue: 'Lista de valores (separados por coma)',
                valueIcon: Icons.checklist_rounded,
                valueAccentColor: Colors.teal,
                onUpdate: (k, v) => _updateIns(item.id, k, v),
                onDelete: () => _removeIns(item.id),
              ),
            );
          }),
      ],

      const SizedBox(height: 10),

      _maybeTour(
        tk?.notIns,
        TourCatalog.reverseSqlTableNotIns,
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _notInsExpanded = !_notInsExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _notInsExpanded
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 18,
                  color: Colors.deepOrangeAccent,
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.do_not_disturb_on_outlined,
                  size: 15,
                  color: Colors.deepOrangeAccent,
                ),
                const SizedBox(width: 6),
                const Text(
                  'Valores NOT IN (not_ins):',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                if (_notInsItems.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.deepOrangeAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_notInsItems.length}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.deepOrangeAccent,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '(WHERE col NOT IN (...))',
                    style: TextStyle(
                      fontSize: 11,
                      color: widget.isDark ? Colors.white38 : Colors.black45,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text(
                    'Agregar NOT IN',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: _addNotInsRow,
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),

      if (_notInsExpanded) ...[
        if (_notInsItems.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            decoration: BoxDecoration(
              color: widget.isDark ? Colors.black12 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Sin cláusulas NOT IN configuradas',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: Colors.grey,
              ),
            ),
          )
        else
          ..._notInsItems.map((item) {
            return Padding(
              key: ValueKey('not_ins_${item.id}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: _FilterRow(
                filterKey: item.key,
                filterValue: item.value,
                isDark: widget.isDark,
                availableColumns: _tableColumns,
                hintValue: '1, 2, 3, 4 ó \'A\', \'B\'',
                labelValue: 'Lista de valores excluidos',
                valueIcon: Icons.block_flipped,
                valueAccentColor: Colors.deepOrangeAccent,
                onUpdate: (k, v) => _updateNotIns(item.id, k, v),
                onDelete: () => _removeNotIns(item.id),
              ),
            );
          }),
      ],

      // --- SECCIÓN 4: Valores Fijos de Columnas (set_columns) ---
      if (widget.table.dml != ReverseSqlDml.delete) ...[
        const SizedBox(height: 10),
        _maybeTour(
          tk?.setColumns,
          TourCatalog.reverseSqlTableSetColumns,
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () =>
                setState(() => _setColumnsExpanded = !_setColumnsExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
              child: Row(
                children: [
                  Icon(
                    _setColumnsExpanded
                        ? Icons.expand_more_rounded
                        : Icons.chevron_right_rounded,
                    size: 18,
                    color: Colors.tealAccent.shade700,
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.edit_attributes_rounded,
                    size: 15,
                    color: Colors.tealAccent.shade700,
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    'Valores fijos (set_columns):',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 12.5,
                    ),
                  ),
                  if (_setColumnsItems.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.teal.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        '${_setColumnsItems.length}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          color: Colors.tealAccent.shade700,
                        ),
                      ),
                    ),
                  ],
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    icon: const Icon(Icons.add, size: 14),
                    label: const Text(
                      'Agregar columna',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: _addSetColumnRow,
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),

        if (_setColumnsExpanded) ...[
          if (_setColumnsItems.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
              decoration: BoxDecoration(
                color: widget.isDark ? Colors.black12 : Colors.grey.shade100,
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Text(
                'Sin columnas personalizadas (set_columns). Las columnas conservarán los datos extraídos de la BD.',
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: Colors.grey,
                ),
              ),
            )
          else
            ..._setColumnsItems.map((item) {
              return Padding(
                key: ValueKey('set_columns_${item.id}'),
                padding: const EdgeInsets.only(bottom: 6),
                child: _FilterRow(
                  filterKey: item.key,
                  filterValue: item.value,
                  isDark: widget.isDark,
                  availableColumns: _tableColumns,
                  hintValue: "'VALOR', SYSDATE ó 123",
                  labelValue: 'Nuevo valor fijo a asignar',
                  valueIcon: Icons.edit_note_rounded,
                  valueAccentColor: Colors.tealAccent.shade700,
                  onUpdate: (k, v) => _updateSetColumn(item.id, k, v),
                  onDelete: () => _removeSetColumn(item.id),
                ),
              );
            }),
        ],
      ],
    ];
  }

  List<Widget> _buildTab1Children({
    required ReverseSqlTableTourKeys? tk,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    return [
      // PESTAÑA 1: SQL & Subconsultas (EXISTS, SQL verbatim, Columns, Ignore PK)
      // --- SECCIÓN 1: Subconsultas EXISTS (exists) ---
      _maybeTour(
        tk?.exists,
        TourCatalog.reverseSqlTableExists,
        InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => setState(() => _existsExpanded = !_existsExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            child: Row(
              children: [
                Icon(
                  _existsExpanded
                      ? Icons.expand_more_rounded
                      : Icons.chevron_right_rounded,
                  size: 18,
                  color: Colors.purpleAccent,
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.data_object_rounded,
                  size: 15,
                  color: Colors.purpleAccent,
                ),
                const SizedBox(width: 6),
                const Text(
                  'Subconsultas EXISTS:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
                ),
                if (_existsItems.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.purpleAccent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_existsItems.length}',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.purpleAccent,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '(WHERE EXISTS (SELECT 1 ...))',
                    style: TextStyle(
                      fontSize: 11,
                      color: widget.isDark ? Colors.white38 : Colors.black45,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  icon: const Icon(Icons.add, size: 14),
                  label: const Text(
                    'Agregar EXISTS',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: _addExistsRow,
                ),
              ],
            ),
          ),
        ),
      ),
      const SizedBox(height: 4),

      if (_existsExpanded) ...[
        if (_existsItems.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
            decoration: BoxDecoration(
              color: widget.isDark ? Colors.black12 : Colors.grey.shade100,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              'Sin subconsultas EXISTS configuradas',
              style: TextStyle(
                fontSize: 11,
                fontStyle: FontStyle.italic,
                color: Colors.grey,
              ),
            ),
          )
        else
          ..._existsItems.map((item) {
            return Padding(
              key: ValueKey('exists_${item.id}'),
              padding: const EdgeInsets.only(bottom: 6),
              child: _ExistsRow(
                value: item.value,
                isDark: widget.isDark,
                inputFill: inputFill,
                borderSideColor: borderColor,
                onChanged: (v) => _updateExists(item.id, v),
                onDelete: () => _removeExists(item.id),
              ),
            );
          }),
      ],

      const SizedBox(height: 10),

      // --- SECCIÓN 2: SQL Personalizado & Columnas ---
      InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: () => setState(() => _sqlExpanded = !_sqlExpanded),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
          child: Row(
            children: [
              Icon(
                _sqlExpanded
                    ? Icons.expand_more_rounded
                    : Icons.chevron_right_rounded,
                size: 18,
                color: Colors.indigoAccent,
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.tune_rounded,
                size: 15,
                color: Colors.indigoAccent,
              ),
              const SizedBox(width: 6),
              const Text(
                'SQL Directo, Ignorar PK & Columnas:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12.5),
              ),
              if ((widget.table.sql != null &&
                      widget.table.sql!.trim().isNotEmpty) ||
                  (widget.table.columns != null &&
                      widget.table.columns!.trim().isNotEmpty) ||
                  (widget.table.ignorePk != null &&
                      widget.table.ignorePk!.trim().isNotEmpty)) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.indigoAccent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Activo',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: Colors.indigoAccent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      const SizedBox(height: 6),

      if (_sqlExpanded) ...[
        // SQL personalizado & Ignore PK
        Row(
          children: [
            Expanded(
              child: _maybeTour(
                tk?.sql,
                TourCatalog.reverseSqlTableSql,
                SizedBox(
                  height: 34,
                  child: TextField(
                    controller: _sqlCtrl,
                    style: const TextStyle(
                      fontSize: 12,
                      fontFamily: 'Consolas, monospace',
                    ),
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: 'SQL Personalizado (sql)',
                      labelStyle: const TextStyle(fontSize: 11),
                      floatingLabelBehavior: FloatingLabelBehavior.always,
                      hintText: 'Query sin saltos de línea (opcional)',
                      hintStyle: TextStyle(
                        fontSize: 11,
                        color: widget.isDark ? Colors.white38 : Colors.black38,
                      ),
                      prefixIcon: const Icon(
                        Icons.code_rounded,
                        size: 15,
                        color: Colors.indigoAccent,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 34,
                      ),
                      filled: true,
                      fillColor: inputFill,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      border: makeInputBorder(),
                      enabledBorder: makeInputBorder(),
                      focusedBorder: makeInputBorder(
                        color: Colors.indigoAccent,
                        width: 1.2,
                      ),
                    ),
                    onChanged: (val) {
                      final next = widget.table.copyWith(sql: val.trim());
                      widget.onChanged(
                        next.copyWith(
                          columnsByScope: _pruneOrphanScopeColumns(next),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            if (widget.table.supportsPkSelection &&
                (widget.table.pkAdd ?? true)) ...[
              const SizedBox(width: 10),
              Expanded(
                child: _maybeTour(
                  tk?.ignorePk,
                  TourCatalog.reverseSqlTableIgnorePk,
                  SizedBox(
                    height: 34,
                    child: TextField(
                      controller: _ignorePkCtrl,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'Consolas, monospace',
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: 'Ignorar PK (ignore_pk)',
                        labelStyle: const TextStyle(fontSize: 11),
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                        hintText: 'Ej. cd_campo1, cd_campo2',
                        hintStyle: TextStyle(
                          fontSize: 11,
                          color: widget.isDark
                              ? Colors.white38
                              : Colors.black38,
                        ),
                        prefixIcon: const Icon(
                          Icons.vpn_key_off_outlined,
                          size: 15,
                          color: Colors.deepOrangeAccent,
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 34,
                        ),
                        filled: true,
                        fillColor: inputFill,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        border: makeInputBorder(),
                        enabledBorder: makeInputBorder(),
                        focusedBorder: makeInputBorder(
                          color: Colors.deepOrangeAccent,
                          width: 1.2,
                        ),
                      ),
                      onChanged: (val) => widget.onChanged(
                        widget.table.copyWith(ignorePk: val.trim()),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),

        if (widget.table.dml == ReverseSqlDml.merge ||
            widget.table.dml == ReverseSqlDml.update) ...[
          const SizedBox(height: 10),
          ..._buildColumnsSection(
            tk: tk,
            inputFill: inputFill,
            borderColor: borderColor,
            makeInputBorder: makeInputBorder,
          ),
        ],
      ],
    ];
  }

  Color _scopeColor(ReverseSqlScopeKind kind) {
    switch (kind) {
      case ReverseSqlScopeKind.inValue:
        return Colors.deepPurpleAccent;
      case ReverseSqlScopeKind.filters:
        return Colors.blueAccent;
      case ReverseSqlScopeKind.notIns:
        return Colors.deepOrangeAccent;
      case ReverseSqlScopeKind.exists:
        return Colors.purpleAccent;
      case ReverseSqlScopeKind.sql:
        return Colors.teal;
    }
  }

  List<Widget> _buildColumnsSection({
    required ReverseSqlTableTourKeys? tk,
    required Color inputFill,
    required Color borderColor,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    final scopes = widget.table.resolveColumnScopes();
    final hasScopes = scopes.isNotEmpty;
    final isRequired = widget.table.dml == ReverseSqlDml.update;
    final headerTitle = hasScopes
        ? 'Columnas a actualizar por condición (${scopes.length})${isRequired ? ' *' : ''}'
        : (isRequired
              ? 'Columnas a actualizar por condición *'
              : 'Columnas a actualizar por condición (opcional)');

    return [
      _maybeTour(
        tk?.columns,
        TourCatalog.reverseSqlTableColumns,
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: widget.isDark
                ? Colors.teal.withValues(alpha: 0.06)
                : Colors.teal.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: Colors.teal.withValues(alpha: widget.isDark ? 0.28 : 0.22),
              width: 0.9,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.account_tree_outlined,
                    size: 15,
                    color: Colors.teal,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      headerTitle,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  if (widget.onDetectUpdatedColumns != null &&
                      scopes.length > 1)
                    SizedBox(
                      height: 26,
                      child: OutlinedButton.icon(
                        key: const ValueKey('detect_all_scope_columns_btn'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          visualDensity: VisualDensity.compact,
                          side: BorderSide(
                            color: Colors.teal.withValues(alpha: 0.5),
                          ),
                          foregroundColor: Colors.teal,
                        ),
                        onPressed: _isDetectingAllScopes
                            ? null
                            : () => _detectAllScopes(scopes),
                        icon: _isDetectingAllScopes
                            ? const SizedBox(
                                width: 12,
                                height: 12,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: Colors.teal,
                                ),
                              )
                            : const Icon(Icons.auto_fix_high_rounded, size: 13),
                        label: const Text(
                          'Detectar todos',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                hasScopes
                    ? 'Cada fila corresponde a un valor de IN o filtro configurado (filters, not_ins, exists, sql).'
                    : 'Sin condiciones definidas (ins, filters, not_ins, exists o sql). Configura las columnas generales a actualizar.',
                style: TextStyle(
                  fontSize: 10.5,
                  color: widget.isDark ? Colors.white60 : Colors.black54,
                ),
              ),
              const SizedBox(height: 8),
              if (!hasScopes)
                _ColumnsAutocompleteField(
                  controller: _colsCtrl,
                  focusNode: _colsFocusNode,
                  tableColumns: _tableColumns,
                  isDark: widget.isDark,
                  labelText: widget.table.dml == ReverseSqlDml.merge
                      ? 'Columnas a actualizar (columns - opcional)'
                      : 'Columnas a actualizar (columns) *',
                  hintText: 'Ej. cd_procedimiento_antes, in_matriz_certificado',
                  accentColor: Colors.teal,
                  inputFill: inputFill,
                  makeInputBorder: makeInputBorder,
                  isDetecting: _isDetectingColumns,
                  detectTooltip: _isDetectingColumns
                      ? 'Detectando columnas modificadas...'
                      : 'Detectar columnas modificadas vs ${widget.referenceAmbiente}',
                  detectButtonKey: const ValueKey('detect_updated_columns_btn'),
                  onDetectPressed: widget.onDetectUpdatedColumns == null
                      ? null
                      : () => _detectUpdatedColumns(
                          targetTable: widget.table,
                          isAuto: false,
                        ),
                  onChanged: (val) => widget.onChanged(
                    widget.table.copyWith(columns: val.trim()),
                  ),
                )
              else
                ...scopes.map((scope) {
                  final legacyFallback = widget.table.columnsByScope.isEmpty
                      ? (widget.table.columns?.trim() ?? '')
                      : '';
                  final ctrl = _scopeColsCtrls.putIfAbsent(
                    scope.scopeKey,
                    () => TextEditingController(
                      text:
                          widget.table.columnsForScope(scope.scopeKey) ??
                          legacyFallback,
                    ),
                  );
                  final fn = _scopeColsFocusNodes.putIfAbsent(
                    scope.scopeKey,
                    () => FocusNode(),
                  );
                  final color = _scopeColor(scope.kind);
                  final isDetectingScope = _detectingScopeKeys.contains(
                    scope.scopeKey,
                  );

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(
                                  alpha: widget.isDark ? 0.22 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: color.withValues(
                                    alpha: widget.isDark ? 0.5 : 0.35,
                                  ),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                scope.kind.badge,
                                style: TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                  color: color,
                                  fontFamily: 'Consolas, monospace',
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                scope.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  fontFamily: 'Consolas, monospace',
                                  color: widget.isDark
                                      ? Colors.white.withValues(alpha: 0.9)
                                      : Colors.black87,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        _ColumnsAutocompleteField(
                          fieldKey: ValueKey('scope_columns_${scope.scopeKey}'),
                          controller: ctrl,
                          focusNode: fn,
                          tableColumns: _tableColumns,
                          isDark: widget.isDark,
                          labelText: 'Columnas para ${scope.label}',
                          hintText:
                              'Ej. cd_procedimiento_antes, in_matriz_certificado',
                          accentColor: color,
                          inputFill: inputFill,
                          makeInputBorder: makeInputBorder,
                          isDetecting: isDetectingScope,
                          detectTooltip: isDetectingScope
                              ? 'Detectando columnas para ${scope.label}...'
                              : 'Detectar columnas modificadas para ${scope.label} vs ${widget.referenceAmbiente}',
                          detectButtonKey: ValueKey(
                            'detect_scope_columns_${scope.scopeKey}',
                          ),
                          onDetectPressed: widget.onDetectUpdatedColumns == null
                              ? null
                              : () => _detectUpdatedColumnsForScope(scope),
                          onChanged: (val) =>
                              _updateScopeColumns(scope.scopeKey, val),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _buildTab2Children({
    required ReverseSqlTableTourKeys? tk,
    required Color dmlColor,
    required Color inputFill,
    required OutlineInputBorder Function({Color? color, double width})
    makeInputBorder,
  }) {
    return [
      // PESTAÑA 2: Orden y Límite
      Row(
        children: [
          // ORDER BY
          Expanded(
            flex: 3,
            child: _maybeTour(
              tk?.orderBy,
              TourCatalog.reverseSqlTableOrderBy,
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'ORDER BY (Opcional):',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: widget.isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 32,
                    child: TextField(
                      controller: _orderByCtrl,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'Consolas, monospace',
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'ej. fe_alta DESC, cd_codigo ASC',
                        hintStyle: TextStyle(
                          fontSize: 11,
                          color: widget.isDark
                              ? Colors.white24
                              : Colors.black26,
                        ),
                        prefixIcon: const Icon(
                          Icons.sort_rounded,
                          size: 15,
                          color: Colors.blueGrey,
                        ),
                        filled: true,
                        fillColor: inputFill,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        border: makeInputBorder(),
                        enabledBorder: makeInputBorder(),
                        focusedBorder: makeInputBorder(
                          color: dmlColor,
                          width: 1.5,
                        ),
                      ),
                      onChanged: (val) {
                        widget.onChanged(
                          widget.table.copyWith(
                            orderBy: val.trim().isEmpty ? null : val.trim(),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          // LIMIT
          Expanded(
            flex: 1,
            child: _maybeTour(
              tk?.limit,
              TourCatalog.reverseSqlTableLimit,
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Límite Filas:',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: widget.isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 32,
                    child: TextField(
                      controller: _limitCtrl,
                      keyboardType: TextInputType.number,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'Consolas, monospace',
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'ej. 100',
                        hintStyle: TextStyle(
                          fontSize: 11,
                          color: widget.isDark
                              ? Colors.white24
                              : Colors.black26,
                        ),
                        prefixIcon: const Icon(
                          Icons.format_list_numbered_rounded,
                          size: 15,
                          color: Colors.blueGrey,
                        ),
                        filled: true,
                        fillColor: inputFill,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        border: makeInputBorder(),
                        enabledBorder: makeInputBorder(),
                        focusedBorder: makeInputBorder(
                          color: dmlColor,
                          width: 1.5,
                        ),
                      ),
                      onChanged: (val) {
                        final parsedInt = int.tryParse(val.trim());
                        widget.onChanged(
                          widget.table.copyWith(limit: parsedInt),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        'Define el orden de extracción y la cantidad máxima de filas a procesar desde la base de datos origen.',
        style: TextStyle(
          fontSize: 11,
          fontStyle: FontStyle.italic,
          color: widget.isDark ? Colors.white38 : Colors.black45,
        ),
      ),
    ];
  }
}

/// Elemento interno mutable para desacoplar las filas de filtros durante edición.
class _FilterItem {
  final int id;
  String key;
  String value;

  _FilterItem({required this.id, required this.key, required this.value});
}

class _FilterRow extends StatefulWidget {
  final String filterKey;
  final String filterValue;
  final bool isDark;
  final List<({String name, String dataType})> availableColumns;
  final String? hintValue;
  final String? labelValue;
  final IconData? valueIcon;
  final Color? valueAccentColor;
  final void Function(String key, String value) onUpdate;
  final VoidCallback onDelete;

  const _FilterRow({
    required this.filterKey,
    required this.filterValue,
    required this.isDark,
    this.availableColumns = const [],
    this.hintValue,
    this.labelValue,
    this.valueIcon,
    this.valueAccentColor,
    required this.onUpdate,
    required this.onDelete,
  });

  @override
  State<_FilterRow> createState() => _FilterRowState();
}

class _FilterRowState extends State<_FilterRow> {
  late final TextEditingController _keyCtrl;
  late final TextEditingController _valCtrl;
  late final FocusNode _keyFocusNode;
  late final FocusNode _valFocusNode;

  @override
  void initState() {
    super.initState();
    _keyCtrl = TextEditingController(text: widget.filterKey);
    _valCtrl = TextEditingController(text: widget.filterValue);
    _keyFocusNode = FocusNode();
    _valFocusNode = FocusNode();
  }

  @override
  void didUpdateWidget(_FilterRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.filterKey != _keyCtrl.text) {
      _keyCtrl.text = widget.filterKey;
    }
    if (widget.filterValue != _valCtrl.text) {
      _valCtrl.text = widget.filterValue;
    }
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    _valCtrl.dispose();
    _keyFocusNode.dispose();
    _valFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = widget.isDark
        ? const Color(0xFF33353F)
        : Colors.grey.shade300;
    final inputFill = widget.isDark ? const Color(0xFF16181D) : Colors.white;
    final valAccent = widget.valueAccentColor ?? Colors.lightBlueAccent;

    OutlineInputBorder makeInputBorder({Color? color, double width = 1.0}) {
      return OutlineInputBorder(
        borderRadius: BorderRadius.circular(6),
        borderSide: BorderSide(color: color ?? borderColor, width: width),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Campo: Columna con Autocompletado y Tipo de Dato
          SizedBox(
            width: 220,
            height: 32,
            child: RawAutocomplete<({String name, String dataType})>(
              textEditingController: _keyCtrl,
              focusNode: _keyFocusNode,
              optionsBuilder: (TextEditingValue textEditingValue) {
                if (widget.availableColumns.isEmpty) {
                  return const Iterable<
                    ({String name, String dataType})
                  >.empty();
                }
                final query = textEditingValue.text.trim().toUpperCase();
                return widget.availableColumns.where((col) {
                  return query.isEmpty ||
                      col.name.toUpperCase().contains(query);
                });
              },
              displayStringForOption: (option) => option.name,
              onSelected: (option) {
                _keyCtrl.text = option.name;
                widget.onUpdate(option.name, _valCtrl.text);
              },
              optionsViewBuilder: (context, onSelected, options) {
                return Align(
                  alignment: Alignment.topLeft,
                  child: Material(
                    elevation: 6,
                    borderRadius: BorderRadius.circular(8),
                    color: widget.isDark
                        ? const Color(0xFF25262E)
                        : Colors.white,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxHeight: 220,
                        maxWidth: 300,
                      ),
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        shrinkWrap: true,
                        itemCount: options.length,
                        separatorBuilder: (_, _) => Divider(
                          height: 1,
                          color: widget.isDark
                              ? Colors.white10
                              : Colors.black12,
                        ),
                        itemBuilder: (context, index) {
                          final opt = options.elementAt(index);
                          return _AutocompleteOptionTile(
                            index: index,
                            isDark: widget.isDark,
                            highlightColor: Colors.orangeAccent,
                            onTap: () => onSelected(opt),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.vpn_key_outlined,
                                  size: 13,
                                  color: Colors.orangeAccent,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    opt.name,
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      fontFamily: 'Consolas, monospace',
                                    ),
                                  ),
                                ),
                                if (opt.dataType.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.blue.withValues(
                                        alpha: widget.isDark ? 0.25 : 0.12,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(
                                        color: Colors.blue.withValues(
                                          alpha: widget.isDark ? 0.4 : 0.25,
                                        ),
                                        width: 0.8,
                                      ),
                                    ),
                                    child: Text(
                                      opt.dataType,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w500,
                                        color: widget.isDark
                                            ? Colors.lightBlueAccent
                                            : Colors.blue.shade700,
                                        fontFamily: 'Consolas, monospace',
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
              fieldViewBuilder:
                  (context, controller, focusNode, onFieldSubmitted) {
                    return TextField(
                      controller: controller,
                      focusNode: focusNode,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        fontFamily: 'Consolas, monospace',
                      ),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'ej. cd_procedimiento',
                        hintStyle: TextStyle(
                          fontSize: 11,
                          color: widget.isDark
                              ? Colors.white38
                              : Colors.black38,
                        ),
                        labelText: 'Columna',
                        labelStyle: const TextStyle(fontSize: 11),
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                        prefixIcon: const Icon(
                          Icons.vpn_key_outlined,
                          size: 14,
                          color: Colors.orangeAccent,
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 32,
                        ),
                        filled: true,
                        fillColor: inputFill,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        border: makeInputBorder(),
                        enabledBorder: makeInputBorder(),
                        focusedBorder: makeInputBorder(
                          color: Colors.orangeAccent,
                          width: 1.2,
                        ),
                      ),
                      onSubmitted: (_) => onFieldSubmitted(),
                      onChanged: (k) => widget.onUpdate(k, _valCtrl.text),
                    );
                  },
            ),
          ),
          const SizedBox(width: 8),
          // Campo: Condición / Filtro
          Expanded(
            child: SizedBox(
              height: 32,
              child: TextField(
                controller: _valCtrl,
                focusNode: _valFocusNode,
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'Consolas, monospace',
                ),
                decoration: InputDecoration(
                  isDense: true,
                  hintText:
                      widget.hintValue ??
                      "= 'VALOR', like '%test%' o in ('A','B')",
                  hintStyle: TextStyle(
                    fontSize: 11,
                    color: widget.isDark ? Colors.white38 : Colors.black38,
                  ),
                  labelText: widget.labelValue ?? 'Condición / Filtro (WHERE)',
                  labelStyle: const TextStyle(fontSize: 11),
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                  prefixIcon: Icon(
                    widget.valueIcon ?? Icons.filter_list_rounded,
                    size: 14,
                    color: valAccent,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 32,
                  ),
                  filled: true,
                  fillColor: inputFill,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  border: makeInputBorder(),
                  enabledBorder: makeInputBorder(),
                  focusedBorder: makeInputBorder(color: valAccent, width: 1.2),
                ),
                onChanged: (v) => widget.onUpdate(_keyCtrl.text, v),
              ),
            ),
          ),
          const SizedBox(width: 4),
          // Botón eliminar fila
          Tooltip(
            message: widget.labelValue != null
                ? 'Eliminar IN'
                : 'Eliminar filtro',
            child: InkWell(
              borderRadius: BorderRadius.circular(6),
              onTap: widget.onDelete,
              child: Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: borderColor, width: 0.8),
                  color: widget.isDark
                      ? Colors.redAccent.withValues(alpha: 0.08)
                      : Colors.red.shade50,
                ),
                child: const Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: Colors.redAccent,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ExistsRow extends StatefulWidget {
  final String value;
  final bool isDark;
  final Color inputFill;
  final Color borderSideColor;
  final ValueChanged<String> onChanged;
  final VoidCallback onDelete;

  const _ExistsRow({
    required this.value,
    required this.isDark,
    required this.inputFill,
    required this.borderSideColor,
    required this.onChanged,
    required this.onDelete,
  });

  @override
  State<_ExistsRow> createState() => _ExistsRowState();
}

class _ExistsRowState extends State<_ExistsRow> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focusNode = FocusNode();
  }

  @override
  void didUpdateWidget(_ExistsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  OutlineInputBorder _makeInputBorder({Color? color, double width = 1.0}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(
        color: color ?? widget.borderSideColor,
        width: width,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: SizedBox(
            height: 32,
            child: TextField(
              controller: _controller,
              focusNode: _focusNode,
              style: const TextStyle(
                fontSize: 12,
                fontFamily: 'Consolas, monospace',
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'SELECT 1 FROM otra_tabla WHERE...',
                hintStyle: TextStyle(
                  fontSize: 11,
                  color: widget.isDark ? Colors.white24 : Colors.black26,
                ),
                prefixIcon: const Icon(
                  Icons.code_rounded,
                  size: 15,
                  color: Colors.purpleAccent,
                ),
                filled: true,
                fillColor: widget.inputFill,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 8,
                ),
                border: _makeInputBorder(),
                enabledBorder: _makeInputBorder(),
                focusedBorder: _makeInputBorder(
                  color: Colors.purpleAccent,
                  width: 1.5,
                ),
              ),
              onChanged: widget.onChanged,
            ),
          ),
        ),
        const SizedBox(width: 6),
        IconButton(
          icon: const Icon(Icons.close_rounded, size: 16),
          color: Colors.redAccent,
          splashRadius: 16,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          tooltip: 'Eliminar subconsulta',
          onPressed: widget.onDelete,
        ),
      ],
    );
  }
}

/// Campo reutilizable con autocompletado de columnas separadas por coma
/// y botón opcional de autodetección contra el ambiente de referencia.
class _ColumnsAutocompleteField extends StatelessWidget {
  final Key? fieldKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final List<({String name, String dataType})> tableColumns;
  final bool isDark;
  final String labelText;
  final String hintText;
  final Color accentColor;
  final Color inputFill;
  final OutlineInputBorder Function({Color? color, double width})
  makeInputBorder;
  final bool isDetecting;
  final String detectTooltip;
  final Key? detectButtonKey;
  final VoidCallback? onDetectPressed;
  final ValueChanged<String> onChanged;

  const _ColumnsAutocompleteField({
    this.fieldKey,
    required this.controller,
    required this.focusNode,
    required this.tableColumns,
    required this.isDark,
    required this.labelText,
    required this.hintText,
    required this.accentColor,
    required this.inputFill,
    required this.makeInputBorder,
    required this.isDetecting,
    required this.detectTooltip,
    this.detectButtonKey,
    required this.onDetectPressed,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      child: RawAutocomplete<({String name, String dataType})>(
        textEditingController: controller,
        focusNode: focusNode,
        optionsBuilder: (TextEditingValue textEditingValue) {
          if (tableColumns.isEmpty) {
            return const Iterable<({String name, String dataType})>.empty();
          }
          final full = textEditingValue.text;
          final lastToken = full.split(',').last.trim().toUpperCase();
          return tableColumns.where((col) {
            return lastToken.isEmpty ||
                col.name.toUpperCase().contains(lastToken);
          });
        },
        displayStringForOption: (option) => option.name,
        onSelected: (option) {
          final full = controller.text;
          final parts = full.split(',');
          if (parts.isNotEmpty) {
            parts.removeLast();
          }
          parts.add(parts.isEmpty ? option.name : ' ${option.name}');
          final newText = parts.join(',');
          controller.text = newText;
          controller.selection = TextSelection.collapsed(
            offset: newText.length,
          );
          onChanged(newText.trim());
        },
        optionsViewBuilder: (context, onSelected, options) {
          return Align(
            alignment: Alignment.topLeft,
            child: Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(8),
              color: isDark ? const Color(0xFF25262E) : Colors.white,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxHeight: 220,
                  maxWidth: 320,
                ),
                child: ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  shrinkWrap: true,
                  itemCount: options.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    color: isDark ? Colors.white10 : Colors.black12,
                  ),
                  itemBuilder: (context, index) {
                    final opt = options.elementAt(index);
                    return _AutocompleteOptionTile(
                      index: index,
                      isDark: isDark,
                      highlightColor: accentColor,
                      onTap: () => onSelected(opt),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.view_column_outlined,
                            size: 13,
                            color: accentColor,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              opt.name,
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                fontFamily: 'Consolas, monospace',
                              ),
                            ),
                          ),
                          if (opt.dataType.isNotEmpty) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: accentColor.withValues(
                                  alpha: isDark ? 0.25 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: accentColor.withValues(
                                    alpha: isDark ? 0.4 : 0.25,
                                  ),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                opt.dataType,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                  color: isDark
                                      ? accentColor.withValues(alpha: 0.9)
                                      : accentColor,
                                  fontFamily: 'Consolas, monospace',
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          );
        },
        fieldViewBuilder: (context, ctrl, fn, onFieldSubmitted) {
          return TextField(
            key: fieldKey,
            controller: ctrl,
            focusNode: fn,
            style: const TextStyle(
              fontSize: 12,
              fontFamily: 'Consolas, monospace',
            ),
            decoration: InputDecoration(
              isDense: true,
              labelText: labelText,
              labelStyle: const TextStyle(fontSize: 11),
              floatingLabelBehavior: FloatingLabelBehavior.always,
              hintText: hintText,
              hintStyle: TextStyle(
                fontSize: 11,
                color: isDark ? Colors.white38 : Colors.black38,
              ),
              prefixIcon: Icon(
                Icons.view_column_outlined,
                size: 15,
                color: accentColor,
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 34,
              ),
              suffixIcon: onDetectPressed != null
                  ? Tooltip(
                      message: detectTooltip,
                      child: IconButton(
                        key: detectButtonKey,
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 34,
                        ),
                        icon: isDetecting
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: accentColor,
                                ),
                              )
                            : Icon(
                                Icons.auto_fix_high_rounded,
                                size: 15,
                                color: accentColor,
                              ),
                        onPressed: isDetecting ? null : onDetectPressed,
                      ),
                    )
                  : null,
              suffixIconConstraints: const BoxConstraints(
                minWidth: 32,
                minHeight: 34,
              ),
              filled: true,
              fillColor: inputFill,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 8,
              ),
              border: makeInputBorder(),
              enabledBorder: makeInputBorder(),
              focusedBorder: makeInputBorder(color: accentColor, width: 1.2),
            ),
            onSubmitted: (_) => onFieldSubmitted(),
            onChanged: onChanged,
          );
        },
      ),
    );
  }
}

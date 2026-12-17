import 'package:flutter/material.dart';
import '../../models/deploy_ticket.dart';
import '../../models/reverse_sql_config.dart';

/// Representa un artefacto seleccionable de un [DeployTicket], incluyendo
/// soporte para partes divididas (`split_file`) de configuraciones `RSQL`.
class DeployArtifactItem {
  final String nombre;
  final String categoria;
  final MaterialColor color;
  final int categoryIndex;
  final int nuOrden;
  final String? contenidoDirecto;
  final int? splitPart;
  final int totalParts;
  final bool isSplitTable;
  final List<String> groupTables;
  final bool initiallyExcluded;

  const DeployArtifactItem(
    this.nombre,
    this.categoria,
    this.color, {
    this.categoryIndex = 0,
    this.nuOrden = 1,
    this.contenidoDirecto,
    this.splitPart,
    this.totalParts = 1,
    this.isSplitTable = false,
    this.groupTables = const [],
    this.initiallyExcluded = false,
  });

  DeployArtifactItem copyWith({
    int? nuOrden,
    int? splitPart,
    int? totalParts,
    bool? isSplitTable,
    List<String>? groupTables,
    bool? initiallyExcluded,
  }) => DeployArtifactItem(
    nombre,
    categoria,
    color,
    categoryIndex: categoryIndex,
    nuOrden: nuOrden ?? this.nuOrden,
    contenidoDirecto: contenidoDirecto,
    splitPart: splitPart ?? this.splitPart,
    totalParts: totalParts ?? this.totalParts,
    isSplitTable: isSplitTable ?? this.isSplitTable,
    groupTables: groupTables ?? this.groupTables,
    initiallyExcluded: initiallyExcluded ?? this.initiallyExcluded,
  );

  String get selectionKey => splitPart != null
      ? '$categoria::$categoryIndex::$nombre#P$splitPart'
      : '$categoria::$categoryIndex::$nombre';

  String get orderIdentityKey {
    final base =
        '$categoria::${DeployTicketOrderItem.normalizeNameForIdentity(categoria, nombre)}';
    return (categoria == 'RSQL' && splitPart != null)
        ? '$base#P$splitPart'
        : base;
  }
}

/// Recolecta todos los artefactos de [ticket] respetando el orden de ejecución
/// resuelto (`resolvedExecutionOrder`) y expandiendo partes divididas de `RSQL`.
List<DeployArtifactItem> collectDeployTicketArtifacts(DeployTicket ticket) {
  final bucketsByKey = <String, List<DeployArtifactItem>>{};
  final rsqlByBaseKey = <String, DeployArtifactItem>{};
  final rsqlConfigCache = <String, ReverseSqlConfig>{};

  ReverseSqlConfig getRsqlConfig(DeployArtifactItem base) {
    return rsqlConfigCache.putIfAbsent(base.nombre, () {
      final raw = base.contenidoDirecto ?? '';
      if (raw.trim().isEmpty) return ReverseSqlConfig();
      try {
        return ReverseSqlConfig.parseYaml(raw);
      } catch (_) {
        return ReverseSqlConfig();
      }
    });
  }

  void addStrings(List<String> items, String category, MaterialColor color) {
    var idx = 0;
    for (final item in items) {
      final name = item.trim();
      if (name.isEmpty) continue;
      final idKey =
          '$category::${DeployTicketOrderItem.normalizeNameForIdentity(category, name)}';
      bucketsByKey
          .putIfAbsent(idKey, () => [])
          .add(DeployArtifactItem(name, category, color, categoryIndex: idx));
      idx++;
    }
  }

  void addScripts(
    List<DeployTicketScript> items,
    String category,
    MaterialColor color,
  ) {
    var idx = 0;
    for (final item in items) {
      final name = item.nombre.trim();
      if (name.isEmpty) continue;
      final idKey =
          '$category::${DeployTicketOrderItem.normalizeNameForIdentity(category, name)}';
      final art = DeployArtifactItem(
        name,
        category,
        color,
        categoryIndex: idx,
        contenidoDirecto: item.contenido,
      );
      if (category == 'RSQL') {
        rsqlByBaseKey.putIfAbsent(idKey, () => art);
      } else {
        bucketsByKey.putIfAbsent(idKey, () => []).add(art);
      }
      idx++;
    }
  }

  addStrings(ticket.reglasNegocio, 'RN', Colors.blue);
  addStrings(ticket.procedimientos, 'PROC', Colors.deepOrange);
  addStrings(ticket.paquetes, 'PCK', Colors.purple);
  addStrings(ticket.funciones, 'FUN', Colors.teal);
  addScripts(ticket.sql, 'SQL', Colors.amber);
  addScripts(ticket.reverseSql, 'RSQL', Colors.deepOrange);
  addStrings(ticket.objetos, 'OBJ', Colors.indigo);
  addStrings(ticket.triggers, 'TRG', Colors.cyan);
  addScripts(ticket.bloqueLogico, 'BLK', Colors.pink);

  final ordered = <DeployArtifactItem>[];
  for (final orderItem in ticket.resolvedExecutionOrder()) {
    final cat = orderItem.categoria.trim().toUpperCase();
    if (cat == 'RSQL') {
      final base = rsqlByBaseKey[orderItem.baseIdentityKey];
      if (base == null) continue;
      if (orderItem.splitPart != null) {
        final cfg = getRsqlConfig(base);
        final groups = cfg.fileGroups;
        final partIdx = orderItem.splitPart! - 1;
        final groupTables = (partIdx >= 0 && partIdx < groups.length)
            ? groups[partIdx]
            : const <ReverseSqlTableConfig>[];
        final isSplitTable =
            groupTables.length == 1 && groupTables.first.splitFile == true;
        ordered.add(
          base.copyWith(
            nuOrden: orderItem.nuOrden,
            splitPart: orderItem.splitPart,
            totalParts: groups.isEmpty ? 1 : groups.length,
            isSplitTable: isSplitTable,
            groupTables: groupTables.map((t) => t.name).toList(),
            initiallyExcluded: orderItem.excluido,
          ),
        );
      } else {
        ordered.add(
          base.copyWith(
            nuOrden: orderItem.nuOrden,
            initiallyExcluded: orderItem.excluido,
          ),
        );
      }
      continue;
    }

    final bucket = bucketsByKey[orderItem.baseIdentityKey];
    if (bucket != null && bucket.isNotEmpty) {
      final matched = bucket.removeAt(0);
      ordered.add(
        matched.copyWith(
          nuOrden: orderItem.nuOrden,
          initiallyExcluded: orderItem.excluido,
        ),
      );
    }
  }

  return ordered;
}

/// Construye el `ordenEjecucion` actualizado según [selectedArtifactKeys],
/// renumerando dinámicamente los elementos activos y marcando como excluidos
/// los no seleccionados.
List<DeployTicketOrderItem> buildDeployOrderItems({
  required List<DeployArtifactItem> allArtifacts,
  required Set<String> selectedArtifactKeys,
}) {
  var nextActiveOrder = 1;
  return [
    for (final art in allArtifacts)
      DeployTicketOrderItem(
        categoria: art.categoria,
        nombre: art.nombre,
        nuOrden: selectedArtifactKeys.contains(art.selectionKey)
            ? nextActiveOrder++
            : 0,
        splitPart: art.splitPart,
        excluido: !selectedArtifactKeys.contains(art.selectionKey),
      ),
  ];
}

/// Calcula el número de orden efectivo (`1..N`) para cada artefacto seleccionado.
Map<String, int> computeDynamicArtifactOrderByKey({
  required List<DeployArtifactItem> allArtifacts,
  required Set<String> selectedArtifactKeys,
}) {
  final map = <String, int>{};
  var nextActiveOrder = 1;
  for (final art in allArtifacts) {
    if (selectedArtifactKeys.contains(art.selectionKey)) {
      map[art.selectionKey] = nextActiveOrder++;
    }
  }
  return map;
}

/// Construye una copia filtrada de [ticket] conservando únicamente los
/// artefactos presentes en [selectedArtifactKeys] y actualizando `ordenEjecucion`.
DeployTicket buildFilteredDeployTicket({
  required DeployTicket ticket,
  required List<DeployArtifactItem> allArtifacts,
  required Set<String> selectedArtifactKeys,
}) {
  List<String> filterStrings(List<String> source, String category) {
    final result = <String>[];
    var idx = 0;
    for (final raw in source) {
      final name = raw.trim();
      if (name.isEmpty) continue;
      final key = '$category::$idx::$name';
      if (selectedArtifactKeys.contains(key)) {
        result.add(raw);
      }
      idx++;
    }
    return result;
  }

  List<DeployTicketScript> filterScripts(
    List<DeployTicketScript> source,
    String category,
  ) {
    final result = <DeployTicketScript>[];
    var idx = 0;
    for (final script in source) {
      final name = script.nombre.trim();
      if (name.isEmpty) continue;
      final key = '$category::$idx::$name';
      if (selectedArtifactKeys.contains(key)) {
        result.add(script);
      }
      idx++;
    }
    return result;
  }

  // Para RSQL, conservar el script .yaml padre si al menos una de sus partes
  // (o el archivo completo si no está dividido) está seleccionada.
  final selectedRsqlIndices = <int>{};
  for (final art in allArtifacts) {
    if (art.categoria == 'RSQL' &&
        selectedArtifactKeys.contains(art.selectionKey)) {
      selectedRsqlIndices.add(art.categoryIndex);
    }
  }
  final filteredRsql = <DeployTicketScript>[];
  var rsqlIdx = 0;
  for (final script in ticket.reverseSql) {
    if (script.nombre.trim().isEmpty) continue;
    if (selectedRsqlIndices.contains(rsqlIdx)) {
      filteredRsql.add(script);
    }
    rsqlIdx++;
  }

  return ticket.copyWith(
    reglasNegocio: filterStrings(ticket.reglasNegocio, 'RN'),
    procedimientos: filterStrings(ticket.procedimientos, 'PROC'),
    paquetes: filterStrings(ticket.paquetes, 'PCK'),
    funciones: filterStrings(ticket.funciones, 'FUN'),
    sql: filterScripts(ticket.sql, 'SQL'),
    reverseSql: filteredRsql,
    objetos: filterStrings(ticket.objetos, 'OBJ'),
    triggers: filterStrings(ticket.triggers, 'TRG'),
    bloqueLogico: filterScripts(ticket.bloqueLogico, 'BLK'),
    ordenEjecucion: buildDeployOrderItems(
      allArtifacts: allArtifacts,
      selectedArtifactKeys: selectedArtifactKeys,
    ),
  );
}

/// Panel reutilizable de selección de artefactos/scripts de un ticket de pase,
/// con el mismo diseño que `PushHotfixDialog`: contador, Seleccionar/Deseleccionar
/// todos, chips de filtro por categoría y listado con orden dinámico.
class DeployTicketArtifactSelectorPanel extends StatelessWidget {
  final List<DeployArtifactItem> allArtifacts;
  final Set<String> selectedArtifactKeys;
  final String? selectedCategoryFilter;
  final bool enabled;
  final String title;
  final String checkboxKeyPrefix;
  final double maxListHeight;
  final ValueChanged<String?> onCategoryFilterChanged;
  final void Function(DeployArtifactItem item, bool? selected) onToggleItem;
  final VoidCallback onSelectAll;
  final VoidCallback onDeselectAll;

  const DeployTicketArtifactSelectorPanel({
    super.key,
    required this.allArtifacts,
    required this.selectedArtifactKeys,
    required this.selectedCategoryFilter,
    required this.onCategoryFilterChanged,
    required this.onToggleItem,
    required this.onSelectAll,
    required this.onDeselectAll,
    this.enabled = true,
    this.title = 'Archivos / Scripts a exportar',
    this.checkboxKeyPrefix = 'export_artifact_checkbox',
    this.maxListHeight = 220,
  });

  Widget _badge(String text, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.4), width: 0.7),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9.5,
          fontWeight: FontWeight.bold,
          color: color.shade400,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark
        ? Colors.white.withValues(alpha: 0.03)
        : Colors.grey.shade50;
    final borderColor = isDark ? Colors.white12 : Colors.grey.shade300;

    final categories = <String>[];
    for (final art in allArtifacts) {
      if (!categories.contains(art.categoria)) {
        categories.add(art.categoria);
      }
    }

    final filteredArtifacts = selectedCategoryFilter == null
        ? allArtifacts
        : allArtifacts
              .where((a) => a.categoria == selectedCategoryFilter)
              .toList();

    final allSelected =
        allArtifacts.isNotEmpty &&
        selectedArtifactKeys.length == allArtifacts.length;
    final noneSelected = selectedArtifactKeys.isEmpty;
    final dynamicOrderMap = computeDynamicArtifactOrderByKey(
      allArtifacts: allArtifacts,
      selectedArtifactKeys: selectedArtifactKeys,
    );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                Icons.description_outlined,
                size: 16,
                color: Colors.teal.shade400,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '$title (${selectedArtifactKeys.length}/${allArtifacts.length}):',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (allArtifacts.isNotEmpty) ...[
                TextButton.icon(
                  onPressed: (!enabled || allSelected) ? null : onSelectAll,
                  icon: const Icon(Icons.done_all_rounded, size: 14),
                  label: const Text(
                    'Seleccionar todos',
                    style: TextStyle(fontSize: 11),
                  ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 4),
                TextButton.icon(
                  onPressed: (!enabled || noneSelected) ? null : onDeselectAll,
                  icon: const Icon(Icons.remove_done_rounded, size: 14),
                  label: const Text(
                    'Deseleccionar todos',
                    style: TextStyle(fontSize: 11),
                  ),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ],
          ),
          if (categories.length > 1) ...[
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  ChoiceChip(
                    label: Text(
                      'Todos (${allArtifacts.length})',
                      style: const TextStyle(fontSize: 10.5),
                    ),
                    selected: selectedCategoryFilter == null,
                    onSelected: enabled
                        ? (_) => onCategoryFilterChanged(null)
                        : null,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  for (final cat in categories) ...[
                    const SizedBox(width: 6),
                    ChoiceChip(
                      label: Text(
                        '$cat (${allArtifacts.where((a) => a.categoria == cat).length})',
                        style: const TextStyle(fontSize: 10.5),
                      ),
                      selected: selectedCategoryFilter == cat,
                      onSelected: enabled
                          ? (_) => onCategoryFilterChanged(cat)
                          : null,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          if (allArtifacts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No se han registrado artefactos en este ticket.',
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
            )
          else if (filteredArtifacts.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Sin coincidencias para el filtro aplicado.',
                style: TextStyle(
                  fontSize: 11,
                  fontStyle: FontStyle.italic,
                  color: isDark ? Colors.white54 : Colors.black54,
                ),
              ),
            )
          else
            Container(
              constraints: BoxConstraints(maxHeight: maxListHeight),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: filteredArtifacts.length,
                separatorBuilder: (_, _) => Divider(
                  height: 1,
                  color: borderColor.withValues(alpha: 0.5),
                ),
                itemBuilder: (context, idx) {
                  final art = filteredArtifacts[idx];
                  final isSelected = selectedArtifactKeys.contains(
                    art.selectionKey,
                  );
                  final effectiveOrder = dynamicOrderMap[art.selectionKey];
                  final isSplitPart =
                      art.categoria == 'RSQL' && art.splitPart != null;
                  final tablesSummary = art.groupTables
                      .map((t) => t.toUpperCase())
                      .join(', ');
                  return InkWell(
                    onTap: !enabled
                        ? null
                        : () => onToggleItem(art, !isSelected),
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 28,
                            height: 28,
                            child: Checkbox(
                              key: ValueKey(
                                '${checkboxKeyPrefix}_${art.orderIdentityKey}',
                              ),
                              value: isSelected,
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              onChanged: !enabled
                                  ? null
                                  : (val) => onToggleItem(art, val),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Container(
                            constraints: BoxConstraints(
                              minWidth: isSelected ? 28 : 54,
                            ),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? (isDark
                                        ? Colors.white10
                                        : Colors.grey.shade200)
                                  : Colors.orange.withValues(
                                      alpha: isDark ? 0.2 : 0.14,
                                    ),
                              borderRadius: BorderRadius.circular(4),
                              border: isSelected
                                  ? (isSplitPart
                                        ? Border.all(
                                            color: Colors.amber.withValues(
                                              alpha: 0.5,
                                            ),
                                            width: 0.7,
                                          )
                                        : null)
                                  : Border.all(
                                      color: Colors.orange.withValues(
                                        alpha: 0.45,
                                      ),
                                      width: 0.7,
                                    ),
                            ),
                            child: Text(
                              isSelected && effectiveOrder != null
                                  ? '#$effectiveOrder'
                                  : 'Excluido',
                              style: TextStyle(
                                fontSize: isSelected ? 10 : 9.5,
                                fontWeight: FontWeight.w700,
                                color: isSelected
                                    ? (isSplitPart
                                          ? (isDark
                                                ? Colors.amberAccent.shade100
                                                : Colors.amber.shade900)
                                          : (isDark
                                                ? Colors.white70
                                                : Colors.black87))
                                    : (isDark
                                          ? Colors.orange.shade200
                                          : Colors.orange.shade900),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Opacity(
                            opacity: isSelected ? 1.0 : 0.5,
                            child: _badge(art.categoria, art.color),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        art.nombre,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          fontFamily: 'Consolas, monospace',
                                          color: isSelected
                                              ? null
                                              : (isDark
                                                    ? Colors.white38
                                                    : Colors.black38),
                                          decoration: isSelected
                                              ? null
                                              : TextDecoration.lineThrough,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (isSplitPart) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1.5,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.amber.withValues(
                                            alpha: isDark ? 0.18 : 0.14,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                          border: Border.all(
                                            color: Colors.amber.withValues(
                                              alpha: 0.45,
                                            ),
                                            width: 0.7,
                                          ),
                                        ),
                                        child: Text(
                                          art.isSplitTable
                                              ? 'P${art.splitPart} · split_file'
                                              : 'P${art.splitPart} · lote',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w700,
                                            color: isDark
                                                ? Colors.amberAccent.shade100
                                                : Colors.amber.shade900,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                                if (isSplitPart && tablesSummary.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 1.5),
                                    child: Text(
                                      'Tablas: $tablesSummary',
                                      style: TextStyle(
                                        fontSize: 10,
                                        color: isDark
                                            ? Colors.white54
                                            : Colors.black54,
                                      ),
                                      overflow: TextOverflow.ellipsis,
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
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_monaco/flutter_monaco.dart';

import '../code_editor_panel.dart' show showEjecutarLlamadaWindow;
import '../object_source_page.dart' show kTypeColors;
import '../plsql_symbols.dart' show PlSqlSymbol, PlSqlSymbolKind;

/// Panel lateral de navegación para subprogramas y variables de paquetes/tipos
/// (PACKAGE / PACKAGE BODY).
///
/// Encapsula el filtrado por texto, el listado de funciones/procedimientos y
/// variables con su tipo de dato, y la acción de salto a la línea en Monaco.
class ObjectSourcePackageNav extends StatefulWidget {
  final List<({String name, String kind, int line})> subprograms;
  final List<({String name, String kind, int line})> specSubprograms;
  final List<PlSqlSymbol> variables;
  final List<PlSqlSymbol> specVariables;
  final String? activeSubprogram;
  final String objectType;
  final String objectName;
  final String ambiente;
  final bool isDark;
  final MonacoController? specCtrl;
  final TabController? tabCtrl;
  final ValueChanged<String> onSubprogramSelected;

  const ObjectSourcePackageNav({
    super.key,
    required this.subprograms,
    required this.specSubprograms,
    this.variables = const [],
    this.specVariables = const [],
    required this.activeSubprogram,
    required this.objectType,
    required this.objectName,
    required this.ambiente,
    required this.isDark,
    required this.specCtrl,
    required this.tabCtrl,
    required this.onSubprogramSelected,
  });

  @override
  State<ObjectSourcePackageNav> createState() => _ObjectSourcePackageNavState();
}

class _ObjectSourcePackageNavState extends State<ObjectSourcePackageNav> {
  final TextEditingController _navSearchCtrl = TextEditingController();
  bool _subprogramsExpanded = true;
  bool _variablesExpanded = true;

  @override
  void initState() {
    super.initState();
    widget.tabCtrl?.addListener(_onTabChanged);
  }

  @override
  void didUpdateWidget(covariant ObjectSourcePackageNav oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tabCtrl != widget.tabCtrl) {
      oldWidget.tabCtrl?.removeListener(_onTabChanged);
      widget.tabCtrl?.addListener(_onTabChanged);
    }
  }

  @override
  void dispose() {
    widget.tabCtrl?.removeListener(_onTabChanged);
    _navSearchCtrl.dispose();
    super.dispose();
  }

  void _onTabChanged() {
    if (mounted) setState(() {});
  }

  void _navigateToLine(int targetLine) {
    if (targetLine <= 0) return;
    widget.specCtrl?.revealLine(targetLine, center: true);
    widget.specCtrl?.runJavaScript(
      'try{'
      'var m=editor.getModel();'
      'editor.setSelection({'
      'startLineNumber:$targetLine,startColumn:1,'
      'endLineNumber:$targetLine,endColumn:m.getLineMaxColumn($targetLine)'
      '});'
      '}catch(e){}',
    );
  }

  void _navigateTo(({String name, String kind, int line}) sub) {
    final onSpec = widget.tabCtrl == null || widget.tabCtrl!.index == 0;
    final targetLine = onSpec
        ? (widget.specSubprograms
                  .where((s) => s.name.toUpperCase() == sub.name.toUpperCase())
                  .firstOrNull
                  ?.line ??
              sub.line)
        : sub.line;

    _navigateToLine(targetLine);
    widget.onSubprogramSelected(sub.name);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final border = widget.isDark
        ? const Color(0xFF3A3A3A)
        : const Color(0xFFDDE2EA);
    final typeColor = kTypeColors[widget.objectType] ?? const Color(0xFF0078D4);
    final query = _navSearchCtrl.text.trim().toLowerCase();
    final onSpec = widget.tabCtrl == null || widget.tabCtrl!.index == 0;
    final activeVars = onSpec
        ? (widget.specVariables.isNotEmpty
              ? widget.specVariables
              : widget.variables)
        : widget.variables;

    final filteredSubs = query.isEmpty
        ? widget.subprograms
        : widget.subprograms
              .where((s) => s.name.toLowerCase().contains(query))
              .toList();
    final filteredVars = query.isEmpty
        ? activeVars
        : activeVars.where((v) {
            final matchName = v.name.toLowerCase().contains(query);
            final matchType =
                v.dataType?.toLowerCase().contains(query) ?? false;
            return matchName || matchType;
          }).toList();

    final totalAll = widget.subprograms.length + activeVars.length;
    final totalFiltered = filteredSubs.length + filteredVars.length;

    return Container(
      width: 210,
      decoration: BoxDecoration(
        color: widget.isDark ? const Color(0xFF1E1F22) : cs.surfaceContainerLow,
        border: Border(right: BorderSide(color: border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: widget.isDark
                ? const Color(0xFF252526)
                : cs.surfaceContainerHighest,
            child: Row(
              children: [
                Icon(Icons.account_tree_outlined, size: 13, color: typeColor),
                const SizedBox(width: 6),
                Text(
                  activeVars.isNotEmpty ? 'Outline' : 'Subprogramas',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface,
                  ),
                ),
                const Spacer(),
                Text(
                  '$totalFiltered/$totalAll',
                  style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          // Search bar
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
            child: SizedBox(
              height: 28,
              child: TextField(
                controller: _navSearchCtrl,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 12, fontFamily: 'Consolas'),
                decoration: InputDecoration(
                  hintText: 'Filtrar…',
                  hintStyle: TextStyle(
                    fontSize: 12,
                    color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                  ),
                  prefixIcon: Icon(
                    Icons.search,
                    size: 14,
                    color: cs.onSurfaceVariant,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 28,
                    minHeight: 28,
                  ),
                  suffixIcon: _navSearchCtrl.text.isNotEmpty
                      ? GestureDetector(
                          onTap: () {
                            _navSearchCtrl.clear();
                            setState(() {});
                          },
                          child: Icon(
                            Icons.close,
                            size: 12,
                            color: cs.onSurfaceVariant,
                          ),
                        )
                      : null,
                  suffixIconConstraints: const BoxConstraints(
                    minWidth: 24,
                    minHeight: 28,
                  ),
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 6),
                  filled: true,
                  fillColor: widget.isDark
                      ? const Color(0xFF2D2D30)
                      : cs.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(6),
                    borderSide: BorderSide(
                      color: cs.outlineVariant,
                      width: 0.5,
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(6),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                      width: 0.5,
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(6),
                    borderSide: BorderSide(color: typeColor, width: 1.2),
                  ),
                ),
              ),
            ),
          ),
          // List
          Expanded(
            child: totalFiltered == 0
                ? Center(
                    child: Text(
                      'Sin resultados',
                      style: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.only(bottom: 6),
                    children: [
                      if (filteredSubs.isNotEmpty) ...[
                        if (activeVars.isNotEmpty)
                          _NavSectionHeader(
                            title: 'SUBPROGRAMAS',
                            count: filteredSubs.length,
                            expanded: _subprogramsExpanded,
                            onToggle: () => setState(
                              () =>
                                  _subprogramsExpanded = !_subprogramsExpanded,
                            ),
                          ),
                        if (_subprogramsExpanded || activeVars.isEmpty)
                          for (final sub in filteredSubs)
                            _buildSubprogramTile(context, cs, sub),
                      ],
                      if (filteredVars.isNotEmpty) ...[
                        _NavSectionHeader(
                          title: 'VARIABLES',
                          count: filteredVars.length,
                          expanded: _variablesExpanded,
                          onToggle: () => setState(
                            () => _variablesExpanded = !_variablesExpanded,
                          ),
                        ),
                        if (_variablesExpanded)
                          for (final v in filteredVars)
                            _buildVariableTile(context, cs, v),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSubprogramTile(
    BuildContext context,
    ColorScheme cs,
    ({String name, String kind, int line}) sub,
  ) {
    final isProcedure = sub.kind == 'PROCEDURE';
    final kindColor = isProcedure
        ? const Color(0xFFCA5010)
        : const Color(0xFF8764B8);
    final isActive = widget.activeSubprogram == sub.name;
    return InkWell(
      onTap: () => _navigateTo(sub),
      mouseCursor: SystemMouseCursors.click,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        decoration: BoxDecoration(
          color: isActive
              ? kindColor.withValues(alpha: 0.12)
              : Colors.transparent,
          border: Border(
            left: BorderSide(
              color: isActive ? kindColor : Colors.transparent,
              width: 2,
            ),
          ),
        ),
        padding: EdgeInsets.fromLTRB(isActive ? 6 : 8, 5, 8, 5),
        child: Row(
          children: [
            Container(
              width: 20,
              height: 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: kindColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                isProcedure ? 'P' : 'F',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: kindColor,
                ),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Tooltip(
                message: sub.name,
                waitDuration: const Duration(milliseconds: 600),
                child: Text(
                  sub.name,
                  style: TextStyle(
                    fontSize: 12,
                    fontFamily: 'Consolas',
                    fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            Text(
              '${sub.line}',
              style: TextStyle(
                fontSize: 10,
                color: cs.onSurfaceVariant.withValues(
                  alpha: isActive ? 0.8 : 0.5,
                ),
                fontFamily: 'Consolas',
              ),
            ),
            const SizedBox(width: 4),
            Tooltip(
              message: 'Ejecutar ${widget.objectName}.${sub.name}',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  showEjecutarLlamadaWindow(
                    context,
                    ambiente: widget.ambiente,
                    objeto: '${widget.objectName}.${sub.name}',
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.all(3.0),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    size: 14,
                    color: kindColor,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVariableTile(
    BuildContext context,
    ColorScheme cs,
    PlSqlSymbol v,
  ) {
    final isConstant = v.kind == PlSqlSymbolKind.constant;
    final badgeColor = isConstant
        ? const Color(0xFF008272)
        : const Color(0xFF2B88D8);
    final hasType = v.dataType != null && v.dataType!.isNotEmpty;
    final tooltipMsg = StringBuffer(v.name);
    if (hasType) tooltipMsg.write(' : ${v.dataType}');
    if (v.scope != null && v.scope!.isNotEmpty) {
      tooltipMsg.write(' (${v.scope})');
    }

    return InkWell(
      onTap: () => _navigateToLine(v.line),
      mouseCursor: SystemMouseCursors.click,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Row(
          children: [
            Container(
              width: 20,
              height: 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: badgeColor.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                isConstant ? 'C' : 'V',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: badgeColor,
                ),
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Tooltip(
                message: tooltipMsg.toString(),
                waitDuration: const Duration(milliseconds: 500),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      v.name,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: 'Consolas',
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                    if (hasType)
                      Text(
                        v.dataType!,
                        style: TextStyle(
                          fontSize: 10,
                          fontFamily: 'Consolas',
                          color: cs.onSurfaceVariant.withValues(alpha: 0.72),
                        ),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                  ],
                ),
              ),
            ),
            if (v.line > 0) ...[
              const SizedBox(width: 4),
              Text(
                '${v.line}',
                style: TextStyle(
                  fontSize: 10,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                  fontFamily: 'Consolas',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NavSectionHeader extends StatelessWidget {
  final String title;
  final int count;
  final bool expanded;
  final VoidCallback onToggle;

  const _NavSectionHeader({
    required this.title,
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onToggle,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 6, 8, 2),
        child: Row(
          children: [
            Icon(
              expanded ? Icons.expand_more : Icons.chevron_right,
              size: 13,
              color: cs.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(width: 2),
            Text(
              title,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                letterSpacing: 0.6,
              ),
            ),
            const SizedBox(width: 4),
            Text(
              '($count)',
              style: TextStyle(
                fontSize: 9,
                color: cs.onSurfaceVariant.withValues(alpha: 0.45),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

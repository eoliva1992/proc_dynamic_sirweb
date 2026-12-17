import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/schema_source_search.dart';
import '../services/schema_recents_service.dart';
import '../services/schema_service.dart';
import '../services/tour_service.dart';
import 'code_editor_panel.dart' show showEjecutarLlamadaWindow;
import 'constellation_background.dart';
import 'guided_tour/tour_catalog.dart';
import 'guided_tour/tour_host.dart';
import 'guided_tour/tour_tooltip_card.dart';
import 'schema_object_details_sheet.dart';
import 'source_float_window.dart' show openSourceWindow;

const _kTiposInvocables = {'PROCEDURE', 'FUNCTION', 'PACKAGE'};

const _kSourceTypes = {
  'PROCEDURE',
  'FUNCTION',
  'PACKAGE',
  'TYPE',
  'VIEW',
  'TABLE',
};

const _kTypeColors = {
  'TABLE': Color(0xFF0078D4),
  'VIEW': Color(0xFF107C10),
  'PROCEDURE': Color(0xFFCA5010),
  'FUNCTION': Color(0xFF8764B8),
  'PACKAGE': Color(0xFFC19C00),
  'TYPE': Color(0xFF2E7D9E),
};
const _kTypeIcons = {
  'TABLE': Icons.table_chart_outlined,
  'VIEW': Icons.visibility_outlined,
  'PROCEDURE': Icons.code_rounded,
  'FUNCTION': Icons.functions_rounded,
  'PACKAGE': Icons.inventory_2_outlined,
  'TYPE': Icons.data_object_outlined,
};

class _PaletteItem {
  final String name;
  final String type;
  final String owner;
  final bool isRecent;
  final bool isSourceMatch;
  final int? line;
  final String? matchedText;
  final int? matchCount;

  const _PaletteItem({
    required this.name,
    required this.type,
    this.owner = '',
    this.isRecent = false,
    this.isSourceMatch = false,
    this.line,
    this.matchedText,
    this.matchCount,
  });
}

/// Abre la command palette de esquema (estilo VS Code) para búsqueda rápida.
Future<void> showSchemaCommandPalette(
  BuildContext context, {
  required String ambiente,
}) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'schema-palette',
    barrierColor: Colors.black.withValues(alpha: 0.42),
    transitionDuration: const Duration(milliseconds: 140),
    transitionBuilder: (ctx, anim, _, child) => FadeTransition(
      opacity: anim,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, -0.04),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: anim, curve: Curves.easeOut)),
        child: child,
      ),
    ),
    pageBuilder: (ctx, _, anim2) => _SchemaCommandPalette(ambiente: ambiente),
  );
}

class _SchemaCommandPalette extends StatefulWidget {
  final String ambiente;
  const _SchemaCommandPalette({required this.ambiente});

  @override
  State<_SchemaCommandPalette> createState() => _SchemaCommandPaletteState();
}

class _SchemaCommandPaletteState extends State<_SchemaCommandPalette> {
  final _ctrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  String _query = '';
  List<SchemaObjectRef>? _recents;
  SchemaMetadata? _meta;
  Timer? _debounce;
  Timer? _sourceDebounce;
  int _focusedIdx = 0;
  final _scrollCtrl = ScrollController();

  // Búsqueda en código fuente del servidor
  bool _sourceLoading = false;
  SchemaSourceSearchResult _sourceResult = const SchemaSourceSearchResult();
  String _lastSearchedSourceText = '';

  @override
  void initState() {
    super.initState();
    _meta = SchemaService.instance.getCached(ambiente: widget.ambiente);
    _loadRecents();
    _ctrl.addListener(_onQueryChanged);
    // Asegurar autofocus en el campo de texto del buscador
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _searchFocusNode.dispose();
    _debounce?.cancel();
    _sourceDebounce?.cancel();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onQueryChanged() {
    _debounce?.cancel();
    _sourceDebounce?.cancel();

    _debounce = Timer(const Duration(milliseconds: 80), () {
      if (mounted) {
        setState(() {
          _query = _ctrl.text.trim().toLowerCase();
          _focusedIdx = 0;
        });
      }
    });

    final currentText = _ctrl.text.trim();
    if (currentText.length >= 3) {
      _sourceDebounce = Timer(const Duration(milliseconds: 400), () {
        _searchSource(currentText);
      });
    } else {
      if (_sourceResult.isNotEmpty || _sourceLoading) {
        setState(() {
          _sourceLoading = false;
          _sourceResult = const SchemaSourceSearchResult();
          _lastSearchedSourceText = '';
        });
      }
    }
  }

  Future<void> _searchSource(String text) async {
    if (text == _lastSearchedSourceText) return;
    if (!mounted) return;

    setState(() {
      _sourceLoading = true;
    });

    try {
      final res = await SchemaService.instance.searchSource(
        texto: text,
        ambiente: widget.ambiente,
        maxResultados: 100,
      );
      if (!mounted) return;
      if (_ctrl.text.trim() == text) {
        setState(() {
          _sourceResult = res;
          _lastSearchedSourceText = text;
          _sourceLoading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _sourceLoading = false;
        });
      }
    }
  }

  Future<void> _loadRecents() async {
    final r = await SchemaRecentsService.instance.getRecents(
      ambiente: widget.ambiente,
    );
    if (mounted) setState(() => _recents = r);
  }

  List<_PaletteItem> get _results {
    if (_query.isEmpty) {
      return (_recents ?? [])
          .map(
            (r) => _PaletteItem(
              name: r.name,
              type: r.type,
              owner: r.owner,
              isRecent: true,
            ),
          )
          .toList();
    }
    final meta = _meta;
    if (meta == null) return [];
    final results = <_PaletteItem>[];
    for (final t in meta.tables) {
      if (t.toLowerCase().contains(_query)) {
        results.add(_PaletteItem(name: t, type: 'TABLE'));
      }
    }
    for (final v in meta.views) {
      if (v.toLowerCase().contains(_query)) {
        results.add(_PaletteItem(name: v, type: 'VIEW'));
      }
    }
    for (final o in meta.objects) {
      if (o.name.toLowerCase().contains(_query)) {
        results.add(_PaletteItem(name: o.name, type: o.type, owner: o.owner));
      }
    }
    final nameResults = results.take(60).toList();

    // Incorporar resultados de búsqueda en fuente Oracle
    if (_query.isNotEmpty && _sourceResult.isNotEmpty) {
      // Si la búsqueda por nombre no devolvió nada, sugerir los objetos directamente
      if (nameResults.isEmpty && _sourceResult.objects.isNotEmpty) {
        for (final obj in _sourceResult.objects) {
          nameResults.add(
            _PaletteItem(
              name: obj.name,
              type: obj.objectType,
              owner: obj.owner,
              isSourceMatch: true,
              line: obj.firstLine,
              matchCount: obj.matchCount,
            ),
          );
        }
      }

      // Añadir detalle de líneas individuales encontradas
      for (final m in _sourceResult.matches.take(30)) {
        nameResults.add(
          _PaletteItem(
            name: m.name,
            type: m.objectType,
            owner: m.owner,
            isSourceMatch: true,
            line: m.line,
            matchedText: m.text,
          ),
        );
      }
    }

    return nameResults;
  }

  void _select(_PaletteItem item) {
    if (!mounted) return;
    // Capturamos el Navigator ANTES del pop: tras cerrar la paleta este
    // contexto queda desactivado y cualquier lookup de ancestro es inseguro.
    final navigator = Navigator.of(context);
    navigator.pop();
    SchemaRecentsService.instance.addRecent(
      SchemaObjectRef(
        name: item.name,
        type: item.type,
        owner: item.owner,
        ambiente: widget.ambiente,
      ),
    );

    if (item.isSourceMatch && item.line != null) {
      final effectiveType = item.type.toUpperCase() == 'PACKAGE BODY'
          ? 'PACKAGE'
          : item.type;
      final term = _query.trim();
      openSourceWindow(
        navigator.context,
        name: item.name,
        objectType: effectiveType,
        ambiente: widget.ambiente,
        initialLine: item.line,
        initialSearchTerm: term.isNotEmpty ? term : null,
      );
    } else {
      showObjectDetails(
        navigator.context,
        name: item.name,
        type: item.type,
        ambiente: widget.ambiente,
      );
    }
  }

  void _abrirFuente(_PaletteItem item) {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    navigator.pop();
    SchemaRecentsService.instance.addRecent(
      SchemaObjectRef(
        name: item.name,
        type: item.type,
        owner: item.owner,
        ambiente: widget.ambiente,
      ),
    );
    final effectiveType = item.type.toUpperCase() == 'PACKAGE BODY'
        ? 'PACKAGE'
        : item.type;
    final term = _query.trim();
    openSourceWindow(
      navigator.context,
      name: item.name,
      objectType: effectiveType,
      ambiente: widget.ambiente,
      initialLine: item.line,
      initialSearchTerm: term.isNotEmpty ? term : null,
    );
  }

  Future<void> _limpiarRecientes() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        titlePadding: EdgeInsets.zero,
        title: const ConstellationDialogTitle(child: Text('Limpiar recientes')),
        content: const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            '¿Eliminar todo el historial de recientes del ambiente actual?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await SchemaRecentsService.instance.clearRecents(ambiente: widget.ambiente);
    if (!mounted) return;
    await _loadRecents();
    if (mounted) {
      setState(() {
        _focusedIdx = 0;
      });
    }
  }

  void _ejecutar(_PaletteItem item) {
    if (!mounted) return;
    final navigator = Navigator.of(context);
    navigator.pop();
    SchemaRecentsService.instance.addRecent(
      SchemaObjectRef(
        name: item.name,
        type: item.type,
        owner: item.owner,
        ambiente: widget.ambiente,
      ),
    );
    showEjecutarLlamadaWindow(
      navigator.context,
      ambiente: widget.ambiente,
      objeto: item.name,
    );
  }

  bool _handleKeyEvent(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final items = _results;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        setState(
          () => _focusedIdx = (_focusedIdx + 1).clamp(0, items.length - 1),
        );
        _scrollToFocused(items.length);
        return true;
      case LogicalKeyboardKey.arrowUp:
        setState(
          () => _focusedIdx = (_focusedIdx - 1).clamp(0, items.length - 1),
        );
        _scrollToFocused(items.length);
        return true;
      case LogicalKeyboardKey.enter:
        if (_focusedIdx >= 0 && _focusedIdx < items.length) {
          _select(items[_focusedIdx]);
        }
        return true;
    }
    return false;
  }

  void _scrollToFocused(int total) {
    if (total == 0) return;
    final rowH = 38.0;
    final target = _focusedIdx * rowH;
    _scrollCtrl.animateTo(
      target.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
      duration: const Duration(milliseconds: 80),
      curve: Curves.easeOut,
    );
  }

  final GlobalKey _tourSearchKey = GlobalKey();
  final GlobalKey _tourResultsKey = GlobalKey();
  VoidCallback? _startTourCallback;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final items = _results;

    return TourHost(
      scope: TourScope.schemaCommandPalette,
      welcomeStep: TourCatalog.welcomeSchemaPalette,
      keysProvider: () => [_tourSearchKey, _tourResultsKey],
      builder: (showcaseCtx, startTour) {
        _startTourCallback = startTour;
        return Center(
          child: Material(
            color: Colors.transparent,
            child: Focus(
              onKeyEvent: (node, event) {
                if (_handleKeyEvent(event)) {
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: Container(
                width: 620,
                constraints: const BoxConstraints(maxHeight: 500),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1E1E1E) : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: isDark ? 0.55 : 0.18,
                      ),
                      blurRadius: 48,
                      offset: const Offset(0, 16),
                    ),
                  ],
                  border: Border.all(
                    color: isDark
                        ? const Color(0xFF3A3A3A)
                        : const Color(0xFFDDE2EA),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GuidedShowcase(
                      showcaseKey: _tourSearchKey,
                      step: TourCatalog.paletteInput,
                      targetPadding: EdgeInsets.zero,
                      child: _buildSearchField(isDark),
                    ),
                    Divider(
                      height: 1,
                      color: isDark
                          ? const Color(0xFF3A3A3A)
                          : const Color(0xFFE8E8E8),
                    ),
                    GuidedShowcase(
                      showcaseKey: _tourResultsKey,
                      step: TourCatalog.paletteResults,
                      targetPadding: EdgeInsets.zero,
                      child: items.isEmpty && _query.isEmpty
                          ? _buildEmptyState(isDark)
                          : items.isEmpty
                          ? _buildNoResults(isDark)
                          : _buildList(items, isDark),
                    ),
                    _buildFooter(isDark),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSearchField(bool isDark) {
    return ConstellationHeader(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(12)),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _ctrl,
              focusNode: _searchFocusNode,
              autofocus: true,
              style: TextStyle(
                fontSize: 14,
                fontFamily: 'Consolas',
                color: isDark ? const Color(0xFFD4D4D4) : Colors.black87,
              ),
              decoration: InputDecoration(
                hintText: 'Buscar tablas, vistas, procedimientos...',
                hintStyle: TextStyle(
                  fontSize: 13,
                  color: isDark ? Colors.white38 : Colors.black38,
                  fontFamily: 'Consolas',
                ),
                prefixIcon: Icon(
                  Icons.search_rounded,
                  size: 20,
                  color: isDark ? Colors.white38 : Colors.black38,
                ),
                suffixIcon: _query.isNotEmpty
                    ? IconButton(
                        icon: Icon(
                          Icons.clear,
                          size: 16,
                          color: isDark ? Colors.white38 : Colors.black38,
                        ),
                        onPressed: () {
                          _ctrl.clear();
                          setState(() => _query = '');
                        },
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                      )
                    : null,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: isDark
                    ? const Color(0xFF2D2D2D)
                    : const Color(0xFFF5F7FA),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          TourHelpButton(
            onPressed: () => _startTourCallback?.call(),
            tooltip: 'Ver guía de la paleta de objetos',
            style: TourHelpButtonStyle.headerAdaptive,
          ),
        ],
      ),
    );
  }

  Widget _buildList(List<_PaletteItem> items, bool isDark) {
    String? lastType;
    final rows = <Widget>[];

    if (_query.isEmpty && items.isNotEmpty) {
      rows.add(
        _sectionLabel(
          'RECIENTES',
          isDark,
          action: Tooltip(
            message: 'Limpiar recientes',
            child: InkWell(
              onTap: _limpiarRecientes,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: Icon(
                  Icons.delete_sweep_outlined,
                  size: 14,
                  color: isDark ? Colors.white38 : Colors.black45,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final hasOnlySourceMatches =
        _query.isNotEmpty && items.every((i) => i.isSourceMatch);
    bool didAddDidYouMeanSection = false;
    bool didAddContentSection = false;

    for (int i = 0; i < items.length; i++) {
      final item = items[i];

      if (_query.isNotEmpty) {
        if (hasOnlySourceMatches && !didAddDidYouMeanSection) {
          rows.add(_sectionDidYouMean(isDark));
          didAddDidYouMeanSection = true;
        } else if (!hasOnlySourceMatches &&
            item.isSourceMatch &&
            !didAddContentSection) {
          rows.add(_sectionLabel('COINCIDENCIAS EN CÓDIGO FUENTE', isDark));
          didAddContentSection = true;
        } else if (!item.isSourceMatch && item.type != lastType) {
          rows.add(_sectionLabel(item.type, isDark));
          lastType = item.type;
        }
      }

      rows.add(_buildRow(item, i, isDark));
    }

    return Flexible(
      child: ListView(
        controller: _scrollCtrl,
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 4),
        children: rows,
      ),
    );
  }

  Widget _sectionDidYouMean(bool isDark) {
    return Container(
      margin: const EdgeInsets.fromLTRB(10, 8, 10, 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF0078D4).withValues(alpha: isDark ? 0.16 : 0.08),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: const Color(
            0xFF0078D4,
          ).withValues(alpha: isDark ? 0.35 : 0.25),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.lightbulb_outline_rounded,
            size: 15,
            color: Color(0xFF0078D4),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '¿Quizás quisiste decir...? (Coincidencias en código)',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: isDark
                    ? const Color(0xFF90CAFF)
                    : const Color(0xFF005A9E),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String label, bool isDark, {Widget? action}) {
    final color = _kTypeColors[label];
    final icon = color != null ? _kTypeIcons[label] : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
      child: Row(
        children: [
          if (icon != null && color != null) ...[
            Icon(icon, size: 11, color: color.withValues(alpha: 0.7)),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.9,
              color: isDark ? Colors.white38 : Colors.black38,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Divider(
              height: 1,
              color: isDark ? const Color(0xFF3A3A3A) : const Color(0xFFEEEEEE),
            ),
          ),
          if (action != null) ...[const SizedBox(width: 6), action],
        ],
      ),
    );
  }

  Widget _buildRow(_PaletteItem item, int idx, bool isDark) {
    final color = _kTypeColors[item.type] ?? Colors.grey;
    final icon = _kTypeIcons[item.type] ?? Icons.storage_outlined;
    final isSelected = idx == _focusedIdx;

    return Material(
      color: isSelected
          ? (isDark ? const Color(0xFF094771) : const Color(0xFFE5F2FF))
          : Colors.transparent,
      child: InkWell(
        onTap: () => _select(item),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 7, 14, 7),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Icon(
                  item.isSourceMatch ? Icons.data_object_rounded : icon,
                  size: 13,
                  color: color,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: _HighlightedText(
                            text: item.name,
                            query: _query,
                            isDark: isDark,
                          ),
                        ),
                        if (item.line != null) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? Colors.white10
                                  : Colors.black.withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              'L${item.line}',
                              style: TextStyle(
                                fontSize: 10,
                                fontFamily: 'Consolas',
                                fontWeight: FontWeight.bold,
                                color: isDark
                                    ? Colors.cyanAccent.shade100
                                    : const Color(0xFF0078D4),
                              ),
                            ),
                          ),
                        ],
                        if (item.matchCount != null &&
                            item.matchCount! > 1) ...[
                          const SizedBox(width: 6),
                          Text(
                            '(${item.matchCount} coincidencias)',
                            style: TextStyle(
                              fontSize: 10,
                              color: isDark ? Colors.white38 : Colors.black38,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (item.matchedText != null &&
                        item.matchedText!.trim().isNotEmpty) ...[
                      const SizedBox(height: 2),
                      _HighlightedText(
                        text: item.matchedText!.trim(),
                        query: _query,
                        isDark: isDark,
                        fontSize: 11,
                        textColor: isDark ? Colors.white54 : Colors.black54,
                      ),
                    ],
                  ],
                ),
              ),
              if (item.isRecent) ...[
                Icon(
                  Icons.history,
                  size: 13,
                  color: isDark
                      ? Colors.white24
                      : Colors.black.withValues(alpha: 0.24),
                ),
                const SizedBox(width: 6),
              ],
              if (_kSourceTypes.contains(item.type)) ...[
                Tooltip(
                  message: 'Ver fuente',
                  child: InkWell(
                    onTap: () => _abrirFuente(item),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: Icon(
                        Icons.description_outlined,
                        size: 15,
                        color: color,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              if (_kTiposInvocables.contains(item.type)) ...[
                Tooltip(
                  message: 'Ejecutar (Ctrl+Shift+E)',
                  child: InkWell(
                    onTap: () => _ejecutar(item),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 15,
                        color: color,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(
                    color: color.withValues(alpha: 0.35),
                    width: 0.7,
                  ),
                ),
                child: Text(
                  item.type,
                  style: TextStyle(
                    fontSize: 9,
                    color: color,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool isDark) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.history_toggle_off_outlined,
          size: 32,
          color: isDark ? Colors.white24 : Colors.black26,
        ),
        const SizedBox(height: 10),
        Text(
          'Sin objetos visitados recientemente',
          style: TextStyle(
            fontSize: 13,
            color: isDark ? Colors.white38 : Colors.black38,
          ),
        ),
      ],
    ),
  );

  Widget _buildNoResults(bool isDark) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_sourceLoading) ...[
          const SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 12),
          Text(
            'Buscando en el código fuente...',
            style: TextStyle(
              fontSize: 12,
              fontStyle: FontStyle.italic,
              color: isDark ? Colors.white54 : Colors.black54,
            ),
          ),
        ] else ...[
          Icon(
            Icons.search_off_rounded,
            size: 28,
            color: isDark ? Colors.white24 : Colors.black26,
          ),
          const SizedBox(height: 8),
          Text(
            'Sin resultados para "$_query"',
            style: TextStyle(
              fontSize: 13,
              color: isDark ? Colors.white38 : Colors.black38,
            ),
          ),
        ],
      ],
    ),
  );

  Widget _buildFooter(bool isDark) {
    final borderColor = isDark
        ? const Color(0xFF3A3A3A)
        : const Color(0xFFE8E8E8);
    final bg = isDark ? const Color(0xFF252526) : const Color(0xFFF5F7FA);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: borderColor)),
        color: bg,
        borderRadius: const BorderRadius.only(
          bottomLeft: Radius.circular(12),
          bottomRight: Radius.circular(12),
        ),
      ),
      child: Row(
        children: [
          _footerKey('↑↓', 'navegar', isDark),
          const SizedBox(width: 12),
          _footerKey('↵', 'abrir', isDark),
          const SizedBox(width: 12),
          _footerKey('Esc', 'cerrar', isDark),
          if (_sourceLoading) ...[
            const SizedBox(width: 16),
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.5),
            ),
            const SizedBox(width: 6),
            Text(
              'Buscando en código...',
              style: TextStyle(
                fontSize: 10,
                fontStyle: FontStyle.italic,
                color: isDark ? Colors.white54 : Colors.black54,
              ),
            ),
          ],
          const Spacer(),
          Text(
            widget.ambiente,
            style: TextStyle(
              fontSize: 10,
              color: isDark ? Colors.white38 : Colors.black38,
            ),
          ),
        ],
      ),
    );
  }

  Widget _footerKey(String key, String label, bool isDark) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.grey.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: Colors.grey.withValues(alpha: 0.3)),
        ),
        child: Text(
          key,
          style: TextStyle(
            fontSize: 10,
            fontFamily: 'Consolas',
            color: isDark ? Colors.white70 : Colors.black54,
          ),
        ),
      ),
      const SizedBox(width: 4),
      Text(
        label,
        style: TextStyle(
          fontSize: 10,
          color: isDark ? Colors.white38 : Colors.black38,
        ),
      ),
    ],
  );
}

// ── Texto con porción coincidente resaltada ──────────────────────────────────

class _HighlightedText extends StatelessWidget {
  final String text;
  final String query;
  final bool isDark;
  final double fontSize;
  final Color? textColor;

  const _HighlightedText({
    required this.text,
    required this.query,
    required this.isDark,
    this.fontSize = 13,
    this.textColor,
  });

  @override
  Widget build(BuildContext context) {
    final baseColor =
        textColor ?? (isDark ? const Color(0xFFD4D4D4) : Colors.black87);
    final highlightColor = const Color(0xFF0078D4);

    if (query.isEmpty) {
      return Text(
        text,
        style: TextStyle(
          fontSize: fontSize,
          fontFamily: 'Consolas',
          color: baseColor,
          fontWeight: FontWeight.w500,
        ),
        overflow: TextOverflow.ellipsis,
      );
    }

    final lower = text.toLowerCase();
    final idx = lower.indexOf(query.toLowerCase());
    if (idx < 0) {
      return Text(
        text,
        style: TextStyle(
          fontSize: fontSize,
          fontFamily: 'Consolas',
          color: baseColor,
          fontWeight: FontWeight.w500,
        ),
        overflow: TextOverflow.ellipsis,
      );
    }

    return Text.rich(
      TextSpan(
        children: [
          if (idx > 0) TextSpan(text: text.substring(0, idx)),
          TextSpan(
            text: text.substring(idx, idx + query.length),
            style: TextStyle(
              color: highlightColor,
              fontWeight: FontWeight.w700,
              backgroundColor: highlightColor.withValues(alpha: 0.12),
            ),
          ),
          if (idx + query.length < text.length)
            TextSpan(text: text.substring(idx + query.length)),
        ],
        style: TextStyle(
          fontSize: fontSize,
          fontFamily: 'Consolas',
          color: baseColor,
          fontWeight: FontWeight.w500,
        ),
      ),
      overflow: TextOverflow.ellipsis,
    );
  }
}

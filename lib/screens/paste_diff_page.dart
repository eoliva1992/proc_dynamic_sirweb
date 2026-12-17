import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_monaco/flutter_monaco.dart' as fm;

import '../services/editor_cursor_store.dart';
import '../services/tour_service.dart';
import '../widgets/app_toast.dart';
import '../widgets/constellation_background.dart';
import '../widgets/floating_window.dart';
import '../widgets/guided_tour/tour_catalog.dart';
import '../widgets/guided_tour/tour_host.dart';
import '../widgets/guided_tour/tour_tooltip_card.dart';
import '../widgets/native_diff_viewer.dart';

void showPasteDiff(
  BuildContext context, {
  String initialSource = '',
  String initialTarget = '',
}) {
  showFloatingWindow(
    context,
    (close) => PasteDiffPage(
      onClose: close,
      initialSource: initialSource,
      initialTarget: initialTarget,
    ),
  );
}

class PasteDiffPage extends StatefulWidget {
  final VoidCallback? onClose;
  final String initialSource;
  final String initialTarget;

  const PasteDiffPage({
    super.key,
    this.onClose,
    this.initialSource = '',
    this.initialTarget = '',
  });

  @override
  State<PasteDiffPage> createState() => _PasteDiffPageState();
}

class _PasteDiffPageState extends State<PasteDiffPage>
    with SingleTickerProviderStateMixin {
  late String _sourceText = widget.initialSource;
  late String _targetText = widget.initialTarget;
  fm.MonacoController? _sourceCtrl;
  fm.MonacoController? _targetCtrl;
  final _diffController = NativeDiffController();
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _history = <({String source, String target})>[];

  late final AnimationController _entryCtrl;
  late final Animation<double> _entryFade;
  late final Animation<double> _entryScale;
  late final Animation<Offset> _entrySlide;
  bool _closing = false;
  double _swapTurns = 0.0;

  bool _sideBySide = true;
  bool _showAllLines = true;
  bool _editorsCollapsed = false;
  String _searchQuery = '';
  bool _maximized = false;
  bool _minimized = false;
  int? _slot;
  Offset _position = Offset.zero;
  double? _winW;
  double? _winH;
  double? _restoreW;
  double? _restoreH;
  Offset _restorePos = Offset.zero;
  Duration _anim = Duration.zero;

  static const double _kMinW = 640;
  static const double _kHeaderH = 44;
  static const Color _kSourceAccent = Color(0xFF3B82F6);
  static const Color _kTargetAccent = Color(0xFFF59E0B);
  final GlobalKey _tourToolbarKey = GlobalKey();
  final GlobalKey _tourEditorsKey = GlobalKey();
  final GlobalKey _tourApplySourceKey = GlobalKey();
  final GlobalKey _tourApplyTargetKey = GlobalKey();
  VoidCallback? _startWindowTour;

  @override
  void initState() {
    super.initState();
    _entryCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 160),
    );
    final curved = CurvedAnimation(
      parent: _entryCtrl,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _entryFade = Tween<double>(begin: 0.0, end: 1.0).animate(curved);
    _entryScale = Tween<double>(begin: 0.965, end: 1.0).animate(curved);
    _entrySlide = Tween<Offset>(
      begin: const Offset(0, 0.018),
      end: Offset.zero,
    ).animate(curved);
    _entryCtrl.forward();
  }

  @override
  void dispose() {
    FloatingWindowSlots.release(_slot);
    // MonacoEditor gestiona el ciclo de vida de su propio controller.
    _sourceCtrl = null;
    _targetCtrl = null;
    _entryCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _diffController.dispose();
    super.dispose();
  }

  void _toggleEditorsCollapsed() {
    setState(() => _editorsCollapsed = !_editorsCollapsed);
  }

  /// Al comparar oculta automáticamente el panel de edición de fuentes para
  /// dar el máximo espacio al visor de diff.
  void _focusDiffComparison() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _editorsCollapsed = true);
  }

  Future<void> _pasteFromClipboard({required bool isSource}) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text;
    if (pasted == null || pasted.isEmpty) {
      AppToast.info('El portapapeles no tiene texto');
      return;
    }
    _rememberState();
    if (isSource) {
      _setTexts(pasted, _target);
    } else {
      _setTexts(_source, pasted);
    }
  }

  void _clearPanel({required bool isSource}) {
    if (isSource && _source.isEmpty) return;
    if (!isSource && _target.isEmpty) return;
    _rememberState();
    if (isSource) {
      _setTexts('', _target);
    } else {
      _setTexts(_source, '');
    }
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
        _restoreW = _winW;
        _restoreH = _winH;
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

  String get _source => _sourceText;
  String get _target => _targetText;

  bool get _hasChanges => _source != _target;

  void _rememberState() {
    final previous = _history.isEmpty ? null : _history.last;
    if (previous?.source == _source && previous?.target == _target) return;
    _history.add((source: _source, target: _target));
  }

  void _setTexts(String source, String target) {
    _sourceCtrl?.document.setText(source);
    _targetCtrl?.document.setText(target);
    setState(() {
      _sourceText = source;
      _targetText = target;
    });
  }

  void _undo() {
    if (_history.isEmpty) return;
    final previous = _history.removeLast();
    _setTexts(previous.source, previous.target);
  }

  void _swapSides() {
    _rememberState();
    setState(() => _swapTurns += 0.5);
    _setTexts(_target, _source);
  }

  Future<void> _applyAllToTarget() async {
    if (_source == _target) return;
    if (!await _confirmReplace('destino')) return;
    _rememberState();
    _setTexts(_source, _source);
  }

  Future<void> _applyAllToSource() async {
    if (_source == _target) return;
    if (!await _confirmReplace('origen')) return;
    _rememberState();
    _setTexts(_target, _target);
  }

  Future<bool> _confirmReplace(String side) async {
    final result = await showFloatingDialog<bool>(
      context,
      (context, close) => AlertDialog(
        title: Text('Reemplazar todo el $side'),
        content: Text(
          'Se sobrescribirá todo el contenido del $side con el otro panel. '
          'Podrás deshacer la operación con Ctrl+Z.',
        ),
        actions: [
          TextButton(
            onPressed: () => close(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => close(true),
            child: const Text('Reemplazar'),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _applyLineToTarget(int hunkIndex, int hunkRow) {
    final hunks = computeHunks(_source, _target);
    if (hunkIndex >= hunks.length) return;
    final hunk = hunks[hunkIndex];
    final sourceLines = _source.split('\n');
    final targetLines = _target.split('\n');
    final sourceCount = hunk.origEnd - hunk.origStart;
    final targetCount = hunk.modEnd - hunk.modStart;
    if (hunkRow >= sourceCount && hunkRow >= targetCount) return;

    _rememberState();
    if (hunkRow < sourceCount && hunkRow < targetCount) {
      targetLines[hunk.modStart + hunkRow] =
          sourceLines[hunk.origStart + hunkRow];
    } else if (hunkRow < sourceCount) {
      targetLines.insert(
        hunk.modStart + targetCount,
        sourceLines[hunk.origStart + hunkRow],
      );
    } else {
      targetLines.removeAt(hunk.modStart + hunkRow - sourceCount);
    }
    _setTexts(_source, targetLines.join('\n'));
  }

  void _applyLineToSource(int hunkIndex, int hunkRow) {
    final hunks = computeHunks(_source, _target);
    if (hunkIndex >= hunks.length) return;
    final hunk = hunks[hunkIndex];
    final sourceLines = _source.split('\n');
    final targetLines = _target.split('\n');
    final sourceCount = hunk.origEnd - hunk.origStart;
    final targetCount = hunk.modEnd - hunk.modStart;
    if (hunkRow >= sourceCount && hunkRow >= targetCount) return;

    _rememberState();
    if (hunkRow < sourceCount && hunkRow < targetCount) {
      sourceLines[hunk.origStart + hunkRow] =
          targetLines[hunk.modStart + hunkRow];
    } else if (hunkRow < targetCount) {
      sourceLines.insert(
        hunk.origStart + sourceCount,
        targetLines[hunk.modStart + hunkRow],
      );
    } else {
      sourceLines.removeAt(hunk.origStart + hunkRow - targetCount);
    }
    _setTexts(sourceLines.join('\n'), _target);
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppToast.success('$label copiado al portapapeles');
  }

  Future<void> _save(String text, String fileName, String label) async {
    final path = await FilePicker.saveFile(
      dialogTitle: 'Guardar $label',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: ['sql', 'txt', 'diff'],
    );
    if (path == null) return;
    await File(path).writeAsString(text, flush: true);
    if (!mounted) return;
    AppToast.success('$label guardado en $path');
  }

  Future<void> _runOutputAction(_OutputAction action) async {
    final diff = _unifiedDiff(_source, _target);
    switch (action) {
      case _OutputAction.saveTarget:
        await _save(_target, 'diff_destino.sql', 'texto destino');
      case _OutputAction.copyTarget:
        await _copy(_target, 'Texto destino');
      case _OutputAction.saveDiff:
        await _save(diff, 'diff_unificado.diff', 'diff unificado');
      case _OutputAction.copyDiff:
        await _copy(diff, 'Diff unificado');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.sizeOf(context);
    final gripColor = (isDark ? Colors.white : Colors.black).withValues(
      alpha: 0.18,
    );

    // Ventana contenida por defecto (nunca a pantalla completa).
    if (_maximized) {
      _winW = (size.width - 48).clamp(320.0, size.width);
      _winH = (size.height - 48).clamp(280.0, size.height);
    } else {
      _winW ??= (size.width * 0.85).clamp(_kMinW, 1400.0);
      _winH ??= (size.height * 0.82).clamp(480.0, 900.0);
    }
    // Nunca más grande que la pantalla (evita clamps invertidos al posicionar).
    if (_winW! > size.width) _winW = size.width;
    if (_winH! > size.height) _winH = size.height;

    // Geometría efectiva: minimizada ocupa solo la barra de título.
    final double w, h, left, top;
    if (_minimized) {
      w = FloatingWindowSlots.barW;
      h = FloatingWindowSlots.barH;
      final (l, t) = FloatingWindowSlots.offsetFor(_slot ?? 0, size);
      left = l;
      top = t;
    } else {
      w = _winW!;
      h = _winH!;
      left = ((size.width - w) / 2 + _position.dx).clamp(
        0.0,
        (size.width - w).clamp(0.0, double.infinity),
      );
      top = ((size.height - h) / 2 + _position.dy).clamp(
        0.0,
        (size.height - h).clamp(0.0, double.infinity),
      );
    }

    return TourHost(
      scope: TourScope.pasteDiff,
      welcomeStep: TourCatalog.welcomePasteDiff,
      keysProvider: () => [
        _tourToolbarKey,
        _tourEditorsKey,
        _tourApplySourceKey,
        _tourApplyTargetKey,
      ],
      builder: (showcaseCtx, startTour) {
        _startWindowTour = startTour;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
                _undo,
            const SingleActivator(LogicalKeyboardKey.f11): _toggleMaximized,
            const SingleActivator(LogicalKeyboardKey.escape): _close,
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
                  child: FadeTransition(
                    opacity: _entryFade,
                    child: SlideTransition(
                      position: _entrySlide,
                      child: ScaleTransition(
                        scale: _entryScale,
                        child: Material(
                          color: Colors.transparent,
                          child: AnimatedContainer(
                            duration: _anim,
                            curve: Curves.easeOutCubic,
                            decoration: BoxDecoration(
                              color: isDark
                                  ? cs.surfaceContainerHigh
                                  : cs.surface,
                              borderRadius: BorderRadius.circular(
                                _maximized ? 6 : (_minimized ? 8 : 14),
                              ),
                              border: _maximized
                                  ? null
                                  : Border.all(
                                      color: cs.outlineVariant.withValues(
                                        alpha: isDark ? 0.55 : 0.85,
                                      ),
                                      width: 1,
                                    ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: isDark ? 0.55 : 0.16,
                                  ),
                                  blurRadius: _minimized ? 16 : 44,
                                  spreadRadius: _minimized ? 0 : 2,
                                  offset: Offset(0, _minimized ? 4 : 18),
                                ),
                              ],
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: _minimized
                                ? MinimizedWindowCard(
                                    title: 'Comparador de Texto (Diff)',
                                    icon: Icons.compare_arrows_rounded,
                                    accentColor: Colors.blue.shade400,
                                    badge: 'DIFF',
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
                                          Positioned.fill(
                                            child: Column(
                                              children: [
                                                const SizedBox(
                                                  height: _kHeaderH,
                                                ),
                                                Expanded(child: _buildBody()),
                                              ],
                                            ),
                                          ),
                                          Positioned(
                                            left: 0,
                                            top: 0,
                                            width: w,
                                            child: _buildHeader(isDark, cs),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // ── Resize: borde derecho ─────────────────────────────────────
                if (!_maximized && !_minimized)
                  Positioned(
                    left: left + w - 5,
                    top: top + 44,
                    width: 10,
                    height: (h - 54).clamp(0.0, double.infinity),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeLeftRight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (d) => setState(() {
                          _anim = Duration.zero;
                          _winW = (_winW! + d.delta.dx).clamp(
                            _kMinW,
                            size.width - 40,
                          );
                        }),
                      ),
                    ),
                  ),

                // ── Resize: borde inferior ────────────────────────────────────
                if (!_maximized && !_minimized)
                  Positioned(
                    left: left + 16,
                    top: top + h - 5,
                    width: (w - 32).clamp(0.0, double.infinity),
                    height: 10,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeUpDown,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (d) => setState(() {
                          _anim = Duration.zero;
                          _winH = (_winH! + d.delta.dy).clamp(
                            360.0,
                            size.height - 40,
                          );
                        }),
                      ),
                    ),
                  ),

                // ── Resize: esquina inferior derecha (grip) ───────────────────
                if (!_maximized && !_minimized)
                  Positioned(
                    left: left + w - 18,
                    top: top + h - 18,
                    width: 22,
                    height: 22,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.resizeUpLeftDownRight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: (d) => setState(() {
                          _anim = Duration.zero;
                          _winW = (_winW! + d.delta.dx).clamp(
                            _kMinW,
                            size.width - 40,
                          );
                          _winH = (_winH! + d.delta.dy).clamp(
                            360.0,
                            size.height - 40,
                          );
                        }),
                        child: CustomPaint(
                          painter: WindowGripPainter(gripColor),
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

  // ── Barra de título (arrastrable) ──────────────────────────────────────────

  Widget _buildHeader(bool isDark, ColorScheme cs) {
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    return MouseRegion(
      cursor: (_maximized || _minimized)
          ? SystemMouseCursors.basic
          : SystemMouseCursors.grab,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (_maximized || _minimized)
            ? null
            : (d) => setState(() {
                _anim = Duration.zero;
                _position += d.delta;
              }),
        child: ConstellationHeader(
          height: _kHeaderH,
          padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF161B22) : const Color(0xFFF6F8FA),
            border: _minimized
                ? null
                : Border(bottom: BorderSide(color: divColor)),
          ),
          child: Row(
            children: [
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _minimized ? _toggleMinimized : _toggleMaximized,
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(
                            alpha: isDark ? 0.18 : 0.12,
                          ),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: cs.primary.withValues(alpha: 0.35),
                            width: 0.8,
                          ),
                        ),
                        child: Icon(
                          Icons.difference_rounded,
                          size: 14,
                          color: cs.primary,
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (!_minimized) ...[
                        Text(
                          'Diff pegado',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.15,
                            color: cs.onSurface,
                          ),
                        ),
                        const SizedBox(width: 8),
                        _buildHeaderBadge('ORIGEN ↔ DESTINO', cs.primary),
                        const SizedBox(width: 8),
                        ListenableBuilder(
                          listenable: _diffController,
                          builder: (_, _) {
                            final tot = _diffController.totalHunks;
                            final identical = !_hasChanges && tot == 0;
                            final col = identical
                                ? (isDark
                                      ? const Color(0xFF3FB950)
                                      : const Color(0xFF1A7F37))
                                : cs.primary;
                            final label = identical
                                ? 'Sin cambios'
                                : (tot > 0
                                      ? '$tot ${tot == 1 ? 'cambio' : 'cambios'}'
                                      : 'Hay diferencias');
                            return AnimatedContainer(
                              duration: const Duration(milliseconds: 220),
                              curve: Curves.easeOutCubic,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: col.withValues(
                                  alpha: isDark ? 0.16 : 0.10,
                                ),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: col.withValues(alpha: 0.38),
                                  width: 0.7,
                                ),
                              ),
                              child: AnimatedSwitcher(
                                duration: const Duration(milliseconds: 180),
                                switchInCurve: Curves.easeOutCubic,
                                switchOutCurve: Curves.easeInCubic,
                                transitionBuilder: (child, anim) =>
                                    FadeTransition(
                                      opacity: anim,
                                      child: ScaleTransition(
                                        scale: Tween<double>(
                                          begin: 0.92,
                                          end: 1.0,
                                        ).animate(anim),
                                        child: child,
                                      ),
                                    ),
                                child: Row(
                                  key: ValueKey(label),
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      identical
                                          ? Icons.check_circle_rounded
                                          : Icons.compare_arrows_rounded,
                                      size: 11,
                                      color: col,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      label,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                        color: col,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!_minimized)
                TourHelpButton(
                  onPressed: () => _startWindowTour?.call(),
                  tooltip: 'Ver guía del comparador de texto',
                  style: TourHelpButtonStyle.headerAdaptive,
                ),
              WindowButton.titleBar(
                icon: _minimized
                    ? Icons.expand_less_rounded
                    : Icons.remove_rounded,
                tooltip: _minimized ? 'Restaurar' : 'Minimizar',
                onTap: _toggleMinimized,
              ),
              WindowButton.titleBar(
                icon: _maximized
                    ? Icons.close_fullscreen_rounded
                    : Icons.open_in_full_rounded,
                tooltip: _maximized
                    ? 'Restaurar tamaño  (F11)'
                    : 'Maximizar  (F11)',
                size: 13,
                onTap: () {
                  if (_minimized) {
                    _toggleMinimized();
                  } else {
                    _toggleMaximized();
                  }
                },
              ),
              WindowButton.titleBar(
                icon: Icons.close_rounded,
                tooltip: 'Cerrar  (Esc)',
                isClose: true,
                size: 16,
                onTap: _close,
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Barra de acciones (comparar, hunks, utilidades, búsqueda, exportar) ───

  Widget _buildActionsBar() {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF151A21) : const Color(0xFFF8FAFC),
        border: Border(bottom: BorderSide(color: divColor)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minWidth: (constraints.maxWidth - 20).clamp(0.0, double.infinity),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // ── Izquierda: Comparar / Editar + Deshacer + Intercambiar + Exportar ──
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) => FadeTransition(
                        opacity: anim,
                        child: ScaleTransition(
                          scale: Tween<double>(
                            begin: 0.94,
                            end: 1.0,
                          ).animate(anim),
                          child: child,
                        ),
                      ),
                      child: !_editorsCollapsed
                          ? FilledButton.icon(
                              key: const ValueKey('btn-comparar'),
                              onPressed: _focusDiffComparison,
                              icon: const Icon(
                                Icons.compare_arrows_rounded,
                                size: 15,
                              ),
                              label: const Text(
                                'Comparar',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 29),
                                elevation: 0,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                            )
                          : FilledButton.tonalIcon(
                              key: const ValueKey('btn-editar-fuentes'),
                              onPressed: _toggleEditorsCollapsed,
                              icon: const Icon(
                                Icons.edit_note_rounded,
                                size: 15,
                              ),
                              label: const Text(
                                'Editar fuentes',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 29),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(width: 8),
                    _vSep(divColor),
                    // Deshacer con badge animado
                    Tooltip(
                      message: 'Deshacer',
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: _history.isEmpty ? null : _undo,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 5,
                          ),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Icon(
                                Icons.undo_rounded,
                                size: 17,
                                color: _history.isEmpty
                                    ? cs.onSurfaceVariant.withValues(
                                        alpha: 0.30,
                                      )
                                    : Colors.amber.shade600,
                              ),
                              Positioned(
                                top: -4,
                                right: -6,
                                child: AnimatedScale(
                                  scale: _history.isEmpty ? 0.0 : 1.0,
                                  duration: const Duration(milliseconds: 180),
                                  curve: Curves.easeOutBack,
                                  child: Container(
                                    constraints: const BoxConstraints(
                                      minWidth: 14,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                    ),
                                    height: 14,
                                    decoration: BoxDecoration(
                                      color: Colors.amber.shade600,
                                      borderRadius: BorderRadius.circular(7),
                                    ),
                                    child: Center(
                                      child: Text(
                                        '${_history.length}',
                                        style: const TextStyle(
                                          fontSize: 8,
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Tooltip(
                      message: 'Intercambiar origen y destino',
                      waitDuration: const Duration(milliseconds: 400),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: _swapSides,
                        child: Padding(
                          padding: const EdgeInsets.all(5),
                          child: AnimatedRotation(
                            turns: _swapTurns,
                            duration: const Duration(milliseconds: 260),
                            curve: Curves.easeOutBack,
                            child: Icon(
                              Icons.swap_horiz_rounded,
                              size: 17,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                    ),
                    MenuAnchor(
                      alignmentOffset: const Offset(0, 4),
                      menuChildren: [
                        MenuItemButton(
                          leadingIcon: const Icon(
                            Icons.save_outlined,
                            size: 16,
                          ),
                          onPressed: () =>
                              _runOutputAction(_OutputAction.saveTarget),
                          child: const Text('Guardar texto destino'),
                        ),
                        MenuItemButton(
                          leadingIcon: const Icon(
                            Icons.copy_outlined,
                            size: 16,
                          ),
                          onPressed: () =>
                              _runOutputAction(_OutputAction.copyTarget),
                          child: const Text('Copiar texto destino'),
                        ),
                        MenuItemButton(
                          leadingIcon: const Icon(
                            Icons.save_alt_outlined,
                            size: 16,
                          ),
                          onPressed: () =>
                              _runOutputAction(_OutputAction.saveDiff),
                          child: const Text('Guardar diff unificado'),
                        ),
                        MenuItemButton(
                          leadingIcon: const Icon(
                            Icons.content_copy_outlined,
                            size: 16,
                          ),
                          onPressed: () =>
                              _runOutputAction(_OutputAction.copyDiff),
                          child: const Text('Copiar diff unificado'),
                        ),
                      ],
                      builder: (ctx, controller, _) => _actionIconBtn(
                        tooltip: 'Guardar o copiar resultado',
                        icon: Icons.output_rounded,
                        onTap: () => controller.isOpen
                            ? controller.close()
                            : controller.open(),
                        cs: cs,
                      ),
                    ),
                    _vSep(divColor),
                    // Navegación de hunks tipo pill
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isDark
                            ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                            : cs.surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: divColor.withValues(alpha: 0.8),
                          width: 0.8,
                        ),
                      ),
                      child: ListenableBuilder(
                        listenable: _diffController,
                        builder: (_, _) {
                          final tot = _diffController.totalHunks;
                          final cur = _diffController.currentHunk;
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _actionIconBtn(
                                tooltip: 'Cambio anterior',
                                icon: Icons.keyboard_arrow_up_rounded,
                                size: 17,
                                onTap: _diffController.hasPrev
                                    ? _diffController.previousChange
                                    : null,
                                cs: cs,
                              ),
                              Container(
                                constraints: const BoxConstraints(
                                  minWidth: 52,
                                  minHeight: 22,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color:
                                      (tot == 0
                                              ? Colors.green.shade500
                                              : cs.primary)
                                          .withValues(alpha: 0.10),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  tot == 0 ? '0 / 0' : '${cur + 1} / $tot',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontFamily: 'Consolas',
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurface,
                                  ),
                                ),
                              ),
                              _actionIconBtn(
                                tooltip: 'Siguiente cambio',
                                icon: Icons.keyboard_arrow_down_rounded,
                                size: 17,
                                onTap: _diffController.hasNext
                                    ? _diffController.nextChange
                                    : null,
                                cs: cs,
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                // ── Derecha: búsqueda en el diff ──
                SizedBox(
                  width: 185,
                  height: 28,
                  child: TextField(
                    controller: _searchCtrl,
                    focusNode: _searchFocusNode,
                    onChanged: (v) => setState(() => _searchQuery = v),
                    style: const TextStyle(fontSize: 11.5),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: isDark
                          ? cs.surfaceContainerHighest.withValues(alpha: 0.40)
                          : cs.surface,
                      hintText: 'Buscar en diff...',
                      hintStyle: TextStyle(
                        fontSize: 11,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                      ),
                      prefixIcon: Icon(
                        Icons.search_rounded,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                      prefixIconConstraints: const BoxConstraints(
                        minWidth: 28,
                        minHeight: 28,
                      ),
                      suffixIcon: _searchQuery.isEmpty
                          ? null
                          : InkWell(
                              borderRadius: BorderRadius.circular(6),
                              onTap: () {
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(4),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                      suffixIconConstraints: const BoxConstraints(
                        minWidth: 24,
                        minHeight: 24,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: divColor),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: divColor),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: cs.primary, width: 1.4),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _vSep(Color color) => Container(
    width: 1,
    height: 20,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: color,
  );

  Widget _actionIconBtn({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onTap,
    required ColorScheme cs,
    double size = 17,
  }) => Tooltip(
    message: tooltip,
    waitDuration: const Duration(milliseconds: 400),
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(5),
        child: Icon(
          icon,
          size: size,
          color: onTap == null
              ? cs.onSurfaceVariant.withValues(alpha: 0.30)
              : cs.onSurfaceVariant,
        ),
      ),
    ),
  );

  Widget _buildBody() {
    return Column(
      children: [
        GuidedShowcase(
          showcaseKey: _tourToolbarKey,
          step: TourCatalog.pasteDiffToolbar,
          child: _buildActionsBar(),
        ),
        Expanded(
          child: GuidedShowcase(
            showcaseKey: _tourEditorsKey,
            step: TourCatalog.pasteDiffEditors,
            targetPadding: EdgeInsets.zero,
            child: ListenableBuilder(
              listenable: TourService.instance,
              builder: (_, child) => IgnorePointer(
                ignoring: TourService.instance.isTourActive,
                child: child,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final narrow = constraints.maxWidth < 900;
                  final editorsExpandedH =
                      (constraints.maxHeight * (narrow ? 0.45 : 0.44)).clamp(
                        170.0,
                        (constraints.maxHeight - 180.0).clamp(
                          170.0,
                          double.infinity,
                        ),
                      );
                  return Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 240),
                        curve: Curves.easeOutCubic,
                        height: _editorsCollapsed ? 36.0 : editorsExpandedH,
                        clipBehavior: Clip.hardEdge,
                        decoration: const BoxDecoration(),
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 180),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          child: _editorsCollapsed
                              ? KeyedSubtree(
                                  key: const ValueKey('editors-collapsed'),
                                  child: _buildCollapsedEditorsBar(),
                                )
                              : KeyedSubtree(
                                  key: const ValueKey('editors-expanded'),
                                  child: _buildEditors(narrow),
                                ),
                        ),
                      ),
                      const Divider(height: 1),
                      Expanded(child: _buildViewer()),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
        _buildFooter(),
      ],
    );
  }

  Widget _buildCollapsedEditorsBar() {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    return InkWell(
      onTap: _toggleEditorsCollapsed,
      child: Container(
        height: 36,
        padding: const EdgeInsets.only(left: 12, right: 6),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF11161D) : const Color(0xFFF1F5F9),
          border: Border(bottom: BorderSide(color: divColor)),
        ),
        child: Row(
          children: [
            Icon(Icons.code_rounded, size: 15, color: cs.primary),
            const SizedBox(width: 8),
            Text(
              'Fuentes ocultas',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '· Modo comparación expandido',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
            const Spacer(),
            Text(
              'Origen y destino',
              style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: 4),
            IconButton(
              tooltip: 'Mostrar fuentes',
              onPressed: _toggleEditorsCollapsed,
              icon: const Icon(Icons.expand_more_rounded, size: 18),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    FloatingWindowSlots.release(_slot);
    _slot = null;
    if (!_minimized && _entryCtrl.status != AnimationStatus.dismissed) {
      try {
        await _entryCtrl.reverse();
      } catch (_) {}
    }
    if (!mounted) return;
    final close = widget.onClose;
    if (close != null) {
      close();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Widget _buildHeaderBadge(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: color.withValues(alpha: .32), width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 9.5,
          fontWeight: FontWeight.w700,
          letterSpacing: .5,
        ),
      ),
    );
  }

  Widget _buildFooter() {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    final statusColor = _hasChanges
        ? cs.primary
        : (isDark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF161B22) : const Color(0xFFF6F8FA),
        border: Border(top: BorderSide(color: divColor)),
      ),
      child: Row(
        children: [
          GuidedShowcase(
            showcaseKey: _tourApplySourceKey,
            step: TourCatalog.pasteDiffBtnApplySource,
            child: FilledButton.tonalIcon(
              onPressed: _hasChanges ? _applyAllToSource : null,
              icon: const Icon(Icons.arrow_back_rounded, size: 15),
              label: const Text(
                'Aplicar todo al origen',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          GuidedShowcase(
            showcaseKey: _tourApplyTargetKey,
            step: TourCatalog.pasteDiffBtnApplyTarget,
            child: FilledButton.tonalIcon(
              onPressed: _hasChanges ? _applyAllToTarget : null,
              icon: const Icon(Icons.arrow_forward_rounded, size: 15),
              label: const Text(
                'Aplicar todo al destino',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
          const Spacer(),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: isDark ? 0.14 : 0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: statusColor.withValues(alpha: 0.35),
                width: 0.8,
              ),
            ),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: Row(
                key: ValueKey(_hasChanges),
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _hasChanges
                        ? Icons.difference_rounded
                        : Icons.check_circle_outline_rounded,
                    size: 13,
                    color: statusColor,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _hasChanges ? 'Hay diferencias' : 'Sin cambios',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: statusColor,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditors(bool narrow) {
    final cs = Theme.of(context).colorScheme;
    final panels = [
      _buildEditor(
        title: 'Origen',
        initialText: _sourceText,
        isSource: true,
        color: _kSourceAccent,
      ),
      _buildEditor(
        title: 'Destino',
        initialText: _targetText,
        isSource: false,
        color: _kTargetAccent,
      ),
    ];
    return Column(
      children: [
        SizedBox(
          height: 34,
          child: Padding(
            padding: const EdgeInsets.only(left: 12, right: 6),
            child: Row(
              children: [
                Icon(Icons.code_rounded, size: 15, color: cs.primary),
                const SizedBox(width: 8),
                Text(
                  'FUENTES',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.7,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Ocultar fuentes',
                  onPressed: _toggleEditorsCollapsed,
                  icon: const Icon(Icons.expand_less_rounded, size: 19),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: narrow
                ? Column(
                    children: [
                      Expanded(child: panels[0]),
                      const SizedBox(height: 8),
                      Expanded(child: panels[1]),
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: panels[0]),
                      const SizedBox(width: 10),
                      Expanded(child: panels[1]),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildEditor({
    required String title,
    required String initialText,
    required bool isSource,
    required Color color,
  }) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderCol = cs.outlineVariant.withValues(alpha: isDark ? 0.50 : 0.75);
    final lineCount = isSource
        ? _source.split('\n').length
        : _target.split('\n').length;
    return Container(
      key: ValueKey('${title.toLowerCase()}-editor-panel'),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF0D1117) : cs.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderCol),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF161B22) : const Color(0xFFF6F8FA),
              border: Border(bottom: BorderSide(color: borderCol)),
            ),
            child: Row(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$lineCount L',
                  style: TextStyle(
                    fontSize: 10,
                    fontFamily: 'Consolas',
                    color: cs.onSurfaceVariant.withValues(alpha: 0.75),
                  ),
                ),
                const Spacer(),
                _actionIconBtn(
                  tooltip: 'Pegar desde portapapeles en $title',
                  icon: Icons.content_paste_rounded,
                  size: 14,
                  onTap: () => _pasteFromClipboard(isSource: isSource),
                  cs: cs,
                ),
                _actionIconBtn(
                  tooltip: 'Limpiar $title',
                  icon: Icons.delete_outline_rounded,
                  size: 14,
                  onTap: () => _clearPanel(isSource: isSource),
                  cs: cs,
                ),
              ],
            ),
          ),
          Expanded(
            child: fm.MonacoEditor(
              initialText: initialText,
              options: fm.EditorOptions(
                language: fm.MonacoLanguage.sql,
                theme: isDark ? fm.MonacoTheme.vsDark : fm.MonacoTheme.vs,
                fontSize: 13,
                cursorStyle: editorCursorStore.cursorStyle,
                minimap: const fm.MonacoMinimapOptions(enabled: false),
                lineNumbers: fm.MonacoLineNumbers.on,
                wordWrap: fm.MonacoWordWrap.on,
                // Necesario para que el buscador nativo (Ctrl+F) reciba clicks
                // dentro del WebView2 embebido.
                extra: const {'fixedOverflowWidgets': true},
              ),
              contentDebounce: const Duration(milliseconds: 300),
              onReady: (ctrl) {
                if (isSource) {
                  _sourceCtrl = ctrl;
                } else {
                  _targetCtrl = ctrl;
                }
              },
              onContentChanged: (text) => setState(() {
                if (isSource) {
                  _sourceText = text;
                } else {
                  _targetText = text;
                }
              }),
              onError: (e, _) => debugPrint('Monaco error ($title): $e'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildViewer() {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    return Column(
      children: [
        Container(
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF11161D) : const Color(0xFFF1F5F9),
            border: Border(bottom: BorderSide(color: divColor)),
          ),
          child: Row(
            children: [
              Icon(Icons.compare_rounded, size: 15, color: cs.primary),
              const SizedBox(width: 7),
              Text(
                'Comparación',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(width: 14),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Lado a lado')),
                  ButtonSegment(value: false, label: Text('Unificada')),
                ],
                selected: {_sideBySide},
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                ),
                onSelectionChanged: (values) =>
                    setState(() => _sideBySide = values.first),
              ),
              const SizedBox(width: 6),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: true, label: Text('Completo')),
                  ButtonSegment(value: false, label: Text('Solo diffs')),
                ],
                selected: {_showAllLines},
                showSelectedIcon: false,
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 26),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(7),
                  ),
                  textStyle: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                ),
                onSelectionChanged: (values) =>
                    setState(() => _showAllLines = values.first),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: isDark
                      ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                      : cs.surface,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: divColor, width: 0.7),
                ),
                child: Text(
                  '${_source.split('\n').length} / ${_target.split('\n').length} líneas',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'Consolas',
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            child: KeyedSubtree(
              key: ValueKey('diff-$_sideBySide-$_showAllLines'),
              child: NativeDiffViewer(
                origText: _source,
                modText: _target,
                sideBySide: _sideBySide,
                showAllLines: _showAllLines,
                controller: _diffController,
                searchQuery: _searchQuery,
                leftTitle: 'ORIGEN',
                rightTitle: 'DESTINO',
                leftAccentColor: _kSourceAccent,
                rightAccentColor: _kTargetAccent,
                onApplyLineToTarget: _applyLineToTarget,
                onApplyLineToSource: _applyLineToSource,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

enum _OutputAction { saveTarget, copyTarget, saveDiff, copyDiff }

String _unifiedDiff(String source, String target) {
  final sourceLines = source.split('\n');
  final targetLines = target.split('\n');
  final result = <String>['--- origen', '+++ destino'];
  var sourceIndex = 0;
  var targetIndex = 0;
  while (sourceIndex < sourceLines.length || targetIndex < targetLines.length) {
    if (sourceIndex < sourceLines.length &&
        targetIndex < targetLines.length &&
        sourceLines[sourceIndex] == targetLines[targetIndex]) {
      result.add(' ${sourceLines[sourceIndex]}');
      sourceIndex++;
      targetIndex++;
    } else {
      if (sourceIndex < sourceLines.length) {
        result.add('-${sourceLines[sourceIndex++]}');
      }
      if (targetIndex < targetLines.length) {
        result.add('+${targetLines[targetIndex++]}');
      }
    }
  }
  return '${result.join('\n')}\n';
}

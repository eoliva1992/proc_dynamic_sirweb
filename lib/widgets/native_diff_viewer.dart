/// Native Flutter diff viewer.
///
/// Características:
/// – [itemExtent] fijo → scroll O(1) en archivos de 100 k+ líneas.
/// – Modo side-by-side con scroll sincronizado O modo unificado.
/// – Highlight intra-línea char-level para líneas modificadas.
/// – Secciones no modificadas colapsables (toca para expandir).
/// – [showAllLines] para alternar entre "solo diffs" y "código completo".
/// – Callbacks por línea para aplicar cambios bidireccionales.
library;

import 'dart:math' as math;

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;
import 'package:flutter/material.dart';

// ════════════════════════════════════════════════════════════════════════════
// Public API
// ════════════════════════════════════════════════════════════════════════════

typedef DiffHunk = ({int origStart, int origEnd, int modStart, int modEnd});

enum DiffEditSide { none, source, target }

/// Normaliza saltos de línea (`\r\n` y `\r` → `\n`) para evitar falsos
/// positivos al comparar texto proveniente de distintos ambientes/archivos.
String normalizeDiffEol(String text) =>
    text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

/// Calcula hunks de diferencias a nivel de línea usando Unicode encoding.
///
/// Normaliza saltos de línea (`\r\n`/`\r` → `\n`) y, cuando
/// [ignoreTrailingWhitespace] es `true` (por defecto), ignora espacios o
/// tabuladores invisibles al final de cada línea para evitar falsos positivos
/// entre ambientes Oracle (`ALL_SOURCE` / `CLOB`).
List<DiffHunk> computeHunks(
  String orig,
  String mod, {
  bool ignoreTrailingWhitespace = true,
}) {
  final cleanOrig = normalizeDiffEol(orig);
  final cleanMod = normalizeDiffEol(mod);
  if (cleanOrig == cleanMod) return [];
  final oL = cleanOrig.split('\n');
  final mL = cleanMod.split('\n');
  String keyFor(String line) =>
      ignoreTrailingWhitespace ? line.trimRight() : line;
  final idx = <String, int>{};
  int code(String s) => idx.putIfAbsent(keyFor(s), () {
    final n = idx.length + 1;
    return n < 0xD800 ? n : n + 0x800;
  });
  final enc1 = String.fromCharCodes(oL.map(code));
  final enc2 = String.fromCharCodes(mL.map(code));
  if (enc1 == enc2) return [];
  final ds = dmp.diff(enc1, enc2, checklines: false, timeout: 0);
  final hunks = <DiffHunk>[];
  var o = 0, m = 0;
  for (final d in ds) {
    final n = d.text.length;
    if (d.operation == dmp.DIFF_EQUAL) {
      o += n;
      m += n;
    } else if (d.operation == dmp.DIFF_DELETE) {
      if (hunks.isNotEmpty &&
          hunks.last.origEnd == o &&
          hunks.last.modEnd == m) {
        final h = hunks.removeLast();
        o += n;
        hunks.add((
          origStart: h.origStart,
          origEnd: o,
          modStart: h.modStart,
          modEnd: m,
        ));
      } else {
        final s = o;
        o += n;
        hunks.add((origStart: s, origEnd: o, modStart: m, modEnd: m));
      }
    } else {
      if (hunks.isNotEmpty &&
          hunks.last.origEnd == o &&
          hunks.last.modEnd == m) {
        final h = hunks.removeLast();
        m += n;
        hunks.add((
          origStart: h.origStart,
          origEnd: o,
          modStart: h.modStart,
          modEnd: m,
        ));
      } else {
        final s = m;
        m += n;
        hunks.add((origStart: o, origEnd: o, modStart: s, modEnd: m));
      }
    }
  }
  return hunks;
}

/// Controla la navegación entre hunks del [NativeDiffViewer].
class NativeDiffController extends ChangeNotifier {
  int _cur = -1;
  int _tot = 0;

  int get currentHunk => _cur;
  int get totalHunks => _tot;
  bool get hasNext => _tot > 0 && _cur < _tot - 1;
  bool get hasPrev => _cur > 0;

  /// true = la próxima notificación debe hacer scroll al hunk actual.
  bool _scrollOnNotify = false;
  bool get scrollOnNotify => _scrollOnNotify;

  /// Línea de orig actualmente visible en el visor (1-based).
  /// Actualizada automáticamente al scrollear; escucharla con [ValueListenableBuilder].
  final visibleOrigLine = ValueNotifier<int>(1);

  /// Línea de orig (1-based) a la que scrollear. null = sin solicitud pendiente.
  int? _lineScrollRequest;
  int? get lineScrollRequest => _lineScrollRequest;

  /// Línea de mod/destino (1-based) a la que scrollear. null = sin solicitud pendiente.
  int? _modLineScrollRequest;
  int? get modLineScrollRequest => _modLineScrollRequest;

  void _init(int total) {
    _tot = total;
    _cur = total > 0 ? 0 : -1;
    _scrollOnNotify = false;
    notifyListeners();
  }

  void nextChange() {
    if (!hasNext) return;
    _cur++;
    _scrollOnNotify = true;
    notifyListeners();
  }

  void previousChange() {
    if (!hasPrev) return;
    _cur--;
    _scrollOnNotify = true;
    notifyListeners();
  }

  /// Solicita al viewer que scrollee hasta la línea [lineNum] (1-based, lado ORIGEN).
  void scrollToOrigLine(int lineNum) {
    _lineScrollRequest = lineNum;
    _modLineScrollRequest = null;
    _scrollOnNotify = false;
    notifyListeners();
  }

  /// Solicita al viewer que scrollee hasta la línea [lineNum] (1-based, lado DESTINO).
  void scrollToModLine(int lineNum) {
    _modLineScrollRequest = lineNum;
    _lineScrollRequest = null;
    _scrollOnNotify = false;
    notifyListeners();
  }

  @override
  void dispose() {
    visibleOrigLine.dispose();
    super.dispose();
  }
}

/// Visor de diffs nativo, performante, con soporte para líneas individuales.
class NativeDiffViewer extends StatefulWidget {
  const NativeDiffViewer({
    super.key,
    required this.origText,
    required this.modText,
    required this.sideBySide,
    this.controller,
    this.showAllLines = false,
    this.lineOffset = 0,
    this.onApplyLineToTarget,
    this.onApplyLineToSource,
    this.searchQuery = '',
    this.editableSide = DiffEditSide.none,
    this.onEditLine,
    this.leftTitle,
    this.rightTitle,
    this.leftAccentColor,
    this.rightAccentColor,
  });

  final String origText;
  final String modText;
  final bool sideBySide;
  final NativeDiffController? controller;

  /// false = colapsa líneas sin cambios (solo muestra diffs + contexto).
  /// true  = muestra el código fuente completo.
  final bool showAllLines;

  /// Offset sumado a todos los números de línea mostrados en el gutter.
  /// Útil cuando se pasa un fragmento: poner lineOffset = lineStart (0-based)
  /// para que los números reflejen la posición real en el archivo completo.
  final int lineOffset;

  /// Llamado cuando el usuario toca "→" en una fila del panel izquierdo.
  /// Parámetros: (hunkIdx, hunkRow) — posición 0-based dentro del hunk.
  final void Function(int hunkIdx, int hunkRow)? onApplyLineToTarget;

  /// Llamado cuando el usuario toca "←" en una fila del panel derecho.
  final void Function(int hunkIdx, int hunkRow)? onApplyLineToSource;

  /// Texto a resaltar sin alterar las filas ni el cálculo de diferencias.
  final String searchQuery;

  final DiffEditSide editableSide;
  final void Function(bool isSource, int lineNumber, String value)? onEditLine;

  /// Título opcional para el encabezado del panel izquierdo (Origen).
  final String? leftTitle;

  /// Título opcional para el encabezado del panel derecho (Destino).
  final String? rightTitle;

  /// Color de acento opcional para el panel izquierdo (Origen).
  final Color? leftAccentColor;

  /// Color de acento opcional para el panel derecho (Destino).
  final Color? rightAccentColor;

  @override
  State<NativeDiffViewer> createState() => _NativeDiffViewerState();
}

// ════════════════════════════════════════════════════════════════════════════
// Modelo interno
// ════════════════════════════════════════════════════════════════════════════

enum _K { equal, changed, collapsed }

class _SbsRow {
  const _SbsRow({
    required this.kind,
    this.left,
    this.right,
    this.leftNum,
    this.rightNum,
    this.hunkIdx = -1,
    this.hunkRow = -1,
    this.colCount = 0,
    this.colOrig = -1,
    this.colMod = -1,
  });
  final _K kind;
  final String? left;
  final String? right;
  final int? leftNum;
  final int? rightNum;
  final int hunkIdx;
  final int hunkRow; // posición 0-based dentro del hunk
  final int colCount;
  final int colOrig;
  final int colMod;
}

class _URow {
  const _URow({
    required this.kind,
    this.text,
    this.origNum,
    this.modNum,
    this.isAdded = false,
    this.hunkIdx = -1,
    this.colCount = 0,
    this.colOrig = -1,
    this.colMod = -1,
  });
  final _K kind;
  final String? text;
  final int? origNum;
  final int? modNum;
  final bool isAdded;
  final int hunkIdx;
  final int colCount;
  final int colOrig;
  final int colMod;
}

// ════════════════════════════════════════════════════════════════════════════
// Constructores de filas
// ════════════════════════════════════════════════════════════════════════════

const _kCtx = 4;

List<_SbsRow> _buildSbs(
  List<String> orig,
  List<String> mod,
  List<DiffHunk> hunks,
  Set<int> expanded,
  bool showAll,
  int lineOffset,
) {
  final rows = <_SbsRow>[];
  var oPos = 0, mPos = 0;

  void addEq(int oS, int mS, int count, bool isFirst, bool isLast) {
    if (count <= 0) return;
    final head = isFirst ? 0 : _kCtx;
    final tail = isLast ? 0 : _kCtx;
    final col = count - head - tail;
    if (showAll || hunks.isEmpty || col <= 0 || expanded.contains(oS + head)) {
      for (var i = 0; i < count; i++) {
        rows.add(
          _SbsRow(
            kind: _K.equal,
            left: orig[oS + i],
            right: mod[mS + i],
            leftNum: oS + i + 1 + lineOffset,
            rightNum: mS + i + 1 + lineOffset,
          ),
        );
      }
      return;
    }
    for (var i = 0; i < head; i++) {
      rows.add(
        _SbsRow(
          kind: _K.equal,
          left: orig[oS + i],
          right: mod[mS + i],
          leftNum: oS + i + 1 + lineOffset,
          rightNum: mS + i + 1 + lineOffset,
        ),
      );
    }
    rows.add(
      _SbsRow(
        kind: _K.collapsed,
        colCount: col,
        colOrig: oS + head,
        colMod: mS + head,
      ),
    );
    for (var i = count - tail; i < count; i++) {
      rows.add(
        _SbsRow(
          kind: _K.equal,
          left: orig[oS + i],
          right: mod[mS + i],
          leftNum: oS + i + 1 + lineOffset,
          rightNum: mS + i + 1 + lineOffset,
        ),
      );
    }
  }

  for (var hi = 0; hi < hunks.length; hi++) {
    final h = hunks[hi];
    addEq(oPos, mPos, h.origStart - oPos, hi == 0, false);
    final oC = h.origEnd - h.origStart;
    final mC = h.modEnd - h.modStart;
    for (var i = 0; i < math.max(oC, mC); i++) {
      rows.add(
        _SbsRow(
          kind: _K.changed,
          left: i < oC ? orig[h.origStart + i] : null,
          right: i < mC ? mod[h.modStart + i] : null,
          leftNum: i < oC ? h.origStart + i + 1 + lineOffset : null,
          rightNum: i < mC ? h.modStart + i + 1 + lineOffset : null,
          hunkIdx: hi,
          hunkRow: i,
        ),
      );
    }
    oPos = h.origEnd;
    mPos = h.modEnd;
  }
  addEq(oPos, mPos, orig.length - oPos, hunks.isEmpty, true);
  return rows;
}

List<_URow> _buildUnified(
  List<String> orig,
  List<String> mod,
  List<DiffHunk> hunks,
  Set<int> expanded,
  bool showAll,
  int lineOffset,
) {
  final rows = <_URow>[];
  var oPos = 0, mPos = 0;

  void addEq(int oS, int mS, int count, bool isFirst, bool isLast) {
    if (count <= 0) return;
    final head = isFirst ? 0 : _kCtx;
    final tail = isLast ? 0 : _kCtx;
    final col = count - head - tail;
    if (showAll || hunks.isEmpty || col <= 0 || expanded.contains(oS + head)) {
      for (var i = 0; i < count; i++) {
        rows.add(
          _URow(
            kind: _K.equal,
            text: orig[oS + i],
            origNum: oS + i + 1 + lineOffset,
            modNum: mS + i + 1 + lineOffset,
          ),
        );
      }
      return;
    }
    for (var i = 0; i < head; i++) {
      rows.add(
        _URow(
          kind: _K.equal,
          text: orig[oS + i],
          origNum: oS + i + 1 + lineOffset,
          modNum: mS + i + 1 + lineOffset,
        ),
      );
    }
    rows.add(
      _URow(
        kind: _K.collapsed,
        colCount: col,
        colOrig: oS + head,
        colMod: mS + head,
      ),
    );
    for (var i = count - tail; i < count; i++) {
      rows.add(
        _URow(
          kind: _K.equal,
          text: orig[oS + i],
          origNum: oS + i + 1 + lineOffset,
          modNum: mS + i + 1 + lineOffset,
        ),
      );
    }
  }

  for (var hi = 0; hi < hunks.length; hi++) {
    final h = hunks[hi];
    addEq(oPos, mPos, h.origStart - oPos, hi == 0, false);
    for (var i = h.origStart; i < h.origEnd; i++) {
      rows.add(
        _URow(
          kind: _K.changed,
          text: orig[i],
          origNum: i + 1 + lineOffset,
          hunkIdx: hi,
        ),
      );
    }
    for (var i = h.modStart; i < h.modEnd; i++) {
      rows.add(
        _URow(
          kind: _K.changed,
          text: mod[i],
          modNum: i + 1 + lineOffset,
          hunkIdx: hi,
          isAdded: true,
        ),
      );
    }
    oPos = h.origEnd;
    mPos = h.modEnd;
  }
  addEq(oPos, mPos, orig.length - oPos, hunks.isEmpty, true);
  return rows;
}

// ════════════════════════════════════════════════════════════════════════════
// State
// ════════════════════════════════════════════════════════════════════════════

const double _kLineH = 22;
const _kFont = TextStyle(fontFamily: 'Consolas', fontSize: 12, height: 1.1);

class _NativeDiffViewerState extends State<NativeDiffViewer> {
  late List<String> _oLines, _mLines;
  late List<DiffHunk> _hunks;
  late List<_SbsRow> _sbs;
  late List<_URow> _unified;
  late List<int> _sbsHunkRow;
  late List<int> _uHunkRow;
  int _deletedLines = 0;
  int _addedLines = 0;
  final _expanded = <int>{};
  final _lCtrl = ScrollController();
  final _rCtrl = ScrollController();
  final _uCtrl = ScrollController();
  bool _syncLock = false;

  @override
  void initState() {
    super.initState();
    _lCtrl.addListener(_syncR);
    _lCtrl.addListener(_reportVisibleLineSbs);
    _rCtrl.addListener(_syncL);
    _uCtrl.addListener(_reportVisibleLineUnified);
    _fullRebuild();
    widget.controller?.addListener(_onCtrl);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.controller?._init(_hunks.length);
    });
  }

  /// Notifica al controlador qué línea de ORIGEN es visible (SBS, panel izq).
  void _reportVisibleLineSbs() {
    final ctrl = widget.controller;
    if (ctrl == null || !_lCtrl.hasClients || _sbs.isEmpty) return;
    final rowIdx = (_lCtrl.offset / _kLineH).floor().clamp(0, _sbs.length - 1);
    for (var i = rowIdx; i >= 0; i--) {
      final ln = _sbs[i].leftNum;
      if (ln != null) {
        ctrl.visibleOrigLine.value = ln;
        return;
      }
    }
  }

  /// Notifica al controlador qué línea de ORIGEN es visible (unified).
  void _reportVisibleLineUnified() {
    final ctrl = widget.controller;
    if (ctrl == null || !_uCtrl.hasClients || _unified.isEmpty) return;
    final rowIdx = (_uCtrl.offset / _kLineH).floor().clamp(
      0,
      _unified.length - 1,
    );
    for (var i = rowIdx; i >= 0; i--) {
      final ln = _unified[i].origNum;
      if (ln != null) {
        ctrl.visibleOrigLine.value = ln;
        return;
      }
    }
  }

  void _syncR() {
    if (_syncLock || !_rCtrl.hasClients || !_lCtrl.hasClients) return;
    _syncLock = true;
    _rCtrl.jumpTo(_lCtrl.offset.clamp(0.0, _rCtrl.position.maxScrollExtent));
    _syncLock = false;
  }

  void _syncL() {
    if (_syncLock || !_lCtrl.hasClients || !_rCtrl.hasClients) return;
    _syncLock = true;
    _lCtrl.jumpTo(_rCtrl.offset.clamp(0.0, _lCtrl.position.maxScrollExtent));
    _syncLock = false;
  }

  void _onCtrl() {
    if (!mounted) return;
    // ¿Solicitud de scroll a línea específica?
    final lineReq = widget.controller?.lineScrollRequest;
    if (lineReq != null) {
      widget.controller!._lineScrollRequest = null;
      _scrollToOrigLineInView(lineReq);
    }
    final modLineReq = widget.controller?.modLineScrollRequest;
    if (modLineReq != null) {
      widget.controller!._modLineScrollRequest = null;
      _scrollToModLineInView(modLineReq);
    }
    setState(() {});
    // Scroll a hunk solo en navegación explícita (next/previous).
    if (widget.controller?._scrollOnNotify == true) {
      widget.controller!._scrollOnNotify = false;
      _scrollToCurrentHunk();
    }
  }

  /// Scrollea al primer row que tiene [origLineNum] en el lado izquierdo (SBS)
  /// o como número de línea orig (unified).
  void _scrollToOrigLineInView(int origLineNum) {
    if (widget.sideBySide) {
      for (var i = 0; i < _sbs.length; i++) {
        if (_sbs[i].leftNum == origLineNum || _sbs[i].rightNum == origLineNum) {
          final off = i * _kLineH;
          _goto(_lCtrl, off);
          _goto(_rCtrl, off);
          return;
        }
      }
    } else {
      for (var i = 0; i < _unified.length; i++) {
        if (_unified[i].origNum == origLineNum) {
          _goto(_uCtrl, i * _kLineH);
          return;
        }
      }
    }
  }

  /// Scrollea al primer row que tiene [modLineNum] en el lado derecho (SBS)
  /// o como número de línea mod (unified).
  void _scrollToModLineInView(int modLineNum) {
    if (widget.sideBySide) {
      for (var i = 0; i < _sbs.length; i++) {
        if (_sbs[i].rightNum == modLineNum || _sbs[i].leftNum == modLineNum) {
          final off = i * _kLineH;
          _goto(_lCtrl, off);
          _goto(_rCtrl, off);
          return;
        }
      }
    } else {
      for (var i = 0; i < _unified.length; i++) {
        if (_unified[i].modNum == modLineNum) {
          _goto(_uCtrl, i * _kLineH);
          return;
        }
      }
    }
  }

  void _scrollToCurrentHunk() {
    final hi = widget.controller?.currentHunk ?? -1;
    if (hi < 0) return;
    if (widget.sideBySide) {
      if (hi < _sbsHunkRow.length && _sbsHunkRow[hi] >= 0) {
        final off = _sbsHunkRow[hi] * _kLineH;
        _goto(_lCtrl, off);
        _goto(_rCtrl, off);
      }
    } else {
      if (hi < _uHunkRow.length && _uHunkRow[hi] >= 0) {
        _goto(_uCtrl, _uHunkRow[hi] * _kLineH);
      }
    }
  }

  void _goto(ScrollController c, double off) {
    if (!c.hasClients) return;
    c.animateTo(
      off.clamp(0.0, c.position.maxScrollExtent),
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _fullRebuild() {
    final cleanOrig = normalizeDiffEol(widget.origText);
    final cleanMod = normalizeDiffEol(widget.modText);
    _oLines = cleanOrig.split('\n');
    _mLines = cleanMod.split('\n');
    _hunks = computeHunks(cleanOrig, cleanMod);
    var del = 0;
    var add = 0;
    for (final h in _hunks) {
      del += h.origEnd - h.origStart;
      add += h.modEnd - h.modStart;
    }
    _deletedLines = del;
    _addedLines = add;
    _rowsRebuild();
  }

  void _rowsRebuild() {
    _sbs = _buildSbs(
      _oLines,
      _mLines,
      _hunks,
      _expanded,
      widget.showAllLines,
      widget.lineOffset,
    );
    _unified = _buildUnified(
      _oLines,
      _mLines,
      _hunks,
      _expanded,
      widget.showAllLines,
      widget.lineOffset,
    );
    _sbsHunkRow = List.filled(_hunks.length, -1);
    for (var i = 0; i < _sbs.length; i++) {
      final hi = _sbs[i].hunkIdx;
      if (hi >= 0 && _sbsHunkRow[hi] == -1) _sbsHunkRow[hi] = i;
    }
    _uHunkRow = List.filled(_hunks.length, -1);
    for (var i = 0; i < _unified.length; i++) {
      final hi = _unified[i].hunkIdx;
      if (hi >= 0 && _uHunkRow[hi] == -1) _uHunkRow[hi] = i;
    }
  }

  void _expand(int colOrig) {
    _expanded.add(colOrig);
    setState(_rowsRebuild);
  }

  @override
  void didUpdateWidget(NativeDiffViewer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller?.removeListener(_onCtrl);
      widget.controller?.addListener(_onCtrl);
    }
    if (old.origText != widget.origText || old.modText != widget.modText) {
      _expanded.clear();
      setState(_fullRebuild);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.controller?._init(_hunks.length);
      });
    } else if (old.sideBySide != widget.sideBySide ||
        old.showAllLines != widget.showAllLines ||
        old.lineOffset != widget.lineOffset) {
      setState(_rowsRebuild);
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onCtrl);
    _lCtrl.dispose();
    _rCtrl.dispose();
    _uCtrl.dispose();
    super.dispose();
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final cur = widget.controller?.currentHunk ?? -1;
    final hasHeaders =
        (widget.leftTitle?.isNotEmpty ?? false) ||
        (widget.rightTitle?.isNotEmpty ?? false);
    final body = widget.sideBySide
        ? _buildSbs2(dark, cs, cur)
        : _buildUnified2(dark, cs, cur);
    if (!hasHeaders) return body;
    return Column(
      children: [
        _buildPanelHeaderBar(dark, cs),
        Expanded(child: body),
      ],
    );
  }

  Widget _buildPanelHeaderBar(bool dark, ColorScheme cs) {
    final bg = dark ? const Color(0xFF161B22) : const Color(0xFFF6F8FA);
    final div = dark ? const Color(0xFF30363D) : const Color(0xFFD0D7DE);
    final leftColor = widget.leftAccentColor ?? cs.primary;
    final rightColor = widget.rightAccentColor ?? cs.secondary;
    final delColor = dark ? const Color(0xFFFF7B72) : const Color(0xFFCF222E);
    final addColor = dark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37);

    Widget statPill(String text, Color color) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: dark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.7),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );

    Widget sideHeader({
      required String title,
      required Color accent,
      required bool isLeft,
      required bool isEditing,
      required String statText,
      required Color statColor,
      required int statCount,
    }) {
      return Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        color: bg,
        child: Row(
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface.withValues(alpha: 0.88),
                  letterSpacing: 0.2,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isEditing) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.4),
                    width: 0.7,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.edit_rounded, size: 10, color: cs.primary),
                    const SizedBox(width: 3),
                    Text(
                      'EDITANDO',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (statCount > 0) statPill(statText, statColor),
          ],
        ),
      );
    }

    if (!widget.sideBySide) {
      return Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: bg,
          border: Border(bottom: BorderSide(color: div)),
        ),
        child: Row(
          children: [
            if (widget.leftTitle != null) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: leftColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                widget.leftTitle!,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface.withValues(alpha: 0.85),
                ),
              ),
            ],
            if (widget.leftTitle != null && widget.rightTitle != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Icon(
                  Icons.arrow_forward_rounded,
                  size: 13,
                  color: cs.onSurfaceVariant,
                ),
              ),
            if (widget.rightTitle != null) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: rightColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  widget.rightTitle!,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurface.withValues(alpha: 0.85),
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ] else
              const Spacer(),
            if (_deletedLines > 0) ...[
              statPill('−$_deletedLines', delColor),
              const SizedBox(width: 5),
            ],
            if (_addedLines > 0) statPill('+$_addedLines', addColor),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: bg,
        border: Border(bottom: BorderSide(color: div)),
      ),
      child: Row(
        children: [
          Expanded(
            child: sideHeader(
              title: widget.leftTitle ?? 'Origen',
              accent: leftColor,
              isLeft: true,
              isEditing: widget.editableSide == DiffEditSide.source,
              statText: '−$_deletedLines',
              statColor: delColor,
              statCount: _deletedLines,
            ),
          ),
          Container(width: 1, height: 28, color: div),
          Expanded(
            child: sideHeader(
              title: widget.rightTitle ?? 'Destino',
              accent: rightColor,
              isLeft: false,
              isEditing: widget.editableSide == DiffEditSide.target,
              statText: '+$_addedLines',
              statColor: addColor,
              statCount: _addedLines,
            ),
          ),
        ],
      ),
    );
  }

  // ── Side-by-side ───────────────────────────────────────────────────────────

  Widget _buildSbs2(bool dark, ColorScheme cs, int cur) => Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: _panel(dark, cs, cur, isLeft: true)),
      Container(
        width: 1,
        color: dark ? const Color(0xFF30363D) : const Color(0xFFD0D7DE),
      ),
      Expanded(child: _panel(dark, cs, cur, isLeft: false)),
    ],
  );

  Widget _panel(bool dark, ColorScheme cs, int cur, {required bool isLeft}) =>
      ListView.builder(
        controller: isLeft ? _lCtrl : _rCtrl,
        itemCount: _sbs.length,
        itemExtent: _kLineH,
        itemBuilder: (_, i) => _sbsCell(_sbs[i], isLeft, dark, cs, cur),
      );

  Widget _sbsCell(
    _SbsRow row,
    bool isLeft,
    bool dark,
    ColorScheme cs,
    int cur,
  ) {
    if (row.kind == _K.collapsed) {
      return _collapsedCell(row.colCount, row.colOrig, dark);
    }

    final text = isLeft ? row.left : row.right;
    final num = isLeft ? row.leftNum : row.rightNum;
    final isChanged = row.kind == _K.changed;
    final isCurrent = isChanged && row.hunkIdx == cur;
    final hasSide = text != null;
    final editable =
        text != null &&
        widget.onEditLine != null &&
        ((isLeft && widget.editableSide == DiffEditSide.source) ||
            (!isLeft && widget.editableSide == DiffEditSide.target));
    final searchHit =
        text != null &&
        widget.searchQuery.trim().isNotEmpty &&
        text.toUpperCase().contains(widget.searchQuery.trim().toUpperCase());

    final emptyBg = dark ? const Color(0xFF14181F) : const Color(0xFFF6F8FA);
    final gutterNeutral = dark
        ? const Color(0xFF161B22)
        : const Color(0xFFF6F8FA);
    final gutterDivider = dark
        ? const Color(0xFF262C36)
        : const Color(0xFFE5E9F0);

    Color? bg;
    Color lnBg;
    if (isChanged) {
      if (isLeft) {
        bg = hasSide
            ? (dark ? const Color(0xFF311B1F) : const Color(0xFFFFEBE9))
            : emptyBg;
        lnBg = hasSide
            ? (dark ? const Color(0xFF4C2228) : const Color(0xFFFFD7D5))
            : emptyBg;
      } else {
        bg = hasSide
            ? (dark ? const Color(0xFF172D20) : const Color(0xFFE6FFEC))
            : emptyBg;
        lnBg = hasSide
            ? (dark ? const Color(0xFF1F472E) : const Color(0xFFCCFFD8))
            : emptyBg;
      }
      if (searchHit) {
        bg = Color.alphaBlend(
          (dark ? const Color(0xFFD29922) : const Color(0xFFFFD33D)).withValues(
            alpha: dark ? 0.30 : 0.42,
          ),
          bg,
        );
      }
    } else {
      bg = searchHit
          ? (dark ? const Color(0xFF423610) : const Color(0xFFFFF5B8))
          : null;
      lnBg = searchHit
          ? (dark ? const Color(0xFF554512) : const Color(0xFFFFEA8A))
          : gutterNeutral;
    }

    final showBtn =
        isChanged &&
        hasSide &&
        (isLeft
            ? widget.onApplyLineToTarget != null
            : widget.onApplyLineToSource != null);

    final lnNumStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 10,
      height: 1.0,
      color: dark ? const Color(0xFF7D8590) : const Color(0xFF6E7781),
    );

    final Widget gutter = Container(
      width: 50,
      decoration: BoxDecoration(
        color: lnBg,
        border: Border(right: BorderSide(color: gutterDivider, width: 0.8)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 5),
              child: Text(
                num != null ? '$num' : '',
                textAlign: TextAlign.right,
                style: lnNumStyle,
              ),
            ),
          ),
          if (showBtn)
            Tooltip(
              message: isLeft
                  ? 'Copiar línea a Destino'
                  : 'Copiar línea a Origen',
              waitDuration: const Duration(milliseconds: 500),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => isLeft
                      ? widget.onApplyLineToTarget!(row.hunkIdx, row.hunkRow)
                      : widget.onApplyLineToSource!(row.hunkIdx, row.hunkRow),
                  child: Container(
                    width: 15,
                    height: double.infinity,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    decoration: BoxDecoration(
                      color:
                          (isLeft
                                  ? const Color(0xFF238636)
                                  : const Color(0xFFD97706))
                              .withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: Icon(
                      isLeft
                          ? Icons.arrow_forward_rounded
                          : Icons.arrow_back_rounded,
                      size: 10,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: bg,
        border: isCurrent
            ? Border(
                left: BorderSide(color: cs.primary, width: isLeft ? 3 : 0),
                right: BorderSide(color: cs.primary, width: isLeft ? 0 : 3),
              )
            : null,
      ),
      child: Row(
        children: [
          gutter,
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: text != null
                  ? editable
                        ? _editableLine(
                            text,
                            num!,
                            isSource: isLeft,
                            dark: dark,
                          )
                        : _lineContent(
                            text: text,
                            other: isLeft ? row.right : row.left,
                            showLeft: isLeft,
                            isChanged: isChanged,
                            dark: dark,
                          )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }

  // ── Unified ────────────────────────────────────────────────────────────────

  Widget _buildUnified2(bool dark, ColorScheme cs, int cur) => ListView.builder(
    controller: _uCtrl,
    itemCount: _unified.length,
    itemExtent: _kLineH,
    itemBuilder: (_, i) => _uCell(_unified[i], dark, cs, cur),
  );

  Widget _uCell(_URow row, bool dark, ColorScheme cs, int cur) {
    if (row.kind == _K.collapsed) {
      return _collapsedCell(row.colCount, row.colOrig, dark);
    }

    final isCurrent = row.hunkIdx >= 0 && row.hunkIdx == cur;
    final isChanged = row.kind == _K.changed;
    final isSource = !row.isAdded;
    final lineNumber = isSource ? row.origNum : row.modNum;
    final editable =
        row.text != null &&
        lineNumber != null &&
        widget.onEditLine != null &&
        ((isSource && widget.editableSide == DiffEditSide.source) ||
            (!isSource && widget.editableSide == DiffEditSide.target));
    final searchHit =
        row.text != null &&
        widget.searchQuery.trim().isNotEmpty &&
        row.text!.toUpperCase().contains(
          widget.searchQuery.trim().toUpperCase(),
        );
    final gutterNeutral = dark
        ? const Color(0xFF161B22)
        : const Color(0xFFF6F8FA);
    final gutterDivider = dark
        ? const Color(0xFF262C36)
        : const Color(0xFFE5E9F0);
    Color? bg;
    Color lnBg;
    String sign;
    Color signColor;

    if (isChanged) {
      if (row.isAdded) {
        bg = dark ? const Color(0xFF172D20) : const Color(0xFFE6FFEC);
        lnBg = dark ? const Color(0xFF1F472E) : const Color(0xFFCCFFD8);
        sign = '+';
        signColor = dark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37);
      } else {
        bg = dark ? const Color(0xFF311B1F) : const Color(0xFFFFEBE9);
        lnBg = dark ? const Color(0xFF4C2228) : const Color(0xFFFFD7D5);
        sign = '−';
        signColor = dark ? const Color(0xFFFF7B72) : const Color(0xFFCF222E);
      }
      if (searchHit) {
        bg = Color.alphaBlend(
          (dark ? const Color(0xFFD29922) : const Color(0xFFFFD33D)).withValues(
            alpha: dark ? 0.30 : 0.42,
          ),
          bg,
        );
      }
    } else {
      bg = searchHit
          ? (dark ? const Color(0xFF423610) : const Color(0xFFFFF5B8))
          : null;
      lnBg = searchHit
          ? (dark ? const Color(0xFF554512) : const Color(0xFFFFEA8A))
          : gutterNeutral;
      sign = ' ';
      signColor = Colors.transparent;
    }

    final lnC = dark ? const Color(0xFF7D8590) : const Color(0xFF6E7781);
    final lnStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 10,
      height: 1.0,
      color: lnC,
    );

    return Container(
      decoration: BoxDecoration(
        color: bg,
        border: isCurrent
            ? Border(left: BorderSide(color: cs.primary, width: 3))
            : null,
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            alignment: Alignment.centerRight,
            color: lnBg,
            padding: const EdgeInsets.only(right: 5),
            child: Text(
              row.origNum != null ? '${row.origNum}' : '',
              style: lnStyle,
            ),
          ),
          Container(
            width: 38,
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(
              color: lnBg,
              border: Border(
                right: BorderSide(color: gutterDivider, width: 0.8),
              ),
            ),
            padding: const EdgeInsets.only(right: 5),
            child: Text(
              row.modNum != null ? '${row.modNum}' : '',
              style: lnStyle,
            ),
          ),
          SizedBox(
            width: 18,
            child: Text(
              sign,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 12,
                height: 1.0,
                color: signColor,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: editable
                  ? _editableLine(
                      row.text!,
                      lineNumber,
                      isSource: isSource,
                      dark: dark,
                    )
                  : Text(
                      row.text ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _kFont.copyWith(
                        color: dark
                            ? const Color(0xFFE6EDF3)
                            : const Color(0xFF1F2328),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _editableLine(
    String text,
    int lineNumber, {
    required bool isSource,
    required bool dark,
  }) => Tooltip(
    message: 'Editá esta línea y presioná Enter para confirmar',
    child: TextFormField(
      initialValue: text,
      maxLines: 1,
      textInputAction: TextInputAction.done,
      style: _kFont.copyWith(color: dark ? Colors.white : Colors.black87),
      decoration: const InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
      ),
      onFieldSubmitted: (value) =>
          widget.onEditLine?.call(isSource, lineNumber, value),
    ),
  );

  // ── Collapsed ──────────────────────────────────────────────────────────────

  Widget _collapsedCell(int count, int colOrig, bool dark) {
    final bg = dark ? const Color(0xFF1C2330) : const Color(0xFFDDF4FF);
    final fg = dark ? const Color(0xFF8B949E) : const Color(0xFF0969DA);
    final border = dark ? const Color(0xFF2D3748) : const Color(0xFFB6E3FF);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => _expand(colOrig),
        child: Container(
          decoration: BoxDecoration(
            color: bg,
            border: Border.symmetric(
              horizontal: BorderSide(color: border, width: 0.5),
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.unfold_more_rounded, size: 13, color: fg),
              const SizedBox(width: 5),
              Text(
                '$count líneas sin cambios · clic para expandir',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Intra-line char diff ───────────────────────────────────────────────────

  Widget _lineContent({
    required String text,
    required String? other,
    required bool showLeft,
    required bool isChanged,
    required bool dark,
  }) {
    final base = _kFont.copyWith(
      color: dark ? const Color(0xFFE6EDF3) : const Color(0xFF1F2328),
    );
    if (!isChanged || other == null || text.length + other.length > 600) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base,
      );
    }
    final left = showLeft ? text.trimRight() : other.trimRight();
    final right = showLeft ? other.trimRight() : text.trimRight();
    final ds = dmp.diff(left, right, timeout: 0.5);
    final spans = <InlineSpan>[];
    for (final d in ds) {
      if (d.operation == dmp.DIFF_EQUAL) {
        spans.add(TextSpan(text: d.text, style: base));
      } else if (showLeft && d.operation == dmp.DIFF_DELETE) {
        spans.add(
          TextSpan(
            text: d.text,
            style: base.copyWith(
              backgroundColor: dark
                  ? const Color(0xFF8E2B32)
                  : const Color(0xFFFFB8B5),
              color: dark ? const Color(0xFFFFD8D6) : const Color(0xFF82071E),
            ),
          ),
        );
      } else if (!showLeft && d.operation == dmp.DIFF_INSERT) {
        spans.add(
          TextSpan(
            text: d.text,
            style: base.copyWith(
              backgroundColor: dark
                  ? const Color(0xFF236638)
                  : const Color(0xFFABF2BC),
              color: dark ? const Color(0xFFD2FEDB) : const Color(0xFF116329),
            ),
          ),
        );
      }
    }
    if (spans.isEmpty) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: base,
      );
    }
    return RichText(
      text: TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

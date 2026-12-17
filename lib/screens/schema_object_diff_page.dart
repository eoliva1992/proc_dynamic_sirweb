import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:shared_preferences/shared_preferences.dart';
import '../services/app_log.dart';
import '../services/backup_service.dart';
import '../services/schema_service.dart';
import '../utils/ambiente_diff_resolver.dart';
import '../widgets/_editor_theme_palette.dart';
import '../widgets/ambiente_selector.dart';
import '../widgets/app_toast.dart';
import '../widgets/constellation_background.dart';
import '../widgets/floating_window.dart';
import '../widgets/native_diff_viewer.dart';

// ─────────────────────────────────────────────────────────────────────────────

/// Abre el comparador de objetos de esquema como ventana flotante.
///
/// Usa la misma infraestructura que el resto de los modales de la app
/// (`showFloatingWindow` → overlay raíz, sin barrera modal): se puede mover con
/// el cursor arrastrando la barra de título, redimensionar desde los bordes,
/// minimizar a la barra inferior y maximizar (F11). Mientras está abierta el
/// resto de la aplicación sigue siendo utilizable.
///
/// Devuelve el callback para cerrarla programáticamente.
VoidCallback showSchemaObjectDiff(
  BuildContext context, {
  required String objectName,
  required String objectType,
  required String sourceAmbiente,
}) {
  AppLog.instance.transaction(
    'Abrir comparador de $objectName ($objectType)',
    source: 'Comparación',
    datos: {'Origen': sourceAmbiente},
  );
  return showFloatingWindow(
    context,
    (close) => SchemaObjectDiffPage(
      objectName: objectName,
      objectType: objectType,
      sourceAmbiente: sourceAmbiente,
      onClose: close,
    ),
  );
}

class SchemaObjectDiffPage extends StatefulWidget {
  final String objectName;
  final String objectType; // PROCEDURE, FUNCTION, PACKAGE, TYPE
  final String sourceAmbiente;

  /// Cierra la ventana flotante. Si es `null` se hace `Navigator.pop`.
  final VoidCallback? onClose;

  const SchemaObjectDiffPage({
    super.key,
    required this.objectName,
    required this.objectType,
    required this.sourceAmbiente,
    this.onClose,
  });

  @override
  State<SchemaObjectDiffPage> createState() => _SchemaObjectDiffPageState();
}

class _SchemaObjectDiffPageState extends State<SchemaObjectDiffPage> {
  /// Ancho mínimo de la ventana: por debajo la toolbar no entra.
  static const double _kMinW = 720;

  /// Alto de la barra de título.
  static const double _kHeaderH = 44;
  // ── Ambientes comparados ───────────────────────────────────────────────────
  /// Ambiente ORIGEN (izquierda). Editable desde la toolbar.
  late String _sourceAmbiente;

  /// Ambiente DESTINO (derecha). Editable desde la toolbar.
  late String _targetAmbiente;

  /// Estado del objeto en Oracle (`ALL_OBJECTS.STATUS`) por ambiente.
  String? _sourceStatus;
  String? _targetStatus;
  bool _statusLoading = true;

  /// Cambia uno de los ambientes comparados.
  ///
  /// Si el nuevo ambiente coincide con el del otro lado, se intercambian para
  /// que nunca se compare un ambiente contra sí mismo.
  ///
  /// No dispara la comparación: sólo prepara los ambientes. El usuario decide
  /// cuándo traer el código con el botón **Comparar**.
  void _changeAmbiente(String nuevo, {required bool isSource}) {
    if (nuevo == (isSource ? _sourceAmbiente : _targetAmbiente)) return;
    setState(() {
      if (isSource) {
        if (nuevo == _targetAmbiente) _targetAmbiente = _sourceAmbiente;
        _sourceAmbiente = nuevo;
      } else {
        if (nuevo == _sourceAmbiente) _sourceAmbiente = _targetAmbiente;
        _targetAmbiente = nuevo;
      }
      _resetComparacion();
    });
    _loadObjectStatuses();
  }

  /// Intercambia origen y destino. Tampoco recompara automáticamente.
  void _swapAmbientes() {
    setState(() {
      final tmp = _sourceAmbiente;
      _sourceAmbiente = _targetAmbiente;
      _targetAmbiente = tmp;
      _resetComparacion();
    });
    _loadObjectStatuses();
  }

  /// Descarta la comparación en curso (se debe volver a pulsar *Comparar*).
  void _resetComparacion() {
    _sourceCode = null;
    _sourceData = null;
    _targetData = null;
    _compilationErrors = [];
    _focusedProcName = null;
    _procItems = [];
    _sidebarActiveIdx = -1;
    _history.clear();
    _error = null;
    _sourceMissing = false;
    _targetMissing = false;
    _editSide = DiffEditSide.none;
  }

  Future<String?> _fetchObjectStatus(String ambiente) async {
    final readAmbiente = AmbienteDiffResolver.resolveReadAmbienteForDiff(
      ambiente,
    );
    try {
      final info = await SchemaService.instance.getObjectInfo(
        widget.objectName,
        widget.objectType,
        ambiente: readAmbiente,
      );
      for (final property in info) {
        if (property.name.toUpperCase() == 'STATUS') {
          return property.value.trim().toUpperCase();
        }
      }
    } catch (_) {}
    return null;
  }

  Future<void> _loadObjectStatuses() async {
    final sourceAmbiente = _sourceAmbiente;
    final targetAmbiente = _targetAmbiente;
    setState(() => _statusLoading = true);
    final statuses = await Future.wait([
      _fetchObjectStatus(sourceAmbiente),
      _fetchObjectStatus(targetAmbiente),
    ]);
    if (!mounted ||
        sourceAmbiente != _sourceAmbiente ||
        targetAmbiente != _targetAmbiente) {
      return;
    }
    setState(() {
      _sourceStatus = statuses[0];
      _targetStatus = statuses[1];
      _statusLoading = false;
    });
  }

  // ── Carga ──────────────────────────────────────────────────────────────────
  bool _loading = false;
  String? _sourceCode;
  String? _error;

  /// El objeto no existe en el ambiente ORIGEN.
  bool _sourceMissing = false;

  /// El objeto no existe en el ambiente DESTINO.
  bool _targetMissing = false;

  /// Transferencia (creación del objeto en el ambiente donde falta) en curso.
  bool _transferring = false;

  /// Ambiente donde falta el objeto (null si existe en ambos).
  String? get _missingAmbiente => _sourceMissing
      ? _sourceAmbiente
      : (_targetMissing ? _targetAmbiente : null);

  /// Ambiente que sí tiene el objeto cuando falta en el otro lado.
  String get _presentAmbiente =>
      _sourceMissing ? _targetAmbiente : _sourceAmbiente;

  // ── Paquete (SPEC/BODY) ────────────────────────────────────────────────────
  ({String spec, String? body})? _sourceData;
  ({String spec, String? body})? _targetData;
  String _part = 'BODY';
  bool get _isPackage => widget.objectType == 'PACKAGE';

  // ── Compilación ────────────────────────────────────────────────────────────
  bool _errorsExpanded = false;
  bool _compiling = false;
  List<({int line, int position, String text, String attribute})>
  _compilationErrors = [];

  // ── Vista ──────────────────────────────────────────────────────────────────
  static const String _prefKeySideBySide = 'schema_object_diff_side_by_side';
  static const String _prefKeyShowAllLines =
      'schema_object_diff_show_all_lines';
  bool _sideBySide = true;
  bool _showAllLines = true; // por defecto muestra el código completo

  // ── Geometría de la ventana flotante ───────────────────────────────────────
  /// Desplazamiento respecto del centro de la pantalla (arrastre).
  Offset _position = Offset.zero;
  double? _winW;
  double? _winH;

  /// Ventana maximizada (ocupa casi toda la pantalla).
  bool _maximized = false;

  /// Ventana minimizada a la barra inferior.
  bool _minimized = false;
  int? _slot;

  /// Geometría previa, para restaurar al des-maximizar.
  double? _restoreW;
  double? _restoreH;
  Offset _restorePos = Offset.zero;

  /// 180 ms al maximizar/minimizar; cero mientras se arrastra o redimensiona.
  Duration _anim = Duration.zero;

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
        // Devolver el teclado a la app mientras la ventana está minimizada.
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });
  }

  void _close() {
    FloatingWindowSlots.release(_slot);
    _slot = null;
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  // ── Sidebar (solo PACKAGE) ─────────────────────────────────────────────────
  String _sidebarFilter = '';
  bool _sidebarVisible = true;
  double _sidebarWidth = 210;
  final _sidebarListCtrl = ScrollController();
  int _sidebarActiveIdx = -1; // índice activo en _procItems
  List<({String name, String type, int lineNum, int lineEnd})> _procItems = [];

  // ── Foco en procedimiento ──────────────────────────────────────────────────
  /// Nombre del procedimiento enfocado. null = sin foco (vista completa).
  String? _focusedProcName;

  // ── Texto ──────────────────────────────────────────────────────────────────
  String _modifiedText = '';
  late String _currentOriginal;

  // ── Historial y controlador ────────────────────────────────────────────────
  final _diffCtrl = NativeDiffController();
  final _history = <({String original, String modified})>[];
  final _sidebarFilterCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  DiffEditSide _editSide = DiffEditSide.none;
  String _searchQuery = '';
  int _searchIndex = 0;

  // ─────────────────────────────────────────────────────────────────────────
  // Lifecycle
  // ─────────────────────────────────────────────────────────────────────────

  @override
  void initState() {
    super.initState();
    _sidebarFilterCtrl.addListener(() {
      setState(() => _sidebarFilter = _sidebarFilterCtrl.text);
    });
    _sourceAmbiente = widget.sourceAmbiente;
    _targetAmbiente = AmbienteSelector.ambientes.firstWhere(
      (a) => a != _sourceAmbiente,
    );
    _diffCtrl.visibleOrigLine.addListener(_onVisibleLineChanged);
    unawaited(_loadDiffViewPreferences());
    _loadObjectStatuses();
  }

  Future<void> _loadDiffViewPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedSideBySide = prefs.getBool(_prefKeySideBySide);
      final savedShowAll = prefs.getBool(_prefKeyShowAllLines);
      if (!mounted) return;
      if (savedSideBySide != null || savedShowAll != null) {
        setState(() {
          if (savedSideBySide != null) _sideBySide = savedSideBySide;
          if (savedShowAll != null) _showAllLines = savedShowAll;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveDiffViewPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKeySideBySide, _sideBySide);
      await prefs.setBool(_prefKeyShowAllLines, _showAllLines);
    } catch (_) {}
  }

  @override
  void dispose() {
    FloatingWindowSlots.release(_slot);
    _diffCtrl.dispose();
    _sidebarFilterCtrl.dispose();
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _sidebarListCtrl.dispose();
    super.dispose();
  }

  /// Sincroniza el ítem activo del sidebar con la línea visible en el visor.
  void _onVisibleLineChanged() {
    if (!mounted || _procItems.isEmpty) return;
    final visLine = _diffCtrl.visibleOrigLine.value;
    var newIdx = -1;
    for (var i = _procItems.length - 1; i >= 0; i--) {
      if (_procItems[i].lineNum <= visLine) {
        newIdx = i;
        break;
      }
    }
    if (newIdx == _sidebarActiveIdx) return;
    _sidebarActiveIdx = newIdx;
    // Auto-scroll del sidebar al ítem activo
    if (newIdx >= 0 && _sidebarListCtrl.hasClients) {
      const itemH = 38.0;
      final off = newIdx * itemH;
      final vp = _sidebarListCtrl.position.viewportDimension;
      final cur = _sidebarListCtrl.offset;
      if (off < cur || off + itemH > cur + vp) {
        _sidebarListCtrl.animateTo(
          off.clamp(0.0, _sidebarListCtrl.position.maxScrollExtent),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
      }
    }
    // Rebuild solo para el highlight
    if (mounted) setState(() {});
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Helpers de foco
  // ─────────────────────────────────────────────────────────────────────────

  /// Ítem del proc actualmente enfocado (null si sin foco).
  ({String name, String type, int lineNum, int lineEnd})?
  get _focusedProcItem => _focusedProcName == null
      ? null
      : _procItems.where((p) => p.name == _focusedProcName).firstOrNull;

  /// Texto ORIGEN que el visor muestra (fragmento si hay foco).
  String get _viewOrig {
    final fp = _focusedProcItem;
    if (fp == null) return _currentOriginal;
    final lines = _currentOriginal.split('\n');
    final s = (fp.lineNum - 1).clamp(0, lines.length);
    final e = fp.lineEnd.clamp(s, lines.length);
    return lines.sublist(s, e).join('\n');
  }

  /// Texto DESTINO que el visor muestra (fragmento si hay foco).
  /// Usa los límites del procedimiento en _modifiedText (no los del origen).
  String get _viewMod {
    final fp = _focusedProcItem;
    if (fp == null) return _modifiedText;
    final bounds = _findProcBounds(fp.name, _modifiedText);
    if (bounds == null) {
      return _modifiedText; // proc no encontrado en destino → vista completa
    }
    final lines = _modifiedText.split('\n');
    final s = (bounds.lineNum - 1).clamp(0, lines.length);
    final e = bounds.lineEnd.clamp(s, lines.length);
    return lines.sublist(s, e).join('\n');
  }

  List<({bool isSource, int line})> get _searchMatches {
    final q = _searchQuery.trim().toUpperCase();
    if (q.isEmpty) return const [];
    final matches = <({bool isSource, int line})>[];
    for (final entry in _viewOrig.split('\n').asMap().entries) {
      if (entry.value.toUpperCase().contains(q)) {
        matches.add((isSource: true, line: entry.key + 1 + _viewLineOffset));
      }
    }
    for (final entry in _viewMod.split('\n').asMap().entries) {
      if (entry.value.toUpperCase().contains(q)) {
        matches.add((isSource: false, line: entry.key + 1 + _viewLineOffset));
      }
    }
    return matches;
  }

  void _setSearchQuery(String value) {
    setState(() {
      _searchQuery = value;
      _searchIndex = 0;
    });
    if (value.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _searchQuery != value) return;
        final matches = _searchMatches;
        if (matches.isNotEmpty) {
          _diffCtrl.scrollToOrigLine(matches.first.line);
        }
      });
    }
  }

  void _moveSearch(int delta) {
    final matches = _searchMatches;
    if (matches.isEmpty) return;
    setState(() {
      _searchIndex = (_searchIndex + delta) % matches.length;
      if (_searchIndex < 0) _searchIndex += matches.length;
    });
    _diffCtrl.scrollToOrigLine(matches[_searchIndex].line);
  }

  /// Offset para números de línea del visor cuando hay foco.
  int get _viewLineOffset => (_focusedProcItem?.lineNum ?? 1) - 1;

  /// Reconstruye DESTINO completo reemplazando el fragmento enfocado por [fragment].
  /// Usa los límites del procedimiento en _modifiedText para un corte preciso.
  String _spliceMod(String fragment) {
    final fp = _focusedProcItem;
    if (fp == null) return fragment;
    final bounds = _findProcBounds(fp.name, _modifiedText);
    if (bounds == null) {
      return fragment; // no se puede empalmar, retornar tal cual
    }
    final lines = _modifiedText.split('\n');
    final s = (bounds.lineNum - 1).clamp(0, lines.length);
    final e = bounds.lineEnd.clamp(s, lines.length);
    return [
      ...lines.sublist(0, s),
      ...fragment.split('\n'),
      ...lines.sublist(e),
    ].join('\n');
  }

  /// Reconstruye ORIGEN completo reemplazando el fragmento enfocado por [fragment].
  String _spliceOrig(String fragment) {
    final fp = _focusedProcItem;
    if (fp == null) return fragment;
    final lines = _currentOriginal.split('\n');
    final s = (fp.lineNum - 1).clamp(0, lines.length);
    final e = fp.lineEnd.clamp(s, lines.length);
    return [
      ...lines.sublist(0, s),
      ...fragment.split('\n'),
      ...lines.sublist(e),
    ].join('\n');
  }

  void _focusProc(String name) => setState(() {
    _focusedProcName = name;
    _compilationErrors = [];
  });

  void _clearFocus() => setState(() => _focusedProcName = null);

  // ─────────────────────────────────────────────────────────────────────────
  // Helpers
  // ─────────────────────────────────────────────────────────────────────────

  String _extract(({String spec, String? body}) data, {String? forPart}) {
    final p = forPart ?? _part;
    if (_isPackage && p == 'SPEC') return data.spec;
    if (data.body != null && data.body!.isNotEmpty) return data.body!;
    return data.spec;
  }

  String get _objectTypeName => switch (widget.objectType) {
    'PACKAGE' => 'Paquete',
    'PROCEDURE' => 'Procedimiento',
    'FUNCTION' => 'Función',
    'TYPE' => 'Tipo',
    _ => widget.objectType,
  };

  String get _bodyNote => _isPackage ? ' · ${_part.toLowerCase()}' : '';

  // ─────────────────────────────────────────────────────────────────────────
  // Carga / compilación
  // ─────────────────────────────────────────────────────────────────────────

  /// `true` cuando el error del backend significa "el objeto no existe en ese
  /// ambiente" (y no un fallo real de conexión / permisos).
  static bool _isMissingObjectError(Object e) {
    final m = e
        .toString()
        .toLowerCase()
        .replaceAll('ó', 'o')
        .replaceAll('í', 'i');
    return m.contains('no se encontro codigo fuente') ||
        m.contains('no se encontro el objeto') ||
        m.contains('no existe');
  }

  /// Trae el fuente de un ambiente. Devuelve `null` si el objeto no existe allí.
  ///
  /// Cuando [ambiente] apunta a Producción, lee desde `Replica` (actualizada
  /// dos veces al día desde Producción) para evitar restricciones de permisos.
  Future<({String spec, String? body})?> _fetchSource(String ambiente) async {
    final readAmbiente = AmbienteDiffResolver.resolveReadAmbienteForDiff(
      ambiente,
    );
    try {
      return await SchemaService.instance.getObjectSource(
        widget.objectName,
        widget.objectType,
        ambiente: readAmbiente,
      );
    } catch (e) {
      if (_isMissingObjectError(e)) return null;
      rethrow;
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _sourceMissing = false;
      // Al comparar se oculta el modo edición para maximizar el espacio del diff.
      _editSide = DiffEditSide.none;
      _targetMissing = false;
    });
    try {
      final results = await Future.wait([
        _fetchSource(_sourceAmbiente),
        _fetchSource(_targetAmbiente),
      ]);
      if (!mounted) return;
      final srcRaw = results[0];
      final tgtRaw = results[1];
      // No existe en ninguno de los dos ambientes: no hay nada que comparar.
      if (srcRaw == null && tgtRaw == null) {
        setState(() {
          _error =
              'El objeto ${widget.objectName} no existe en $_sourceAmbiente '
              'ni en $_targetAmbiente.';
          _loading = false;
        });
        return;
      }
      const ({String spec, String? body}) vacio = (spec: '', body: null);
      final srcData = srcRaw ?? vacio;
      final tgtData = tgtRaw ?? vacio;
      final src = _extract(srcData);
      final tgt = _extract(tgtData);
      final procs = _parseProcFuncs(src.isNotEmpty ? src : tgt);
      AppLog.instance.transaction(
        'Comparar ${widget.objectName}: $_sourceAmbiente vs $_targetAmbiente',
        source: 'Comparación',
        datos: {
          'Origen': srcRaw == null ? 'no existe' : '${src.length} chars',
          'Destino': tgtRaw == null ? 'no existe' : '${tgt.length} chars',
          'Iguales': (src == tgt).toString(),
        },
      );
      setState(() {
        _sourceMissing = srcRaw == null;
        _targetMissing = tgtRaw == null;
        _sourceData = srcData;
        _targetData = tgtData;
        _sourceCode = src;
        _modifiedText = tgt;
        _editSide = DiffEditSide.none;
        _currentOriginal = src;
        _history.clear();
        _loading = false;
        _sidebarFilterCtrl.clear();
        _sidebarFilter = '';
        _procItems = procs;
        _focusedProcName = null;
        _sidebarActiveIdx = procs.isNotEmpty
            ? 0
            : -1; // primer ítem por defecto
      });
    } catch (e, st) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
      AppLog.instance.exception(
        'Comparar ${widget.objectName}',
        e,
        stack: st,
        source: 'Comparación',
        datos: {
          'Objeto': '${widget.objectName} (${widget.objectType})',
          'Origen': _sourceAmbiente,
          'Destino': _targetAmbiente,
        },
      );
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Transferencia al ambiente donde el objeto no existe
  // ─────────────────────────────────────────────────────────────────────────

  /// Incluir los privilegios (GRANT) del ambiente origen en la transferencia.
  bool _transferGrants = true;

  /// Incluir los sinónimos (públicos y privados) en la transferencia.
  bool _transferSynonyms = true;

  /// Owner del objeto en [ambiente] (`INTEGRACION`, `SIR`, …). Vacío si no se
  /// puede resolver: en ese caso el DDL se emite sin calificar el esquema.
  Future<String> _resolveOwner(String ambiente) async {
    final readAmbiente = AmbienteDiffResolver.resolveReadAmbienteForDiff(
      ambiente,
    );
    try {
      final info = await SchemaService.instance.getObjectInfo(
        widget.objectName,
        widget.objectType,
        ambiente: readAmbiente,
      );
      for (final e in info) {
        if (e.name.toUpperCase() == 'OWNER') return e.value.toUpperCase();
      }
    } catch (_) {
      /* se ignora: se usa el nombre sin esquema */
    }
    return '';
  }

  /// `OWNER.OBJETO` o sólo `OBJETO` si no se resolvió el owner.
  String _qualified(String owner) =>
      owner.isEmpty ? widget.objectName : '$owner.${widget.objectName}';

  /// Crea el objeto en el ambiente donde falta compilando el fuente completo
  /// del ambiente que sí lo tiene, y replica sus GRANTs y sinónimos.
  ///
  /// Para PACKAGE compila SPEC y luego BODY. El objeto se crea con
  /// `CREATE OR REPLACE`, por lo que queda compilado y registrado en el
  /// diccionario de la base destino.
  Future<void> _transferMissing() async {
    final destino = _missingAmbiente;
    if (destino == null || _transferring) return;
    final origenAmbiente = _presentAmbiente;
    final origen = _sourceMissing ? _targetData : _sourceData;
    if (origen == null) return;

    setState(() {
      _transferring = true;
      _compilationErrors = [];
    });
    AppLog.instance.info(
      'Transferencia ${widget.objectName} ($_objectTypeName): '
      '$origenAmbiente → $destino',
      source: 'Transferencia',
    );
    try {
      final errores =
          <({int line, int position, String text, String attribute})>[];

      // ── 1. Objeto ────────────────────────────────────────────────────────
      if (_isPackage) {
        if (origen.spec.trim().isNotEmpty) {
          errores.addAll(
            await SchemaService.instance.compileObject(
              origen.spec,
              widget.objectName,
              'PACKAGE',
              ambiente: destino,
            ),
          );
        }
        final body = origen.body ?? '';
        if (errores.isEmpty && body.trim().isNotEmpty) {
          errores.addAll(
            await SchemaService.instance.compileObject(
              body,
              widget.objectName,
              'PACKAGE BODY',
              ambiente: destino,
            ),
          );
        }
      } else {
        final texto = _extract(origen);
        if (texto.trim().isEmpty) {
          throw Exception('No hay fuente para transferir.');
        }
        errores.addAll(
          await SchemaService.instance.compileObject(
            texto,
            widget.objectName,
            widget.objectType,
            ambiente: destino,
          ),
        );
      }

      if (errores.isNotEmpty) {
        AppLog.instance.compilation(
          objectName: widget.objectName,
          objectType: widget.objectType,
          ambiente: destino,
          errors: errores,
          source: 'Transferencia',
        );
        if (!mounted) return;
        setState(() {
          _transferring = false;
          _compilationErrors = errores;
        });
        AppToast.error(
          'La transferencia a $destino terminó con errores de compilación '
          '— ver consola',
        );
        return;
      }
      AppLog.instance.compilation(
        objectName: widget.objectName,
        objectType: widget.objectType,
        ambiente: destino,
        errors: const [],
        source: 'Transferencia',
      );

      // ── 2. GRANTs y sinónimos ────────────────────────────────────────────
      final extras = await _transferGrantsAndSynonyms(
        origenAmbiente: origenAmbiente,
        destino: destino,
      );

      if (!mounted) return;
      setState(() => _transferring = false);

      final resumen = StringBuffer('${widget.objectName} creado en $destino');
      if (extras.grants > 0) {
        resumen.write(' · ${extras.grants} grant(s)');
      }
      if (extras.synonyms > 0) {
        resumen.write(' · ${extras.synonyms} sinónimo(s)');
      }
      AppToast.success(resumen.toString(), source: 'Transferencia');
      if (extras.fallos.isNotEmpty) {
        AppToast.errorWithDetail(
          'No se pudieron aplicar ${extras.fallos.length} sentencia(s) '
          'en $destino',
          extras.fallos.join('\n'),
          source: 'Transferencia',
        );
      }
      await _load();
    } catch (e, st) {
      if (!mounted) return;
      setState(() => _transferring = false);
      AppLog.instance.exception(
        'Transferir ${widget.objectName} a $destino',
        e,
        stack: st,
        source: 'Transferencia',
        datos: {
          'Objeto': '${widget.objectName} ($_objectTypeName)',
          'Origen': origenAmbiente,
          'Destino': destino,
        },
      );
      AppToast.error(
        'Falló la transferencia a $destino: ${AppLog.describe(e)} '
        '— ver consola',
      );
    }
  }

  /// Replica en [destino] los privilegios y sinónimos que el objeto tiene en
  /// [origenAmbiente].
  ///
  /// Genera y ejecuta sentencias del estilo:
  /// ```sql
  /// GRANT EXECUTE ON INTEGRACION.OBJ_RECIBOS TO PUBLIC;
  /// CREATE OR REPLACE PUBLIC SYNONYM OBJ_RECIBOS FOR INTEGRACION.OBJ_RECIBOS;
  /// ```
  /// Nunca aborta la transferencia: los fallos se acumulan y se informan.
  Future<({int grants, int synonyms, List<String> fallos})>
  _transferGrantsAndSynonyms({
    required String origenAmbiente,
    required String destino,
  }) async {
    final fallos = <String>[];
    var grantsOk = 0;
    var synonymsOk = 0;
    if (!_transferGrants && !_transferSynonyms) {
      return (grants: 0, synonyms: 0, fallos: fallos);
    }

    // El owner se resuelve en el destino (ya se creó el objeto allí); si no se
    // puede, se usa el del origen.
    var owner = await _resolveOwner(destino);
    if (owner.isEmpty) owner = await _resolveOwner(origenAmbiente);
    final target = _qualified(owner);

    Future<void> run(String ddl) async {
      try {
        await SchemaService.instance.executeDdl(
          ddl,
          objectName: widget.objectName,
          objectType: widget.objectType,
          ambiente: destino,
        );
        AppLog.instance.ddl(ddl, ambiente: destino, source: 'Transferencia');
      } catch (e) {
        final msg = e.toString().replaceFirst('Exception: ', '');
        AppLog.instance.ddl(
          ddl,
          ambiente: destino,
          errorMessage: msg,
          source: 'Transferencia',
        );
        fallos.add('$ddl → $msg');
      }
    }

    final readOrigen = AmbienteDiffResolver.resolveReadAmbienteForDiff(
      origenAmbiente,
    );

    if (_transferGrants) {
      final privs = await SchemaService.instance.getObjectPrivileges(
        widget.objectName,
        ambiente: readOrigen,
      );
      for (final p in privs) {
        if (p.privilege.isEmpty || p.grantee.isEmpty) continue;
        final ddl =
            'GRANT ${p.privilege} ON $target TO ${p.grantee}'
            '${p.grantable ? ' WITH GRANT OPTION' : ''}';
        final antes = fallos.length;
        await run(ddl);
        if (fallos.length == antes) grantsOk++;
      }
    }

    if (_transferSynonyms) {
      final syns = await SchemaService.instance.getSynonyms(
        widget.objectName,
        ambiente: readOrigen,
      );
      for (final s in syns) {
        if (s.synonymName.isEmpty) continue;
        final nombre = s.isPublic || s.owner.isEmpty || s.owner == 'PUBLIC'
            ? s.synonymName
            : '${s.owner}.${s.synonymName}';
        final ddl =
            'CREATE OR REPLACE ${s.isPublic ? 'PUBLIC ' : ''}'
            'SYNONYM $nombre FOR $target';
        final antes = fallos.length;
        await run(ddl);
        if (fallos.length == antes) synonymsOk++;
      }
    }

    return (grants: grantsOk, synonyms: synonymsOk, fallos: fallos);
  }

  Future<void> _compile({required bool isSource}) async {
    final code = isSource ? _currentOriginal : _modifiedText;
    final ambiente = isSource ? _sourceAmbiente : _targetAmbiente;
    final lado = isSource ? 'origen' : 'destino';
    setState(() {
      _compiling = true;
      _compilationErrors = [];
    });
    try {
      final errors = await SchemaService.instance.compileObject(
        code,
        widget.objectName,
        widget.objectType,
        ambiente: ambiente,
      );
      if (!mounted) return;
      setState(() {
        _compiling = false;
        _compilationErrors = errors;
      });
      AppLog.instance.compilation(
        objectName: widget.objectName,
        objectType: widget.objectType,
        ambiente: ambiente,
        part: _isPackage ? _part : null,
        errors: errors,
      );
      if (errors.isEmpty) {
        AppToast.success('Compilado correctamente en $ambiente');
      } else {
        AppToast.error(
          'Compilación con ${errors.length} error(es) — ver consola',
        );
      }
    } catch (e, st) {
      if (!mounted) return;
      setState(() => _compiling = false);
      AppLog.instance.exception(
        'Compilar ${widget.objectName} en $ambiente',
        e,
        stack: st,
        source: 'Compilación',
        datos: {
          'Objeto': '${widget.objectName} (${widget.objectType})',
          'Ambiente': ambiente,
          'Lado': lado,
          if (_isPackage) 'Parte': _part,
        },
      );
      AppToast.error(
        'No se pudo compilar en $ambiente: '
        '${AppLog.describe(e)} — ver consola',
      );
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Backup
  // ─────────────────────────────────────────────────────────────────────────

  /// Exporta [text] al disco como backup .sql del objeto de esquema.
  /// [isSource] distingue el label del toast y el nombre del archivo.
  Future<void> _backup({required String text, required bool isSource}) async {
    final ambiente = isSource ? _sourceAmbiente : _targetAmbiente;
    final label = isSource ? 'Origen' : 'Destino';
    // Para PACKAGE indicamos la parte actual (SPEC / BODY)
    final part = _isPackage ? _part : null;
    try {
      final savedPath = await BackupService.exportarDdl(
        objectName: widget.objectName,
        objectType: widget.objectType,
        ambiente: ambiente,
        source: text,
        part: part,
      );
      if (savedPath != null) {
        AppToast.successWithAction(
          'Backup $label exportado correctamente',
          detail: savedPath,
          actionLabel: 'Abrir ubicación',
          onAction: () => BackupService.revealInExplorer(savedPath),
        );
      }
    } catch (e) {
      AppToast.error('Error al exportar backup: $e');
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Vista SPEC / BODY
  // ─────────────────────────────────────────────────────────────────────────

  void _switchPart(String part) {
    if (_part == part || _sourceData == null) return;
    // Pasar `forPart: part` para que _extract use el NUEVO part, no el actual
    final src = _extract(_sourceData!, forPart: part);
    final tgt = _extract(_targetData!, forPart: part);
    final procs = _parseProcFuncs(src);
    _sidebarFilterCtrl.clear();
    // Preservar el foco si el mismo proc/func existe en la nueva parte
    final preservedFocus =
        _focusedProcName != null && procs.any((p) => p.name == _focusedProcName)
        ? _focusedProcName
        : null;
    setState(() {
      _part = part;
      _sourceCode = src;
      _modifiedText = tgt;
      _currentOriginal = src;
      _history.clear();
      _compilationErrors = [];
      _procItems = procs;
      _focusedProcName = preservedFocus;
      _sidebarFilter = '';
      _sidebarActiveIdx = preservedFocus != null
          ? procs.indexWhere((p) => p.name == preservedFocus)
          : (procs.isNotEmpty ? 0 : -1);
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Navegación
  // ─────────────────────────────────────────────────────────────────────────

  void _nextChange() => _diffCtrl.nextChange();
  void _prevChange() => _diffCtrl.previousChange();

  // ─────────────────────────────────────────────────────────────────────────
  // Aplicar cambios — por HUNK
  // ─────────────────────────────────────────────────────────────────────────

  /// Aplica el hunk [idx] copiando ORIGEN → DESTINO.
  void _applyHunkToTarget(int idx) {
    final oFrag = _viewOrig;
    final mFrag = _viewMod;
    final hunks = computeHunks(oFrag, mFrag);
    if (idx < 0 || idx >= hunks.length) return;
    final h = hunks[idx];
    final oL = oFrag.split('\n');
    final dL = mFrag.split('\n');
    final newFrag = [
      ...dL.sublist(0, h.modStart),
      ...oL.sublist(h.origStart, h.origEnd),
      ...dL.sublist(h.modEnd),
    ].join('\n');
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _modifiedText = _spliceMod(newFrag);
    });
  }

  /// Aplica el hunk [idx] copiando DESTINO → ORIGEN.
  void _applyHunkToSource(int idx) {
    final oFrag = _viewOrig;
    final mFrag = _viewMod;
    final hunks = computeHunks(oFrag, mFrag);
    if (idx < 0 || idx >= hunks.length) return;
    final h = hunks[idx];
    final oL = oFrag.split('\n');
    final dL = mFrag.split('\n');
    final newFrag = [
      ...oL.sublist(0, h.origStart),
      ...dL.sublist(h.modStart, h.modEnd),
      ...oL.sublist(h.origEnd),
    ].join('\n');
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _currentOriginal = _spliceOrig(newFrag);
    });
  }

  void _applyCurrentHunkToTarget() => _applyHunkToTarget(_diffCtrl.currentHunk);
  void _applyCurrentHunkToSource() => _applyHunkToSource(_diffCtrl.currentHunk);

  void _applyAllToTarget() {
    final orig = _viewOrig;
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _modifiedText = _spliceMod(orig);
    });
  }

  void _applyAllToSource() {
    final mod = _viewMod;
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _currentOriginal = _spliceOrig(mod);
    });
  }

  Future<void> _confirmReplace({
    required bool towardsTarget,
    required bool focusedOnly,
  }) async {
    final direction = towardsTarget ? 'ORIGEN → DESTINO' : 'DESTINO → ORIGEN';
    final scope = focusedOnly
        ? 'solo ${_focusedProcName!}'
        : 'todo el contenido';
    final part = _isPackage ? ' · $_part' : '';
    final destination = towardsTarget ? _targetAmbiente : _sourceAmbiente;
    final source = towardsTarget ? _sourceAmbiente : _targetAmbiente;

    final confirmed = await showFloatingDialog<bool>(
      context,
      (dialogContext, close) => AlertDialog(
        title: const Text('Confirmar reemplazo'),
        content: Text(
          'Se reemplazará $scope de $destination con el contenido de '
          '$source ($direction)$part.\n\n'
          'El cambio será local en este comparador y podrá deshacerse con '
          'Ctrl+Z.',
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
    if (confirmed != true || !mounted) return;

    if (focusedOnly) {
      if (towardsTarget) {
        _applyAllToTarget();
      } else {
        _applyAllToSource();
      }
    } else {
      final sourceText = towardsTarget ? _currentOriginal : _modifiedText;
      setState(() {
        _history.add((original: _currentOriginal, modified: _modifiedText));
        if (towardsTarget) {
          _modifiedText = sourceText;
        } else {
          _currentOriginal = sourceText;
        }
      });
    }
  }

  Widget _replaceMenu(ColorScheme cs) {
    final hasFocus = _focusedProcName != null;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        MenuItemButton(
          onPressed: () =>
              _confirmReplace(towardsTarget: true, focusedOnly: false),
          leadingIcon: Icon(Icons.keyboard_double_arrow_right, size: 15),
          child: const Text('Completo: Origen → Destino'),
        ),
        MenuItemButton(
          onPressed: () =>
              _confirmReplace(towardsTarget: false, focusedOnly: false),
          leadingIcon: Icon(Icons.keyboard_double_arrow_left, size: 15),
          child: const Text('Completo: Destino → Origen'),
        ),
        if (hasFocus) ...[
          const Divider(height: 1),
          MenuItemButton(
            onPressed: () =>
                _confirmReplace(towardsTarget: true, focusedOnly: true),
            leadingIcon: Icon(Icons.arrow_forward, size: 15),
            child: Text('Solo ${_focusedProcName!}: Origen → Destino'),
          ),
          MenuItemButton(
            onPressed: () =>
                _confirmReplace(towardsTarget: false, focusedOnly: true),
            leadingIcon: Icon(Icons.arrow_back, size: 15),
            child: Text('Solo ${_focusedProcName!}: Destino → Origen'),
          ),
        ],
      ],
      builder: (context, controller, _) => Tooltip(
        message: 'Reemplazar contenido',
        waitDuration: const Duration(milliseconds: 400),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Icon(Icons.find_replace_rounded, size: 15, color: cs.error),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Aplicar cambios — por LÍNEA (callbacks del viewer)
  // ─────────────────────────────────────────────────────────────────────────

  /// Copia la línea [hunkRow] del hunk [hunkIdx] de ORIGEN → DESTINO.
  void _applyLineToTarget(int hunkIdx, int hunkRow) {
    final oFrag = _viewOrig;
    final mFrag = _viewMod;
    final hunks = computeHunks(oFrag, mFrag);
    if (hunkIdx >= hunks.length) return;
    final h = hunks[hunkIdx];
    final oC = h.origEnd - h.origStart;
    final mC = h.modEnd - h.modStart;
    final hasO = hunkRow < oC;
    final hasM = hunkRow < mC;
    final oL = oFrag.split('\n');
    final dL = List<String>.from(mFrag.split('\n'));

    if (hasO && hasM) {
      dL[h.modStart + hunkRow] = oL[h.origStart + hunkRow];
    } else if (hasO && !hasM) {
      final at = (h.modEnd + (hunkRow - mC)).clamp(0, dL.length);
      dL.insert(at, oL[h.origStart + hunkRow]);
    } else if (!hasO && hasM) {
      final ri = h.modStart + hunkRow;
      if (ri >= 0 && ri < dL.length) dL.removeAt(ri);
    }

    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _modifiedText = _spliceMod(dL.join('\n'));
    });
  }

  /// Copia la línea [hunkRow] del hunk [hunkIdx] de DESTINO → ORIGEN.
  void _applyLineToSource(int hunkIdx, int hunkRow) {
    final oFrag = _viewOrig;
    final mFrag = _viewMod;
    final hunks = computeHunks(oFrag, mFrag);
    if (hunkIdx >= hunks.length) return;
    final h = hunks[hunkIdx];
    final oC = h.origEnd - h.origStart;
    final mC = h.modEnd - h.modStart;
    final hasO = hunkRow < oC;
    final hasM = hunkRow < mC;
    final oL = List<String>.from(oFrag.split('\n'));
    final dL = mFrag.split('\n');

    if (hasO && hasM) {
      oL[h.origStart + hunkRow] = dL[h.modStart + hunkRow];
    } else if (hasO && !hasM) {
      final ri = h.origStart + hunkRow;
      if (ri >= 0 && ri < oL.length) oL.removeAt(ri);
    } else if (!hasO && hasM) {
      final at = (h.origEnd + (hunkRow - oC)).clamp(0, oL.length);
      oL.insert(at, dL[h.modStart + hunkRow]);
    }

    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _currentOriginal = _spliceOrig(oL.join('\n'));
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Undo
  // ─────────────────────────────────────────────────────────────────────────

  void _undo() {
    if (_history.isEmpty) return;
    final prev = _history.last;
    setState(() {
      _history.removeLast();
      _currentOriginal = prev.original;
      _modifiedText = prev.modified;
    });
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Editar origen / destino (reutilizable)
  // ─────────────────────────────────────────────────────────────────────────

  void _setEditSide(bool isSource) {
    setState(() {
      _editSide = isSource ? DiffEditSide.source : DiffEditSide.target;
    });
  }

  void _stopEditing() => setState(() => _editSide = DiffEditSide.none);

  void _editLine(bool isSource, int lineNumber, String value) {
    final lines = (isSource ? _currentOriginal : _modifiedText).split('\n');
    var lineIndex = lineNumber - 1;
    if (!isSource && _focusedProcName != null) {
      final bounds = _findProcBounds(_focusedProcName!, _modifiedText);
      if (bounds != null) {
        lineIndex = bounds.lineNum - 1 + lineNumber - _viewLineOffset - 1;
      }
    }
    if (lineIndex < 0 ||
        lineIndex >= lines.length ||
        lines[lineIndex] == value) {
      return;
    }
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      lines[lineIndex] = value;
      if (isSource) {
        _currentOriginal = lines.join('\n');
      } else {
        _modifiedText = lines.join('\n');
      }
      _compilationErrors = [];
    });
  }

  Widget _buildDiffViewer() => NativeDiffViewer(
    origText: _viewOrig,
    modText: _viewMod,
    sideBySide: _sideBySide,
    showAllLines: _showAllLines,
    lineOffset: _viewLineOffset,
    controller: _diffCtrl,
    onApplyLineToTarget: _applyLineToTarget,
    onApplyLineToSource: _applyLineToSource,
    searchQuery: _searchQuery,
    editableSide: _editSide,
    onEditLine: _editLine,
    leftTitle:
        'ORIGEN · $_sourceAmbiente${_sourceStatus != null ? ' ($_sourceStatus)' : ''}',
    rightTitle:
        'DESTINO · $_targetAmbiente${_targetStatus != null ? ' ($_targetStatus)' : ''}',
    leftAccentColor: AmbienteSelector.colorForAmbiente(_sourceAmbiente),
    rightAccentColor: AmbienteSelector.colorForAmbiente(_targetAmbiente),
  );

  // ─────────────────────────────────────────────────────────────────────────
  // Sidebar: parseo de PROCEDURE / FUNCTION en paquetes
  // ─────────────────────────────────────────────────────────────────────────

  static final _plsqlRe = RegExp(
    r'^\s*(PROCEDURE|FUNCTION)\s+([A-Za-z_][A-Za-z0-9_$#]*)',
    caseSensitive: false,
  );

  /// Parsea el código fuente y devuelve lista de (name, type, lineNum, lineEnd).
  /// [lineEnd] es el número de línea exclusivo del fin del procedimiento (0-based count).
  List<({String name, String type, int lineNum, int lineEnd})> _parseProcFuncs(
    String source,
  ) {
    final lines = source.split('\n');
    final raw = <({String name, String type, int lineNum})>[];
    final seen = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trimLeft();
      if (trimmed.startsWith('--')) continue;
      final m = _plsqlRe.firstMatch(lines[i]);
      if (m == null) continue;
      final name = m.group(2)!.toUpperCase();
      final type = m.group(1)!.toUpperCase();
      if (!seen.contains(name)) {
        seen.add(name);
        raw.add((name: name, type: type, lineNum: i + 1));
      }
    }
    return List.generate(raw.length, (i) {
      final end = i + 1 < raw.length ? raw[i + 1].lineNum - 1 : lines.length;
      return (
        name: raw[i].name,
        type: raw[i].type,
        lineNum: raw[i].lineNum,
        lineEnd: end,
      );
    });
  }

  /// Busca los límites de un procedimiento/función por nombre en [text].
  /// Parsea [text] de forma independiente para obtener rangos precisos.
  /// Retorna null si el nombre no se encuentra en el texto.
  ({int lineNum, int lineEnd})? _findProcBounds(String name, String text) {
    final items = _parseProcFuncs(text);
    final found = items.where((p) => p.name == name).firstOrNull;
    if (found == null) return null;
    return (lineNum: found.lineNum, lineEnd: found.lineEnd);
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final srcColor = AmbienteSelector.colorForAmbiente(_sourceAmbiente);
    final tgtColor = AmbienteSelector.colorForAmbiente(_targetAmbiente);
    final size = MediaQuery.sizeOf(context);
    final gripColor = (isDark ? Colors.white : Colors.black).withValues(
      alpha: 0.18,
    );

    // Ventana contenida por defecto (nunca a pantalla completa).
    if (_maximized) {
      _winW = (size.width - 48).clamp(320.0, size.width);
      _winH = (size.height - 48).clamp(280.0, size.height);
    } else {
      _winW ??= (size.width * 0.80).clamp(_kMinW, 1180.0);
      _winH ??= (size.height * 0.80).clamp(420.0, 860.0);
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

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f11): _toggleMaximized,
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: Focus(
        // Minimizada no debe retener el teclado: el foco vuelve a la app.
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
              child: Material(
                color: Colors.transparent,
                child: AnimatedContainer(
                  duration: _anim,
                  curve: Curves.easeOutCubic,
                  decoration: BoxDecoration(
                    color: isDark ? cs.surfaceContainerHigh : cs.surface,
                    borderRadius: BorderRadius.circular(
                      _maximized ? 6 : (_minimized ? 8 : 14),
                    ),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(
                        alpha: isDark ? 0.35 : 0.60,
                      ),
                      width: 1.0,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.55 : 0.18,
                        ),
                        blurRadius: _minimized ? 16 : 36,
                        offset: Offset(0, _minimized ? 4 : 14),
                      ),
                    ],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: _minimized
                      ? MinimizedWindowCard(
                          title: widget.objectName,
                          icon: Icons.difference_rounded,
                          accentColor: Colors.blue.shade400,
                          badge: widget.objectType,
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
                                      // Hueco reservado para la barra de título.
                                      const SizedBox(height: _kHeaderH),
                                      Expanded(
                                        child: _buildBody(
                                          isDark,
                                          cs,
                                          srcColor,
                                          tgtColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                // La barra de título usa el ancho *visible* para que
                                // al minimizar siga viéndose completa.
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
                    child: CustomPaint(painter: WindowGripPainter(gripColor)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ── Barra de título (arrastrable) ──────────────────────────────────────────

  Widget _buildHeader(bool isDark, ColorScheme cs) {
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    final hasDiff = _sourceCode != null && _error == null && !_loading;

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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxWidth < 940;
            return ConstellationHeader(
              height: _kHeaderH,
              // Sin padding a la derecha: los botones de ventana deben quedar
              // pegados al borde, como en una ventana nativa.
              padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF161B22)
                    : const Color(0xFFF6F8FA),
                border: _minimized
                    ? null
                    : Border(bottom: BorderSide(color: divColor)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: _minimized
                          ? _toggleMinimized
                          : _toggleMaximized,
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
                          if (!compact && !_minimized) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: cs.primary.withValues(alpha: 0.35),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                'SCHEMA DIFF',
                                style: TextStyle(
                                  color: cs.primary,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.6,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Flexible(
                            child: Text(
                              widget.objectName,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.15,
                                color: cs.onSurface,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? cs.surfaceContainerHighest.withValues(
                                      alpha: 0.65,
                                    )
                                  : cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: cs.outlineVariant.withValues(alpha: 0.5),
                                width: 0.7,
                              ),
                            ),
                            child: Text(
                              widget.objectType + _bodyNote,
                              style: TextStyle(
                                fontSize: 10,
                                color: cs.onSurfaceVariant,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.3,
                              ),
                            ),
                          ),
                          if (hasDiff && !compact && !_minimized) ...[
                            const SizedBox(width: 8),
                            ListenableBuilder(
                              listenable: _diffCtrl,
                              builder: (_, _) {
                                final tot = _diffCtrl.totalHunks;
                                final identical =
                                    tot == 0 && _missingAmbiente == null;
                                final badgeColor = identical
                                    ? (isDark
                                          ? const Color(0xFF3FB950)
                                          : const Color(0xFF1A7F37))
                                    : cs.primary;
                                return Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: badgeColor.withValues(
                                      alpha: isDark ? 0.16 : 0.10,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: badgeColor.withValues(alpha: 0.38),
                                      width: 0.7,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        identical
                                            ? Icons.check_circle_rounded
                                            : Icons.compare_arrows_rounded,
                                        size: 11,
                                        color: badgeColor,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        identical
                                            ? 'Idénticos'
                                            : '$tot ${tot == 1 ? 'cambio' : 'cambios'}',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          color: badgeColor,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),

                  // ── Controles de ventana: pegados al borde derecho ──────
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
            );
          },
        ),
      ),
    );
  }

  // ── Controles de comparación (van en la toolbar, no en la barra de título) ─

  List<Widget> _compareControls(ColorScheme cs, {bool compact = false}) => [
    // SPEC / BODY (solo PACKAGE con body)
    if (_isPackage && (_sourceData?.body?.isNotEmpty ?? false)) ...[
      SegmentedButton<String>(
        style: SegmentedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        ),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'SPEC', label: Text('Spec')),
          ButtonSegment(value: 'BODY', label: Text('Body')),
        ],
        selected: {_part},
        onSelectionChanged: (s) => _switchPart(s.first),
      ),
      const SizedBox(width: 8),
    ],
    // Comparar / Recomparar
    Tooltip(
      message: compact
          ? 'Volver a comparar  ($_sourceAmbiente vs $_targetAmbiente)'
          : 'Comparar $_sourceAmbiente vs $_targetAmbiente',
      child: compact
          ? FilledButton.tonalIcon(
              onPressed: _loading ? null : _load,
              icon: _loading
                  ? SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: cs.primary,
                      ),
                    )
                  : const Icon(Icons.refresh_rounded, size: 14),
              label: const Text(
                'Recomparar',
                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                minimumSize: const Size(0, 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            )
          : FilledButton.icon(
              onPressed: _loading ? null : _load,
              icon: _loading
                  ? const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.5,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.compare_arrows_rounded, size: 15),
              label: const Text(
                'Comparar',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
              ),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 7,
                ),
                minimumSize: const Size(0, 32),
                elevation: 0,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
    ),
  ];

  /// Botón para intercambiar los ambientes origen y destino.
  Widget _swapButton(ColorScheme cs) => Tooltip(
    message: 'Intercambiar origen y destino',
    child: InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: _swapAmbientes,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: cs.outlineVariant.withValues(alpha: 0.55),
            width: 0.8,
          ),
        ),
        child: Icon(
          Icons.swap_horiz_rounded,
          size: 16,
          color: cs.onSurfaceVariant,
        ),
      ),
    ),
  );

  Widget _buildSearchControl(ColorScheme cs) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final matches = _searchMatches;
    final count = matches.length;
    final position = count == 0 ? 0 : _searchIndex + 1;
    final hasQuery = _searchQuery.trim().isNotEmpty;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 175,
          height: 28,
          child: TextField(
            controller: _searchCtrl,
            focusNode: _searchFocusNode,
            onChanged: _setSearchQuery,
            onEditingComplete: () {
              _moveSearch(1);
              _searchFocusNode.requestFocus();
            },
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
              suffixIcon: !hasQuery
                  ? null
                  : InkWell(
                      borderRadius: BorderRadius.circular(6),
                      onTap: () {
                        _searchCtrl.clear();
                        _setSearchQuery('');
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
                borderSide: BorderSide(
                  color: cs.outlineVariant.withValues(alpha: 0.6),
                ),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: cs.outlineVariant.withValues(
                    alpha: isDark ? 0.45 : 0.70,
                  ),
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: cs.primary, width: 1.4),
              ),
            ),
          ),
        ),
        if (hasQuery) ...[
          const SizedBox(width: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: (count == 0 ? cs.error : cs.primary).withValues(
                alpha: 0.12,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '$position/$count',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                fontFamily: 'Consolas',
                color: count == 0 ? cs.error : cs.primary,
              ),
            ),
          ),
          _tbBtn(
            tooltip: 'Coincidencia anterior',
            icon: Icons.keyboard_arrow_up_rounded,
            size: 16,
            onTap: count == 0 ? () {} : () => _moveSearch(-1),
          ),
          _tbBtn(
            tooltip: 'Siguiente coincidencia',
            icon: Icons.keyboard_arrow_down_rounded,
            size: 16,
            onTap: count == 0 ? () {} : () => _moveSearch(1),
          ),
        ],
      ],
    );
  }

  /// Menú de dos opciones (Origen / Destino) para las acciones de la toolbar.
  ///
  /// Usa [MenuAnchor] en vez de `PopupMenuButton`: la ventana vive en el
  /// overlay raíz por encima de las rutas del Navigator, así que un menú
  /// abierto como ruta quedaría detrás de la ventana.
  Widget _srcTgtMenu(
    ColorScheme cs, {
    required String tooltip,
    required IconData icon,
    required IconData srcIcon,
    required IconData tgtIcon,
    required String srcLabel,
    required String tgtLabel,
    required void Function(bool isSource) onSelected,
  }) {
    Widget item({
      required bool isSource,
      required IconData ic,
      required String label,
    }) {
      final amb = isSource ? _sourceAmbiente : _targetAmbiente;
      final color = AmbienteSelector.colorForAmbiente(amb);
      return MenuItemButton(
        onPressed: () => onSelected(isSource),
        leadingIcon: Icon(ic, size: 15, color: color),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            Text(
              amb.toUpperCase(),
              style: TextStyle(fontSize: 10, color: color),
            ),
          ],
        ),
      );
    }

    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        item(isSource: true, ic: srcIcon, label: srcLabel),
        item(isSource: false, ic: tgtIcon, label: tgtLabel),
      ],
      builder: (context, controller, _) => Tooltip(
        message: tooltip,
        waitDuration: const Duration(milliseconds: 400),
        child: InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Icon(icon, size: 15, color: cs.onSurfaceVariant),
          ),
        ),
      ),
    );
  }

  // ── Body ───────────────────────────────────────────────────────────────────

  Widget _buildBody(
    bool isDark,
    ColorScheme cs,
    Color srcColor,
    Color tgtColor,
  ) {
    // La toolbar (con los controles de comparación) está siempre visible;
    // debajo cambia el contenido según el estado.
    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyZ, control: true):
            _history.isEmpty ? () {} : _undo,
        SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): _prevChange,
        SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): _nextChange,
        SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
            _applyCurrentHunkToSource,
        SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
            _applyCurrentHunkToTarget,
        SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true, shift: true):
            _applyAllToSource,
        SingleActivator(LogicalKeyboardKey.arrowRight, alt: true, shift: true):
            _applyAllToTarget,
      },
      child: Focus(
        autofocus: false,
        child: Column(
          children: [
            _buildToolbar(isDark, cs, srcColor, tgtColor),
            if (AmbienteDiffResolver.isProdAmbiente(_sourceAmbiente) ||
                AmbienteDiffResolver.isProdAmbiente(_targetAmbiente))
              _buildReplicaFallbackBanner(isDark),
            Expanded(child: _buildContent(isDark, cs)),
          ],
        ),
      ),
    );
  }

  Widget _buildReplicaFallbackBanner(bool isDark) {
    final prodSide = AmbienteDiffResolver.isProdAmbiente(_sourceAmbiente)
        ? _sourceAmbiente
        : _targetAmbiente;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.purple.withValues(alpha: isDark ? 0.16 : 0.08),
        border: Border(
          bottom: BorderSide(color: Colors.purple.withValues(alpha: 0.3)),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.copy_all_outlined,
            size: 14,
            color: isDark
                ? Colors.purpleAccent.shade100
                : Colors.purple.shade700,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'Lectura para $prodSide redirigida automáticamente a '
              '${AmbienteDiffResolver.replicaAmbiente} '
              '(actualizada 2 veces al día desde Producción).',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w500,
                color: isDark
                    ? Colors.purpleAccent.shade100
                    : Colors.purple.shade900,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  /// Contenido bajo la toolbar: carga, error, placeholder o el visor de diff.
  Widget _buildContent(bool isDark, ColorScheme cs) {
    final srcColor = AmbienteSelector.colorForAmbiente(_sourceAmbiente);
    final tgtColor = AmbienteSelector.colorForAmbiente(_targetAmbiente);
    if (_loading) {
      return Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          decoration: BoxDecoration(
            color: isDark
                ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: cs.primary,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                'Comparando ${widget.objectName}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _sourceAmbiente,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: srcColor,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Icon(
                      Icons.compare_arrows_rounded,
                      size: 14,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    _targetAmbiente,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: tgtColor,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 440),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: isDark
                ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Colors.orange.shade400.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.orange.shade400.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.warning_amber_rounded,
                  size: 24,
                  color: Colors.orange.shade400,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonalIcon(
                key: const ValueKey('schema_diff_retry_btn'),
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded, size: 16),
                label: const Text('Reintentar'),
                style: FilledButton.styleFrom(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_sourceCode == null) {
      return Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          decoration: BoxDecoration(
            color: isDark
                ? cs.surfaceContainerHighest.withValues(alpha: 0.28)
                : cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.6),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.10),
                  shape: BoxShape.circle,
                  border: Border.all(color: cs.primary.withValues(alpha: 0.30)),
                ),
                child: Icon(
                  Icons.compare_arrows_rounded,
                  size: 26,
                  color: cs.primary,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Listo para comparar',
                style: TextStyle(
                  color: cs.onSurface,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Seleccioná los ambientes arriba y presioná Comparar para inspeccionar diferencias.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: cs.onSurfaceVariant,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  '$_sourceAmbiente → $_targetAmbiente · $_objectTypeName',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        // Sidebar de procedimientos/funciones (solo PACKAGE)
        if (_isPackage && _sidebarVisible) _buildSidebar(isDark, cs),
        // Visor principal
        Expanded(
          child: Column(
            children: [
              if (_editSide != DiffEditSide.none)
                _buildEditingBanner(isDark, cs),
              if (_missingAmbiente != null) _buildMissingBanner(isDark, cs),
              if (_missingAmbiente == null)
                ListenableBuilder(
                  listenable: _diffCtrl,
                  builder: (_, _) => _diffCtrl.totalHunks == 0
                      ? _buildIdenticalBanner(isDark, cs)
                      : const SizedBox.shrink(),
                ),
              Expanded(child: _buildDiffViewer()),
              if (_compilationErrors.isNotEmpty) _buildErrorsPanel(isDark, cs),
            ],
          ),
        ),
      ],
    );
  }

  /// Banner compacto que solo aparece cuando el usuario entra explícitamente
  /// en modo edición. Al presionar Comparar/Recomparar se oculta automáticamente.
  Widget _buildEditingBanner(bool isDark, ColorScheme cs) {
    final isSource = _editSide == DiffEditSide.source;
    final amb = isSource ? _sourceAmbiente : _targetAmbiente;
    final role = isSource ? 'ORIGEN' : 'DESTINO';
    final accent = AmbienteSelector.colorForAmbiente(amb);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.14 : 0.09),
        border: Border(
          bottom: BorderSide(color: accent.withValues(alpha: 0.35)),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.edit_note_rounded, size: 16, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Modo edición activo en $role ($amb) · Editá cualquier línea y presioná Enter para confirmar.',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: cs.onSurface,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.tonalIcon(
            onPressed: _stopEditing,
            icon: const Icon(Icons.check_rounded, size: 14),
            label: const Text(
              'Listo',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            ),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: const Size(0, 26),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Confirmación discreta cuando ambos ambientes son idénticos en la vista actual.
  Widget _buildIdenticalBanner(bool isDark, ColorScheme cs) {
    final okColor = isDark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37);
    final canSwitchPart =
        _isPackage && (_sourceData?.body?.isNotEmpty ?? false);
    final otherPart = _part == 'BODY' ? 'SPEC' : 'BODY';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: okColor.withValues(alpha: isDark ? 0.12 : 0.08),
        border: Border(
          bottom: BorderSide(color: okColor.withValues(alpha: 0.32)),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_outline_rounded, size: 15, color: okColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _focusedProcName != null
                  ? 'Sin diferencias en $_focusedProcName entre $_sourceAmbiente y $_targetAmbiente.'
                  : 'Sin diferencias entre $_sourceAmbiente y $_targetAmbiente en esta vista.',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: okColor,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (canSwitchPart) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => _switchPart(otherPart),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                minimumSize: const Size(0, 24),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                'Ver $otherPart',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: okColor,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Aviso cuando el objeto existe en un ambiente pero no en el otro, con la
  /// acción para transferirlo (crearlo) en el ambiente donde falta.
  Widget _buildMissingBanner(bool isDark, ColorScheme cs) {
    final destino = _missingAmbiente!;
    final accent = isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.amber.shade900.withValues(alpha: 0.25)
            : Colors.amber.shade50.withValues(alpha: 0.90),
        border: Border(
          bottom: BorderSide(
            color: (isDark ? Colors.amber.shade700 : Colors.amber.shade300)
                .withValues(alpha: 0.6),
          ),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(Icons.info_outline_rounded, size: 15, color: accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$_objectTypeName ${widget.objectName} no existe en $destino. '
              'Podés transferirlo desde $_presentAmbiente.',
              style: TextStyle(
                color: cs.onSurface,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 12),
          FilledButton.icon(
            onPressed: _transferring ? null : _confirmTransfer,
            icon: _transferring
                ? const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.5,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 14),
            label: Text(
              _transferring ? 'Transfiriendo…' : 'Transferir a $destino',
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              minimumSize: Size.zero,
              elevation: 0,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Pide confirmación antes de crear el objeto en el ambiente destino y
  /// permite elegir si se replican los GRANTs y los sinónimos.
  Future<void> _confirmTransfer() async {
    final destino = _missingAmbiente;
    if (destino == null) return;
    var grants = _transferGrants;
    var synonyms = _transferSynonyms;
    // `showDialog` montaría la ruta por DEBAJO del overlay donde vive esta
    // ventana flotante (quedaría tapada), por eso se usa showFloatingDialog.
    final ok = await showFloatingDialog<bool>(
      context,
      (ctx, close) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Transferir objeto'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Se va a crear y compilar ${widget.objectName} '
                  '($_objectTypeName) en $destino usando el fuente de '
                  '$_presentAmbiente.',
                  style: const TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 12),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: grants,
                  onChanged: (v) => setDlg(() => grants = v ?? false),
                  title: const Text(
                    'Copiar privilegios (GRANT)',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: const Text(
                    'GRANT EXECUTE ON … TO PUBLIC',
                    style: TextStyle(fontSize: 11, fontFamily: 'Consolas'),
                  ),
                ),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: synonyms,
                  onChanged: (v) => setDlg(() => synonyms = v ?? false),
                  title: const Text(
                    'Copiar sinónimos (públicos y privados)',
                    style: TextStyle(fontSize: 13),
                  ),
                  subtitle: const Text(
                    'CREATE OR REPLACE PUBLIC SYNONYM … FOR …',
                    style: TextStyle(fontSize: 11, fontFamily: 'Consolas'),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => close(false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => close(true),
              child: Text('Transferir a $destino'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (!mounted) return;
    setState(() {
      _transferGrants = grants;
      _transferSynonyms = synonyms;
    });
    await _transferMissing();
  }

  // ── Toolbar ────────────────────────────────────────────────────────────────

  Widget _buildToolbar(
    bool isDark,
    ColorScheme cs,
    Color srcColor,
    Color tgtColor,
  ) {
    final divColor = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);
    final hasDiff = _sourceCode != null && _error == null && !_loading;
    final primaryBarBg = isDark
        ? const Color(0xFF151A21)
        : const Color(0xFFF8FAFC);
    final secondaryBarBg = isDark
        ? const Color(0xFF11161D)
        : const Color(0xFFF1F5F9);

    // Sin comparación cargada: barra limpia con los selectores de ambiente y Comparar.
    if (!hasDiff) {
      return Container(
        height: 46,
        decoration: BoxDecoration(
          color: primaryBarBg,
          border: Border(bottom: BorderSide(color: divColor)),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: (constraints.maxWidth - 20).clamp(
                  0.0,
                  double.infinity,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _ambBadgeWithStatus(
                    amb: _sourceAmbiente,
                    color: srcColor,
                    role: 'ORIGEN',
                    isSource: true,
                  ),
                  _swapButton(cs),
                  _ambBadgeWithStatus(
                    amb: _targetAmbiente,
                    color: tgtColor,
                    role: 'DESTINO',
                    isSource: false,
                  ),
                  const SizedBox(width: 12),
                  ..._compareControls(cs),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // Con comparación activa: toolbar estructurada en 2 niveles claros.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ── Nivel 1: Contexto (ambientes, parte, recomparar, reemplazar) + Compilar ──
        Container(
          height: 44,
          decoration: BoxDecoration(
            color: primaryBarBg,
            border: Border(
              bottom: BorderSide(color: divColor.withValues(alpha: 0.7)),
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: (constraints.maxWidth - 20).clamp(
                    0.0,
                    double.infinity,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ambBadgeWithStatus(
                          amb: _sourceAmbiente,
                          color: srcColor,
                          role: 'ORIGEN',
                          isSource: true,
                        ),
                        _swapButton(cs),
                        _ambBadgeWithStatus(
                          amb: _targetAmbiente,
                          color: tgtColor,
                          role: 'DESTINO',
                          isSource: false,
                        ),
                        const SizedBox(width: 10),
                        _vSep(divColor),
                        const SizedBox(width: 4),
                        ..._compareControls(cs, compact: true),
                        const SizedBox(width: 4),
                        _vSep(divColor),
                        _replaceMenu(cs),
                        if (_focusedProcName != null) ...[
                          _vSep(divColor),
                          Tooltip(
                            message:
                                'Viendo solo: $_focusedProcName · Clic × para ver el paquete completo',
                            child: Container(
                              margin: const EdgeInsets.symmetric(horizontal: 4),
                              padding: const EdgeInsets.fromLTRB(8, 3, 5, 3),
                              decoration: BoxDecoration(
                                color: cs.primary.withValues(alpha: 0.13),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: cs.primary.withValues(alpha: 0.45),
                                  width: 0.8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.center_focus_strong_rounded,
                                    size: 12,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    _focusedProcName!,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontFamily: 'Consolas',
                                      fontWeight: FontWeight.w700,
                                      color: cs.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  InkWell(
                                    borderRadius: BorderRadius.circular(8),
                                    onTap: _clearFocus,
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 13,
                                      color: cs.primary.withValues(alpha: 0.8),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(width: 12),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_focusedProcName != null)
                          Tooltip(
                            message:
                                'Estás viendo solo "$_focusedProcName".\n'
                                'Salí del foco para compilar el objeto completo.',
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.warning_amber_rounded,
                                  size: 14,
                                  color: Colors.orange.shade400,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  'Salir del foco para compilar',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: Colors.orange.shade400,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                OutlinedButton.icon(
                                  onPressed: _clearFocus,
                                  icon: Icon(
                                    Icons.zoom_out_map_rounded,
                                    size: 12,
                                    color: Colors.orange.shade400,
                                  ),
                                  label: Text(
                                    'Ver todo',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.orange.shade400,
                                    ),
                                  ),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(0, 26),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    side: BorderSide(
                                      color: Colors.orange.shade400.withValues(
                                        alpha: 0.65,
                                      ),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        else ...[
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: srcColor,
                              foregroundColor: AppPalette.contrastOn(srcColor),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              minimumSize: const Size(0, 29),
                              elevation: 0,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: _compiling
                                ? null
                                : () => _compile(isSource: true),
                            icon: _compiling
                                ? SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      color: AppPalette.contrastOn(srcColor),
                                    ),
                                  )
                                : const Icon(Icons.build_outlined, size: 14),
                            label: Text('Compilar $_sourceAmbiente'),
                          ),
                          const SizedBox(width: 6),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: tgtColor,
                              foregroundColor: AppPalette.contrastOn(tgtColor),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 6,
                              ),
                              minimumSize: const Size(0, 29),
                              elevation: 0,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            onPressed: _compiling
                                ? null
                                : () => _compile(isSource: false),
                            icon: _compiling
                                ? SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.5,
                                      color: AppPalette.contrastOn(tgtColor),
                                    ),
                                  )
                                : const Icon(Icons.build_outlined, size: 14),
                            label: Text('Compilar $_targetAmbiente'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // ── Nivel 2: Navegación de hunks, opciones de vista, búsqueda y utilidades ──
        Container(
          height: 38,
          decoration: BoxDecoration(
            color: secondaryBarBg,
            border: Border(bottom: BorderSide(color: divColor)),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: (constraints.maxWidth - 20).clamp(
                    0.0,
                    double.infinity,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Navegación de hunks encapsulada tipo pill
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 3,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: isDark
                                ? cs.surfaceContainerHighest.withValues(
                                    alpha: 0.35,
                                  )
                                : cs.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: divColor.withValues(alpha: 0.8),
                              width: 0.8,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _tbBtn(
                                tooltip:
                                    'Copiar TODO: DESTINO→ORIGEN  (Alt+Shift+←)',
                                icon: Icons.keyboard_double_arrow_left_rounded,
                                color: srcColor,
                                onTap: _applyAllToSource,
                              ),
                              _tbBtn(
                                tooltip:
                                    'Aplicar cambio actual: DESTINO→ORIGEN  (Alt+←)',
                                icon: Icons.chevron_left_rounded,
                                color: srcColor,
                                size: 19,
                                onTap: _applyCurrentHunkToSource,
                              ),
                              _vSep(divColor),
                              _tbBtn(
                                tooltip: 'Cambio anterior  (Alt+↑)',
                                icon: Icons.keyboard_arrow_up_rounded,
                                onTap: _prevChange,
                              ),
                              ListenableBuilder(
                                listenable: _diffCtrl,
                                builder: (_, _) {
                                  final tot = _diffCtrl.totalHunks;
                                  final cur = _diffCtrl.currentHunk;
                                  return Container(
                                    constraints: const BoxConstraints(
                                      minWidth: 56,
                                      minHeight: 22,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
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
                                    child: tot == 0
                                        ? Text(
                                            '✓ Sin cambios',
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: isDark
                                                  ? const Color(0xFF3FB950)
                                                  : const Color(0xFF1A7F37),
                                              fontWeight: FontWeight.w700,
                                            ),
                                          )
                                        : Text(
                                            '${cur + 1} / $tot',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontFamily: 'Consolas',
                                              color: cs.onSurface,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                  );
                                },
                              ),
                              _tbBtn(
                                tooltip: 'Siguiente cambio  (Alt+↓)',
                                icon: Icons.keyboard_arrow_down_rounded,
                                onTap: _nextChange,
                              ),
                              _vSep(divColor),
                              _tbBtn(
                                tooltip:
                                    'Aplicar cambio actual: ORIGEN→DESTINO  (Alt+→)',
                                icon: Icons.chevron_right_rounded,
                                color: tgtColor,
                                size: 19,
                                onTap: _applyCurrentHunkToTarget,
                              ),
                              _tbBtn(
                                tooltip:
                                    'Copiar TODO: ORIGEN→DESTINO  (Alt+Shift+→)',
                                icon: Icons.keyboard_double_arrow_right_rounded,
                                color: tgtColor,
                                onTap: _applyAllToTarget,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        // Controles de visualización tipo pill
                        if (_isPackage) ...[
                          _viewTogglePill(
                            cs: cs,
                            isDark: isDark,
                            active: _sidebarVisible,
                            icon: _sidebarVisible
                                ? Icons.view_sidebar_rounded
                                : Icons.view_sidebar_outlined,
                            label: 'Estructura',
                            tooltip: _sidebarVisible
                                ? 'Ocultar panel de estructura'
                                : 'Mostrar panel de estructura',
                            onTap: () => setState(
                              () => _sidebarVisible = !_sidebarVisible,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        _viewTogglePill(
                          cs: cs,
                          isDark: isDark,
                          active: !_showAllLines,
                          icon: _showAllLines
                              ? Icons.article_outlined
                              : Icons.difference_outlined,
                          label: _showAllLines ? 'Completo' : 'Solo diffs',
                          tooltip: _showAllLines
                              ? 'Mostrar solo líneas con cambios'
                              : 'Mostrar código completo',
                          onTap: () {
                            setState(() => _showAllLines = !_showAllLines);
                            unawaited(_saveDiffViewPreferences());
                          },
                        ),
                        const SizedBox(width: 6),
                        _viewTogglePill(
                          cs: cs,
                          isDark: isDark,
                          active: _sideBySide,
                          icon: _sideBySide
                              ? Icons.vertical_split_outlined
                              : Icons.view_agenda_outlined,
                          label: _sideBySide ? 'Dividida' : 'Unificada',
                          tooltip: _sideBySide
                              ? 'Cambiar a vista unificada'
                              : 'Cambiar a vista dividida (lado a lado)',
                          onTap: () {
                            setState(() => _sideBySide = !_sideBySide);
                            unawaited(_saveDiffViewPreferences());
                          },
                        ),
                      ],
                    ),
                    const SizedBox(width: 12),
                    // Búsqueda, undo, backup y edición discreta
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildSearchControl(cs),
                        const SizedBox(width: 6),
                        _vSep(divColor),
                        Tooltip(
                          message: _history.isEmpty
                              ? 'Nada que deshacer'
                              : 'Deshacer  Ctrl+Z  (${_history.length} operaciones)',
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
                                    size: 16,
                                    color: _history.isEmpty
                                        ? cs.onSurfaceVariant.withValues(
                                            alpha: 0.30,
                                          )
                                        : Colors.amber.shade600,
                                  ),
                                  if (_history.isNotEmpty)
                                    Positioned(
                                      top: -4,
                                      right: -6,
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
                                          borderRadius: BorderRadius.circular(
                                            7,
                                          ),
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
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (_focusedProcName == null)
                          _srcTgtMenu(
                            cs,
                            tooltip: 'Backup del objeto (Origen / Destino)',
                            icon: Icons.save_alt_rounded,
                            srcIcon: Icons.download_rounded,
                            tgtIcon: Icons.download_rounded,
                            srcLabel: 'Backup Origen',
                            tgtLabel: 'Backup Destino',
                            onSelected: (isSource) => isSource
                                ? _backup(
                                    text: _currentOriginal,
                                    isSource: true,
                                  )
                                : _backup(text: _modifiedText, isSource: false),
                          ),
                        _srcTgtMenu(
                          cs,
                          tooltip: _editSide == DiffEditSide.none
                              ? 'Editar código en línea (Origen / Destino)'
                              : 'Cambiar lado en edición (o salir en el banner)',
                          icon: Icons.edit_outlined,
                          srcIcon: Icons.edit_note_rounded,
                          tgtIcon: Icons.edit_rounded,
                          srcLabel: 'Editar Origen',
                          tgtLabel: 'Editar Destino',
                          onSelected: _setEditSide,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _viewTogglePill({
    required ColorScheme cs,
    required bool isDark,
    required bool active,
    required IconData icon,
    required String label,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final fg = active ? cs.primary : cs.onSurfaceVariant;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          height: 26,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: active
                ? cs.primary.withValues(alpha: isDark ? 0.16 : 0.10)
                : (isDark
                      ? cs.surfaceContainerHighest.withValues(alpha: 0.25)
                      : cs.surface),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: active
                  ? cs.primary.withValues(alpha: 0.45)
                  : cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13.5, color: fg),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Helpers toolbar ────────────────────────────────────────────────────────

  Widget _tbBtn({
    required String tooltip,
    required IconData icon,
    Color? color,
    double size = 16,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        mouseCursor: SystemMouseCursors.click,
        hoverColor: Theme.of(
          context,
        ).colorScheme.primary.withValues(alpha: 0.10),
        splashColor: Theme.of(
          context,
        ).colorScheme.primary.withValues(alpha: 0.16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
          child: Icon(
            icon,
            size: size,
            color: color ?? Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _vSep(Color color) => Container(
    width: 1,
    height: 24,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: color.withValues(alpha: 0.65),
  );

  // ── Menú contextual de procedimiento ─────────────────────────────────────

  /// Opciones del menú contextual de un procedimiento del sidebar.
  ///
  /// Se usan con [MenuAnchor] (no `showMenu`) para que el menú quede por
  /// encima de la ventana flotante.
  List<Widget> _procMenuItems(
    ColorScheme cs,
    ({String name, String type, int lineNum, int lineEnd}) item,
  ) => [
    MenuItemButton(
      onPressed: () => _focusProc(item.name),
      leadingIcon: Icon(Icons.center_focus_strong, size: 14, color: cs.primary),
      child: Text(
        'Ver solo: ${item.name}',
        style: const TextStyle(fontSize: 12),
      ),
    ),
    const Divider(height: 1),
    MenuItemButton(
      onPressed: () => _applyProcAllToTarget(item),
      leadingIcon: Icon(
        Icons.arrow_forward,
        size: 14,
        color: Colors.green.shade600,
      ),
      child: const Text(
        'Aplicar cambios → Destino',
        style: TextStyle(fontSize: 12),
      ),
    ),
    MenuItemButton(
      onPressed: () => _applyProcAllToSource(item),
      leadingIcon: Icon(
        Icons.arrow_back,
        size: 14,
        color: Colors.orange.shade600,
      ),
      child: const Text(
        'Aplicar cambios → Origen',
        style: TextStyle(fontSize: 12),
      ),
    ),
  ];

  /// Aplica TODOS los cambios del proc [item] de ORIGEN → DESTINO
  /// independientemente del foco activo.
  void _applyProcAllToTarget(
    ({String name, String type, int lineNum, int lineEnd}) item,
  ) {
    final oLines = _currentOriginal.split('\n');
    final mLines = _modifiedText.split('\n');
    // Límites del lado ORIGEN (del item, ya parseados correctamente)
    final os = (item.lineNum - 1).clamp(0, oLines.length);
    final oEnd = item.lineEnd.clamp(os, oLines.length);
    // Límites del lado DESTINO: buscar el mismo procedimiento en _modifiedText
    final mBounds = _findProcBounds(item.name, _modifiedText);
    final ms = mBounds != null
        ? (mBounds.lineNum - 1).clamp(0, mLines.length)
        : os;
    final mEnd = mBounds != null
        ? mBounds.lineEnd.clamp(ms, mLines.length)
        : item.lineEnd.clamp(ms, mLines.length);
    final origFrag = oLines.sublist(os, oEnd);
    final newMod = [
      ...mLines.sublist(0, ms),
      ...origFrag,
      ...mLines.sublist(mEnd),
    ].join('\n');
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _modifiedText = newMod;
    });
  }

  /// Aplica TODOS los cambios del proc [item] de DESTINO → ORIGEN
  /// independientemente del foco activo.
  void _applyProcAllToSource(
    ({String name, String type, int lineNum, int lineEnd}) item,
  ) {
    final oLines = _currentOriginal.split('\n');
    final mLines = _modifiedText.split('\n');
    // Límites del lado DESTINO: buscar el procedimiento en _modifiedText
    final mBounds = _findProcBounds(item.name, _modifiedText);
    final ms = mBounds != null
        ? (mBounds.lineNum - 1).clamp(0, mLines.length)
        : (item.lineNum - 1).clamp(0, mLines.length);
    final mEnd = mBounds != null
        ? mBounds.lineEnd.clamp(ms, mLines.length)
        : item.lineEnd.clamp(ms, mLines.length);
    // Límites del lado ORIGEN (del item, ya parseados correctamente)
    final os = (item.lineNum - 1).clamp(0, oLines.length);
    final oEnd = item.lineEnd.clamp(os, oLines.length);
    final modFrag = mLines.sublist(ms, mEnd);
    final newOrig = [
      ...oLines.sublist(0, os),
      ...modFrag,
      ...oLines.sublist(oEnd),
    ].join('\n');
    setState(() {
      _history.add((original: _currentOriginal, modified: _modifiedText));
      _currentOriginal = newOrig;
    });
  }

  // ── Sidebar navegación PACKAGE ─────────────────────────────────────────────

  Widget _buildSidebar(bool isDark, ColorScheme cs) {
    final q = _sidebarFilter.trim().toUpperCase();
    final items = q.isEmpty
        ? _procItems
        : _procItems
              .where((e) => e.name.contains(q) || e.type.contains(q))
              .toList();

    // Índice del ítem activo en la lista filtrada (cálculo seguro y limpio)
    int activeInFiltered = -1;
    if (_sidebarActiveIdx >= 0 && _sidebarActiveIdx < _procItems.length) {
      if (q.isEmpty) {
        activeInFiltered = _sidebarActiveIdx;
      } else {
        final activeName = _procItems[_sidebarActiveIdx].name;
        activeInFiltered = items.indexWhere((e) => e.name == activeName);
      }
    }

    final borderCol = cs.outlineVariant.withValues(alpha: isDark ? 0.45 : 0.70);

    return Stack(
      children: [
        // ── Contenido del sidebar ──────────────────────────────────────────
        SizedBox(
          width: _sidebarWidth,
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF0D1117) : const Color(0xFFF6F8FA),
              border: Border(right: BorderSide(color: borderCol)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Encabezado
                Container(
                  padding: const EdgeInsets.fromLTRB(10, 9, 8, 8),
                  decoration: BoxDecoration(
                    border: Border(bottom: BorderSide(color: borderCol)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.account_tree_outlined,
                        size: 13.5,
                        color: cs.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'ESTRUCTURA',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.7,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${items.length}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: cs.primary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // Filtro
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 7, 8, 5),
                  child: SizedBox(
                    height: 30,
                    child: TextField(
                      controller: _sidebarFilterCtrl,
                      style: const TextStyle(fontSize: 11.5),
                      decoration: InputDecoration(
                        hintText: 'Filtrar proc / func...',
                        hintStyle: TextStyle(
                          fontSize: 11,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.55),
                        ),
                        filled: true,
                        fillColor: isDark
                            ? cs.surfaceContainerHighest.withValues(alpha: 0.35)
                            : cs.surface,
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          size: 14,
                          color: cs.onSurfaceVariant,
                        ),
                        prefixIconConstraints: const BoxConstraints(
                          minWidth: 28,
                          minHeight: 28,
                        ),
                        suffixIcon: _sidebarFilter.isNotEmpty
                            ? InkWell(
                                borderRadius: BorderRadius.circular(6),
                                onTap: _sidebarFilterCtrl.clear,
                                child: Padding(
                                  padding: const EdgeInsets.all(4),
                                  child: Icon(
                                    Icons.close_rounded,
                                    size: 13,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              )
                            : null,
                        suffixIconConstraints: const BoxConstraints(
                          minWidth: 24,
                          minHeight: 24,
                        ),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: borderCol),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: borderCol),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(color: cs.primary, width: 1.3),
                        ),
                      ),
                    ),
                  ),
                ),
                // Lista
                Expanded(
                  child: items.isEmpty
                      ? Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.search_off_rounded,
                                size: 22,
                                color: cs.onSurfaceVariant.withValues(
                                  alpha: 0.4,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Sin resultados',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: cs.onSurfaceVariant.withValues(
                                    alpha: 0.6,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        )
                      : ListView.builder(
                          controller: _sidebarListCtrl,
                          itemCount: items.length,
                          itemExtent: 36,
                          itemBuilder: (_, i) {
                            final item = items[i];
                            final isActive = i == activeInFiltered;
                            final isProc = item.type == 'PROCEDURE';
                            final badgeColor = isProc
                                ? (isDark
                                      ? Colors.blue.shade400
                                      : Colors.blue.shade700)
                                : (isDark
                                      ? Colors.purple.shade300
                                      : Colors.purple.shade700);

                            return MenuAnchor(
                              menuChildren: _procMenuItems(cs, item),
                              builder: (ctx, controller, child) =>
                                  GestureDetector(
                                    onSecondaryTapDown: (d) => controller.open(
                                      position: d.localPosition,
                                    ),
                                    child: child,
                                  ),
                              child: Tooltip(
                                message:
                                    '${item.type} ${item.name}  (L${item.lineNum}–L${item.lineEnd})\nClic derecho para más acciones',
                                waitDuration: const Duration(milliseconds: 500),
                                child: Material(
                                  color: isActive
                                      ? cs.primary.withValues(
                                          alpha: isDark ? 0.18 : 0.10,
                                        )
                                      : Colors.transparent,
                                  child: InkWell(
                                    onTap: () {
                                      if (_focusedProcName != null &&
                                          _focusedProcName != item.name) {
                                        _focusProc(item.name);
                                      }
                                      _diffCtrl.scrollToOrigLine(item.lineNum);
                                    },
                                    child: Container(
                                      decoration: isActive
                                          ? BoxDecoration(
                                              border: Border(
                                                left: BorderSide(
                                                  color: cs.primary,
                                                  width: 3,
                                                ),
                                              ),
                                            )
                                          : null,
                                      padding: EdgeInsets.fromLTRB(
                                        isActive ? 7 : 10,
                                        0,
                                        8,
                                        0,
                                      ),
                                      child: Row(
                                        children: [
                                          // Badge tipo P/F
                                          Container(
                                            width: 20,
                                            height: 18,
                                            alignment: Alignment.center,
                                            decoration: BoxDecoration(
                                              color: badgeColor.withValues(
                                                alpha: isActive ? 0.24 : 0.13,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                              border: Border.all(
                                                color: badgeColor.withValues(
                                                  alpha: 0.45,
                                                ),
                                                width: 0.7,
                                              ),
                                            ),
                                            child: Text(
                                              isProc ? 'P' : 'F',
                                              style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.w800,
                                                color: badgeColor,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 7),
                                          // Nombre
                                          Expanded(
                                            child: Text(
                                              item.name,
                                              style: TextStyle(
                                                fontSize: 11.5,
                                                fontFamily: 'Consolas',
                                                fontWeight: isActive
                                                    ? FontWeight.w700
                                                    : FontWeight.w500,
                                                color: isActive
                                                    ? cs.primary
                                                    : cs.onSurface.withValues(
                                                        alpha: 0.85,
                                                      ),
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                          // Número de línea
                                          Text(
                                            'L${item.lineNum}',
                                            style: TextStyle(
                                              fontSize: 9.5,
                                              fontFamily: 'Consolas',
                                              color: isActive
                                                  ? cs.primary.withValues(
                                                      alpha: 0.8,
                                                    )
                                                  : cs.onSurfaceVariant
                                                        .withValues(
                                                          alpha: 0.50,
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
                          },
                        ),
                ),
              ],
            ),
          ),
        ),

        // ── Handle de redimensionado (borde derecho) ───────────────────────
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: 6,
          child: _ResizeHandle(
            onDrag: (dx) => setState(() {
              _sidebarWidth = (_sidebarWidth + dx).clamp(150.0, 480.0);
            }),
            color: cs.primary,
          ),
        ),
      ],
    );
  }

  // ── Panel de errores ───────────────────────────────────────────────────────

  Widget _buildErrorsPanel(bool isDark, ColorScheme cs) {
    final errColor = isDark ? Colors.red.shade300 : Colors.red.shade700;
    final warnColor = isDark ? Colors.orange.shade300 : Colors.orange.shade700;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      constraints: BoxConstraints(maxHeight: _errorsExpanded ? 320 : 165),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1A1416) : const Color(0xFFFFF5F5),
        border: Border(
          top: BorderSide(color: errColor.withValues(alpha: 0.45), width: 1.2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
            decoration: BoxDecoration(
              color: errColor.withValues(alpha: isDark ? 0.12 : 0.08),
              border: Border(
                bottom: BorderSide(color: errColor.withValues(alpha: 0.22)),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded, size: 14, color: errColor),
                const SizedBox(width: 6),
                Text(
                  '${_compilationErrors.length} error(es) de compilación',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: errColor,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                Tooltip(
                  message: 'Copiar errores al portapapeles',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () {
                      final dump = _compilationErrors
                          .map((e) => 'L${e.line} [${e.attribute}] ${e.text}')
                          .join('\n');
                      Clipboard.setData(ClipboardData(text: dump));
                      AppToast.success('Errores copiados al portapapeles');
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.copy_rounded,
                        size: 13.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Tooltip(
                  message: _errorsExpanded
                      ? 'Contraer panel de errores'
                      : 'Expandir panel de errores',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () =>
                        setState(() => _errorsExpanded = !_errorsExpanded),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        _errorsExpanded
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_up_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                Tooltip(
                  message: 'Cerrar panel de errores',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () => setState(() {
                      _compilationErrors = [];
                      _errorsExpanded = false;
                    }),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
              itemCount: _compilationErrors.length,
              itemBuilder: (_, i) {
                final e = _compilationErrors[i];
                final isErr = e.attribute == 'ERROR';
                final col = isErr ? errColor : warnColor;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2.5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        constraints: const BoxConstraints(minWidth: 40),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: col.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'L${e.line}',
                          style: TextStyle(
                            fontSize: 10,
                            fontFamily: 'Consolas',
                            color: col,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SelectableText(
                          e.text,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontFamily: 'Consolas',
                            height: 1.35,
                            color: isDark ? Colors.white70 : Colors.black87,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // ── Badge de ambiente ──────────────────────────────────────────────────────

  Widget _ambBadgeWithStatus({
    required String amb,
    required Color color,
    required String role,
    required bool isSource,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final status = isSource ? _sourceStatus : _targetStatus;
    final statusColor = status == 'VALID'
        ? (isDark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37))
        : status == 'INVALID'
        ? (isDark ? const Color(0xFFF85149) : const Color(0xFFCF222E))
        : Colors.grey.shade500;
    final statusLabel = _statusLoading ? '...' : (status ?? '?');

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ambBadgeSelector(
          amb: amb,
          color: color,
          role: role,
          isSource: isSource,
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Estado Oracle en $amb: ${status ?? 'no disponible'}',
          waitDuration: const Duration(milliseconds: 400),
          child: Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: isDark ? 0.15 : 0.10),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: statusColor.withValues(alpha: 0.45),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_statusLoading)
                  Icon(
                    Icons.hourglass_top_rounded,
                    size: 11,
                    color: statusColor,
                  )
                else
                  Icon(
                    status == 'VALID'
                        ? Icons.check_circle_rounded
                        : status == 'INVALID'
                        ? Icons.error_rounded
                        : Icons.help_outline_rounded,
                    size: 11,
                    color: statusColor,
                  ),
                const SizedBox(width: 4),
                Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// Badge de ambiente que además permite cambiarlo desde un menú.
  ///
  /// Se usa tanto para ORIGEN como para DESTINO: al elegir otro ambiente se
  /// recarga la comparación automáticamente si ya había uno cargado.
  ///
  /// Usa [MenuAnchor] (y no `PopupMenuButton`) porque la ventana vive en el
  /// overlay raíz por encima de las rutas del Navigator: un menú abierto como
  /// ruta quedaría *detrás* de la ventana y sería inaccesible.
  Widget _ambBadgeSelector({
    required String amb,
    required Color color,
    required String role,
    required bool isSource,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        for (final a in AmbienteSelector.ambientes)
          MenuItemButton(
            onPressed: () => _changeAmbiente(a, isSource: isSource),
            leadingIcon: Container(
              width: 10,
              height: 10,
              margin: const EdgeInsets.only(top: 3),
              decoration: BoxDecoration(
                color: AmbienteSelector.colorForAmbiente(a),
                shape: BoxShape.circle,
              ),
            ),
            trailingIcon: a == amb
                ? Icon(Icons.check_rounded, size: 14, color: color)
                : null,
            child: Text(
              a,
              style: TextStyle(
                fontSize: 12,
                fontWeight: a == amb ? FontWeight.w700 : FontWeight.w500,
                color: AmbienteSelector.colorForAmbiente(a),
              ),
            ),
          ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: 'Cambiar ambiente ${role.toLowerCase()}',
        waitDuration: const Duration(milliseconds: 400),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: () =>
              controller.isOpen ? controller.close() : controller.open(),
          child: Container(
            height: 26,
            padding: const EdgeInsets.fromLTRB(8, 0, 4, 0),
            decoration: BoxDecoration(
              color: color.withValues(alpha: isDark ? 0.16 : 0.11),
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: color.withValues(alpha: 0.55),
                width: 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  '$role · $amb',
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
                Icon(Icons.arrow_drop_down_rounded, size: 17, color: color),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ── Widget handle de redimensionado ───────────────────────────────────────────

class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({required this.onDrag, required this.color});
  final void Function(double dx) onDrag;
  final Color color;

  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: 6,
          color: _hovering
              ? widget.color.withValues(alpha: 0.45)
              : Colors.transparent,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: _hovering ? 2 : 1,
              color: _hovering
                  ? widget.color
                  : widget.color.withValues(alpha: 0.3),
            ),
          ),
        ),
      ),
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, IOException, Platform;
import 'dart:developer' as developer;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_monaco/flutter_monaco.dart';
import 'package:http/http.dart' as http;
import 'package:mobx/mobx.dart' show reaction, ReactionDisposer;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:two_dimensional_scrollables/two_dimensional_scrollables.dart';

import '../models/dato_info.dart';
import '../models/autorizacion_proceso.dart';
import '../models/ejecucion_procedimiento.dart';
import '../models/evento_info.dart';
import '../models/llamada_plsql.dart';
import '../models/procedimiento.dart';
import '../models/snippet.dart';
import '../models/sql_execution.dart';
import '../models/sql_http_trace.dart';
import '../models/uso_procedimiento.dart';
import '../models/variable_dinamica.dart';
import '../models/editor_selection.dart';
import 'plantillas/plantillas_browser_dialog.dart';
import 'snippets/snippets_browser_dialog.dart';
import '../providers/procedimientos_provider.dart';
import '../services/backup_service.dart';
import '../services/app_log.dart';
import '../services/editor_cursor_store.dart';
import '../services/schema_service.dart';
import '../services/server_config_service.dart';
import '../services/sirweb_service.dart';
import '../services/snippet_service.dart';
import '../services/tour_service.dart';
import 'constellation_background.dart';
import 'ambiente_selector.dart';
import 'editor_split_container.dart';
import 'guided_tour/tour_catalog.dart';
import 'guided_tour/tour_host.dart';
import 'guided_tour/tour_tooltip_card.dart';
import '_editor_themes.dart';
import '_editor_plsql_checker.dart';
import '_editor_plsql_completions.dart';
import 'procedure_diff_panel.dart';
import 'procedure_technical_details_dialog.dart';
import 'problems_output_console.dart';
import '../services/editor_draft_service.dart';
import '../services/local_file_service.dart';
import 'app_toast.dart';
import 'definition_navigation.dart';
import 'floating_window.dart';
import 'monaco_snippets.dart'
    show
        buildMonacoPasteJs,
        installMonacoSnippetNavigator,
        jumpSnippetPlaceholder;
import 'plsql_symbols.dart' show extractPlSqlVariableDataType;
import 'plsql_tables.dart' show extractSqlTables;
import 'plsql_variable_highlighter.dart'
    show
        applyPlSqlVariableHighlights,
        applyPlSqlVariableThemeCss,
        clearPlSqlVariableHighlights;
import 'source_float_window.dart';
import 'source_tab_controller.dart';
import 'sql_executor/sql_dml_generator_dialog.dart';

part '_editor_toolbar_widgets.dart';
part '_editor_variables_overlay.dart';
part '_editor_outline_panel.dart';
part '_editor_snippets_overlay.dart';
part '_editor_float_window.dart';
part '_editor_info_evento_modal.dart';
part '_editor_info_dato_modal.dart';
part '_editor_info_usos_modal.dart';
part '_editor_ejecutar_modal.dart';
part '_editor_llamada_modal.dart';
part '_editor_info_autorizacion_modal.dart';
part '_editor_navigation.dart';
part '_editor_options_prefs.dart';
part '_editor_completions_system.dart';
part '_editor_build_methods.dart';

// Máximo de caracteres permitidos para validación backend de Oracle DDL.
const _kBackendSizeLimit = 100 * 1024; // 100 KB

/// Límite máximo de caracteres permitido para procedimientos dinámicos.
const int kDynamicProcMaxChars = 32500;

/// Umbral a partir del cual se advierte cercanía al límite máximo.
const int kDynamicProcWarnChars = 30000;

/// Formatea un número entero con separador de miles (ej: 32500 -> '32,500').
String formatDynamicProcCharCount(int number) {
  final s = number.abs().toString();
  final buffer = StringBuffer();
  final len = s.length;
  for (int i = 0; i < len; i++) {
    if (i > 0 && (len - i) % 3 == 0) {
      buffer.write(',');
    }
    buffer.write(s[i]);
  }
  return number < 0 ? '-$buffer' : buffer.toString();
}

/// Formatea una duración en milisegundos y segundos, ej: `1450 ms (1.45 s)`.
String _formatearTiempoMsYSeg(int ms, {String prefix = ''}) {
  final double seg = ms / 1000.0;
  final String segStr;
  if (ms < 10) {
    segStr = seg.toStringAsFixed(3);
  } else {
    segStr = seg.toStringAsFixed(2);
  }
  return '$prefix$ms ms ($segStr s)';
}

/// Rotulo de seccion de los modales del editor.
class _SeccionLabel extends StatelessWidget {
  final String label;
  final bool isDark;
  const _SeccionLabel({required this.label, required this.isDark});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 9,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: isDark
            ? cs.onSurfaceVariant.withValues(alpha: 0.85)
            : cs.onSurfaceVariant,
      ),
    );
  }
}

/// Campo de texto compacto de los modales del editor.
class _CampoTexto extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final String? hint;

  /// Restringe la entrada a digitos (overloads, codigos numericos...).
  final bool numerico;
  final bool isDark;
  final int maxLines;
  final List<TextInputFormatter>? inputFormatters;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  const _CampoTexto({
    required this.controller,
    required this.label,
    required this.numerico,
    required this.isDark,
    this.hint,
    this.maxLines = 1,
    this.inputFormatters,
    this.onChanged,
    this.onSubmitted,
  });
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Una etiqueta vacia no debe dejar hueco: hay usos que la omiten.
        if (label.isNotEmpty) ...[
          _SeccionLabel(label: label, isDark: isDark),
          const SizedBox(height: 4),
        ],
        TextField(
          controller: controller,
          maxLines: maxLines,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          keyboardType: numerico
              ? TextInputType.number
              : (maxLines > 1 ? TextInputType.multiline : TextInputType.text),
          inputFormatters:
              inputFormatters ??
              (numerico ? [FilteringTextInputFormatter.digitsOnly] : null),
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: 11.5,
              color: cs.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 8,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: BorderSide(color: cs.outlineVariant, width: 0.6),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: BorderSide(color: cs.outlineVariant, width: 0.6),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(4),
              borderSide: BorderSide(color: cs.primary, width: 1),
            ),
          ),
        ),
      ],
    );
  }
}

enum _SaveStatus { idle, saving, saved, error }

enum _CompileStatus { idle, compiling, ok, error }

enum _CtxMenuAction {
  gotoDef,
  infoEvento,
  infoDato,
  ejecutar,
  ejecutarLlamada,
  undo,
  redo,
  cut,
  copy,
  paste,
}

class CodeEditorPanel extends StatefulWidget {
  final Procedimiento procedimiento;
  final String ambiente;
  final int reloadRevision;
  final ValueChanged<bool>? onDirtyChanged;
  final Future<void> Function(String code)? onSave;
  final Future<void> Function(String code)? onCompile;
  final ValueChanged<String>? onCodeChanged;
  final void Function(String path, String content)? onOpenLocalFile;
  final VoidCallback? onSaveAsLocal;
  final String? currentFilePath;
  final ValueChanged<String>? onFilePathChanged;
  final ValueChanged<VoidCallback?>? onRegisterTourStarter;
  final bool isActiveTab;

  const CodeEditorPanel({
    super.key,
    required this.procedimiento,
    required this.ambiente,
    this.reloadRevision = 0,
    this.onDirtyChanged,
    this.onSave,
    this.onCompile,
    this.onCodeChanged,
    this.onOpenLocalFile,
    this.onSaveAsLocal,
    this.currentFilePath,
    this.onFilePathChanged,
    this.onRegisterTourStarter,
    this.isActiveTab = false,
  });

  @override
  State<CodeEditorPanel> createState() => _CodeEditorPanelState();

  /// Panel vivo, para que la extensión de diagnóstico sepa a qué editor
  /// hablarle. Es `static` porque el VM service no tiene contexto de widgets.
  static _CodeEditorPanelState? _activeState;

  /// Registra `ext.sirweb.evalJs` en el VM service.
  ///
  /// Permite evaluar JavaScript dentro del WebView2 de Monaco desde
  /// DevTools o `dart:developer`, que es la única forma práctica de depurar
  /// el puente Flutter↔Monaco sin recompilar. **Solo en debug**: en release
  /// sería un agujero para ejecutar código arbitrario en el editor.
  static void registerDebugEvalExtension() {
    if (!kDebugMode) return;
    developer.registerExtension('ext.sirweb.evalJs', (method, params) async {
      final js = params['js'];
      if (js == null || js.isEmpty) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.invalidParams,
          'Falta el parámetro «js»',
        );
      }
      final state = _activeState;
      if (state == null) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          'No hay ningún editor abierto',
        );
      }
      try {
        final value = await state._withCtrl<Object?>(
          (ctrl) => ctrl.evaluateJavaScript<Object?>(js),
        );
        return developer.ServiceExtensionResponse.result(
          jsonEncode({'type': 'evalJs', 'result': value?.toString()}),
        );
      } catch (e) {
        return developer.ServiceExtensionResponse.error(
          developer.ServiceExtensionResponse.extensionError,
          '$e',
        );
      }
    });
  }
}

class _CodeEditorPanelState extends State<CodeEditorPanel> {
  @override
  void setState(VoidCallback fn) {
    if (mounted) super.setState(fn);
  }

  // Compiled once — reused on every completion keystroke and FROM-clause parse
  /// `PKG.` o `PKG.PRE` → captura el objeto y el miembro parcial que se escribe.
  static final _reDotMember = RegExp(r'([A-Za-z]\w*)\.(\w*)$');

  /// `MI_PROC(` o `MI_PKG.MI_PROC(...` → objeto, miembro y lo ya escrito
  /// dentro de los paréntesis (para sugerir parámetros con notación nombrada).
  static final _reCallOpen = RegExp(
    r'([A-Za-z]\w*)(?:\.([A-Za-z]\w*))?\s*\(([^()]*)$',
  );
  static final _reWordEnd = RegExp(r'(\w+)$');

  bool _ready = false;
  MonacoController? _ctrl;
  // El State puede seguir vivo mientras MonacoEditor ya destruyó su
  // controller (cierre del panel, recreación del webview, hot reload).
  // Cualquier llamada posterior lanza MonacoDisposedError, así que se
  // marca el estado y se anula la referencia — ver [_withCtrl].
  bool _disposed = false;
  Timer? _debounce;
  Timer? _backendDebounce;
  Timer? _declareDebounce;
  Timer? _varHighlightDebounce;

  // Multi-documento: un editor, múltiples modelos con undo stack independiente
  final Map<String, MonacoDocument> _docs = {};
  final List<Procedimiento> _openProcs = [];
  String? _activeProcId;

  // Decoraciones para resaltar líneas con errores (independientes de markers)
  MonacoDecorationSet? _errorDecos;
  MonacoCompletionRegistration? _completionReg;
  MonacoCompletionRegistration? _variablesReg;
  MonacoCompletionRegistration? _schemaReg; // tablas, columnas, objetos Oracle
  MonacoCompletionRegistration? _snippetsReg;
  MonacoCompletionRegistration? _declareVarsReg; // variables del bloque DECLARE
  String? _lastDeclareVarsSignature;
  bool _isSuggestWidgetVisible = false;
  VoidCallback? _pendingMarkerUpdate;
  String _editorFullText = '';
  int _charCount = 0;
  // Cache for _extractFromTables — avoids regex on full text for each keystroke
  int? _fromExtractHash;
  Map<String, String> _fromExtractResult = {};
  // Precomputed map from schema objects; rebuilt once when schema loads
  Map<String, String>? _cachedSchemaObjTypes;
  ReactionDisposer? _variablesReaction;

  // ── Opciones del editor (persisten en SharedPreferences) ──────────────
  bool _minimap = true;
  bool _lineNumbers = true;
  bool _folding = true;
  bool _readOnly = false;
  double _fontSize = 14.0;
  bool _wordWrap = false;
  bool _renderWhitespace = false;
  bool _bracketPairColorization = true;
  bool _stickyScroll = true;
  bool _smoothScrolling = false;
  bool _mouseWheelZoom = false;
  bool _formatOnPaste = false;
  bool _quickSuggestions = true;
  bool _parameterHints = true;
  bool _hover = true;
  bool _links = true;
  bool _occurrencesHighlight = true;
  bool _contextMenu = true;
  EditorSplitMode _splitMode = EditorSplitMode.none;
  double _splitRatio = 0.5;
  MonacoController? _ctrl2;
  bool _isSyncingSplit = false;

  // ── Estado de sesión (no persiste entre reinicios) ─────────────────
  final GlobalKey _tourWelcomeKey = GlobalKey();
  final GlobalKey _tourDocTabsKey = GlobalKey();
  final GlobalKey _tourThemeBtnKey = GlobalKey();
  final GlobalKey _tourOptionsBtnKey = GlobalKey();
  final GlobalKey _tourVarsBtnKey = GlobalKey();
  final GlobalKey _tourOutlineBtnKey = GlobalKey();
  final GlobalKey _tourSnippetsBtnKey = GlobalKey();
  final GlobalKey _tourPlantillasBtnKey = GlobalKey();
  final GlobalKey _tourInfoDatoBtnKey = GlobalKey();
  final GlobalKey _tourInfoEventoBtnKey = GlobalKey();
  final GlobalKey _tourAutorizacionesBtnKey = GlobalKey();
  final GlobalKey _tourUsagesBtnKey = GlobalKey();
  final GlobalKey _tourExecDynBtnKey = GlobalKey();
  final GlobalKey _tourExecPlsqlBtnKey = GlobalKey();
  final GlobalKey _tourOpenLocalBtnKey = GlobalKey();
  final GlobalKey _tourSplitBtnKey = GlobalKey();
  final GlobalKey _tourCompileBtnKey = GlobalKey();
  final GlobalKey _tourSaveBtnKey = GlobalKey();
  final GlobalKey _tourSaveLocalBtnKey = GlobalKey();
  final GlobalKey _tourDiffBtnKey = GlobalKey();
  final GlobalKey _tourFormatBtnKey = GlobalKey();
  final GlobalKey _tourEditorCanvasKey = GlobalKey();

  final Set<String> _modifiedProcs = {};
  bool _suppressContentChanged = false;
  final Map<String, int> _errorCounts = {};
  final Map<String, List<PlSqlIssue>> _compileErrorsPerProc = {};
  final Map<String, List<PlSqlIssue>> _backendIssuesPerProc = {};
  bool _backendChecking = false;
  int _backendCheckVersion = 0;
  MonacoActionRegistration? _zoomInAction;
  MonacoActionRegistration? _zoomOutAction;
  MonacoActionRegistration? _saveAction;
  MonacoActionRegistration? _saveAsAction;
  MonacoActionRegistration? _compileAction;
  MonacoActionRegistration? _gotoDefAction;
  MonacoActionRegistration? _infoEventoAction;
  MonacoActionRegistration? _infoDatoAction;
  MonacoActionRegistration? _infoUsosAction;
  MonacoActionRegistration? _infoTechDetailsAction;
  MonacoActionRegistration? _ejecutarAction;
  MonacoActionRegistration? _llamadaAction;
  MonacoActionRegistration? _findAction;
  MonacoActionRegistration? _undoAction;
  MonacoActionRegistration? _redoAction;
  MonacoActionRegistration? _copyAction;
  MonacoActionRegistration? _cutAction;
  MonacoActionRegistration? _pasteAction;
  Timer? _saveTimer;
  Timer? _draftDebounce;
  _SaveStatus _saveStatus = _SaveStatus.idle;
  _CompileStatus _compileStatus = _CompileStatus.idle;
  String? _lastSaveError;
  bool _showProblemsPanel = false;
  double _problemsPanelHeight = 180.0;
  double? _problemsPanelWidth;
  // null hasta que el usuario arrastra la ventana; luego guarda left/top.
  Offset? _problemsPos;
  bool _problemsMaximized = false;
  bool _problemsMinimized = false;
  Duration _problemsAnim = Duration.zero;

  void updateState([VoidCallback? fn]) {
    if (!mounted) return;
    setState(fn ?? () {});
  }

  final Map<String, bool> _draftVisible = {}; // procId → show restore banner
  final GlobalKey _varsButtonKey = GlobalKey();

  // ── Outline & docked panels ───────────────────────────────────────────
  bool _showOutline = false;
  List<_OutlineItem> _outlineItems = const [];
  bool _varsDocked = false;

  // ── Tab scroll overflow indicators ────────────────────────────────────
  final _tabsScrollCtrl = ScrollController();
  bool _tabsCanScrollLeft = false;

  // Last cursor position — kept in sync via onSelectionChanged for goto-definition
  int _lastCursorLine = 1;
  int _lastCursorCol = 1;
  StreamSubscription<Range?>? _selectionSub;

  // Word captured when the context menu opens (via fmMenuOpening event).
  // Used as secondary fallback in _wordAtContextMenu().
  String _lastContextMenuWord = '';
  StreamSubscription<MonacoEvent>? _contextMenuEventSub;
  bool _tabsCanScrollRight = false;

  // ── Menú contextual: Monaco/WebView2 no entrega los clics del mouse al
  // menú contextual nativo de Monaco de forma fiable en este stack
  // (WebView2 en modo composición / off-screen, mouse input sintético vía
  // ICoreWebView2CompositionController.SendMouseInput). Diagnosticado en
  // profundidad: el clic derecho abre el menú correctamente (mousedown/
  // mouseup/contextmenu SÍ llegan al DOM), pero el clic izquierdo posterior
  // sobre una opción del menú NUNCA llega al DOM (ni siquiera mousedown),
  // sin importar interactionEnabled, foco de Monaco (que de hecho nunca se
  // pierde), ni fixedOverflowWidgets — apunta a un bug de entrega de mouse
  // sintético específico de menús nativos abiertos por 'contextmenu' en
  // este WebView. El autocompletado (menú activado por teclado/izq. clic)
  // SÍ funciona con clics, confirmando que el problema es específico del
  // menú contextual, no genérico de todos los overlays de Monaco.
  //
  // Solución: se deshabilita el menú contextual NATIVO de Monaco
  // (`contextMenu: false` en EditorOptions) y se reemplaza por un menú
  // 100% Flutter (`showMenu`) posicionado en las coordenadas del clic
  // derecho, reutilizando las mismas acciones (_goToDefinitionAtCursor,
  // _showInfoEventoAtCursor, etc.) que ya funcionan vía teclado.
  final GlobalKey _editorAreaKey = GlobalKey();

  bool get _isActiveJs {
    final proc = _openProcs.firstWhere(
      (p) => p.cdProcedimiento == _activeProcId,
      orElse: () => widget.procedimiento,
    );
    return proc.inConfiguracion == 'J';
  }

  @override
  void initState() {
    super.initState();
    CodeEditorPanel._activeState = this;
    _openProcs.add(widget.procedimiento);
    _activeProcId = widget.procedimiento.cdProcedimiento;
    _editorFullText = widget.procedimiento.deTexto;
    _charCount = widget.procedimiento.deTexto.length;
    _loadPrefs();
    _tabsScrollCtrl.addListener(_onTabsScroll);
    editorThemeStore.addListener(_onEditorThemeChanged);
    editorCursorStore.addListener(_onEditorCursorChanged);
    widget.onRegisterTourStarter?.call(() => _startEditorTour(isAuto: false));
    TourService.instance.addListener(_onTourServiceChanged);
    // Two frames ensure DWM/DirectComposition is ready before WebView2 init.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          setState(() => _ready = true);
          _maybeAutoStartEditorTour();
        }
      });
    });
  }

  void _startEditorTour({bool isAuto = false}) {
    if (!mounted) return;
    TourService.instance.startTour(
      scope: TourScope.procedureEditor,
      keys: [
        _tourWelcomeKey,
        _tourDocTabsKey,
        _tourThemeBtnKey,
        _tourOptionsBtnKey,
        _tourVarsBtnKey,
        _tourOutlineBtnKey,
        _tourSnippetsBtnKey,
        _tourPlantillasBtnKey,
        _tourInfoDatoBtnKey,
        _tourInfoEventoBtnKey,
        _tourAutorizacionesBtnKey,
        _tourUsagesBtnKey,
        _tourExecDynBtnKey,
        _tourExecPlsqlBtnKey,
        _tourOpenLocalBtnKey,
        _tourSplitBtnKey,
        _tourCompileBtnKey,
        _tourSaveBtnKey,
        _tourSaveLocalBtnKey,
        _tourDiffBtnKey,
        _tourFormatBtnKey,
        _tourEditorCanvasKey,
      ],
      context: context,
      isAuto: isAuto,
    );
  }

  void _maybeAutoStartEditorTour() {
    if (!widget.isActiveTab || !_ready) return;
    if (!TourService.instance.hasSeen(TourScope.mainShell)) return;
    if (!TourService.instance.shouldAutoStart(TourScope.procedureEditor)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActiveTab) return;
      _startEditorTour(isAuto: true);
    });
  }

  void _onTourServiceChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.isActiveTab && !TourService.instance.isTourActive) {
      _maybeAutoStartEditorTour();
    }
  }

  @override
  void didUpdateWidget(CodeEditorPanel old) {
    super.didUpdateWidget(old);
    if (old.onRegisterTourStarter != widget.onRegisterTourStarter) {
      old.onRegisterTourStarter?.call(null);
      widget.onRegisterTourStarter?.call(() => _startEditorTour(isAuto: false));
    }
    if (!old.isActiveTab && widget.isActiveTab) {
      _maybeAutoStartEditorTour();
    }
    final ambienteChanged = old.ambiente != widget.ambiente;
    final reloadRequested = old.reloadRevision != widget.reloadRevision;
    if (ambienteChanged || reloadRequested) {
      // Cancelar cualquier guardado diferido de borrador del ambiente/estado
      // anterior y limpiar flags locales para permitir la carga del nuevo
      // ambiente o versión del servidor.
      _draftDebounce?.cancel();
      final id = widget.procedimiento.cdProcedimiento;
      _modifiedProcs.remove(id);
      _draftVisible.remove(id);
    }
    if (old.procedimiento.cdProcedimiento !=
        widget.procedimiento.cdProcedimiento) {
      _switchToProc(widget.procedimiento);
    } else if (reloadRequested ||
        old.procedimiento.deTexto != widget.procedimiento.deTexto) {
      // Mismo procedimiento, texto distinto o recarga forzada tras descartar:
      // sincronizar el documento con la versión recibida del backend.
      _refreshProcText(
        widget.procedimiento,
        force: reloadRequested || ambienteChanged,
      );
    }
    if (ambienteChanged) {
      // `didUpdateWidget` corre dentro de la fase de build: mostrar el toast
      // acá dispara `AppLog.notifyListeners()` y rompe a los `ListenableBuilder`
      // que escuchan el log ("setState() called during build"). Se difiere al
      // final del frame.
      final nuevoAmbiente = widget.ambiente;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        AppToast.info('Ambiente cambiado a $nuevoAmbiente');
      });
    }
  }

  /// Sincroniza el documento con una versión más reciente del mismo
  /// procedimiento, respetando los cambios sin guardar del usuario salvo
  /// cuando [force] indica un descarte explícito o cambio de ambiente.
  Future<void> _refreshProcText(
    Procedimiento proc, {
    bool force = false,
  }) async {
    final id = proc.cdProcedimiento;
    final i = _openProcs.indexWhere((p) => p.cdProcedimiento == id);
    if (i >= 0) _openProcs[i] = proc;
    // Nunca pisar ediciones locales ni un draft restaurado salvo descarte forzado.
    if (!force && _modifiedProcs.contains(id)) return;
    final doc = _docs[id];
    if (doc == null) return;
    _draftDebounce?.cancel();
    _suppressContentChanged = true;
    try {
      await _withCtrl((_) => doc.setText(proc.deTexto));
    } finally {
      _suppressContentChanged = false;
    }
    if (!mounted) return;
    setState(() {
      if (force) {
        _modifiedProcs.remove(id);
        _draftVisible.remove(id);
      }
      _editorFullText = proc.deTexto;
      _charCount = proc.deTexto.length;
    });
    if (force) {
      widget.onDirtyChanged?.call(false);
    }
    widget.onCodeChanged?.call(proc.deTexto);
    if (id == _activeProcId) {
      _scheduleVariableHighlights(proc.deTexto, immediate: true);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    TourService.instance.removeListener(_onTourServiceChanged);
    widget.onRegisterTourStarter?.call(null);
    if (identical(CodeEditorPanel._activeState, this)) {
      CodeEditorPanel._activeState = null;
    }
    _debounce?.cancel();
    _backendDebounce?.cancel();
    _declareDebounce?.cancel();
    _varHighlightDebounce?.cancel();
    editorThemeStore.removeListener(_onEditorThemeChanged);
    editorCursorStore.removeListener(_onEditorCursorChanged);
    // MonacoEditor puede haber destruido el controller antes que este State,
    // en cuyo caso liberar los registros lanza MonacoDisposedError. Como ya
    // se están destruyendo del lado del webview, se ignora ese fallo.
    _disposeQuietly(() => _completionReg?.dispose());
    _disposeQuietly(() => _variablesReg?.dispose());
    _disposeQuietly(() => _schemaReg?.dispose());
    _disposeQuietly(() => _snippetsReg?.dispose());
    _disposeQuietly(() => _declareVarsReg?.dispose());
    _variablesReaction?.call();
    _disposeQuietly(() => _errorDecos?.dispose());
    _disposeQuietly(() => _zoomInAction?.dispose());
    _disposeQuietly(() => _zoomOutAction?.dispose());
    _disposeQuietly(() => _saveAction?.dispose());
    _disposeQuietly(() => _saveAsAction?.dispose());
    _disposeQuietly(() => _compileAction?.dispose());
    _saveTimer?.cancel();
    _draftDebounce?.cancel();
    _disposeQuietly(() => _gotoDefAction?.dispose());
    _disposeQuietly(() => _infoEventoAction?.dispose());
    _disposeQuietly(() => _infoDatoAction?.dispose());
    _disposeQuietly(() => _infoUsosAction?.dispose());
    _disposeQuietly(() => _infoTechDetailsAction?.dispose());
    _disposeQuietly(() => _ejecutarAction?.dispose());
    _disposeQuietly(() => _llamadaAction?.dispose());
    _disposeQuietly(() => _findAction?.dispose());
    _disposeQuietly(() => _undoAction?.dispose());
    _disposeQuietly(() => _redoAction?.dispose());
    _disposeQuietly(() => _copyAction?.dispose());
    _disposeQuietly(() => _cutAction?.dispose());
    _disposeQuietly(() => _pasteAction?.dispose());
    _selectionSub?.cancel();
    _contextMenuEventSub?.cancel();
    _tabsScrollCtrl
      ..removeListener(_onTabsScroll)
      ..dispose();
    // Se anula al final: los callbacks async pendientes que se resuelvan
    // después de esto verán null en vez de un controller destruido.
    _errorDecos = null;
    _ctrl2 = null;
    _ctrl = null;
    super.dispose();
  }

  // ── Acceso seguro al controller ────────────────────────────────────────

  /// Ejecuta [action] contra el controller de Monaco sólo si sigue vivo.
  ///
  /// `MonacoController` no expone `isDisposed`, y muchas rutas de este panel
  /// son asíncronas (timers de debounce, respuestas del backend, `compute`,
  /// futures de diálogos). Si el widget se destruye mientras una de esas
  /// operaciones está en vuelo, la llamada rebota con `MonacoDisposedError`.
  /// Este helper centraliza el guard y degrada a null en vez de propagar.
  Future<T?> _withCtrl<T>(
    Future<T> Function(MonacoController ctrl) action,
  ) async {
    final ctrl = _ctrl;
    if (ctrl == null || _disposed || !mounted) return null;
    try {
      return await action(ctrl);
    } on MonacoDisposedError {
      // El editor se destruyó mientras la operación estaba en vuelo.
      _ctrl = null;
      _errorDecos = null;
      return null;
    } catch (e) {
      // flutter_monaco no siempre usa MonacoDisposedError: algunas rutas
      // (webview recreado, canal cerrado) lanzan StateError/PlatformException
      // con el mismo significado. Se filtra por mensaje para no tragar
      // errores reales.
      if (_isDisposedError(e)) {
        _ctrl = null;
        _errorDecos = null;
        return null;
      }
      rethrow;
    }
  }

  /// Igual que [_withCtrl] pero para el set de decoraciones de error, que vive
  /// dentro del mismo webview y también rebota una vez destruido.
  Future<void> _withErrorDecos(
    Future<void> Function(MonacoDecorationSet decos) action,
  ) async {
    final decos = _errorDecos;
    if (decos == null || _ctrl == null || _disposed || !mounted) return;
    try {
      await action(decos);
    } catch (e) {
      if (_isDisposedError(e)) {
        _errorDecos = null;
        _ctrl = null;
        return;
      }
      rethrow;
    }
  }

  /// Ejecuta [action] ignorando los fallos por editor ya destruido, tanto
  /// síncronos como los del `Future` que pueda devolver.
  /// Pensado para `dispose()`, donde `MonacoEditor` puede haber liberado el
  /// controller antes que este State libere sus registros.
  static void _disposeQuietly(Object? Function() action) {
    void report(Object e) {
      if (!_isDisposedError(e)) {
        debugPrint('[CodeEditorPanel] error al liberar recurso: $e');
      }
    }

    try {
      final result = action();
      if (result is Future) {
        result.catchError((Object e) {
          report(e);
          return null;
        });
      }
    } catch (e) {
      report(e);
    }
  }

  static bool _isDisposedError(Object e) {
    if (e is MonacoDisposedError) return true;
    final msg = e.toString();
    return msg.contains('MonacoDisposedError') ||
        msg.contains('has been disposed');
  }

  /// Libera un registro de completions ignorando el fallo por editor ya
  /// destruido (el registro vive dentro del webview, que puede haberse ido).
  Future<void> _disposeRegQuietly(MonacoCompletionRegistration? reg) async {
    if (reg == null) return;
    try {
      await reg.dispose();
    } catch (e) {
      if (!_isDisposedError(e)) rethrow;
    }
  }

  // ── Setup al estar listo ────────────────────────────────────────────────

  Future<void> _onReady(MonacoController ctrl) async {
    _ctrl = ctrl;
    final proc = widget.procedimiento;

    // ── Fase 1 — camino crítico: mostrar el código cuanto antes ───────────
    // El draft es I/O de disco y los temas viajan al WebView: son operaciones
    // independientes, así que se lanzan a la vez en lugar de encadenarlas.
    // El protocolo de flutter_monaco correlaciona respuestas por id, de modo
    // que admite varias llamadas en vuelo sin mezclarlas.
    final draftFuture = EditorDraftService.load(
      proc.cdProcedimiento,
      widget.ambiente,
    );
    final themeFuture = EditorThemeStore.defineAllThemes(ctrl)
        .then((_) => ctrl.setTheme(editorThemeStore.monacoTheme))
        .then(
          (_) => applyPlSqlVariableThemeCss(ctrl, editorThemeStore.currentMeta),
        )
        .catchError((_) {});

    final draft = await draftFuture;
    final hasDraft = draft != null && draft != proc.deTexto;
    final text = hasDraft ? draft : proc.deTexto;

    final doc = await ctrl.openDocument(
      text: text,
      language: _langFor(proc),
      uri: _uriFor(proc),
    );
    _docs[proc.cdProcedimiento] = doc;
    await ctrl.activateDocument(doc);
    await themeFuture;
    if (proc.inConfiguracion != 'J') {
      unawaited(
        applyPlSqlVariableHighlights(
          ctrl,
          text,
          modelUri: _uriFor(proc).toString(),
          dynamicVarDescriptions: _dynamicVarDescriptions(),
        ).catchError((_) {}),
      );
    }

    // Cachear el texto completo antes del primer keystroke para que outline y
    // completions funcionen desde el arranque, y reportarlo para que
    // currentEditorCode quede seteado.
    _editorFullText = text;
    widget.onCodeChanged?.call(text);
    if (hasDraft && mounted) {
      setState(() {
        _modifiedProcs.add(proc.cdProcedimiento);
        _draftVisible[proc.cdProcedimiento] = true;
      });
      widget.onDirtyChanged?.call(true);
    }

    _applyEditorOptions();

    // ── Fase 2 — el resto, fuera del camino crítico ───────────────────────
    if (_disposed || !mounted) return;
    unawaited(_setupEditorExtras(ctrl, proc));
  }

  /// Parches JS sobre el WebView. No bloquean la primera pintura del código.
  Future<void> _installEditorPatches(MonacoController ctrl) async {
    // Tab acepta sugerencias, Enter NO (solo nueva línea).
    // Also force quickSuggestions on so completions fire while typing identifiers.
    await ctrl.runJavaScript(
      'try { window.editor.updateOptions({'
      '  acceptSuggestionOnEnter: "off",'
      '  tabCompletion: "onlySnippets",'
      '  wordBasedSuggestions: "currentDocument",'
      '  quickSuggestions: { other: true, comments: false, strings: false }'
      '}); } catch(e) {}',
    );

    // Monitor Monaco suggestion widget visibility to prevent background timers
    // (markers, completion registrations) from invalidating and closing open autocompletion.
    await ctrl.runJavaScript(
      '(function(){'
      '  var lastState = false;'
      '  function checkSuggestState() {'
      '    try {'
      '      var isVis = false;'
      '      var sw = document.querySelector(".suggest-widget");'
      '      if (sw) {'
      '        var style = window.getComputedStyle(sw);'
      '        if (sw.classList.contains("visible") || (style.display !== "none" && style.visibility !== "hidden" && sw.offsetHeight > 0)) {'
      '          isVis = true;'
      '        }'
      '      }'
      '      if (isVis !== lastState) {'
      '        lastState = isVis;'
      '        if (window.FlutterMonaco && window.FlutterMonaco.emit) {'
      '          window.FlutterMonaco.emit("fmSuggestVisibility", { visible: isVis });'
      '        }'
      '      }'
      '    } catch(_) {}'
      '  }'
      '  var obs = new MutationObserver(checkSuggestState);'
      '  obs.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ["class", "style"] });'
      '  setInterval(checkSuggestState, 200);'
      '})()',
    );

    // forceFocus (editor-api.js) calls window.focus → document.body.focus →
    // ed.focus → ta.focus in that order. Block forceFocus only while an auxiliary
    // input is active or the search widget is opening.
    await ctrl.runJavaScript(
      '(function(){'
      '  window.__fmFindWanted = false;'
      '  window.__fmContextMenuAux = null;'
      '  function isAuxFocused(){'
      '    var act = document.activeElement;'
      '    if(act && (act.tagName==="INPUT" || act.tagName==="TEXTAREA")) {'
      '      if(!act.classList.contains("inputarea") && !act.classList.contains("native-edit-context")) return true;'
      '    }'
      '    return false;'
      '  }'
      '  window.__fmAuxInput = function(){'
      '    if (window.__fmContextMenuAux) return window.__fmContextMenuAux;'
      '    var act = document.activeElement;'
      '    if(act && (act.tagName==="INPUT" || act.tagName==="TEXTAREA")) {'
      '      if(!act.classList.contains("inputarea") && !act.classList.contains("native-edit-context")) return act;'
      '    }'
      '    return null;'
      '  };'
      '  function shouldSuppressForceFocus(){'
      '    return window.__fmFindWanted || isAuxFocused();'
      '  }'
      '  function patchFn(obj, name){'
      '    if(!obj || !obj[name] || obj[name]._fp) return;'
      '    var orig = obj[name].bind(obj);'
      '    var patched = function(){'
      '      if(!shouldSuppressForceFocus()) return orig.apply(this, arguments);'
      '    };'
      '    patched._fp = true;'
      '    obj[name] = patched;'
      '  }'
      '  if(window.flutterMonaco){'
      '    patchFn(window.flutterMonaco, "forceFocus");'
      '    patchFn(window.flutterMonaco, "focus");'
      '    window.flutterMonaco.__fp = true;'
      '  }'
      '  function tryPatch(){'
      '    if(window.flutterMonaco && !window.flutterMonaco.__fp){'
      '      patchFn(window.flutterMonaco, "forceFocus");'
      '      patchFn(window.flutterMonaco, "focus");'
      '      window.flutterMonaco.__fp = true;'
      '    }'
      '  }'
      '  tryPatch();'
      '  var obs=new MutationObserver(tryPatch);'
      '  obs.observe(document.body,{childList:true,subtree:true});'
      '  document.addEventListener("mousedown",function(e){'
      '    window.__fmContextMenuAux = null;'
      '    var fw = document.querySelector(".find-widget");'
      '    if(!fw || !fw.contains(e.target)) {'
      '      window.__fmFindWanted = false;'
      '    }'
      '  },true);'
      '  window.__fmOpenFind = function(){'
      '    window.__fmFindWanted = true;'
      '    try { window.editor.trigger("keyboard", "actions.find"); } catch(e){}'
      '    var count = 0;'
      '    var chase = setInterval(function(){'
      '      count++;'
      '      var inp = document.querySelector(".find-widget .find-part input");'
      '      if(inp) {'
      '        inp.focus();'
      '        if(document.activeElement === inp || count > 20) {'
      '          clearInterval(chase);'
      '          window.__fmFindWanted = false;'
      '        }'
      '      } else if(count > 20) {'
      '        clearInterval(chase);'
      '        window.__fmFindWanted = false;'
      '      }'
      '    }, 25);'
      '  };'
      '  window.__fmUndo = function(){'
      '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
      '    if (aux) { document.execCommand("undo"); return; }'
      '    if (window.editor) { try { window.editor.trigger("keyboard", "undo"); } catch(e){} }'
      '  };'
      '  window.__fmRedo = function(){'
      '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
      '    if (aux) { document.execCommand("redo"); return; }'
      '    if (window.editor) { try { window.editor.trigger("keyboard", "redo"); } catch(e){} }'
      '  };'
      '  window.__fmCutNow = function(){'
      '    var text = "";'
      '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
      '    if (aux) {'
      '      var st = aux.selectionStart, en = aux.selectionEnd;'
      '      if (st == null || en == null || st === en) return;'
      '      var val = aux.value || "";'
      '      text = val.substring(st, en);'
      '      aux.value = val.substring(0, st) + val.substring(en);'
      '      aux.selectionStart = aux.selectionEnd = st;'
      '      aux.dispatchEvent(new Event("input", { bubbles: true }));'
      '    } else if (window.editor) {'
      '      var s = window.editor.getSelection();'
      '      var m = window.editor.getModel();'
      '      if (!s || s.isEmpty() || !m) return;'
      '      text = m.getValueInRange(s);'
      '      window.editor.pushUndoStop();'
      '      window.editor.executeEdits("flutter-cut", [{ range: s, text: "", forceMoveMarkers: true }]);'
      '      window.editor.pushUndoStop();'
      '    }'
      '    if (!text) return;'
      '    window.FlutterMonaco.emit("fmClipboardCutDone", { text: text });'
      '  };'
      '  document.addEventListener("keydown",function(e){'
      '    var isMod = e.ctrlKey || e.metaKey;'
      '    if (!isMod) return;'
      '    var key = e.key.toLowerCase();'
      '    if (key === "f" && !e.shiftKey) {'
      '      e.preventDefault();'
      '      window.__fmOpenFind();'
      '    } else if (key === "x" && !e.shiftKey) {'
      '      e.preventDefault();'
      '      try { window.__fmCutNow(); } catch(_) {}'
      '    } else if (key === "z" && !e.shiftKey) {'
      '      var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
      '      if (aux) {'
      '        e.preventDefault();'
      '        window.__fmUndo();'
      '      }'
      '    } else if ((key === "y" && !e.shiftKey) || (key === "z" && e.shiftKey)) {'
      '      var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
      '      if (aux) {'
      '        e.preventDefault();'
      '        window.__fmRedo();'
      '      }'
      '    }'
      '  },true);'
      '})()',
    );

    // ── Menú contextual reemplazado por uno Flutter nativo (ver docs en el
    // campo _editorAreaKey). Captura el evento nativo 'contextmenu' del DOM
    // (100% fiable, a diferencia del click posterior sobre un menú de
    // Monaco), evita el menú de Monaco (ya deshabilitado vía
    // EditorOptions.contextMenu:false, pero preventDefault por si acaso) y
    // reporta a Dart la palabra/posición bajo el cursor + coordenadas de
    // pantalla para abrir el menú Flutter en el lugar correcto.
    await ctrl.runJavaScript(
      'document.addEventListener("contextmenu",function(e){'
      '  e.preventDefault();'
      '  try {'
      '    var isAux = e.target && (e.target.tagName === "INPUT" || e.target.tagName === "TEXTAREA" || (e.target.closest && e.target.closest(".find-widget")));'
      '    window.__fmContextMenuAux = isAux'
      '      ? (e.target.tagName === "INPUT" || e.target.tagName === "TEXTAREA"'
      '          ? e.target'
      '          : document.querySelector(".find-widget .find-part input"))'
      '      : null;'
      '    if (!isAux && window.editor) {'
      '      try { window.editor.focus(); } catch(_) {}'
      '    }'
      '    var target = (!isAux && window.editor.getTargetAtClientPoint)'
      '      ? window.editor.getTargetAtClientPoint(e.clientX, e.clientY)'
      '      : null;'
      '    var pos = (target && target.position) || (!isAux ? window.editor.getPosition() : null);'
      '    var word = "";'
      '    if (pos) {'
      '      var w = window.editor.getModel().getWordAtPosition(pos);'
      '      word = w ? w.word : "";'
      '      var sel = window.editor.getSelection();'
      '      var withinSel = sel && !sel.isEmpty() && sel.containsPosition(pos);'
      '      if (!withinSel) {'
      '        window.editor.setPosition(pos);'
      '      }'
      '    } else if (isAux && window.__fmContextMenuAux) {'
      '      var aux = window.__fmContextMenuAux;'
      '      var s = aux.selectionStart, end = aux.selectionEnd;'
      '      if (s != null && end != null && s !== end) {'
      '        word = aux.value.substring(s, end);'
      '      }'
      '    }'
      '    window.FlutterMonaco.emit("fmMenuOpening", {'
      '      x: e.clientX, y: e.clientY, word: word,'
      '      line: pos ? pos.lineNumber : 0,'
      '      col: pos ? pos.column : 0'
      '    });'
      '  } catch(_) {}'
      '},true);',
    );
  }

  /// Registros, acciones y listeners del editor. Se ejecuta después de que el
  /// código ya es visible, y agrupa en paralelo todo lo que antes era una
  /// cadena de ~20 `await` secuenciales (cada uno un round-trip al WebView).
  Future<void> _setupEditorExtras(
    MonacoController ctrl,
    Procedimiento proc,
  ) async {
    // Completions: las cuatro registraciones son independientes entre sí.
    final completionsFuture = Future.wait([
      ctrl
          .registerStaticCompletions(
            id: 'plsql-keywords',
            languages: [MonacoLanguage.sql, MonacoLanguage('plsql')],
            triggerCharacters: [' ', '.', '('],
            items: plsqlCompletionItems,
          )
          .then((r) => _completionReg = r),
      _registerVariableCompletions(),
      _registerSnippetCompletions(),
      _registerDeclareVarCompletions(),
    ]);

    _variablesReaction = reaction(
      (_) => procedimientosProvider.variablesDinamicas.toList(),
      (_) {
        if (_ctrl != null) {
          _registerVariableCompletions();
          if (!_isActiveJs && _editorFullText.isNotEmpty) {
            _scheduleVariableHighlights(_editorFullText);
          }
        }
      },
    );

    // Completion dinámico (tablas, columnas y objetos Oracle) y parches JS:
    // ambos son fire-and-forget, no hay que esperarlos para seguir.
    _registerSchemaCompletions(ctrl);
    unawaited(_installEditorPatches(ctrl));
    unawaited(installMonacoSnippetNavigator(ctrl));

    // LSP: intentar conectar sql-language-server si está instalado
    _tryConnectLsp(ctrl);

    // Conjunto de decoraciones para líneas con errores + las 11 acciones
    // custom, todas en paralelo.
    await Future.wait([
      ctrl.createDecorationSet().then((d) => _errorDecos = d),
      completionsFuture,
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.zoom.increase'),
              label: 'Aumentar tamaño de fuente',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.equal),
              ],
            ),
            () async {
              if (mounted) {
                _toggle(() => _fontSize = (_fontSize + 2).clamp(10, 28));
              }
            },
          )
          .then((a) => _zoomInAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.zoom.decrease'),
              label: 'Reducir tamaño de fuente',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.minus),
              ],
            ),
            () async {
              if (mounted) {
                _toggle(() => _fontSize = (_fontSize - 2).clamp(10, 28));
              }
            },
          )
          .then((a) => _zoomOutAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.save'),
              label: 'Guardar procedimiento',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyS),
              ],
            ),
            () async {
              unawaited(_saveCurrentDocument());
            },
          )
          .then((a) => _saveAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.saveAs'),
              label: 'Guardar como archivo local…',
              keybindings: [
                MonacoKeybinding(
                  ctrlCmd: true,
                  shift: true,
                  key: MonacoKey.keyS,
                ),
              ],
            ),
            () async {
              unawaited(_saveAsLocalFile());
            },
          )
          .then((a) => _saveAsAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.compile'),
              label: 'Compilar procedimiento (Oracle)',
              keybindings: [MonacoKeybinding(key: MonacoKey.f5)],
            ),
            () async {
              unawaited(_compileCurrentDocument());
            },
          )
          .then((a) => _compileAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.goto.definition'),
              label: 'Ir a definición',
              keybindings: [MonacoKeybinding(key: MonacoKey.f12)],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.5,
            ),
            () async => _goToDefinitionAtCursor(),
          )
          .then((a) => _gotoDefAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.info.evento'),
              label: 'Información del evento',
              keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyI)],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.6,
            ),
            () async {
              unawaited(_showInfoEventoAtCursor());
            },
          )
          .then((a) => _infoEventoAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.info.dato'),
              label: 'Información del dato',
              keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyD)],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.7,
            ),
            () async {
              unawaited(_showInfoDatoAtCursor());
            },
          )
          .then((a) => _infoDatoAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.info.usos'),
              label: 'Usos del procedimiento',
              keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyU)],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.8,
            ),
            () async {
              unawaited(_showUsosProcedimiento());
            },
          )
          .then((a) => _infoUsosAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.info.detalles_tecnicos'),
              label: 'Detalles técnicos de la regla',
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.85,
            ),
            () async {
              unawaited(_showTechnicalDetails());
            },
          )
          .then((a) => _infoTechDetailsAction = a),
      // Abre la ventana de ejecución del procedimiento dinámico.
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.ejecutar.procedimiento'),
              label: 'Ejecutar procedimiento dinámico…',
              keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyR)],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.82,
            ),
            () async {
              unawaited(_ejecutarProcedimiento());
            },
          )
          .then((a) => _ejecutarAction = a),
      // Abre la ventana de invocación de objetos PL/SQL.
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.ejecutar.llamada'),
              label: 'Ejecutar objeto PL/SQL…',
              keybindings: [
                MonacoKeybinding(
                  ctrlCmd: true,
                  shift: true,
                  key: MonacoKey.keyE,
                ),
              ],
              contextMenuGroupId: 'navigation',
              contextMenuOrder: 1.83,
            ),
            () async {
              unawaited(_ejecutarLlamadaPlsql());
            },
          )
          .then((a) => _llamadaAction = a),
      // Abre la ventana de InfoEvento (sin requerir una palabra bajo el cursor).
      ctrl.addAction(
        MonacoActionDescriptor(
          id: MonacoAction('custom.buscar.evento'),
          label: 'Consultar evento…',
          keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyE)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.85,
        ),
        () async {
          unawaited(_openInfoEventoWindow());
        },
      ),
      // Abre la ventana de consulta de autorizaciones de proceso.
      ctrl.addAction(
        MonacoActionDescriptor(
          id: MonacoAction('custom.buscar.autorizacion'),
          label: 'Consultar autorizaciones…',
          keybindings: [MonacoKeybinding(alt: true, key: MonacoKey.keyA)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.9,
        ),
        () async {
          unawaited(_openAutorizacionesWindow());
        },
      ),
      // Ctrl+F para abrir el buscador de forma controlada sin perder el foco
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.find'),
              label: 'Buscar en el documento',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyF),
              ],
            ),
            () async {
              await ctrl.runJavaScript(
                'if(window.__fmOpenFind) window.__fmOpenFind();',
              );
            },
          )
          .then((a) => _findAction = a),
      // Clipboard bridge: navigator.clipboard is blocked on file:// (WebView2).
      // These actions override Ctrl+C/X/V so Flutter's native clipboard is used.
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.undo'),
              label: 'Deshacer',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyZ),
              ],
            ),
            () async => _undo(),
          )
          .then((a) => _undoAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.redo'),
              label: 'Rehacer',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyY),
                MonacoKeybinding(
                  ctrlCmd: true,
                  shift: true,
                  key: MonacoKey.keyZ,
                ),
              ],
            ),
            () async => _redo(),
          )
          .then((a) => _redoAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.clipboard.copy'),
              label: 'Copiar',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyC),
              ],
            ),
            () async => _copySelectionToClipboard(),
          )
          .then((a) => _copyAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.clipboard.cut'),
              label: 'Cortar',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyX),
              ],
            ),
            () async => _cutSelectionToClipboard(),
          )
          .then((a) => _cutAction = a),
      ctrl
          .addAction(
            MonacoActionDescriptor(
              id: MonacoAction('custom.clipboard.paste'),
              label: 'Pegar',
              keybindings: [
                MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyV),
              ],
            ),
            () async => _pasteFromClipboard(),
          )
          .then((a) => _pasteAction = a),
      ctrl.addAction(
        const MonacoActionDescriptor(
          id: MonacoAction('custom.snippet.nav_next'),
          label: 'Siguiente parámetro / Retomar navegación',
          keybindings: [MonacoKeybinding(ctrlCmd: true, key: MonacoKey.keyJ)],
        ),
        () async => jumpSnippetPlaceholder(ctrl, forward: true),
      ),
      ctrl.addAction(
        const MonacoActionDescriptor(
          id: MonacoAction('custom.snippet.nav_prev'),
          label: 'Parámetro anterior',
          keybindings: [
            MonacoKeybinding(ctrlCmd: true, shift: true, key: MonacoKey.keyJ),
          ],
        ),
        () async => jumpSnippetPlaceholder(ctrl, forward: false),
      ),
    ]);

    if (_disposed || !mounted) return;

    _scheduleCheck(proc.deTexto);

    // Cache cursor position for goto-definition fallback.
    _selectionSub = ctrl.onSelectionChanged.listen((range) {
      if (range != null) {
        _lastCursorLine = range.startLine;
        _lastCursorCol = range.startColumn;
      }
    });

    // Escucha eventos emitidos desde los parches DOM del WebView
    _contextMenuEventSub = ctrl.events.listen((event) {
      if (event is! MonacoUnknownEvent) return;
      if (event.name == 'fmClipboardCut') {
        unawaited(_cutSelectionToClipboard());
      } else if (event.name == 'fmClipboardCutDone') {
        final text = (event.data['text'] as String?) ?? '';
        if (text.isNotEmpty) {
          unawaited(Clipboard.setData(ClipboardData(text: text)));
          AppToast.info('Cortado al portapapeles');
        }
      } else if (event.name == 'fmSuggestVisibility') {
        final vis = (event.data['visible'] as bool?) ?? false;
        _isSuggestWidgetVisible = vis;
        if (!vis && _pendingMarkerUpdate != null) {
          final cb = _pendingMarkerUpdate;
          _pendingMarkerUpdate = null;
          cb?.call();
        }
      } else if (event.name == 'fmMenuOpening') {
        final data = event.data;
        final word = (data['word'] as String?) ?? '';
        final line = (data['line'] as num?)?.toInt() ?? 0;
        final col = (data['col'] as num?)?.toInt() ?? 0;
        final x = (data['x'] as num?)?.toDouble() ?? 0.0;
        final y = (data['y'] as num?)?.toDouble() ?? 0.0;
        _lastContextMenuWord = word;
        if (line > 0) {
          _lastCursorLine = line;
          _lastCursorCol = col;
        }
        if (mounted) {
          _showFlutterContextMenu(Offset(x, y), word);
        }
      }
    });

    // Captura la palabra bajo el cursor cuando se abre el menú contextual.
    // Necesario porque cuando el callback de la action se ejecuta,
    // _lastContextMenuWord ya tiene la palabra correcta del clic derecho.
    await ctrl.runJavaScript(
      'try {'
      '  window._fmContextWord = "";'
      '  window.editor.onContextMenu(function(e) {'
      '    try {'
      '      var pos = (e.target && e.target.position)'
      '        || window.editor.getPosition();'
      '      if (!pos) return;'
      '      var w = window.editor.getModel().getWordAtPosition(pos);'
      '      window._fmContextWord = w ? w.word : "";'
      '      window.FlutterMonaco.emit("fmContextMenu", {'
      '        word: window._fmContextWord,'
      '        line: pos.lineNumber,'
      '        col: pos.column'
      '      });'
      '    } catch(_) {}'
      '  });'
      '} catch(ex) {}',
    );

    if (mounted && _showOutline) {
      compute(_parseOutlineItems, _editorFullText).then((items) {
        if (mounted) setState(() => _outlineItems = items);
      });
    }
  }

  void _toggleOutline() {
    if (_showOutline) {
      setState(() => _showOutline = false);
      _savePrefs();
      return;
    }
    // Show panel immediately, populate asynchronously
    setState(() => _showOutline = true);
    _savePrefs();
    final cached = _editorFullText.isNotEmpty
        ? _editorFullText
        : widget.procedimiento.deTexto;
    compute(_parseOutlineItems, cached).then((items) {
      if (mounted) setState(() => _outlineItems = items);
    });
    // Refresh from live Monaco text in case there are unsaved edits
    _withCtrl((ctrl) => ctrl.document.getText()).then((text) {
      if (text == null || text.isEmpty || !mounted) return;
      compute(_parseOutlineItems, text).then((items) {
        if (mounted) setState(() => _outlineItems = items);
      });
    });
  }

  /// Selección activa en el editor Monaco con su rango de líneas y texto.
  Future<EditorSelection?> _selectionInfo() async {
    final raw = await _withCtrl<String?>(
      (ctrl) => ctrl.evaluateJavaScript<String>(
        r'(()=>{ try {'
        r' const s=window.editor.getSelection(); if(!s||s.isEmpty())return null;'
        r' const t=window.editor.getModel().getValueInRange(s);'
        r' if(!t)return null;'
        r' return JSON.stringify({startLine:s.startLineNumber,'
        r' endLine:s.endLineNumber, text:t});'
        r' } catch(e){ return null; } })()',
      ),
    );
    if (raw == null || raw.isEmpty) return null;
    try {
      return EditorSelection.fromJson(jsonDecode(raw) as Map<String, dynamic>?);
    } catch (_) {
      return null;
    }
  }

  void _onTabsScroll() {
    if (!_tabsScrollCtrl.hasClients) return;
    final pos = _tabsScrollCtrl.position;
    final canLeft = pos.pixels > 0;
    final canRight = pos.pixels < pos.maxScrollExtent;
    if (canLeft != _tabsCanScrollLeft || canRight != _tabsCanScrollRight) {
      setState(() {
        _tabsCanScrollLeft = canLeft;
        _tabsCanScrollRight = canRight;
      });
    }
  }

  // ── Multi-documento ────────────────────────────────────────────────────

  Future<void> _switchToProc(Procedimiento proc) async {
    final ctrl = _ctrl;
    if (ctrl == null) {
      // Editor aún no listo — actualizar la lista para que _onReady lo tome
      if (mounted) {
        setState(() {
          if (!_openProcs.any(
            (p) => p.cdProcedimiento == proc.cdProcedimiento,
          )) {
            _openProcs.add(proc);
          }
          _activeProcId = proc.cdProcedimiento;
        });
      }
      return;
    }

    if (!_docs.containsKey(proc.cdProcedimiento)) {
      final draft = await EditorDraftService.load(
        proc.cdProcedimiento,
        widget.ambiente,
      );
      final hasDraft = draft != null && draft != proc.deTexto;
      // `EditorDraftService.load` es async: el editor pudo destruirse mientras
      // tanto, así que se vuelve a resolver el controller por el guard.
      final doc = await _withCtrl(
        (c) => c.openDocument(
          text: hasDraft ? draft : proc.deTexto,
          language: _langFor(proc),
          uri: _uriFor(proc),
        ),
      );
      if (doc == null) return;
      _docs[proc.cdProcedimiento] = doc;
      if (mounted) {
        setState(() {
          if (!_openProcs.any(
            (p) => p.cdProcedimiento == proc.cdProcedimiento,
          )) {
            _openProcs.add(proc);
          }
          if (hasDraft) {
            _modifiedProcs.add(proc.cdProcedimiento);
            _draftVisible[proc.cdProcedimiento] = true;
          }
        });
        if (hasDraft) widget.onDirtyChanged?.call(true);
      }
    }

    final doc = _docs[proc.cdProcedimiento];
    if (doc == null) return;
    await _withCtrl((c) => c.activateDocument(doc));
    // Report active document text so currentEditorCode reflects the switched-to proc
    if (mounted) {
      final text = await _withCtrl((c) => c.document.getText());
      if (text != null) {
        setState(() {
          _editorFullText = text;
          _charCount = text.length;
        });
        widget.onCodeChanged?.call(text);
        if (_showOutline) {
          compute(_parseOutlineItems, text).then((items) {
            if (mounted) setState(() => _outlineItems = items);
          });
        }
      }
    }
    if (mounted) setState(() => _activeProcId = proc.cdProcedimiento);
    // inConfiguracion puede diferir del procedimiento anterior — actualizar completions
    _registerVariableCompletions();
    _scheduleCheck(proc.deTexto);
    _scheduleVariableHighlights(_editorFullText, immediate: true);
  }

  Future<void> _closeDoc(Procedimiento proc) async {
    if (_openProcs.length <= 1) return;
    final doc = _docs.remove(proc.cdProcedimiento);
    setState(
      () => _openProcs.removeWhere(
        (p) => p.cdProcedimiento == proc.cdProcedimiento,
      ),
    );
    if (_activeProcId == proc.cdProcedimiento && _openProcs.isNotEmpty) {
      await _switchToProc(_openProcs.last);
    }
    await doc?.close();
  }

  // ── Checkers de sintaxis / Completions / LSP → _editor_completions_system.dart

  // ── Guardar / Compilar → _editor_save_compile.dart ─────────────────────────

  // ── Go to Definition / InfoEvento / InfoDato / Diff → _editor_navigation.dart

  // ── LSP ────────────────────────────────────────────────────────────────

  Future<void> _tryConnectLsp(MonacoController ctrl) async {
    try {
      final server = await LspServerProcess.start('sql-language-server', [
        'up',
        '--method',
        'stdio',
      ]);
      await ctrl.connectLanguageServer(
        id: 'sql-lsp',
        transport: server.transport,
        initializationTimeout: const Duration(seconds: 15),
      );
    } catch (_) {
      // sql-language-server no instalado — saltar silenciosamente
    }
  }

  // ── Variables dinámicas ────────────────────────────────────────────────

  List<VariableDinamica> _filteredVariables() {
    final activeConfig = _openProcs
        .cast<Procedimiento?>()
        .firstWhere(
          (p) => p?.cdProcedimiento == _activeProcId,
          orElse: () => null,
        )
        ?.inConfiguracion;
    if (activeConfig == null) return [];
    return procedimientosProvider.variablesDinamicas
        .where((v) => v.inConfiguracion == activeConfig)
        .toList();
  }

  Future<void> _registerSchemaCompletions(MonacoController ctrl) async {
    await _disposeRegQuietly(_schemaReg);
    _schemaReg = null;

    // Usa getMetadata() — no dispara refresco, solo lee el caché disponible
    SchemaService.instance
        .getMetadata()
        .then((schema) async {
          if (!mounted || _disposed) return;

          // Rebuild once; reused every frame by _EditorOutlinePanel in build()
          _cachedSchemaObjTypes = schema.objects.fold(
            <String, String>{},
            (map, o) => map!..[o.name.toUpperCase()] = o.type,
          );

          _schemaReg = await _withCtrl(
            (c) => c.registerCompletions(
              id: 'oracle-schema',
              languages: [MonacoLanguage.sql, MonacoLanguage('plsql')],
              triggerCharacters: ['.', ' '],
              provider: (request) async {
                final line = request.lineText ?? '';
                final trigger = request.triggerCharacter;
                // Texto completo hasta la línea del cursor para detectar FROM en cualquier línea
                final fullText = _editorFullText;

                // ── Caso 1: "PKG.", "TYPE.", "ALIAS." o "TABLA." ─────────────────
                final dotMatch = _reDotMember.firstMatch(line);
                if (dotMatch != null) {
                  final ref = dotMatch.group(1)!.toUpperCase();
                  final member = dotMatch.group(2)!.toUpperCase();
                  final refType = _cachedSchemaObjTypes?[ref];

                  // 1.a) Package → sus procedimientos y funciones
                  if (refType == 'PACKAGE') {
                    return CompletionList(
                      suggestions: await _packageMemberCompletions(ref, member),
                    );
                  }

                  // 1.b) Type objeto → sus atributos
                  if (refType == 'TYPE') {
                    return CompletionList(
                      suggestions: await _typeMemberCompletions(ref, member),
                    );
                  }

                  // 1.c) Tabla, vista o alias → columnas
                  if (trigger == '.' ||
                      line.endsWith('.') ||
                      member.isNotEmpty) {
                    // Resolver alias en el texto completo del documento
                    final fromMap = _extractFromTables(fullText);
                    final realTable = fromMap[ref] ?? ref;

                    final cols = await SchemaService.instance.getColumns(
                      realTable,
                    );
                    return CompletionList(
                      suggestions: cols
                          .where(
                            (c) => member.isEmpty || c.name.startsWith(member),
                          )
                          .map(
                            (c) => CompletionItem(
                              label: c.name,
                              kind: CompletionItemKind.field,
                              detail: '${c.dataType} · $realTable',
                              insertText: c.name,
                              sortText: '0${c.name}',
                            ),
                          )
                          .toList(),
                    );
                  }
                }

                // ── Caso 1.d: dentro de "MI_PROC(" → parámetros con notación
                // nombrada, incluidos los miembros de un package.
                final callMatch = _reCallOpen.firstMatch(line);
                if (callMatch != null) {
                  final params = await _parameterCompletions(
                    owner: callMatch.group(1)!,
                    member: callMatch.group(2),
                    written: callMatch.group(3) ?? '',
                    prefix: _wordBefore(line),
                  );
                  if (params.isNotEmpty) {
                    return CompletionList(suggestions: params);
                  }
                }

                // ── Caso 2: palabra suelta → prioriza columnas del FROM ───────────
                final word = _wordBefore(line);
                final upper = word.toUpperCase();

                final suggestions = <CompletionItem>[];

                // Extraer tablas del FROM en el texto completo; se acotan
                // las columnas para no desplazar tablas/vistas/objetos si hay muchas.
                final colSuggestions = <CompletionItem>[];
                final fromMap = _extractFromTables(fullText);
                for (final realTable in fromMap.values.toSet()) {
                  // Cargar columnas bajo demanda si no están en caché
                  final cols = schema.cachedColumns.containsKey(realTable)
                      ? schema.cachedColumns[realTable]!
                      : await SchemaService.instance.getColumns(realTable);

                  colSuggestions.addAll(
                    cols
                        .where((c) => upper.isEmpty || c.name.startsWith(upper))
                        .map(
                          (c) => CompletionItem(
                            label: c.name,
                            kind: CompletionItemKind.field,
                            detail: '${c.dataType} · $realTable',
                            sortText: '1${c.name}',
                          ),
                        ),
                  );
                }
                suggestions.addAll(colSuggestions.take(25));

                // Tablas (acotadas para no desplazar vistas/objetos si hay muchas)
                suggestions.addAll(
                  schema.tables
                      .where((t) => upper.isEmpty || t.startsWith(upper))
                      .take(15)
                      .map(
                        (t) => CompletionItem(
                          label: t,
                          kind: CompletionItemKind.classType,
                          detail: 'TABLE',
                          sortText: '2$t',
                        ),
                      ),
                );

                // Vistas
                suggestions.addAll(
                  schema.views
                      .where((v) => upper.isEmpty || v.startsWith(upper))
                      .take(10)
                      .map(
                        (v) => CompletionItem(
                          label: v,
                          kind: CompletionItemKind.interfaceType,
                          detail: 'VIEW',
                          sortText: '3$v',
                        ),
                      ),
                );

                // Objetos (procs, funcs, packages)
                final objMatches = schema.objects
                    .where((o) => upper.isEmpty || o.name.startsWith(upper))
                    .take(20)
                    .toList();

                // Precarga (cacheada) de la firma para armar el snippet de llamada:
                // argumentos de procs/funcs y atributos del constructor de types.
                if (upper.length >= 2) {
                  final pending = objMatches
                      .where(
                        (o) =>
                            o.type == 'PROCEDURE' ||
                            o.type == 'FUNCTION' ||
                            o.type == 'TYPE',
                      )
                      .take(10);
                  await Future.wait([
                    for (final o in pending)
                      if (o.type == 'TYPE')
                        SchemaService.instance.getTypeAttributes(
                          o.name,
                          ambiente: widget.ambiente,
                        )
                      else
                        SchemaService.instance.getObjectArguments(
                          o.name,
                          ambiente: widget.ambiente,
                        ),
                  ]);
                }

                suggestions.addAll(
                  objMatches.take(15).map((o) {
                    final call = _callInsertText(o.name, o.type);
                    return CompletionItem(
                      label: o.name,
                      kind: _objectKind(o.type),
                      detail: _callDetail(o.name, o.type),
                      documentation: _callDocumentation(o.name, o.type),
                      insertText: call.text,
                      insertTextRules: call.isSnippet
                          ? {InsertTextRule.insertAsSnippet}
                          : null,
                      sortText: '4${o.name}',
                    );
                  }),
                );

                return CompletionList(suggestions: suggestions);
              },
            ),
          );
        })
        .catchError((_) {}); // schema no crítico
  }

  /// Extrae { ALIAS_UPPER → TABLA_REAL_UPPER } del texto completo del documento.
  /// Soporta esquema.tabla, identificadores con comillas y FROM/JOIN/DML.
  Map<String, String> _extractFromTables(String sql) {
    final hash = sql.hashCode ^ sql.length;
    if (hash == _fromExtractHash) return _fromExtractResult;
    final result = extractSqlTables(sql);
    _fromExtractHash = hash;
    _fromExtractResult = result;
    return result;
  }

  /// Devuelve la palabra que está escribiendo el usuario al final de la línea.
  String _wordBefore(String line) {
    final match = _reWordEnd.firstMatch(line);
    return match?.group(1) ?? '';
  }

  Future<void> _undo() async {
    await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<void>(
        '(()=>{'
        '  try {'
        '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
        '    if (aux) {'
        '      document.execCommand("undo");'
        '      return;'
        '    }'
        '    if (window.editor) {'
        '      window.editor.trigger("keyboard", "undo");'
        '    }'
        '  } catch(e) {}'
        '})()',
      ),
    );
  }

  Future<void> _redo() async {
    await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<void>(
        '(()=>{'
        '  try {'
        '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
        '    if (aux) {'
        '      document.execCommand("redo");'
        '      return;'
        '    }'
        '    if (window.editor) {'
        '      window.editor.trigger("keyboard", "redo");'
        '    }'
        '  } catch(e) {}'
        '})()',
      ),
    );
  }

  Future<void> _copySelectionToClipboard() async {
    final selected = await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<String>(
        r'(()=>{'
        r'  try {'
        r'    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
        r'    if (aux) {'
        r'      var s = aux.selectionStart, end = aux.selectionEnd;'
        r'      if (s != null && end != null && s !== end) return aux.value.substring(s, end);'
        r'    }'
        r'    const ed = window.editor;'
        r'    if (!ed) return "";'
        r'    const m = ed.getModel();'
        r'    if (!m) return "";'
        r'    let sels = ed.getSelections();'
        r'    if (!sels || sels.length === 0) {'
        r'      const s = ed.getSelection();'
        r'      sels = s ? [s] : [];'
        r'    }'
        r'    const nonEmpty = sels.filter(function(s){ return s && !s.isEmpty(); });'
        r'    if (nonEmpty.length === 0) return "";'
        r'    return nonEmpty.map(function(s){ return m.getValueInRange(s); }).join("\n");'
        r'  } catch(e) { return ""; }'
        r'})()',
      ),
    );

    if (selected == null || selected.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: selected));
    AppToast.info('Copiado al portapapeles');
  }

  Future<void> _cutSelectionToClipboard() async {
    final selected = await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<String>(
        r'(()=>{'
        r'  try {'
        r'    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
        r'    if (aux) {'
        r'      var start = aux.selectionStart != null ? aux.selectionStart : aux.value.length;'
        r'      var end = aux.selectionEnd != null ? aux.selectionEnd : aux.value.length;'
        r'      if (start === end) return "";'
        r'      var val = aux.value || "";'
        r'      var cutText = val.substring(start, end);'
        r'      aux.value = val.substring(0, start) + val.substring(end);'
        r'      aux.selectionStart = aux.selectionEnd = start;'
        r'      aux.focus();'
        r'      aux.dispatchEvent(new Event("input", { bubbles: true }));'
        r'      return cutText;'
        r'    }'
        r'    const ed = window.editor;'
        r'    if (!ed) return "";'
        r'    const model = ed.getModel();'
        r'    if (!model) return "";'
        r'    let sels = ed.getSelections();'
        r'    if (!sels || sels.length === 0) {'
        r'      const s = ed.getSelection();'
        r'      sels = s ? [s] : [];'
        r'    }'
        r'    const nonEmpty = sels.filter(function(s){ return s && !s.isEmpty(); });'
        r'    if (nonEmpty.length === 0) return "";'
        r'    const cutText = nonEmpty.map(function(s){ return model.getValueInRange(s); }).join("\n");'
        r'    ed.focus();'
        r'    ed.pushUndoStop();'
        r'    ed.executeEdits("flutter-cut", nonEmpty.map(function(s){'
        r'      return { range: s, text: "", forceMoveMarkers: true };'
        r'    }));'
        r'    ed.pushUndoStop();'
        r'    return cutText;'
        r'  } catch(e) { return ""; }'
        r'})()',
      ),
    );

    if (selected == null || selected.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: selected));
    AppToast.info('Cortado al portapapeles');
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData('text/plain');
    final text = data?.text;
    if (text == null || text.isEmpty) return;

    // Si el texto pegado contiene sintaxis de snippet (${1:nombre}, $0),
    // se procesa a través del snippetController y del navegador interactivo
    // con soporte de navegación con Tab / Shift+Tab.
    final result = await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<String>(buildMonacoPasteJs(text)),
    );

    if (result == 'ok') return;

    // Fallback (puente JS caído): inserta en la posición del cursor.
    await _withCtrl((ctrl) async {
      final pos = await ctrl.getCursorPosition();
      if (pos == null) return;
      await ctrl.document.insert(pos, text);
    });
  }

  void _showFlutterContextMenu(Offset localPos, String word) {
    final RenderBox? box =
        _editorAreaKey.currentContext?.findRenderObject() as RenderBox?;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;

    final globalPos = box.localToGlobal(localPos);
    final position = RelativeRect.fromRect(
      Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
      Offset.zero & overlay.size,
    );

    final wordLabel = word.isNotEmpty
        ? (word.length > 20 ? '${word.substring(0, 20)}…' : word)
        : '';

    final isJs = _isActiveJs;

    showMenu<_CtxMenuAction>(
      context: context,
      position: position,
      elevation: 6,
      items: [
        PopupMenuItem(
          value: _CtxMenuAction.gotoDef,
          enabled: word.isNotEmpty,
          child: Row(
            children: [
              const Icon(Icons.call_made, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  word.isNotEmpty ? 'Ir a "$wordLabel"' : 'Ir a definición',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Text(
                'F12',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        if (!isJs) ...[
          PopupMenuItem(
            value: _CtxMenuAction.infoEvento,
            enabled: word.isNotEmpty,
            child: Row(
              children: [
                const Icon(Icons.event_note, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    word.isNotEmpty
                        ? 'Info evento "$wordLabel"'
                        : 'Información del evento',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Text(
                  'Alt+I',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
          PopupMenuItem(
            value: _CtxMenuAction.infoDato,
            enabled: word.isNotEmpty,
            child: Row(
              children: [
                const Icon(Icons.info_outline, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    word.isNotEmpty
                        ? 'Info dato "$wordLabel"'
                        : 'Información del dato',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Text(
                  'Alt+D',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
          PopupMenuItem(
            value: _CtxMenuAction.ejecutar,
            child: const Row(
              children: [
                Icon(Icons.play_arrow_rounded, size: 16),
                SizedBox(width: 8),
                Expanded(child: Text('Ejecutar procedimiento…')),
                Text(
                  'Alt+R',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
          PopupMenuItem(
            value: _CtxMenuAction.ejecutarLlamada,
            child: const Row(
              children: [
                Icon(Icons.play_circle_outline_rounded, size: 16),
                SizedBox(width: 8),
                Expanded(child: Text('Ejecutar objeto PL/SQL…')),
                Text(
                  'Ctrl+Shift+E',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
        ],
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _CtxMenuAction.undo,
          child: Row(
            children: [
              Icon(Icons.undo_rounded, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Deshacer')),
              Text(
                'Ctrl+Z',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _CtxMenuAction.redo,
          child: Row(
            children: [
              Icon(Icons.redo_rounded, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Rehacer')),
              Text(
                'Ctrl+Y',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _CtxMenuAction.cut,
          child: Row(
            children: [
              Icon(Icons.cut, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Cortar')),
              Text(
                'Ctrl+X',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _CtxMenuAction.copy,
          child: Row(
            children: [
              Icon(Icons.copy, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Copiar')),
              Text(
                'Ctrl+C',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        const PopupMenuItem(
          value: _CtxMenuAction.paste,
          child: Row(
            children: [
              Icon(Icons.paste, size: 16),
              SizedBox(width: 8),
              Expanded(child: Text('Pegar')),
              Text(
                'Ctrl+V',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
      ],
    ).then((action) async {
      if (action == null || !mounted) {
        unawaited(
          _withCtrl(
            (ctrl) => ctrl.runJavaScript('window.__fmContextMenuAux = null;'),
          ),
        );
        return;
      }
      switch (action) {
        case _CtxMenuAction.gotoDef:
          unawaited(_goToDefinitionAtCursor());
          break;
        case _CtxMenuAction.infoEvento:
          unawaited(_showInfoEventoAtCursor());
          break;
        case _CtxMenuAction.infoDato:
          unawaited(_showInfoDatoAtCursor());
          break;
        case _CtxMenuAction.ejecutar:
          unawaited(_ejecutarProcedimiento());
          break;
        case _CtxMenuAction.ejecutarLlamada:
          unawaited(_ejecutarLlamadaPlsql());
          break;
        case _CtxMenuAction.undo:
          unawaited(_undo());
          break;
        case _CtxMenuAction.redo:
          unawaited(_redo());
          break;
        case _CtxMenuAction.cut:
          await _cutSelectionToClipboard();
          break;
        case _CtxMenuAction.copy:
          await _copySelectionToClipboard();
          break;
        case _CtxMenuAction.paste:
          await _pasteFromClipboard();
          break;
      }
      unawaited(
        _withCtrl(
          (ctrl) => ctrl.runJavaScript('window.__fmContextMenuAux = null;'),
        ),
      );
    });
  }

  void _onEditorThemeChanged() {
    final meta = editorThemeStore.currentMeta;
    unawaited(
      _withCtrl((ctrl) async {
        await ctrl.setTheme(editorThemeStore.monacoTheme);
        await applyPlSqlVariableThemeCss(ctrl, meta);
      }),
    );
    if (_ctrl2 != null) {
      unawaited(
        EditorThemeStore.defineAllThemes(_ctrl2!)
            .then((_) => _ctrl2!.setTheme(editorThemeStore.monacoTheme))
            .then((_) => applyPlSqlVariableThemeCss(_ctrl2!, meta))
            .catchError((_) {}),
      );
    }
  }

  void _onEditorCursorChanged() {
    _applyEditorOptions();
  }

  Future<void> _registerVariableCompletions() async {
    await _disposeRegQuietly(_variablesReg);
    _variablesReg = null;
    final vars = _filteredVariables();
    if (vars.isEmpty) return;
    final items = [
      for (final v in vars)
        CompletionItem(
          label: ':${v.cdVariable}',
          kind: CompletionItemKind.variable,
          detail: v.deVariable,
          documentation: v.deVariable,
          insertText: ':${v.cdVariable}',
        ),
    ];
    _variablesReg = await _withCtrl(
      (ctrl) => ctrl.registerStaticCompletions(
        id: 'plsql-variables',
        languages: [MonacoLanguage.sql, MonacoLanguage('plsql')],
        triggerCharacters: [':', ' ', '.', '('],
        items: items,
      ),
    );
  }

  Future<void> _registerSnippetCompletions() async {
    await _disposeRegQuietly(_snippetsReg);
    _snippetsReg = null;
    final allSnippets = await SnippetService.instance.loadAll();
    final snippets = allSnippets
        .where((s) => s.language.toLowerCase().trim() != 'yaml')
        .toList();
    if (snippets.isEmpty) return;
    _snippetsReg = await _withCtrl(
      (ctrl) => ctrl.registerStaticCompletions(
        id: 'user-snippets',
        languages: [
          MonacoLanguage.sql,
          MonacoLanguage('plsql'),
          MonacoLanguage.javascript,
        ],
        triggerCharacters: [' '],
        items: [
          for (final s in snippets)
            CompletionItem(
              label: s.prefix,
              kind: CompletionItemKind.snippet,
              detail: s.name,
              documentation: s.description.isNotEmpty ? s.description : null,
              insertText: s.body,
              insertTextRules: {InsertTextRule.insertAsSnippet},
              // Sort above built-in keywords so user snippets appear first
              sortText: '0${s.prefix}',
            ),
        ],
      ),
    );
  }

  Future<void> _registerDeclareVarCompletions() async {
    if (_ctrl == null || _disposed || _isActiveJs) return;
    // Don't re-register completions while the autocomplete popup is open to avoid dismissing it
    if (_isSuggestWidgetVisible) {
      _scheduleDeclareVarCompletions();
      return;
    }
    final code = _editorFullText.isNotEmpty
        ? _editorFullText
        : widget.procedimiento.deTexto;
    // Reuse the outline parser — already handles all DECLARE formats correctly
    final outlineItems = await compute(_parseOutlineItems, code);
    final seen = <String>{};
    final items = <CompletionItem>[];
    for (final item in outlineItems) {
      if (item.type != _OutlineItemType.variable &&
          item.type != _OutlineItemType.cursor) {
        continue;
      }
      if (!seen.add(item.name.toUpperCase())) continue;
      items.add(
        CompletionItem(
          label: item.name,
          kind: CompletionItemKind.variable,
          detail: item.dataType,
          insertText: item.name,
          sortText: '0${item.name}',
        ),
      );
    }
    final newSignature = seen.toList()..sort();
    final signatureStr = newSignature.join(',');
    // If outline variables didn't change, avoid disposing and re-registering
    if (_declareVarsReg != null && signatureStr == _lastDeclareVarsSignature) {
      return;
    }
    _lastDeclareVarsSignature = signatureStr;
    await _disposeRegQuietly(_declareVarsReg);
    _declareVarsReg = null;
    if (items.isEmpty) return;
    _declareVarsReg = await _withCtrl(
      (ctrl) => ctrl.registerStaticCompletions(
        id: 'plsql-declare-vars',
        languages: [MonacoLanguage.sql, MonacoLanguage('plsql')],
        triggerCharacters: [':', ' ', '.', '('],
        items: items,
      ),
    );
  }

  void _openSnippetsManager() {
    showSnippetsBrowser(context).then((_) {
      if (mounted) _registerSnippetCompletions();
    });
  }

  void _openPlantillasManager() {
    showPlantillasBrowser(context);
  }

  Future<void> _openLocalFile() async {
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Abrir archivo',
      type: FileType.custom,
      allowedExtensions: const ['sql', 'txt', 'yaml', 'yml'],
    );
    final path = result?.files.single.path;
    if (path == null) return;
    try {
      final content = await File(path).readAsString();
      widget.onOpenLocalFile?.call(path, content);
    } on IOException {
      if (mounted) AppToast.warning('No se pudo leer el archivo seleccionado');
    }
  }

  // ── Guardar ────────────────────────────────────────────────────────────

  Future<void> _saveAsLocalFile() async {
    if (widget.onSaveAsLocal != null) {
      widget.onSaveAsLocal!();
      return;
    }
    final code = await _withCtrl((ctrl) => ctrl.document.getText());
    if (code == null || !mounted) return;
    final procName = _activeProcId ?? widget.procedimiento.cdProcedimiento;
    final savedPath = await LocalFileService.saveFile(
      content: code,
      currentPath: widget.currentFilePath,
      saveAs: true,
      defaultFileName: '${procName}_${widget.ambiente}.sql',
      dialogTitle: 'Guardar procedimiento como…',
      allowedExtensions: const ['sql', 'pls', 'txt'],
    );
    if (savedPath != null && mounted) {
      widget.onFilePathChanged?.call(savedPath);
    }
  }

  Future<void> _saveCurrentDocument() async {
    final onSave = widget.onSave;
    if (onSave == null || _saveStatus == _SaveStatus.saving) return;
    final code = await _withCtrl((ctrl) => ctrl.document.getText());
    if (code == null || !mounted) return;
    setState(() => _saveStatus = _SaveStatus.saving);
    _saveTimer?.cancel();
    try {
      await onSave(code);
      if (!mounted) return;
      // Update deTexto in the open procs list so diff shows correct baseline
      final id = _activeProcId;
      if (id != null) {
        final idx = _openProcs.indexWhere((p) => p.cdProcedimiento == id);
        if (idx != -1) {
          setState(
            () => _openProcs[idx] = _openProcs[idx].copyWith(deTexto: code),
          );
        }
        setState(() {
          _modifiedProcs.remove(id);
          _draftVisible.remove(id);
        });
        _draftDebounce?.cancel();
        unawaited(EditorDraftService.clear(id, widget.ambiente));
      }
      widget.onDirtyChanged?.call(false);
      // Apply Oracle compile errors returned by the server as Monaco markers
      final rawCompileErrors = procedimientosProvider.lastCompileErrors;
      final procId = _activeProcId ?? '';
      if (rawCompileErrors.isNotEmpty) {
        final compileIssues = parseOracleCompileErrors(rawCompileErrors);
        setState(() {
          _compileErrorsPerProc[procId] = compileIssues;
          _errorCounts[procId] =
              (compileIssues + (_backendIssuesPerProc[procId] ?? []))
                  .where((e) => e.severity == MarkerSeverity.error)
                  .length;
        });
        final ctrl = _ctrl;
        if (ctrl != null) {
          await ctrl.document.setMarkers([
            for (final e in [
              ...compileIssues,
              ...(_backendIssuesPerProc[procId] ?? []),
            ])
              MarkerData(
                range: Range(
                  startLine: e.line,
                  startColumn: e.col,
                  endLine: e.line,
                  endColumn: e.endCol,
                ),
                message: e.message,
                severity: e.severity,
                source: e.source,
              ),
          ], owner: 'plsql-checker');
        }
        AppToast.warning(
          '${compileIssues.length} error${compileIssues.length == 1 ? '' : 'es'} de compilación Oracle',
        );
        if (mounted) setState(() => _showProblemsPanel = true);
      } else if (mounted && _compileErrorsPerProc.containsKey(procId)) {
        // Clear previous compile errors on a now-clean save
        setState(() => _compileErrorsPerProc.remove(procId));
        final ctrl = _ctrl;
        if (ctrl != null) {
          await ctrl.document.setMarkers([
            for (final e in [...(_backendIssuesPerProc[procId] ?? [])])
              MarkerData(
                range: Range(
                  startLine: e.line,
                  startColumn: e.col,
                  endLine: e.line,
                  endColumn: e.endCol,
                ),
                message: e.message,
                severity: e.severity,
                source: e.source,
              ),
          ], owner: 'plsql-checker');
        }
      }
      setState(() => _saveStatus = _SaveStatus.saved);
      _saveTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _saveStatus = _SaveStatus.idle);
      });
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      debugPrint('[CodeEditorPanel] Error al guardar: $msg');
      if (!mounted) return;
      // Intentar parsear como errores Oracle estructurados; si no, crear uno genérico
      final procId = _activeProcId ?? '';
      final parsed = parseOracleCompileErrors(msg);
      final serverErrors = parsed.isNotEmpty
          ? parsed
          : [
              PlSqlIssue(
                line: 1,
                col: 1,
                endCol: 2,
                message: msg,
                source: 'Oracle',
              ),
            ];
      setState(() {
        _saveStatus = _SaveStatus.error;
        _lastSaveError = msg;
        _compileErrorsPerProc[procId] = serverErrors;
        _errorCounts[procId] =
            (serverErrors + (_backendIssuesPerProc[procId] ?? []))
                .where((e) => e.severity == MarkerSeverity.error)
                .length;
        _showProblemsPanel = true;
      });
      // Aplicar squiggles y decoraciones en Monaco para ver los errores en el código
      await _withCtrl(
        (ctrl) => ctrl.document.setMarkers([
          for (final e in [
            ...serverErrors,
            ...(_backendIssuesPerProc[procId] ?? []),
          ])
            MarkerData(
              range: Range(
                startLine: e.line,
                startColumn: e.col,
                endLine: e.line,
                endColumn: e.endCol,
              ),
              message: e.message,
              severity: e.severity,
              source: e.source,
            ),
        ], owner: 'plsql-checker'),
      );
      await _withErrorDecos(
        (decos) => decos.set([
          for (final e in serverErrors)
            DecorationOptions.line(
              range: Range.lines(e.line, e.line),
              className: 'plsql-error-line',
              additionalOptions: {
                'overviewRuler': {'color': '#FF4444', 'position': 4},
                'minimap': {'color': '#FF4444', 'position': 1},
              },
            ),
        ]),
      );
      _saveTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _saveStatus = _SaveStatus.idle);
      });
    }
  }

  // ── Compilar (usa el ANTLR4/Oracle del servidor) ─────────────────────

  Future<void> _compileCurrentDocument() async {
    final onCompile = widget.onCompile;
    if (onCompile == null || _compileStatus == _CompileStatus.compiling) return;
    final code = await _withCtrl((ctrl) => ctrl.document.getText());
    if (code == null || !mounted) return;
    setState(() => _compileStatus = _CompileStatus.compiling);
    try {
      await onCompile(code);
      if (!mounted) return;
      final rawCompileErrors = procedimientosProvider.lastCompileErrors;
      final procId = _activeProcId ?? '';
      if (rawCompileErrors.isNotEmpty) {
        final compileIssues = parseOracleCompileErrors(rawCompileErrors);
        setState(() {
          _compileErrorsPerProc[procId] = compileIssues;
          _errorCounts[procId] = ([
            ...compileIssues,
            ...(_backendIssuesPerProc[procId] ?? []),
          ]).where((e) => e.severity == MarkerSeverity.error).length;
          _compileStatus = _CompileStatus.error;
          _showProblemsPanel = true;
        });
        await _withCtrl(
          (ctrl) => ctrl.document.setMarkers([
            for (final e in [
              ...compileIssues,
              ...(_backendIssuesPerProc[procId] ?? []),
            ])
              MarkerData(
                range: Range(
                  startLine: e.line,
                  startColumn: e.col,
                  endLine: e.line,
                  endColumn: e.endCol,
                ),
                message: e.message,
                severity: e.severity,
                source: e.source,
              ),
          ], owner: 'plsql-checker'),
        );
        await _withErrorDecos(
          (decos) => decos.set([
            for (final e in compileIssues)
              DecorationOptions.line(
                range: Range.lines(e.line, e.line),
                className: 'plsql-error-line',
                additionalOptions: {
                  'overviewRuler': {'color': '#FF4444', 'position': 4},
                  'minimap': {'color': '#FF4444', 'position': 1},
                },
              ),
          ]),
        );
      } else {
        if (_compileErrorsPerProc.containsKey(procId)) {
          setState(() => _compileErrorsPerProc.remove(procId));
        }
        setState(() => _compileStatus = _CompileStatus.ok);
      }
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      debugPrint('[CodeEditorPanel] Error al compilar: $msg');
      if (!mounted) return;
      final procId = _activeProcId ?? '';
      final parsed = parseOracleCompileErrors(msg);
      final errors = parsed.isNotEmpty
          ? parsed
          : [
              PlSqlIssue(
                line: 1,
                col: 1,
                endCol: 2,
                message: msg,
                source: 'Oracle',
              ),
            ];
      setState(() {
        _compileStatus = _CompileStatus.error;
        _compileErrorsPerProc[procId] = errors;
        _errorCounts[procId] = errors
            .where((e) => e.severity == MarkerSeverity.error)
            .length;
        _showProblemsPanel = true;
      });
    }
    Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _compileStatus = _CompileStatus.idle);
    });
  }

  // ── Go to Definition / InfoEvento / InfoDato / Diff → _editor_navigation.dart

  // ── Helpers ────────────────────────────────────────────────────────────

  MonacoLanguage _langFor(Procedimiento proc) => proc.inConfiguracion == 'J'
      ? MonacoLanguage.javascript
      : MonacoLanguage.sql;

  Uri _uriFor(Procedimiento proc) {
    final ext = proc.inConfiguracion == 'J' ? 'js' : 'sql';
    return Uri.parse('file:///procs/${proc.cdProcedimiento}.$ext');
  }

  void _onContentChanged(String code) {
    if (_suppressContentChanged) return;
    _editorFullText =
        code; // mantener texto completo para el completion por FROM
    if (_charCount != code.length) {
      setState(() => _charCount = code.length);
    }
    widget.onCodeChanged?.call(code);
    final id = _activeProcId;
    if (id != null &&
        code == widget.procedimiento.deTexto &&
        !_modifiedProcs.contains(id)) {
      // Ignora el eco tardío del contentDebounce de Monaco tras un setText
      // programático (ej. recarga al cambiar de ambiente).
      return;
    }
    if (id != null && !_modifiedProcs.contains(id)) {
      setState(() => _modifiedProcs.add(id));
      widget.onDirtyChanged?.call(true);
    }
    _scheduleCheck(code);
    _scheduleDeclareVarCompletions();
    _scheduleVariableHighlights(code);
    _scheduleDraftSave(id, code);
    if (_showOutline) {
      compute(_parseOutlineItems, code).then((items) {
        if (mounted) setState(() => _outlineItems = items);
      });
    }
  }

  Map<String, String> _dynamicVarDescriptions() {
    final map = <String, String>{};
    for (final v in _filteredVariables()) {
      final key = v.cdVariable.trim().toUpperCase();
      final desc = v.deVariable.trim();
      if (key.isNotEmpty && desc.isNotEmpty) {
        map[key] = desc;
      }
    }
    return map;
  }

  String _activeModelUri() {
    final proc = _openProcs.firstWhere(
      (p) => p.cdProcedimiento == _activeProcId,
      orElse: () => widget.procedimiento,
    );
    return _uriFor(proc).toString();
  }

  void _scheduleVariableHighlights(String code, {bool immediate = false}) {
    _varHighlightDebounce?.cancel();
    void run() {
      if (_disposed || !mounted) return;
      final uri = _activeModelUri();
      if (_isActiveJs) {
        unawaited(
          _withCtrl(
            (ctrl) => clearPlSqlVariableHighlights(ctrl, modelUri: uri),
          ),
        );
        if (_ctrl2 != null) {
          unawaited(clearPlSqlVariableHighlights(_ctrl2!).catchError((_) {}));
        }
        return;
      }
      final descriptions = _dynamicVarDescriptions();
      unawaited(
        _withCtrl(
          (ctrl) => applyPlSqlVariableHighlights(
            ctrl,
            code,
            modelUri: uri,
            dynamicVarDescriptions: descriptions,
          ),
        ),
      );
      if (_ctrl2 != null) {
        unawaited(
          applyPlSqlVariableHighlights(
            _ctrl2!,
            code,
            dynamicVarDescriptions: descriptions,
          ).catchError((_) {}),
        );
      }
    }

    if (immediate) {
      run();
    } else {
      _varHighlightDebounce = Timer(const Duration(milliseconds: 350), run);
    }
  }

  void _scheduleDeclareVarCompletions() {
    _declareDebounce?.cancel();
    _declareDebounce = Timer(
      const Duration(milliseconds: 1500),
      () => unawaited(_registerDeclareVarCompletions()),
    );
  }

  void _scheduleDraftSave(String? id, String code) {
    if (id == null) return;
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 1500), () {
      EditorDraftService.save(id, widget.ambiente, code);
    });
  }

  Future<void> _discardDraft(String procId) async {
    final proc = _openProcs.firstWhere(
      (p) => p.cdProcedimiento == procId,
      orElse: () => widget.procedimiento,
    );
    final doc = _docs[procId];
    if (doc != null) {
      _suppressContentChanged = true;
      try {
        await _withCtrl((_) => doc.setText(proc.deTexto));
      } finally {
        if (procId == _activeProcId) {
          _scheduleVariableHighlights(proc.deTexto, immediate: true);
        }
        _suppressContentChanged = false;
      }
    }
    _draftDebounce?.cancel();
    await EditorDraftService.clear(procId, widget.ambiente);
    if (!mounted) return;
    setState(() {
      _draftVisible.remove(procId);
      _modifiedProcs.remove(procId);
      _editorFullText = proc.deTexto;
      _charCount = proc.deTexto.length;
    });
    widget.onDirtyChanged?.call(false);
    widget.onCodeChanged?.call(proc.deTexto);
  }

  // ── Opciones & Preferencias → _editor_options_prefs.dart ─────────────

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.expand();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Stack(
      children: [
        Column(
          children: [
            // Sub-tabs de documentos (solo visible con >1 proc abierto)
            if (_openProcs.length > 1) _buildDocTabs(isDark),

            // Toolbar compacta (Diff, Format)
            _buildToolbar(isDark),

            // Banner de solo lectura
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              transitionBuilder: (child, animation) => SizeTransition(
                sizeFactor: animation,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: _readOnly
                  ? Container(
                      key: const ValueKey('readonly'),
                      width: double.infinity,
                      color: Colors.amber.withValues(alpha: 0.12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 13,
                            color: Colors.amber[700],
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Editor en modo solo lectura — los cambios no se aplicarán',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.amber[700],
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('noreadonly')),
            ),

            // Draft restore banner
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              transitionBuilder: (child, animation) => SizeTransition(
                sizeFactor: animation,
                alignment: Alignment.topCenter,
                child: FadeTransition(opacity: animation, child: child),
              ),
              child: _draftVisible[_activeProcId] == true
                  ? Container(
                      key: const ValueKey('draft'),
                      width: double.infinity,
                      color: const Color(0xFF0078D4).withValues(alpha: 0.10),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.restore_rounded,
                            size: 13,
                            color: Color(0xFF0078D4),
                          ),
                          const SizedBox(width: 6),
                          const Expanded(
                            child: Text(
                              'Borrador sin guardar restaurado',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFF0078D4),
                              ),
                            ),
                          ),
                          InkWell(
                            onTap: () => _discardDraft(_activeProcId!),
                            child: const Text(
                              'Descartar',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFF0078D4),
                                fontWeight: FontWeight.w600,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('nodraft')),
            ),

            // Editor Monaco + overlay de schema
            Expanded(
              child: GuidedShowcase(
                showcaseKey: _tourEditorCanvasKey,
                step: TourCatalog.editorCanvas,
                targetPadding: EdgeInsets.zero,
                child: IgnorePointer(
                  ignoring: TourService.instance.isTourActive,
                  child: RepaintBoundary(
                    key: _editorAreaKey,
                    child: LayoutBuilder(
                      builder: (context, constraints) => Stack(
                        children: [
                          Row(
                            children: [
                              // Monaco editor — takes all remaining width
                              Expanded(
                                child: EditorSplitContainer(
                                  splitMode: _splitMode,
                                  ratio: _splitRatio,
                                  onRatioChanged: (r) {
                                    setState(() => _splitRatio = r);
                                    _savePrefs();
                                  },
                                  onCloseSecondary: () {
                                    setState(() {
                                      _splitMode = EditorSplitMode.none;
                                      _ctrl2 = null;
                                    });
                                    _savePrefs();
                                  },
                                  primaryChild: MonacoEditor(
                                    initialText: widget.procedimiento.deTexto,
                                    options: EditorOptions(
                                      language: _langFor(widget.procedimiento),
                                      theme: editorThemeStore.monacoTheme,
                                      fontSize: _fontSize,
                                      cursorStyle:
                                          editorCursorStore.cursorStyle,
                                      minimap: MonacoMinimapOptions(
                                        enabled: _minimap,
                                      ),
                                      wordWrap: _wordWrap
                                          ? MonacoWordWrap.on
                                          : MonacoWordWrap.off,
                                      lineNumbers: _lineNumbers
                                          ? MonacoLineNumbers.on
                                          : MonacoLineNumbers.off,
                                      renderWhitespace: _renderWhitespace
                                          ? RenderWhitespace.all
                                          : RenderWhitespace.none,
                                      tabSize: 2,
                                      bracketPairColorization:
                                          _bracketPairColorization,
                                      stickyScroll: MonacoStickyScroll(
                                        enabled: _stickyScroll,
                                      ),
                                      folding: _folding,
                                      readOnly: _readOnly,
                                      smoothScrolling: _smoothScrolling,
                                      mouseWheelZoom: _mouseWheelZoom,
                                      formatOnPaste: _formatOnPaste,
                                      quickSuggestions: _quickSuggestions,
                                      parameterHints: _parameterHints,
                                      hover: _hover,
                                      links: _links,
                                      occurrencesHighlight:
                                          _occurrencesHighlight,
                                      contextMenu: _contextMenu,
                                      extra: const {
                                        'fixedOverflowWidgets': true,
                                      },
                                    ),
                                    showStatusBar: true,
                                    page: const MonacoPageConfig(
                                      customCss:
                                          '.plsql-error-line { background: rgba(255,68,68,0.1) !important; }',
                                    ),
                                    contentDebounce: const Duration(
                                      milliseconds: 600,
                                    ),
                                    onReady: _onReady,
                                    onContentChanged: (text) {
                                      _onContentChanged(text);
                                      if (_splitMode != EditorSplitMode.none &&
                                          !_isSyncingSplit &&
                                          _ctrl2 != null) {
                                        _isSyncingSplit = true;
                                        _ctrl2!.document
                                            .setText(text)
                                            .whenComplete(() {
                                              _isSyncingSplit = false;
                                            });
                                      }
                                    },
                                    onError: (err, _) =>
                                        debugPrint('Monaco error: $err'),
                                    interactionEnabled:
                                        !TourService.instance.isTourActive,
                                  ),
                                  secondaryBuilder: (context) => MonacoEditor(
                                    initialText: _editorFullText.isNotEmpty
                                        ? _editorFullText
                                        : widget.procedimiento.deTexto,
                                    options: EditorOptions(
                                      language: _langFor(widget.procedimiento),
                                      theme: editorThemeStore.monacoTheme,
                                      fontSize: _fontSize,
                                      cursorStyle:
                                          editorCursorStore.cursorStyle,
                                      minimap: MonacoMinimapOptions(
                                        enabled: _minimap,
                                      ),
                                      wordWrap: _wordWrap
                                          ? MonacoWordWrap.on
                                          : MonacoWordWrap.off,
                                      lineNumbers: _lineNumbers
                                          ? MonacoLineNumbers.on
                                          : MonacoLineNumbers.off,
                                      renderWhitespace: _renderWhitespace
                                          ? RenderWhitespace.all
                                          : RenderWhitespace.none,
                                      tabSize: 2,
                                      folding: _folding,
                                      readOnly: _readOnly,
                                      smoothScrolling: _smoothScrolling,
                                      mouseWheelZoom: _mouseWheelZoom,
                                      formatOnPaste: _formatOnPaste,
                                      quickSuggestions: _quickSuggestions,
                                      parameterHints: _parameterHints,
                                      hover: _hover,
                                      links: _links,
                                      occurrencesHighlight:
                                          _occurrencesHighlight,
                                      contextMenu: _contextMenu,
                                      extra: const {
                                        'fixedOverflowWidgets': true,
                                      },
                                    ),
                                    showStatusBar: true,
                                    page: const MonacoPageConfig(
                                      customCss:
                                          '.plsql-error-line { background: rgba(255,68,68,0.1) !important; }',
                                    ),
                                    contentDebounce: const Duration(
                                      milliseconds: 600,
                                    ),
                                    onReady: (ctrl) {
                                      _ctrl2 = ctrl;
                                      final meta = editorThemeStore.currentMeta;
                                      EditorThemeStore.defineAllThemes(ctrl)
                                          .then(
                                            (_) => ctrl.setTheme(
                                              editorThemeStore.monacoTheme,
                                            ),
                                          )
                                          .then(
                                            (_) => applyPlSqlVariableThemeCss(
                                              ctrl,
                                              meta,
                                            ),
                                          )
                                          .then((_) {
                                            if (!_isActiveJs && mounted) {
                                              return applyPlSqlVariableHighlights(
                                                ctrl,
                                                _editorFullText,
                                                dynamicVarDescriptions:
                                                    _dynamicVarDescriptions(),
                                              );
                                            }
                                          })
                                          .catchError((_) {});
                                    },
                                    onContentChanged: (text) {
                                      if (!_isSyncingSplit) {
                                        _isSyncingSplit = true;
                                        _onContentChanged(text);
                                        if (_ctrl != null) {
                                          _ctrl!.document
                                              .setText(text)
                                              .whenComplete(() {
                                                _isSyncingSplit = false;
                                              });
                                        } else {
                                          _isSyncingSplit = false;
                                        }
                                      }
                                    },
                                    onError: (err, _) =>
                                        debugPrint('Monaco split error: $err'),
                                    interactionEnabled:
                                        !TourService.instance.isTourActive,
                                  ),
                                ),
                              ),
                              // Docked variables panel
                              if (_varsDocked)
                                Builder(
                                  builder: (context) {
                                    final dockedVars = _filteredVariables();
                                    if (dockedVars.isEmpty) {
                                      return const SizedBox.shrink();
                                    }
                                    return _VarsDockedPanel(
                                      vars: dockedVars,
                                      onSelected: (v) async {
                                        final ctrl = _ctrl;
                                        if (ctrl == null) return;
                                        final pos = await ctrl
                                            .getCursorPosition();
                                        if (pos != null) {
                                          await ctrl.document.insert(
                                            pos,
                                            ':${v.cdVariable}',
                                          );
                                        }
                                      },
                                      onUnpin: () {
                                        setState(() => _varsDocked = false);
                                        _savePrefs();
                                      },
                                    );
                                  },
                                ),
                              // Outline sidebar
                              if (_showOutline)
                                _EditorOutlinePanel(
                                  items: _outlineItems,
                                  code: _editorFullText,
                                  ambiente: widget.ambiente,
                                  schemaObjects: _cachedSchemaObjTypes,
                                  onItemTap: (line) async {
                                    await _withCtrl((ctrl) async {
                                      await ctrl.revealLine(line, center: true);
                                      await ctrl.setCursorPosition(
                                        Position(line: line, column: 1),
                                      );
                                    });
                                  },
                                  onClose: () {
                                    setState(() => _showOutline = false);
                                    _savePrefs();
                                  },
                                ),
                            ],
                          ),
                          // Panel de problemas (sintaxis + compilación Oracle)
                          if (_showProblemsPanel)
                            ..._buildProblemsPanelLayers(
                              context,
                              constraints.biggest,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        TourWelcomeAnchor(
          showcaseKey: _tourWelcomeKey,
          step: TourCatalog.welcomeCodeEditor,
        ),
      ],
    );
  }
}

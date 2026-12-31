part of 'object_source_page.dart';

// Keeps the Monaco editor alive when switching tabs so it doesn't reload.
// Handles ANTLR4 injection, schema completions and PL/SQL syntax checking.
class _MonacoSourceTab extends StatefulWidget {
  final String source;
  final bool isDark;
  final String ambiente;
  final bool isPlSql;
  final String objectType;
  final bool minimap;
  final bool wordWrap;
  final double fontSize;
  final void Function(fm.MonacoController ctrl)? onControllerReady;
  final void Function(String text)? onTextChanged;
  final void Function(int errorCount)? onErrorCountChanged;
  final void Function(List<PlSqlIssue> issues)? onIssuesChanged;
  final void Function(bool checking)? onBackendChecking;

  /// Callback para navegar a la definición de un objeto Oracle desde el editor.
  final void Function(String name, String objectType)? onGotoDefinition;

  const _MonacoSourceTab({
    required this.source,
    required this.isDark,
    required this.ambiente,
    required this.isPlSql,
    required this.objectType,
    this.minimap = true,
    this.wordWrap = false,
    this.fontSize = 14,
    this.onControllerReady,
    this.onTextChanged,
    this.onErrorCountChanged,
    this.onIssuesChanged,
    this.onBackendChecking,
    this.onGotoDefinition,
  });

  @override
  State<_MonacoSourceTab> createState() => _MonacoSourceTabState();
}

class _MonacoSourceTabState extends State<_MonacoSourceTab>
    with AutomaticKeepAliveClientMixin {
  fm.MonacoController? _ctrl;
  fm.MonacoCompletionRegistration? _kwReg;
  fm.MonacoCompletionRegistration? _schemaReg;
  fm.MonacoCompletionRegistration? _snippetsReg;
  fm.MonacoActionRegistration? _gotoDefAction;
  final List<fm.MonacoActionRegistration> _extraActions = [];

  // Posición del cursor y listeners de menú contextual
  int _lastCursorLine = 1;
  int _lastCursorCol = 1;
  String _lastContextMenuWord = '';
  StreamSubscription<fm.Range?>? _selectionSub;
  StreamSubscription<fm.MonacoEvent>? _contextMenuEventSub;
  final GlobalKey _editorAreaKey = GlobalKey();

  // El State puede sobrevivir al webview: cualquier llamada posterior al
  // controller rebota con MonacoDisposedError — ver [_withCtrl].
  bool _disposed = false;
  bool _contentReady = false;
  Timer? _debounce;
  Timer? _varHighlightDebounce;
  int _checkGen = 0;
  String _editorFullText = '';
  int? _fromExtractHash;
  Map<String, String> _fromExtractResult = {};

  static final _reDotPrefix = RegExp(r'(\w+)\.$');
  static final _reWordEnd = RegExp(r'(\w+)$');

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    snippetsRevision.addListener(_onSnippetsRevisionChanged);
    editorCursorStore.addListener(_onEditorCursorChanged);
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _varHighlightDebounce?.cancel();
    _selectionSub?.cancel();
    _contextMenuEventSub?.cancel();
    snippetsRevision.removeListener(_onSnippetsRevisionChanged);
    editorCursorStore.removeListener(_onEditorCursorChanged);
    // El editor pudo destruirse antes que este State: liberar sus registros
    // lanza MonacoDisposedError, que aquí es inocuo.
    _disposeMonacoQuietly(() => _kwReg?.dispose());
    _disposeMonacoQuietly(() => _schemaReg?.dispose());
    _disposeMonacoQuietly(() => _snippetsReg?.dispose());
    _disposeMonacoQuietly(() => _gotoDefAction?.dispose());
    for (final a in _extraActions) {
      _disposeMonacoQuietly(() => a.dispose());
    }
    _extraActions.clear();
    editorThemeStore.removeListener(_onEditorThemeChanged);
    _ctrl = null;
    super.dispose();
  }

  /// Ejecuta [action] contra el controller sólo si sigue vivo, absorbiendo
  /// el rebote por editor destruido (webview recreado, panel cerrado, etc.).
  Future<T?> _withCtrl<T>(
    Future<T> Function(fm.MonacoController ctrl) action,
  ) async {
    final ctrl = _ctrl;
    if (ctrl == null || _disposed || !mounted) return null;
    try {
      return await action(ctrl);
    } catch (e) {
      if (_isMonacoDisposedError(e)) {
        _ctrl = null;
        return null;
      }
      rethrow;
    }
  }

  void _onEditorThemeChanged() {
    final meta = editorThemeStore.currentMeta;
    unawaited(
      _withCtrl((ctrl) async {
        await ctrl.setTheme(editorThemeStore.monacoTheme);
        await applyPlSqlVariableThemeCss(ctrl, meta);
      }),
    );
  }

  void _scheduleVariableHighlights(String text, {bool immediate = false}) {
    if (!widget.isPlSql) return;
    _varHighlightDebounce?.cancel();
    void run() {
      if (_disposed || !mounted) return;
      unawaited(_withCtrl((ctrl) => applyPlSqlVariableHighlights(ctrl, text)));
    }

    if (immediate) {
      run();
    } else {
      _varHighlightDebounce = Timer(const Duration(milliseconds: 350), run);
    }
    unawaited(_withCtrl((ctrl) => ctrl.setTheme(editorThemeStore.monacoTheme)));
  }

  void _onEditorCursorChanged() {
    unawaited(
      _withCtrl((ctrl) async {
        await ctrl.updateOptions(
          fm.EditorOptions(cursorStyle: editorCursorStore.cursorStyle),
        );
        await ctrl.evaluateJavaScript<dynamic>(
          'if (window.editor) { window.editor.updateOptions({ cursorStyle: "${editorCursorStore.cursorStyleId}" }); }',
        );
      }),
    );
  }

  void _onSnippetsRevisionChanged() {
    if (!mounted || _disposed) return;
    unawaited(_registerSnippetsCompletions());
  }

  Future<void> _registerSnippetsCompletions() async {
    final ctrl = _ctrl;
    if (ctrl == null || _disposed || !mounted) return;
    _disposeMonacoQuietly(() => _snippetsReg?.dispose());
    _snippetsReg = null;
    final reg = await registerUserSnippetCompletions(
      ctrl,
      id: 'source-tab-user-snippets',
    );
    if (!mounted || _disposed) {
      _disposeMonacoQuietly(() => reg?.dispose());
      return;
    }
    _snippetsReg = reg;
  }

  bool _isWordChar(String c) => RegExp(r'\w').hasMatch(c);

  String? _wordAtCachedPosition() {
    if (_editorFullText.isEmpty) return null;
    final lines = _editorFullText.split('\n');
    final line0 = _lastCursorLine - 1;
    if (line0 < 0 || line0 >= lines.length) return null;
    final line = lines[line0];
    final col = (_lastCursorCol - 1).clamp(0, line.length);
    int start = col;
    while (start > 0 && _isWordChar(line[start - 1])) {
      start--;
    }
    int end = col;
    while (end < line.length && _isWordChar(line[end])) {
      end++;
    }
    if (start == end) return null;
    return line.substring(start, end);
  }

  Future<String?> _wordAtContextMenu() async {
    if (_lastContextMenuWord.isNotEmpty) {
      final word = _lastContextMenuWord;
      _lastContextMenuWord = '';
      return word;
    }

    final ctrl = _ctrl;
    if (ctrl != null) {
      try {
        final js = await ctrl.evaluateJavaScript<String>(
          '(()=>{'
          'try{'
          'if(window._fmContextWord&&window._fmContextWord.length>0){'
          '  var w=window._fmContextWord;'
          '  window._fmContextWord="";'
          '  return w;'
          '}'
          'var p=window.editor.getPosition();'
          'var m=window.editor.getModel();'
          'if(!p||!m)return null;'
          'var w2=m.getWordAtPosition(p);'
          'return w2?w2.word:null;'
          '}catch(e){return null;}'
          '})()',
        );
        if (js != null && js.isNotEmpty) return js;
      } catch (e) {
        debugPrint('[CtxMenu] JS eval failed: $e');
      }
    }

    return _wordAtCachedPosition();
  }

  Future<void> _showInfoEventoAtCursor() async {
    if (!mounted) return;
    final word = await _wordAtContextMenu();
    if (word == null || word.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        showInfoEventoWindow(context, word, widget.ambiente);
      }
    });
  }

  Future<void> _openInfoEventoWindow() async {
    if (!mounted) return;
    final word = _wordAtCachedPosition()?.trim() ?? '';
    final esCodigo = word.isNotEmpty && RegExp(r'^\d{3,}$').hasMatch(word);
    showInfoEventoWindow(context, esCodigo ? word : '', widget.ambiente);
  }

  Future<void> _openAutorizacionesWindow() async {
    if (!mounted) return;
    showAutorizacionesWindow(context, widget.ambiente);
  }

  Future<void> _showInfoDatoAtCursor() async {
    if (!mounted) return;
    final word = await _wordAtContextMenu();
    if (word == null || word.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        showInfoDatoWindow(context, word, widget.ambiente);
      }
    });
  }

  Future<void> _ejecutarLlamadaPlsql() async {
    if (!mounted) return;
    String? objetoInicial;
    final selected = await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<String>(
        r'(()=>{'
        r'  try {'
        r'    const s = window.editor.getSelection();'
        r'    if (!s || s.isEmpty()) return null;'
        r'    return window.editor.getModel().getValueInRange(s) || null;'
        r'  } catch(e) { return null; }'
        r'})()',
      ),
    );
    if (selected != null &&
        selected.trim().isNotEmpty &&
        !selected.contains('\n') &&
        selected.trim().length < 100) {
      objetoInicial = selected.trim();
    }
    if (objetoInicial == null) {
      final word = await _wordAtContextMenu();
      if (word != null &&
          word.trim().isNotEmpty &&
          !RegExp(r'^\d+$').hasMatch(word)) {
        objetoInicial = word.trim();
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        showEjecutarLlamadaWindow(
          context,
          ambiente: widget.ambiente,
          objeto: objetoInicial,
        );
      }
    });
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

  Future<void> _undo() async {
    await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<void>(
        '(()=>{'
        '  try {'
        '    var aux = window.__fmAuxInput ? window.__fmAuxInput() : null;'
        '    if (aux) { document.execCommand("undo"); return; }'
        '    if (window.editor) { window.editor.focus(); window.editor.trigger("keyboard", "undo"); }'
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
        '    if (aux) { document.execCommand("redo"); return; }'
        '    if (window.editor) { window.editor.focus(); window.editor.trigger("keyboard", "redo"); }'
        '  } catch(e) {}'
        '})()',
      ),
    );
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
        r'    const m = ed.getModel();'
        r'    if (!m) return "";'
        r'    let sels = ed.getSelections();'
        r'    if (!sels || sels.length === 0) {'
        r'      const s = ed.getSelection();'
        r'      sels = s ? [s] : [];'
        r'    }'
        r'    const nonEmpty = sels.filter(function(s){ return s && !s.isEmpty(); });'
        r'    if (nonEmpty.length === 0) return "";'
        r'    const cutText = nonEmpty.map(function(s){ return m.getValueInRange(s); }).join("\n");'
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

    final result = await _withCtrl(
      (ctrl) => ctrl.evaluateJavaScript<String>(buildMonacoPasteJs(text)),
    );

    if (result == 'ok') return;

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
          value: _CtxMenuAction.ejecutarLlamada,
          child: Row(
            children: [
              const Icon(
                Icons.play_arrow_rounded,
                size: 16,
                color: Colors.amber,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  word.isNotEmpty
                      ? 'Ejecutar "$wordLabel"'
                      : 'Ejecutar llamada PL/SQL',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Text(
                'Ctrl+Shift+E',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _CtxMenuAction.undo,
          child: Row(
            children: [
              Icon(Icons.undo, size: 16),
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
              Icon(Icons.redo, size: 16),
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
    ).then((action) {
      if (action == null || !mounted) return;
      switch (action) {
        case _CtxMenuAction.undo:
          unawaited(_undo());
          break;
        case _CtxMenuAction.redo:
          unawaited(_redo());
          break;
        case _CtxMenuAction.gotoDef:
          if (_ctrl != null) unawaited(_goToDefinition(_ctrl!));
          break;
        case _CtxMenuAction.infoEvento:
          unawaited(_showInfoEventoAtCursor());
          break;
        case _CtxMenuAction.infoDato:
          unawaited(_showInfoDatoAtCursor());
          break;
        case _CtxMenuAction.ejecutarLlamada:
          unawaited(_ejecutarLlamadaPlsql());
          break;
        case _CtxMenuAction.cut:
          unawaited(_cutSelectionToClipboard());
          break;
        case _CtxMenuAction.copy:
          unawaited(_copySelectionToClipboard());
          break;
        case _CtxMenuAction.paste:
          unawaited(_pasteFromClipboard());
          break;
      }
    });
  }

  Future<void> _goToDefinition(fm.MonacoController ctrl) async {
    if (!mounted) return;
    try {
      final word = await ctrl.evaluateJavaScript<String>(
        '(()=>{try{'
        'var p=window.editor.getPosition();'
        'var m=window.editor.getModel();'
        'if(!p||!m)return null;'
        'var w=m.getWordAtPosition(p);'
        'return w?w.word:null;'
        '}catch(e){return null;}})()',
      );
      if (word == null || word.isEmpty || !mounted) return;
      await navigateToDefinition(
        context,
        word,
        ambiente: widget.ambiente,
        onOpenSchema: widget.onGotoDefinition,
      );
    } catch (_) {}
  }

  Future<void> _onReady(fm.MonacoController ctrl) async {
    await applyPlSqlVariableThemeCss(ctrl, editorThemeStore.currentMeta);
    _ctrl = ctrl;
    widget.onControllerReady?.call(ctrl);
    editorThemeStore.addListener(_onEditorThemeChanged);

    // Push content directly via the document API (monacoSetValue is not available in flutter_monaco)
    if (widget.source.isNotEmpty) {
      await ctrl.document.setText(widget.source);
    }
    if (mounted) setState(() => _contentReady = true);

    // Background setup after content is visible
    await Future.wait([
      EditorThemeStore.defineAllThemes(ctrl),
      ctrl
          .registerStaticCompletions(
            id: 'plsql-source-kw',
            languages: [fm.MonacoLanguage.sql, fm.MonacoLanguage('plsql')],
            triggerCharacters: const [' ', '.', '('],
            items: plsqlCompletionItems,
          )
          .then((r) => _kwReg = r),
    ]);
    await ctrl.setTheme(editorThemeStore.monacoTheme);

    _loadSchema(ctrl);
    _registerSchemaCompletions(ctrl);
    _registerSnippetsCompletions();
    unawaited(installMonacoSnippetNavigator(ctrl));

    await ctrl.runJavaScript(
      'try { window.flutterMonaco.updateOptions({'
      '  acceptSuggestionOnEnter:"off", tabCompletion:"on"'
      '}); } catch(e) {}',
    );
    await ctrl.runJavaScript(_kFindAndFocusGuardJs);

    // Context menu native hook
    await ctrl.runJavaScript(
      'document.addEventListener("contextmenu",function(e){'
      '  e.preventDefault();'
      '  try {'
      '    var target = window.editor.getTargetAtClientPoint'
      '      ? window.editor.getTargetAtClientPoint(e.clientX, e.clientY)'
      '      : null;'
      '    var pos = (target && target.position) || window.editor.getPosition();'
      '    var word = "";'
      '    if (pos) {'
      '      var w = window.editor.getModel().getWordAtPosition(pos);'
      '      word = w ? w.word : "";'
      '      var sel = window.editor.getSelection();'
      '      var withinSel = sel && !sel.isEmpty() && sel.containsPosition(pos);'
      '      if (!withinSel) {'
      '        window.editor.setPosition(pos);'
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

    // Acciones y Keybindings
    final List<Future<fm.MonacoActionRegistration>> actionFutures = [];

    if (widget.onGotoDefinition != null) {
      actionFutures.add(
        ctrl.addAction(
          const fm.MonacoActionDescriptor(
            id: fm.MonacoAction('oracle.source.goToDefinition'),
            label: 'Ir a definición',
            keybindings: [fm.MonacoKeybinding(key: fm.MonacoKey.f12)],
            contextMenuGroupId: 'navigation',
            contextMenuOrder: 1.5,
            precondition: 'editorTextFocus',
          ),
          () async => _goToDefinition(ctrl),
        ),
      );
    }

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.info.evento'),
          label: 'Información del evento',
          keybindings: [fm.MonacoKeybinding(alt: true, key: fm.MonacoKey.keyI)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.6,
        ),
        () async {
          unawaited(_showInfoEventoAtCursor());
        },
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.info.dato'),
          label: 'Información del dato',
          keybindings: [fm.MonacoKeybinding(alt: true, key: fm.MonacoKey.keyD)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.7,
        ),
        () async {
          unawaited(_showInfoDatoAtCursor());
        },
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.buscar.evento'),
          label: 'Consultar evento…',
          keybindings: [fm.MonacoKeybinding(alt: true, key: fm.MonacoKey.keyE)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.85,
        ),
        () async {
          unawaited(_openInfoEventoWindow());
        },
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.buscar.autorizacion'),
          label: 'Consultar autorizaciones…',
          keybindings: [fm.MonacoKeybinding(alt: true, key: fm.MonacoKey.keyA)],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.9,
        ),
        () async {
          unawaited(_openAutorizacionesWindow());
        },
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.ejecutar.llamada'),
          label: 'Ejecutar llamada PL/SQL…',
          keybindings: [
            fm.MonacoKeybinding(
              ctrlCmd: true,
              shift: true,
              key: fm.MonacoKey.keyE,
            ),
          ],
          contextMenuGroupId: 'navigation',
          contextMenuOrder: 1.95,
        ),
        () async {
          unawaited(_ejecutarLlamadaPlsql());
        },
      ),
    );

    // Ctrl+F para abrir el buscador de forma controlada sin perder el foco
    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('custom.find'),
          label: 'Buscar en el documento',
          keybindings: [
            fm.MonacoKeybinding(ctrlCmd: true, key: fm.MonacoKey.keyF),
          ],
        ),
        () async {
          await ctrl.runJavaScript(
            'if(window.__fmOpenFind) window.__fmOpenFind();',
          );
        },
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.clipboard.copy'),
          label: 'Copiar',
          keybindings: [
            fm.MonacoKeybinding(ctrlCmd: true, key: fm.MonacoKey.keyC),
          ],
        ),
        () async => _copySelectionToClipboard(),
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.clipboard.cut'),
          label: 'Cortar',
          keybindings: [
            fm.MonacoKeybinding(ctrlCmd: true, key: fm.MonacoKey.keyX),
          ],
        ),
        () async => _cutSelectionToClipboard(),
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('oracle.source.clipboard.paste'),
          label: 'Pegar',
          keybindings: [
            fm.MonacoKeybinding(ctrlCmd: true, key: fm.MonacoKey.keyV),
          ],
        ),
        () async => _pasteFromClipboard(),
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('custom.snippet.nav_next'),
          label: 'Siguiente parámetro / Retomar navegación',
          keybindings: [
            fm.MonacoKeybinding(ctrlCmd: true, key: fm.MonacoKey.keyJ),
          ],
        ),
        () async => jumpSnippetPlaceholder(ctrl, forward: true),
      ),
    );

    actionFutures.add(
      ctrl.addAction(
        const fm.MonacoActionDescriptor(
          id: fm.MonacoAction('custom.snippet.nav_prev'),
          label: 'Parámetro anterior',
          keybindings: [
            fm.MonacoKeybinding(
              ctrlCmd: true,
              shift: true,
              key: fm.MonacoKey.keyJ,
            ),
          ],
        ),
        () async => jumpSnippetPlaceholder(ctrl, forward: false),
      ),
    );

    final registrations = await Future.wait(actionFutures);
    if (widget.onGotoDefinition != null && registrations.isNotEmpty) {
      _gotoDefAction = registrations.first;
      _extraActions.addAll(registrations.skip(1));
    } else {
      _extraActions.addAll(registrations);
    }

    _selectionSub = ctrl.onSelectionChanged.listen((range) {
      if (range != null) {
        _lastCursorLine = range.startLine;
        _lastCursorCol = range.startColumn;
      }
    });

    _contextMenuEventSub = ctrl.events.listen((event) {
      if (event is fm.MonacoUnknownEvent && event.name == 'fmClipboardCut') {
        unawaited(_cutSelectionToClipboard());
        return;
      }
      if (event is fm.MonacoUnknownEvent && event.name == 'fmMenuOpening') {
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

    if (widget.isPlSql && widget.source.isNotEmpty) {
      _scheduleVariableHighlights(widget.source, immediate: true);
      _scheduleCheck(widget.source);
    }
  }

  Future<void> _loadSchema(fm.MonacoController ctrl) async {
    try {
      final schema = await SchemaService.instance.getMetadata(
        ambiente: widget.ambiente,
      );
      final payload = jsonEncode({
        'action': 'setCompletionSchema',
        'tables': schema.tables,
        'views': schema.views,
        'objects': schema.objects
            .map((o) => {'name': o.name, 'type': o.type})
            .toList(),
      });
      await ctrl.runJavaScript('monacoReceiveMessage($payload)');
    } catch (_) {}
  }

  void _registerSchemaCompletions(fm.MonacoController ctrl) {
    _schemaReg?.dispose();
    _schemaReg = null;
    SchemaService.instance
        .getMetadata(ambiente: widget.ambiente)
        .then((schema) async {
          if (!mounted) return;
          _schemaReg = await ctrl.registerCompletions(
            id: 'source-tab-schema',
            languages: [fm.MonacoLanguage.sql, fm.MonacoLanguage('plsql')],
            triggerCharacters: ['.', ' '],
            provider: (request) async {
              final line = request.lineText ?? '';
              final trigger = request.triggerCharacter;
              final fullText = _editorFullText;
              if (trigger == '.' || line.endsWith('.')) {
                final dotMatch = _reDotPrefix.firstMatch(line);
                if (dotMatch != null) {
                  final realTable =
                      _extractFromTables(fullText)[dotMatch
                          .group(1)!
                          .toUpperCase()] ??
                      dotMatch.group(1)!.toUpperCase();
                  final cols = await SchemaService.instance.getColumns(
                    realTable,
                    ambiente: widget.ambiente,
                  );
                  return fm.CompletionList(
                    suggestions: cols
                        .map(
                          (c) => fm.CompletionItem(
                            label: c.name,
                            kind: fm.CompletionItemKind.field,
                            detail: '${c.dataType} · $realTable',
                            insertText: c.name,
                            sortText: '0${c.name}',
                          ),
                        )
                        .toList(),
                  );
                }
              }
              final upper = _wordBefore(line).toUpperCase();
              final suggestions = <fm.CompletionItem>[];
              // Cada categoría se acota por separado: si las columnas de las
              // tablas del FROM llenaran todo el cupo, tablas/vistas/objetos
              // nunca aparecerían en la lista final.
              final colSuggestions = <fm.CompletionItem>[];
              for (final t in _extractFromTables(fullText).values.toSet()) {
                final cols =
                    schema.cachedColumns[t] ??
                    await SchemaService.instance.getColumns(
                      t,
                      ambiente: widget.ambiente,
                    );
                colSuggestions.addAll(
                  cols
                      .where((c) => upper.isEmpty || c.name.startsWith(upper))
                      .map(
                        (c) => fm.CompletionItem(
                          label: c.name,
                          kind: fm.CompletionItemKind.field,
                          detail: '${c.dataType} · $t',
                          sortText: '1${c.name}',
                        ),
                      ),
                );
              }
              suggestions.addAll(colSuggestions.take(25));
              suggestions.addAll(
                schema.tables
                    .where((t) => upper.isEmpty || t.startsWith(upper))
                    .take(15)
                    .map(
                      (t) => fm.CompletionItem(
                        label: t,
                        kind: fm.CompletionItemKind.classType,
                        detail: 'TABLE',
                        sortText: '2$t',
                      ),
                    ),
              );
              suggestions.addAll(
                schema.views
                    .where((v) => upper.isEmpty || v.startsWith(upper))
                    .take(10)
                    .map(
                      (v) => fm.CompletionItem(
                        label: v,
                        kind: fm.CompletionItemKind.interfaceType,
                        detail: 'VIEW',
                        sortText: '3$v',
                      ),
                    ),
              );
              suggestions.addAll(
                schema.objects
                    .where((o) => upper.isEmpty || o.name.startsWith(upper))
                    .take(15)
                    .map(
                      (o) => fm.CompletionItem(
                        label: o.name,
                        kind: o.type == 'FUNCTION'
                            ? fm.CompletionItemKind.functionType
                            : o.type == 'PACKAGE'
                            ? fm.CompletionItemKind.module
                            : fm.CompletionItemKind.method,
                        detail: o.type,
                        sortText: '4${o.name}',
                      ),
                    ),
              );
              return fm.CompletionList(suggestions: suggestions);
            },
          );
        })
        .catchError((_) {});
  }

  Map<String, String> _extractFromTables(String sql) {
    final hash = sql.hashCode ^ sql.length;
    if (hash == _fromExtractHash) return _fromExtractResult;
    final result = extractSqlTables(sql);
    _fromExtractHash = hash;
    _fromExtractResult = result;
    return result;
  }

  String _wordBefore(String line) =>
      _reWordEnd.firstMatch(line)?.group(1) ?? '';

  void _scheduleCheck(String code) {
    _debounce?.cancel();
    final gen = ++_checkGen;
    // Clear stale markers immediately so the editor doesn't show obsolete results
    unawaited(
      _withCtrl((ctrl) => ctrl.document.clearMarkers(owner: 'plsql-checker')),
    );
    widget.onErrorCountChanged?.call(0);
    widget.onIssuesChanged?.call([]);
    final ms = code.length > 15000 ? 3500 : 1200;
    _debounce = Timer(Duration(milliseconds: ms), () {
      if (!mounted || _disposed || _ctrl == null) return;
      _checkSyntax(code, gen);
    });
  }

  Future<void> _checkSyntax(String code, int gen) async {
    final ctrl = _ctrl;
    if (ctrl == null || code.isEmpty) return;
    widget.onBackendChecking?.call(true);
    try {
      final errors = await SchemaService.instance.validateSyntax(
        code,
        widget.objectType,
        ambiente: widget.ambiente,
      );
      if (!mounted || gen != _checkGen) return; // user typed again — discard
      final issues = errors
          .map(
            (e) => PlSqlIssue(
              line: e.line,
              col: e.position,
              endCol: e.position + 1,
              message: e.text,
              severity: e.attribute == 'ERROR'
                  ? fm.MarkerSeverity.error
                  : fm.MarkerSeverity.warning,
              source: 'Oracle',
            ),
          )
          .toList();
      widget.onErrorCountChanged?.call(
        issues.where((e) => e.severity == fm.MarkerSeverity.error).length,
      );
      widget.onIssuesChanged?.call(issues);
      if (!mounted || !identical(_ctrl, ctrl)) return;
      await _withCtrl(
        (c) => c.document.setMarkers([
          for (final e in issues)
            fm.MarkerData(
              range: fm.Range(
                startLine: e.line,
                startColumn: e.col,
                endLine: e.line,
                endColumn: e.endCol,
              ),
              message: e.message,
              severity: e.severity,
              source: 'Oracle',
            ),
        ], owner: 'plsql-checker'),
      );
    } finally {
      if (mounted) widget.onBackendChecking?.call(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    if (widget.source.isEmpty) {
      return const SizedBox.shrink();
    }

    return Stack(
      children: [
        KeyedSubtree(
          key: _editorAreaKey,
          child: fm.MonacoEditor(
            initialText: widget.source.isNotEmpty ? widget.source : '',
            options: fm.EditorOptions(
              language: fm.MonacoLanguage.sql,
              theme: editorThemeStore.monacoTheme,
              fontSize: widget.fontSize,
              cursorStyle: editorCursorStore.cursorStyle,
              minimap: fm.MonacoMinimapOptions(enabled: widget.minimap),
              lineNumbers: fm.MonacoLineNumbers.on,
              wordWrap: widget.wordWrap
                  ? fm.MonacoWordWrap.on
                  : fm.MonacoWordWrap.off,
              renderWhitespace: fm.RenderWhitespace.none,
              tabSize: 2,
              // Ver code_editor_panel.dart: fuerza a que el menú contextual,
              // sugerencias y hover se rendericen dentro del contenedor del
              // editor en vez de anclados a document.body, evitando que los
              // clics del mouse no se registren en el WebView2 embebido.
              extra: const {'fixedOverflowWidgets': true},
            ),
            contentDebounce: const Duration(milliseconds: 100),
            onReady: _onReady,
            onContentChanged: (text) {
              _editorFullText = text;
              widget.onTextChanged?.call(text);
              if (widget.isPlSql) {
                _scheduleCheck(text);
                _scheduleVariableHighlights(text);
              }
            },
          ),
        ),
        if (!_contentReady)
          const Positioned(
            left: 12,
            bottom: 12,
            child: StatusCard(message: 'Cargando contenido...'),
          ),
      ],
    );
  }
}

/// Ejecutor SQL/PL-SQL: editor Monaco + panel de salida profesional.
///
/// Detecta automáticamente el tipo de sentencia bajo el cursor (o de la
/// selección) y enruta al servicio correcto: SELECT, DML/DDL, PL/SQL o
/// EXPLAIN PLAN. Se abre como una pestaña más del tab bar principal, igual
/// que el visor de fuente Oracle.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/sql_execution.dart' show SqlStatement, SqlResolvedError;
import '../providers/procedimientos_provider.dart';
import '../services/backup_service.dart';
import '../services/local_file_service.dart';
import '../services/sql_executor_state_controller.dart';
import '../services/tour_service.dart';
import '../widgets/constellation_background.dart' show ConstellationDialogTitle;
import '../widgets/editor_split_container.dart';
import '../widgets/guided_tour/tour_catalog.dart';
import '../widgets/guided_tour/tour_host.dart';
import '../widgets/guided_tour/tour_tooltip_card.dart';
import '../widgets/monaco_editor_widget.dart';
import '../widgets/monaco_snippets.dart' show jumpSnippetPlaceholder;
import '../widgets/plsql_tables.dart' show extractSqlTables;
import '../widgets/slide_up_panel.dart';
import '../widgets/sql_executor/sql_bind_variables_modal.dart';
import '../widgets/sql_executor/sql_dml_generator_dialog.dart';
import '../widgets/sql_executor/sql_executor_results_panel.dart';
import '../widgets/sql_executor/sql_executor_status_bar.dart';
import '../widgets/sql_executor/sql_executor_toolbar.dart';
import '../widgets/usuario_dialog.dart';

export '../widgets/monaco_snippets.dart' show openSnippetsManager;

class SqlExecutorPage extends StatefulWidget {
  const SqlExecutorPage({
    super.key,
    required this.ambiente,
    required this.onAmbienteChanged,
    this.initialSql = '',
    this.initialSnippet,
    this.initialFilePath,
    this.onCodeChanged,
    this.onFilePathChanged,
    this.onDirtyChanged,
    this.onRegisterTourStarter,
    this.isActiveTab = false,
  });

  final String ambiente;
  final ValueChanged<String> onAmbienteChanged;

  /// Siembra el editor con código SQL o contenido inicial.
  final String initialSql;

  /// Snippet interactivo a insertar en Monaco para navegación con Tab/Shift+Tab.
  final String? initialSnippet;

  /// Ruta del archivo local en disco si la pestaña proviene de un archivo .sql abierto.
  final String? initialFilePath;

  /// Notifica cambios en el contenido del editor SQL para sincronización y persistencia.
  final ValueChanged<String>? onCodeChanged;

  /// Notifica cambios en la ruta del archivo local cuando se abre o guarda con nueva ruta.
  final ValueChanged<String?>? onFilePathChanged;

  /// Notifica si el contenido actual tiene modificaciones sin guardar.
  final ValueChanged<bool>? onDirtyChanged;

  /// Registra el callback para iniciar el tour de esta pestaña desde el botón `?`.
  final ValueChanged<VoidCallback?>? onRegisterTourStarter;

  /// Indica si esta pestaña es actualmente la activa.
  final bool isActiveTab;

  @override
  State<SqlExecutorPage> createState() => _SqlExecutorPageState();
}

class _SqlExecutorPageState extends State<SqlExecutorPage>
    with SingleTickerProviderStateMixin {
  final _monacoCtrl = MonacoEditorController();
  final _monacoCtrl2 = MonacoEditorController();
  late final TabController _resultTabCtrl = TabController(
    length: 5,
    vsync: this,
  );
  late final SqlExecutorStateController _stateCtrl;
  late String _savedBaselineText;
  bool _isDirty = false;

  final GlobalKey _tourWelcomeKey = GlobalKey();
  final GlobalKey _tourAmbienteKey = GlobalKey();
  final GlobalKey _tourExecuteKey = GlobalKey();
  final GlobalKey _tourRunAllKey = GlobalKey();
  final GlobalKey _tourExplainKey = GlobalKey();
  final GlobalKey _tourNewFileKey = GlobalKey();
  final GlobalKey _tourOpenFileKey = GlobalKey();
  final GlobalKey _tourSaveFileKey = GlobalKey();
  final GlobalKey _tourSaveAsKey = GlobalKey();
  final GlobalKey _tourRevealKey = GlobalKey();
  final GlobalKey _tourSnippetsKey = GlobalKey();
  final GlobalKey _tourPlantillasKey = GlobalKey();
  final GlobalKey _tourShortcutsKey = GlobalKey();
  final GlobalKey _tourLimitsKey = GlobalKey();
  final GlobalKey _tourCommitKey = GlobalKey();
  final GlobalKey _tourRollbackKey = GlobalKey();
  final GlobalKey _tourClearOutputKey = GlobalKey();
  final GlobalKey _tourSplitKey = GlobalKey();
  final GlobalKey _tourEditorKey = GlobalKey();
  final GlobalKey _tourResultsKey = GlobalKey();

  void _startSqlTour({bool isAuto = false}) {
    if (!mounted) return;
    TourService.instance.startTour(
      scope: TourScope.sqlExecutor,
      keys: [
        _tourWelcomeKey,
        _tourAmbienteKey,
        _tourExecuteKey,
        _tourRunAllKey,
        _tourExplainKey,
        _tourNewFileKey,
        _tourOpenFileKey,
        _tourSaveFileKey,
        _tourSaveAsKey,
        _tourRevealKey,
        _tourSnippetsKey,
        _tourPlantillasKey,
        _tourShortcutsKey,
        _tourLimitsKey,
        _tourCommitKey,
        _tourRollbackKey,
        _tourClearOutputKey,
        _tourSplitKey,
        _tourEditorKey,
        _tourResultsKey,
      ],
      context: context,
      isAuto: isAuto,
    );
  }

  void _maybeAutoStartSqlTour() {
    if (!widget.isActiveTab) return;
    if (!TourService.instance.hasSeen(TourScope.mainShell)) return;
    if (!TourService.instance.shouldAutoStart(TourScope.sqlExecutor)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.isActiveTab) return;
      _startSqlTour(isAuto: true);
    });
  }

  void _onTourServiceChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.isActiveTab && !TourService.instance.isTourActive) {
      _maybeAutoStartSqlTour();
    }
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    widget.onRegisterTourStarter?.call(() => _startSqlTour(isAuto: false));
    TourService.instance.addListener(_onTourServiceChanged);
    _savedBaselineText = widget.initialSql;
    _stateCtrl = SqlExecutorStateController(
      initialAmbiente: widget.ambiente,
      initialSql: widget.initialSql,
      initialFilePath: widget.initialFilePath,
    );
    _stateCtrl.getSelectedText = _monacoCtrl.getSelectedText;
    _stateCtrl.getSelectionRange = () async {
      final info = await _monacoCtrl.getSelectionInfo();
      if (info == null) return null;
      return (
        text: info.text,
        startLine: info.startLine,
        startColumn: info.startColumn,
      );
    };
    _stateCtrl.ensureUsuario = () async {
      await showUsuarioDialog(context);
      return procedimientosProvider.cdUsuario.trim().isNotEmpty;
    };
    _stateCtrl.confirmProdExecution = _confirmProdExecution;
    _stateCtrl.onRequestBindVariables = (variables, preview) {
      return SqlBindVariablesModal.show(
        context,
        variables: variables,
        statementPreview: preview,
        ambiente: _stateCtrl.ambiente,
      );
    };
    _stateCtrl.onExecutionErrorsChanged = _handleExecutionErrorsChanged;
    _stateCtrl.onNavigateToError = _jumpToEditorError;
    _stateCtrl.onTabChangeRequested = (idx) {
      if (mounted && _resultTabCtrl.index != idx) {
        _resultTabCtrl.index = idx;
      }
    };

    // Liberar cualquier foco retenido por el árbol de Flutter para que
    // el HWND nativo de WebView2 reciba directamente los eventos de teclado de Windows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      _monacoCtrl.focus();
      _maybeAutoStartSqlTour();
    });
  }

  void _handleExecutionErrorsChanged(List<SqlResolvedError> errors) {
    if (errors.isEmpty) {
      _monacoCtrl.clearErrors(owner: 'oracle-compile');
      if (_stateCtrl.splitMode != EditorSplitMode.none) {
        _monacoCtrl2.clearErrors(owner: 'oracle-compile');
      }
      return;
    }
    final monacoErrors = [
      for (final err in errors)
        MonacoError(line: err.line, col: err.column, message: err.message),
    ];
    _monacoCtrl.setErrors(monacoErrors, owner: 'oracle-compile');
    if (_stateCtrl.splitMode != EditorSplitMode.none) {
      _monacoCtrl2.setErrors(monacoErrors, owner: 'oracle-compile');
    }
  }

  void _jumpToEditorError(int line, int column) {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _monacoCtrl.goToPosition(line, column: column, focusEditor: true);
  }

  Future<bool> _confirmProdExecution(SqlStatement stmt) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        titlePadding: EdgeInsets.zero,
        title: const ConstellationDialogTitle(
          child: Row(
            children: [
              Icon(Icons.warning_amber_rounded, color: Colors.red, size: 20),
              SizedBox(width: 8),
              Text('Ejecutar en Producción'),
            ],
          ),
        ),
        content: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Estás por ejecutar una sentencia ${stmt.kind.name.toUpperCase()} '
            'en el ambiente de Producción. Esto puede modificar datos reales.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Ejecutar'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  @override
  void didUpdateWidget(SqlExecutorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onRegisterTourStarter != widget.onRegisterTourStarter) {
      oldWidget.onRegisterTourStarter?.call(null);
      widget.onRegisterTourStarter?.call(() => _startSqlTour(isAuto: false));
    }
    if (!oldWidget.isActiveTab && widget.isActiveTab) {
      _maybeAutoStartSqlTour();
    }
    if (oldWidget.ambiente != widget.ambiente) {
      _stateCtrl.setAmbiente(widget.ambiente);
    }
  }

  @override
  void dispose() {
    TourService.instance.removeListener(_onTourServiceChanged);
    widget.onRegisterTourStarter?.call(null);
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _monacoCtrl2.dispose();
    _resultTabCtrl.dispose();
    _stateCtrl.dispose();
    super.dispose();
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed;
    final shift = kb.isShiftPressed;

    // Ctrl+J / Ctrl+Shift+J: Retomar / navegar parámetros de snippet
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyJ) {
      FocusManager.instance.primaryFocus?.unfocus();
      final rawCtrl = _monacoCtrl.rawController;
      _monacoCtrl.focus();
      if (rawCtrl != null) {
        unawaited(jumpSnippetPlaceholder(rawCtrl, forward: !shift));
      }
      return true;
    }
    return false;
  }

  void _onGenerateDml(List<int> rowIndexes) {
    final result = _stateCtrl.lastResult;
    if (result == null) return;

    // Priorizamos la sentencia que dio origen al resultado activo
    final selectedIdx = _stateCtrl.selectedResultIndex;
    final results = _stateCtrl.results;
    final sourceSql = (selectedIdx >= 0 && selectedIdx < results.length)
        ? results[selectedIdx].statementText
        : '';

    var tables = sourceSql.trim().isNotEmpty
        ? extractSqlTables(sourceSql).values.toSet()
        : <String>{};

    // Fallback: si no se detectó tabla en sourceSql, intentar con el texto completo
    if (tables.isEmpty) {
      tables = extractSqlTables(_stateCtrl.text).values.toSet();
    }

    final table = tables.isEmpty ? '' : tables.first;
    showSqlDmlGeneratorDialog(
      context,
      result: result,
      rowIndexes: rowIndexes,
      suggestedTable: table,
      ambiente: _stateCtrl.ambiente,
      onInsert: (sql) => _monacoCtrl.insertTextAtCursor(sql),
    );
  }

  void _checkDirtyState(String currentCode) {
    final isDirty = currentCode != _savedBaselineText;
    if (_isDirty != isDirty) {
      if (mounted) {
        setState(() => _isDirty = isDirty);
      } else {
        _isDirty = isDirty;
      }
      widget.onDirtyChanged?.call(isDirty);
    }
  }

  void _onEditorCodeChanged(String code) {
    widget.onCodeChanged?.call(code);
    _checkDirtyState(code);
  }

  Future<void> _openLocalSqlFile() async {
    final opened = await LocalFileService.openFile(
      dialogTitle: 'Abrir script SQL',
      allowedExtensions: const ['sql', 'txt', 'pls'],
    );
    if (opened == null || !mounted) return;
    _stateCtrl.loadFromLocalFile(path: opened.path, content: opened.content);
    _savedBaselineText = opened.content;
    _checkDirtyState(opened.content);
    widget.onFilePathChanged?.call(opened.path);
    _monacoCtrl.setText(opened.content);
  }

  Future<void> _saveLocalSqlFile({bool saveAs = false}) async {
    final code = _stateCtrl.text;
    final savedPath = await LocalFileService.saveFile(
      content: code,
      currentPath: _stateCtrl.currentFilePath,
      saveAs: saveAs,
      defaultFileName: 'script.sql',
      dialogTitle: saveAs ? 'Guardar script como…' : 'Guardar script',
      allowedExtensions: const ['sql', 'txt', 'pls'],
    );
    if (savedPath != null && mounted) {
      _savedBaselineText = code;
      _checkDirtyState(code);
      _stateCtrl.setCurrentFilePath(savedPath);
      widget.onFilePathChanged?.call(savedPath);
    }
  }

  Future<void> _newSqlScript() async {
    final hasContent = _stateCtrl.text.trim().isNotEmpty;
    final hasChanges = _stateCtrl.hasPendingChanges || hasContent;

    if (hasChanges) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Nuevo script'),
          content: const Text(
            'El script actual tiene contenido o cambios pendientes. '
            '¿Desea limpiar el editor y comenzar un nuevo documento?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancelar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF0078D4),
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Limpiar editor'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    _monacoCtrl.setText('');
    _stateCtrl.setText('');
    _savedBaselineText = '';
    _checkDirtyState('');
    _stateCtrl.setCurrentFilePath(null);
    widget.onFilePathChanged?.call(null);
    _stateCtrl.clearOutput();
  }

  Future<void> _confirmClearOutput() async {
    final hasResults = _stateCtrl.results.isNotEmpty;
    final hasLog = _stateCtrl.log.isNotEmpty;
    if (!hasResults && !hasLog && _stateCtrl.explainNodes == null) {
      _stateCtrl.clearOutput();
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Limpiar salida'),
        content: const Text(
          '¿Deseas limpiar todos los resultados, mensajes y el plan de ejecución?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFE5484D),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Limpiar'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      _stateCtrl.clearOutput();
    }
  }

  // Cachea el workspace (panel de resultados + Monaco) para que no se
  // reconstruya en cada tecla/movimiento de cursor, sólo cuando cambia algo
  // que realmente afecta (resultados, panel, tema).
  int? _workspaceRevision;
  bool? _workspaceIsDark;
  Widget? _workspaceCache;

  Widget _buildWorkspace(bool isDark) {
    final cached = _workspaceCache;
    if (cached != null &&
        _workspaceRevision == _stateCtrl.revision &&
        _workspaceIsDark == isDark) {
      return cached;
    }
    _workspaceRevision = _stateCtrl.revision;
    _workspaceIsDark = isDark;
    return _workspaceCache = _SqlEditorWorkspace(
      monacoCtrl: _monacoCtrl,
      monacoCtrl2: _monacoCtrl2,
      stateCtrl: _stateCtrl,
      resultTabCtrl: _resultTabCtrl,
      isDark: isDark,
      initialSnippet: widget.initialSnippet,
      onGenerateDml: _onGenerateDml,
      onJumpToError: _jumpToEditorError,
      onSave: () => unawaited(_saveLocalSqlFile()),
      onSaveAs: () => unawaited(_saveLocalSqlFile(saveAs: true)),
      onCodeChanged: _onEditorCodeChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cs = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: _stateCtrl,
      builder: (context, _) {
        final stmt = _stateCtrl.currentStatement();

        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, control: true):
                _stateCtrl.runCurrentOrSelection,
            const SingleActivator(LogicalKeyboardKey.f5): _stateCtrl.runAll,
            const SingleActivator(LogicalKeyboardKey.f10):
                _stateCtrl.runExplainPlan,
            const SingleActivator(LogicalKeyboardKey.escape): () {
              if (_stateCtrl.running) _stateCtrl.cancel();
            },
            const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
                unawaited(_newSqlScript()),
            const SingleActivator(LogicalKeyboardKey.keyS, control: true): () =>
                unawaited(_saveLocalSqlFile()),
            const SingleActivator(
              LogicalKeyboardKey.keyS,
              control: true,
              shift: true,
            ): () =>
                unawaited(_saveLocalSqlFile(saveAs: true)),
            const SingleActivator(LogicalKeyboardKey.keyJ, control: true): () {
              FocusManager.instance.primaryFocus?.unfocus();
              final rawCtrl = _monacoCtrl.rawController;
              _monacoCtrl.focus();
              if (rawCtrl != null) {
                unawaited(jumpSnippetPlaceholder(rawCtrl, forward: true));
              }
            },
            const SingleActivator(
              LogicalKeyboardKey.keyJ,
              control: true,
              shift: true,
            ): () {
              FocusManager.instance.primaryFocus?.unfocus();
              final rawCtrl = _monacoCtrl.rawController;
              _monacoCtrl.focus();
              if (rawCtrl != null) {
                unawaited(jumpSnippetPlaceholder(rawCtrl, forward: false));
              }
            },
            const SingleActivator(
              LogicalKeyboardKey.backslash,
              control: true,
            ): () {
              if (_stateCtrl.splitMode == EditorSplitMode.none) {
                _stateCtrl.setSplitMode(EditorSplitMode.vertical);
              } else {
                _stateCtrl.closeSplit();
              }
            },
          },
          child: Focus(
            // No robar el foco con autofocus al árbol de Flutter.
            // Si la página se monta con un snippet o código, el foco debe recaer en Monaco.
            autofocus: false,
            child: Stack(
              children: [
                Column(
                  children: [
                    // Evita que presionar Tab en el editor o en la ventana escape
                    // a recorrer los botones de la toolbar en lugar de quedarse en el editor.
                    FocusTraversalGroup(
                      descendantsAreFocusable: false,
                      child: SqlExecutorToolbar(
                        ambiente: _stateCtrl.ambiente,
                        onAmbienteChanged: (v) {
                          _stateCtrl.setAmbiente(v);
                          widget.onAmbienteChanged(v);
                        },
                        statement: stmt,
                        running: _stateCtrl.running,
                        onExecuteCurrent: _stateCtrl.runCurrentOrSelection,
                        onExecuteAll: _stateCtrl.runAll,
                        onExplainPlan: _stateCtrl.runExplainPlan,
                        onCancel: _stateCtrl.cancel,
                        onClearOutput: () => unawaited(_confirmClearOutput()),
                        onNewFile: () => unawaited(_newSqlScript()),
                        onOpenFile: () => unawaited(_openLocalSqlFile()),
                        onSaveFile: () => unawaited(_saveLocalSqlFile()),
                        onSaveFileAs: () =>
                            unawaited(_saveLocalSqlFile(saveAs: true)),
                        onRevealInExplorer: _stateCtrl.currentFilePath != null
                            ? () => unawaited(
                                BackupService.revealInExplorer(
                                  _stateCtrl.currentFilePath!,
                                ),
                              )
                            : null,
                        currentFilePath: _stateCtrl.currentFilePath,
                        hasPendingChanges: _stateCtrl.hasPendingChanges,
                        onCommit: _stateCtrl.commit,
                        onRollback: _stateCtrl.rollback,
                        onResumeSnippet: () {
                          FocusManager.instance.primaryFocus?.unfocus();
                          final rawCtrl = _monacoCtrl.rawController;
                          _monacoCtrl.focus();
                          if (rawCtrl != null) {
                            unawaited(
                              jumpSnippetPlaceholder(rawCtrl, forward: true),
                            );
                          }
                        },
                        runStartedAt: _stateCtrl.runStartedAt,
                        hasUnexecutedChanges: _stateCtrl.hasUnexecutedChanges,
                        timeoutSeconds: _stateCtrl.timeoutSeconds,
                        onTimeoutChanged: _stateCtrl.setTimeoutSeconds,
                        maxRows: _stateCtrl.maxRows,
                        onMaxRowsChanged: _stateCtrl.setMaxRows,
                        splitMode: _stateCtrl.splitMode,
                        onSplitModeChanged: _stateCtrl.setSplitMode,
                        onStartTour: () => _startSqlTour(isAuto: false),
                        tourAmbienteKey: _tourAmbienteKey,
                        tourExecuteKey: _tourExecuteKey,
                        tourRunAllKey: _tourRunAllKey,
                        tourExplainKey: _tourExplainKey,
                        tourNewFileKey: _tourNewFileKey,
                        tourOpenFileKey: _tourOpenFileKey,
                        tourSaveFileKey: _tourSaveFileKey,
                        tourSaveAsKey: _tourSaveAsKey,
                        tourRevealKey: _tourRevealKey,
                        tourSnippetsKey: _tourSnippetsKey,
                        tourPlantillasKey: _tourPlantillasKey,
                        tourShortcutsKey: _tourShortcutsKey,
                        tourLimitsKey: _tourLimitsKey,
                        tourCommitKey: _tourCommitKey,
                        tourRollbackKey: _tourRollbackKey,
                        tourClearOutputKey: _tourClearOutputKey,
                        tourSplitKey: _tourSplitKey,
                      ),
                    ),
                    _SqlProgressBar(
                      running: _stateCtrl.running,
                      primaryColor: cs.primary,
                    ),
                    Expanded(
                      child: GuidedShowcase(
                        showcaseKey: _tourEditorKey,
                        step: TourCatalog.sqlEditorArea,
                        targetPadding: EdgeInsets.zero,
                        child: IgnorePointer(
                          ignoring: TourService.instance.isTourActive,
                          child: _buildWorkspace(isDark),
                        ),
                      ),
                    ),
                    GuidedShowcase(
                      showcaseKey: _tourResultsKey,
                      step: TourCatalog.sqlResultsArea,
                      targetPadding: EdgeInsets.zero,
                      child: SqlExecutorStatusBar(
                        cursorLine: _stateCtrl.cursorLine,
                        cursorCol: _stateCtrl.cursorCol,
                        statementCount: _stateCtrl.statements.length,
                        statement: stmt,
                        running: _stateCtrl.running,
                        lastEntry: _stateCtrl.log.isNotEmpty
                            ? _stateCtrl.log.last
                            : null,
                        ambiente: _stateCtrl.ambiente,
                        currentFilePath: _stateCtrl.currentFilePath,
                        isDirty: _isDirty,
                      ),
                    ),
                  ],
                ),
                TourWelcomeAnchor(
                  showcaseKey: _tourWelcomeKey,
                  step: TourCatalog.welcomeSqlExecutor,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Barra de progreso animada que se muestra durante ejecuciones SQL activas.
class _SqlProgressBar extends StatelessWidget {
  const _SqlProgressBar({required this.running, required this.primaryColor});

  final bool running;
  final Color primaryColor;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      height: running ? 2.0 : 0.0,
      child: running
          ? LinearProgressIndicator(
              backgroundColor: Colors.transparent,
              valueColor: AlwaysStoppedAnimation<Color>(primaryColor),
              minHeight: 2,
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Área central de trabajo: Editor Monaco junto al panel flotante de resultados/salida.
class _SqlEditorWorkspace extends StatefulWidget {
  const _SqlEditorWorkspace({
    required this.monacoCtrl,
    required this.monacoCtrl2,
    required this.stateCtrl,
    required this.resultTabCtrl,
    required this.isDark,
    required this.onGenerateDml,
    this.onJumpToError,
    this.initialSnippet,
    this.onSave,
    this.onSaveAs,
    this.onCodeChanged,
  });

  final MonacoEditorController monacoCtrl;
  final MonacoEditorController monacoCtrl2;
  final SqlExecutorStateController stateCtrl;
  final TabController resultTabCtrl;
  final bool isDark;
  final String? initialSnippet;
  final ValueChanged<List<int>> onGenerateDml;
  final void Function(int line, int col)? onJumpToError;
  final VoidCallback? onSave;
  final VoidCallback? onSaveAs;
  final ValueChanged<String>? onCodeChanged;

  @override
  State<_SqlEditorWorkspace> createState() => _SqlEditorWorkspaceState();
}

class _SqlEditorWorkspaceState extends State<_SqlEditorWorkspace> {
  Offset? _detachedPosition;
  double _detachedWidth = 720;
  double _detachedHeight = 380;
  bool _isSyncing = false;

  void _onWindowDrag(Offset delta, Size workspaceSize) {
    setState(() {
      final current =
          _detachedPosition ??
          Offset(
            (workspaceSize.width - _detachedWidth).clamp(
                  20.0,
                  double.infinity,
                ) /
                2,
            (workspaceSize.height - _detachedHeight).clamp(
                  20.0,
                  double.infinity,
                ) /
                2,
          );
      final maxX = (workspaceSize.width - 120).clamp(0.0, double.infinity);
      final maxY = (workspaceSize.height - 60).clamp(0.0, double.infinity);
      _detachedPosition = Offset(
        (current.dx + delta.dx).clamp(0.0, maxX),
        (current.dy + delta.dy).clamp(0.0, maxY),
      );
    });
  }

  void _onResizeDrag(DragUpdateDetails details) {
    setState(() {
      _detachedWidth = (_detachedWidth + details.delta.dx).clamp(360.0, 1600.0);
      _detachedHeight = (_detachedHeight + details.delta.dy).clamp(
        180.0,
        900.0,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final stateCtrl = widget.stateCtrl;
    final isDark = widget.isDark;
    final monacoCtrl = widget.monacoCtrl;
    final monacoCtrl2 = widget.monacoCtrl2;
    final resultTabCtrl = widget.resultTabCtrl;
    final onGenerateDml = widget.onGenerateDml;
    final onJumpToError = widget.onJumpToError;
    final onSave = widget.onSave;
    final onSaveAs = widget.onSaveAs;

    return LayoutBuilder(
      builder: (context, constraints) {
        final workspaceSize = constraints.biggest;
        final isDetached = stateCtrl.resultsPanelDetached;
        final isPinned = stateCtrl.resultsPanelPinned;
        final isVisible = stateCtrl.resultsPanelVisible;

        final pos =
            _detachedPosition ??
            Offset(
              ((workspaceSize.width - _detachedWidth) / 2).clamp(
                12.0,
                double.infinity,
              ),
              ((workspaceSize.height - _detachedHeight) / 2).clamp(
                12.0,
                double.infinity,
              ),
            );

        return Stack(
          fit: StackFit.expand,
          children: [
            EditorSplitContainer(
              splitMode: stateCtrl.splitMode,
              ratio: stateCtrl.splitRatio,
              onRatioChanged: stateCtrl.setSplitRatio,
              onCloseSecondary: stateCtrl.closeSplit,
              primaryChild: MonacoEditorWidget(
                controller: monacoCtrl,
                initialCode: stateCtrl.text,
                initialSnippet: widget.initialSnippet,
                language: 'plsql',
                darkTheme: isDark,
                ambiente: stateCtrl.ambiente,
                autofocus: true,
                onChanged: (code) {
                  stateCtrl.setText(code);
                  widget.onCodeChanged?.call(code);
                  if (stateCtrl.splitMode != EditorSplitMode.none &&
                      !_isSyncing) {
                    _isSyncing = true;
                    monacoCtrl2.setText(code);
                    _isSyncing = false;
                  }
                },
                onCursorChanged: (line, col) => stateCtrl.setCursor(line, col),
                onExecuteCurrent: stateCtrl.runCurrentOrSelection,
                onExecuteAll: stateCtrl.runAll,
                onExplainPlan: stateCtrl.runExplainPlan,
                onSave: onSave,
                onSaveAs: onSaveAs,
              ),
              secondaryBuilder: (context) => MonacoEditorWidget(
                controller: monacoCtrl2,
                initialCode: stateCtrl.text,
                language: 'plsql',
                darkTheme: isDark,
                ambiente: stateCtrl.ambiente,
                onChanged: (code) {
                  stateCtrl.setText(code);
                  widget.onCodeChanged?.call(code);
                  if (!_isSyncing) {
                    _isSyncing = true;
                    monacoCtrl.setText(code);
                    _isSyncing = false;
                  }
                },
                onCursorChanged: (line, col) => stateCtrl.setCursor(line, col),
                onExecuteCurrent: stateCtrl.runCurrentOrSelection,
                onExecuteAll: stateCtrl.runAll,
                onExplainPlan: stateCtrl.runExplainPlan,
                onSave: onSave,
                onSaveAs: onSaveAs,
              ),
            ),
            // Modo acoplado (anclado al borde inferior)
            if (!isDetached) ...[
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: SlideUpPanel(
                  visible: isVisible,
                  height: stateCtrl.resultsPanelHeight,
                  child: SizedBox(
                    height: stateCtrl.resultsPanelHeight,
                    child: TapRegion(
                      groupId: 'sql_results_panel',
                      onTapOutside: (_) {
                        if (!isPinned && isVisible) {
                          stateCtrl.setResultsPanelVisible(false);
                        }
                      },
                      child: SqlExecutorResultsPanel(
                        tabController: resultTabCtrl,
                        visible: isVisible,
                        height: stateCtrl.resultsPanelHeight,
                        onHeightChanged: stateCtrl.setResultsPanelHeight,
                        onToggleVisible: stateCtrl.toggleResultsPanel,
                        results: stateCtrl.results,
                        selectedResultIndex: stateCtrl.selectedResultIndex,
                        onSelectResult: stateCtrl.selectResult,
                        log: stateCtrl.log,
                        httpTraces: stateCtrl.httpTraces,
                        explainNodes: stateCtrl.explainNodes,
                        explainText: stateCtrl.lastExplainResult?.text,
                        maxRows: stateCtrl.maxRows,
                        onMaxRowsChanged: stateCtrl.setMaxRows,
                        onGenerateDml: onGenerateDml,
                        onReplay: (e) {
                          monacoCtrl.insertTextAtCursor(e.statementPreview);
                        },
                        onJumpToError: onJumpToError,
                        onClearLog: stateCtrl.clearLog,
                        onClearHttpTraces: stateCtrl.clearHttpTraces,
                        isDetached: false,
                        onToggleDetached: stateCtrl.toggleResultsPanelDetached,
                        isPinned: isPinned,
                        onTogglePinned: stateCtrl.toggleResultsPanelPinned,
                        onLoadMore: () => stateCtrl.loadMoreRows(),
                        isLoadingMore: stateCtrl.loadingMore,
                      ),
                    ),
                  ),
                ),
              ),
              if (!isVisible)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 12,
                  child: SqlExecutorCollapsedHandle(
                    onExpand: () => stateCtrl.setResultsPanelVisible(true),
                    lastResult: stateCtrl.lastResult,
                  ),
                ),
            ],
            // Modo desacoplado (ventana flotante libre dentro del workspace)
            if (isDetached && isVisible)
              Positioned(
                left: pos.dx,
                top: pos.dy,
                width: _detachedWidth.clamp(320.0, workspaceSize.width),
                height: _detachedHeight.clamp(160.0, workspaceSize.height),
                child: TapRegion(
                  groupId: 'sql_results_panel',
                  onTapOutside: (_) {
                    if (!isPinned && isVisible) {
                      stateCtrl.setResultsPanelVisible(false);
                    }
                  },
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: SqlExecutorResultsPanel(
                          tabController: resultTabCtrl,
                          visible: true,
                          height: _detachedHeight,
                          onHeightChanged: (h) =>
                              setState(() => _detachedHeight = h),
                          onToggleVisible: () =>
                              stateCtrl.setResultsPanelVisible(false),
                          results: stateCtrl.results,
                          selectedResultIndex: stateCtrl.selectedResultIndex,
                          onSelectResult: stateCtrl.selectResult,
                          log: stateCtrl.log,
                          httpTraces: stateCtrl.httpTraces,
                          explainNodes: stateCtrl.explainNodes,
                          explainText: stateCtrl.lastExplainResult?.text,
                          maxRows: stateCtrl.maxRows,
                          onMaxRowsChanged: stateCtrl.setMaxRows,
                          onGenerateDml: onGenerateDml,
                          onReplay: (e) {
                            monacoCtrl.insertTextAtCursor(e.statementPreview);
                          },
                          onJumpToError: onJumpToError,
                          onClearLog: stateCtrl.clearLog,
                          onClearHttpTraces: stateCtrl.clearHttpTraces,
                          isDetached: true,
                          onToggleDetached:
                              stateCtrl.toggleResultsPanelDetached,
                          isPinned: isPinned,
                          onTogglePinned: stateCtrl.toggleResultsPanelPinned,
                          onLoadMore: () => stateCtrl.loadMoreRows(),
                          isLoadingMore: stateCtrl.loadingMore,
                          onHeaderDrag: (delta) =>
                              _onWindowDrag(delta, workspaceSize),
                        ),
                      ),
                      // Tirador para redimensionar en esquina inferior derecha
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onPanUpdate: _onResizeDrag,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.resizeDownRight,
                            child: Container(
                              width: 18,
                              height: 18,
                              alignment: Alignment.bottomRight,
                              padding: const EdgeInsets.all(3),
                              child: Icon(
                                Icons.filter_list_rounded,
                                size: 12,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant
                                    .withValues(alpha: 0.5),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (isDetached && !isVisible)
              Positioned(
                left: 12,
                right: 12,
                bottom: 12,
                child: SqlExecutorCollapsedHandle(
                  onExpand: () => stateCtrl.setResultsPanelVisible(true),
                  lastResult: stateCtrl.lastResult,
                ),
              ),
          ],
        );
      },
    );
  }
}

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_mobx/flutter_mobx.dart';
import 'package:mobx/mobx.dart' show reaction, ReactionDisposer;
import 'package:window_manager/window_manager.dart';
import '../models/procedimiento.dart';
import '../providers/procedimientos_provider.dart';
import '../services/backup_service.dart';
import '../services/connection_status_service.dart';
import '../services/copilot_acp_session.dart';
import '../services/copilot_config_service.dart';
import '../services/editor_draft_service.dart';
import '../services/local_file_service.dart';
import '../services/schema_service.dart';
import '../services/session_service.dart';
import '../services/single_instance_service.dart';
import '../services/sirweb_service.dart';
import '../services/tour_service.dart';
import '../widgets/ambiente_selector.dart';
import '../widgets/app_tab.dart';
import '../widgets/code_editor_panel.dart';
import '../widgets/config_badge.dart';
import '../widgets/connection_alert.dart';
import '../widgets/connection_indicator.dart';
import '../widgets/constellation_background.dart';
import '../widgets/_editor_themes.dart';
import '../widgets/guided_tour/tour_catalog.dart';
import '../widgets/guided_tour/tour_host.dart';
import '../widgets/guided_tour/tour_overlay_scope.dart';
import '../widgets/guided_tour/tour_tooltip_card.dart';
import '../widgets/new_object_dialog.dart';
import '../widgets/new_procedure_dialog.dart';
import '../widgets/notes/note_editor_window.dart';
import '../widgets/notes/notes_manager_overlay.dart';
import '../widgets/notifications/notifications_popover.dart';
import '../services/notification_service.dart';
import '../widgets/object_source_page.dart';
import '../widgets/schema_command_palette.dart';
import '../widgets/schema_sidebar.dart';
import '../widgets/schema_status_overlay.dart';
import '../widgets/app_console.dart';
import '../widgets/app_toast.dart';
import '../widgets/dynamic_backup_dialog.dart';
import '../widgets/procedure_env_status_dialog.dart';
import '../widgets/search_tab_view.dart';
import '../widgets/simple_text_editor_page.dart';
import '../widgets/source_tab_controller.dart';
import '../widgets/server_config_dialog.dart';
import '../widgets/git_repository_config_dialog.dart';
import '../widgets/copilot/copilot_config_dialog.dart';
import '../widgets/usuario_dialog.dart';
import '../widgets/deploy_ticket/azure_devops_auth_dialog.dart';
import '../widgets/deploy_ticket/deploy_tickets_browser_dialog.dart';
import '../widgets/plantillas/plantillas_browser_dialog.dart';
import 'bulk_backup_page.dart';
import 'batch_transfer_page.dart';
import 'env_diff_page.dart';
import 'paste_diff_page.dart';
import 'sql_executor_page.dart';
import 'transfer_dialog.dart';

part '_usuario_button.dart';
part '_main_tab_bar.dart';
part '_screen_transitions.dart';
part '_shortcuts_dialog.dart';

class MainScreen extends StatefulWidget {
  final String? initialFilePath;

  const MainScreen({super.key, this.initialFilePath});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> with WindowListener {
  final List<AppTab> _tabs = [AppTab()];
  int _activeTab = 0;
  int? _loadingTabIndex;
  bool _syncingActiveTab = false;
  bool _closePromptOpen = false;
  bool _schemaSidebarOpen = false;
  double _sidebarWidth = 290.0;
  static const _minSidebarW = 180.0;
  static const _maxSidebarW = 540.0;
  late ReactionDisposer _tabReaction;
  StreamSubscription<String>? _filePathSub;
  StreamSubscription<void>? _focusSub;
  final Set<int> _togglingTabs = {};
  // Tabs whose editor is suspended (WebView2 removed) during diff navigation
  final Set<int> _suspendedTabs = {};

  // Claves de Showcase del shell principal (bienvenida + un paso por control)
  // y registro de starters por tabId.
  final GlobalKey _tourWelcomeKey = GlobalKey();
  final GlobalKey _tourConnectionKey = GlobalKey();
  final GlobalKey _tourSchemaTreeKey = GlobalKey();
  final GlobalKey _tourSchemaQuickSearchKey = GlobalKey();
  final GlobalKey _tourDocumentMenuKey = GlobalKey();
  final GlobalKey _tourNewObjectWizardKey = GlobalKey();
  final GlobalKey _tourExecutePlsqlKey = GlobalKey();
  final GlobalKey _tourSqlExecutorKey = GlobalKey();
  final GlobalKey _tourBatchTransferKey = GlobalKey();
  final GlobalKey _tourBulkBackupKey = GlobalKey();
  final GlobalKey _tourPasteDiffKey = GlobalKey();
  final GlobalKey _tourDeployTicketsKey = GlobalKey();
  final GlobalKey _tourTemplatesCatalogKey = GlobalKey();
  final GlobalKey _tourNotesKey = GlobalKey();
  final GlobalKey _tourNotificationsKey = GlobalKey();
  final GlobalKey _tourAppConsoleKey = GlobalKey();
  final GlobalKey _tourUserKey = GlobalKey();
  final GlobalKey _tourSessionRestoreKey = GlobalKey();
  final GlobalKey _tourThemeSelectorKey = GlobalKey();
  final GlobalKey _tourServerConfigKey = GlobalKey();
  final GlobalKey _tourGitConfigKey = GlobalKey();
  final GlobalKey _tourShortcutsKey = GlobalKey();
  final GlobalKey _tourHelpKey = GlobalKey();
  final GlobalKey _tourTabBarKey = GlobalKey();
  final Map<int, VoidCallback> _tabTourStarters = {};

  // LRU list of tab IDs kept alive in the IndexedStack (search tabs only)
  final List<int> _lruTabIds = [];
  static const _maxLiveSearchTabs = 5;

  Timer? _sessionSaveDebounceTimer;

  /// Programa el guardado de la sesión de pestañas abiertas de manera preventiva
  /// evitando escrituras excesivas ante tipeo continuo.
  void _scheduleSaveSession({
    Duration delay = const Duration(milliseconds: 300),
  }) {
    _sessionSaveDebounceTimer?.cancel();
    _sessionSaveDebounceTimer = Timer(delay, () {
      if (!mounted) return;
      unawaited(SessionService.saveSession(tabs: _tabs, activeTab: _activeTab));
    });
  }

  /// Máximo de pestañas abiertas simultáneamente.
  static const _maxTabs = 18;

  bool get _canAddTab => _tabs.length < _maxTabs;

  /// Devuelve true si se puede abrir una pestaña más; si no, avisa al usuario.
  bool _ensureTabSlot() {
    if (_canAddTab) return true;
    AppToast.warning(
      'Máximo de $_maxTabs pestañas abiertas. Cerrá alguna para continuar.',
      duration: const Duration(seconds: 3),
    );
    return false;
  }

  void _markTabLive(int index) {
    final id = _tabs[index].tabId;
    _lruTabIds.remove(id);
    _lruTabIds.add(id);
    while (_lruTabIds.length > _maxLiveSearchTabs) {
      _lruTabIds.removeAt(0);
    }
  }

  bool _isLive(AppTab tab) {
    return tab.procedimiento != null ||
        tab.inSourceViewMode || // los tabs de fuente siempre viven en el stack
        tab.loading ||
        _lruTabIds.contains(tab.tabId);
  }

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.setPreventClose(true);
    unawaited(windowManager.setTitle('Sirweb Studio'));
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    // Handler global para abrir fuentes como tab desde contextos que no son
    // descendientes del SourceTabController (diálogos en el root navigator).
    SourceTabController.registerGlobal(_addSourceTab);
    DynamicProcedureTabController.registerGlobal(_openDynamicProcedureTab);
    _markTabLive(0);
    // Cargar estado de recorridos guiados y disparar el tour inicial si aplica
    unawaited(_initGuidedTours());
    // Restaurar sesión de pestañas previa estilo Notepad++
    unawaited(_restoreSavedSession());
    final initialFilePath = widget.initialFilePath;
    if (initialFilePath != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_openInitialFile(initialFilePath));
      });
    }
    // Una segunda instancia (lanzada p. ej. vía "Abrir con") reenvía su
    // archivo aquí en vez de abrir otra ventana.
    _filePathSub = SingleInstanceService.filePathRequests.stream.listen((path) {
      unawaited(_bringToFront());
      unawaited(_openInitialFile(path));
    });
    _focusSub = SingleInstanceService.focusRequests.stream.listen((_) {
      unawaited(_bringToFront());
    });
    // Monitoreo de conectividad para el indicador de la barra superior.
    unawaited(ConnectionStatusService.instance.start());
    // Precargar en segundo plano sesión de Copilot CLI, modelos y MCPs para
    // que el chat de Work Items abra de inmediato sin bloquearse validando.
    unawaited(CopilotConfigService.instance.warmUp());
    // Iniciar servicio de notificaciones en tiempo real si hay usuario configurado
    if (procedimientosProvider.cdUsuario.isNotEmpty) {
      unawaited(
        NotificationService.instance.start(
          user: procedimientosProvider.cdUsuario,
        ),
      );
    }
    NotificationService.instance.onOpenNoteRequested = (noteId) {
      if (!mounted) return;
      showNotesManager(context);
    };
    NotificationService.instance.onAuthRenewalRequested = (notif) {
      if (!mounted) return;
      unawaited(
        AzureDevOpsAuthDialog.show(
          context,
          renewalReason: notif.message.isNotEmpty ? notif.message : notif.title,
        ),
      );
    };
    NotificationService.instance.onOpenAzureDevOpsWorkItemRequested =
        (workItemId, ticketId) {
          if (!mounted) return;
          showDeployTicketsBrowser(
            context,
            initialSection: DeployBrowserSection.tickets,
            initialWorkItemId: workItemId,
          );
        };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      procedimientosProvider.cargarConfiguraciones();
    });
    // Prompt for user on first launch if not set
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && procedimientosProvider.cdUsuario.isEmpty) {
        AppToast.warningWithAction(
          'Sin usuario configurado',
          actionLabel: 'Configurar →',
          onAction: () {
            if (mounted) _showUsuarioDialog(context);
          },
        );
      }
    });
    _tabReaction = reaction(
      (_) => (
        procedimientosProvider.procedimientoActual,
        procedimientosProvider.cargandoEditor,
        procedimientosProvider.error,
      ),
      (state) {
        if (!mounted) return;
        if (_syncingActiveTab) return;
        // Only handle explicit tracked loads (ambiente change, new procedure).
        // onSelect manages its own lifecycle via async/await.
        if (_loadingTabIndex == null) return;
        final proc = state.$1;
        final loading = state.$2;
        final error = state.$3;
        // Use the tab that initiated the load; fall back to the active tab.
        final targetIndex = _loadingTabIndex ?? _activeTab;
        if (targetIndex >= _tabs.length) return;
        // If load failed (null proc, no longer loading) and the tab was waiting, clear it
        if (proc == null &&
            !loading &&
            error != null &&
            _tabs[targetIndex].loading) {
          final procCode = _tabs[targetIndex].procedimiento?.cdProcedimiento;
          final amb = _tabs[targetIndex].ambiente;
          _loadingTabIndex = null;
          setState(() {
            _tabs[targetIndex].procedimiento = null;
            _tabs[targetIndex].loading = false;
          });
          // Si el fallo fue de red no se puede afirmar que el procedimiento
          // no exista: mostrar el error real de conexión.
          AppToast.error(
            (procCode != null && !procedimientosProvider.errorDeConexion)
                ? '$procCode no existe en $amb'
                : error,
            duration: const Duration(seconds: 4),
          );
          return;
        }
        if (proc == null) return;
        // Only update the tab when the load finishes, never while it is in progress.
        if (loading) return;
        _loadingTabIndex = null;
        final target = _tabs[targetIndex];
        setState(() {
          target.procedimiento = proc;
          target.currentEditorCode = proc.deTexto;
          target.loading = false;
        });
        _scheduleSaveSession(delay: Duration.zero);
      },
    );
  }

  @override
  void dispose() {
    _sessionSaveDebounceTimer?.cancel();
    windowManager.removeListener(this);
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _tabReaction();
    unawaited(_filePathSub?.cancel());
    unawaited(_focusSub?.cancel());
    unawaited(CopilotAcpSession.instance.dispose());
    for (final tab in _tabs) {
      tab.searchState.dispose();
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    if (_closePromptOpen) return;
    _sessionSaveDebounceTimer?.cancel();

    final restoreEnabled = await SessionService.isRestoreEnabled();
    if (restoreEnabled) {
      // Hot Exit estilo Notepad++: persiste todas las pestañas y borradores sin interrumpir
      await SessionService.saveSession(tabs: _tabs, activeTab: _activeTab);
      await CopilotAcpSession.instance.dispose();
      SchemaService.instance.dispose();
      exit(0);
    }

    final dirtyTabs = _tabs.where((tab) {
      if (!tab.isDirty) return false;
      return tab.procedimiento != null ||
          tab.inSourceViewMode ||
          tab.inSqlExecutorMode;
    }).toList();

    if (dirtyTabs.isNotEmpty) {
      if (!mounted) return;
      _closePromptOpen = true;
      final names = dirtyTabs.map((tab) => _tabDisplayLabel(tab)).toList();
      final itemsSummary = names.take(5).map((n) => '• $n').join('\n');
      final moreCount = names.length - 5;
      final message = names.length == 1
          ? '${names.first} tiene cambios sin guardar.\n¿Descartarlos y salir de la aplicación?'
          : 'Hay ${names.length} editores con cambios sin guardar:\n\n$itemsSummary'
                '${moreCount > 0 ? '\n• ... y $moreCount más' : ''}\n\n'
                '¿Descartar los cambios y salir de la aplicación?';

      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(message),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Seguir editando'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Descartar y salir'),
            ),
          ],
        ),
      );
      _closePromptOpen = false;
      if (discard != true || !mounted) return;
    }
    // Al salir sin restauración habilitada, aseguramos limpiar la sesión
    await SessionService.clearSession();
    // windowManager.destroy() calls PostQuitMessage(0) which terminates the
    // entire Win32 message loop — if desktop_multi_window sub-windows close
    // while that races, the whole process dies. exit(0) is sufficient and
    // avoids the PostQuitMessage path entirely.
    await CopilotAcpSession.instance.dispose();
    SchemaService.instance.dispose();
    exit(0);
  }

  Future<void> _initGuidedTours() async {
    await TourService.instance.load();
    if (!mounted) return;
    if (!TourService.instance.shouldAutoStart(TourScope.mainShell)) return;
    // Esperar brevemente a que la barra y pestañas iniciales terminen su layout.
    Future.delayed(const Duration(milliseconds: 650), () {
      if (!mounted) return;
      _startMainShellTour(isAuto: true);
    });
  }

  void _startMainShellTour({bool isAuto = false}) {
    if (!mounted) return;
    TourService.instance.startTour(
      scope: TourScope.mainShell,
      keys: [
        _tourWelcomeKey,
        _tourConnectionKey,
        _tourSchemaTreeKey,
        _tourSchemaQuickSearchKey,
        _tourDocumentMenuKey,
        _tourNewObjectWizardKey,
        _tourExecutePlsqlKey,
        _tourSqlExecutorKey,
        _tourBatchTransferKey,
        _tourBulkBackupKey,
        _tourPasteDiffKey,
        _tourDeployTicketsKey,
        _tourTemplatesCatalogKey,
        _tourNotesKey,
        _tourNotificationsKey,
        _tourAppConsoleKey,
        _tourUserKey,
        _tourSessionRestoreKey,
        _tourThemeSelectorKey,
        _tourServerConfigKey,
        _tourGitConfigKey,
        _tourShortcutsKey,
        _tourHelpKey,
        _tourTabBarKey,
      ],
      isAuto: isAuto,
    );
  }

  // Global shortcut handler — fires even when Monaco/WebView2 has focus
  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    // Si hay un tour activo, Esc cierra el recorrido y las flechas navegan.
    if (TourService.instance.isTourActive) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        TourService.instance.dismissTour();
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight ||
          event.logicalKey == LogicalKeyboardKey.enter) {
        TourService.instance.nextStep();
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
        TourService.instance.previousStep();
        return true;
      }
      return false;
    }
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed;
    final shift = kb.isShiftPressed;
    if (!ctrl && !shift && event.logicalKey == LogicalKeyboardKey.f1) {
      _showShortcutsHelp(context);
      return true;
    }
    if (ctrl && !shift) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.keyT:
          _addSearchTab();
          return true;
        case LogicalKeyboardKey.keyW:
          _closeTab(_activeTab);
          return true;
        case LogicalKeyboardKey.tab:
          _cycleTab(1);
          return true;
        case LogicalKeyboardKey.keyK:
          _showSchemaCommandPalette(context);
          return true;
        case LogicalKeyboardKey.keyO:
          unawaited(_pickAndOpenLocalFile());
          return true;
        default:
          break;
      }
    }
    if (ctrl && shift) {
      if (event.logicalKey == LogicalKeyboardKey.tab) {
        _cycleTab(-1);
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyN) {
        showNewNoteWindow(context);
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyO) {
        _openBlankDocumentTab();
        return true;
      }
    }
    return false;
  }

  void _goBackToSearch() {
    final tab = _tabs[_activeTab];
    if (tab.isDirty) {
      showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('¿Qué querés hacer con los cambios?'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Cancelar'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop('discard'),
              child: const Text('Descartar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.primary,
                foregroundColor: Theme.of(ctx).colorScheme.onPrimary,
              ),
              onPressed: () => Navigator.of(ctx).pop('save'),
              child: const Text('Guardar y salir'),
            ),
          ],
        ),
      ).then((action) async {
        if (action == 'discard') {
          _doGoBackToSearch();
        } else if (action == 'save') {
          final proc = tab.procedimiento;
          if (proc == null) {
            _doGoBackToSearch();
            return;
          }
          // Save via provider using current in-memory text (best effort)
          _syncingActiveTab = true;
          procedimientosProvider.setAmbiente(tab.ambiente);
          procedimientosProvider.setProcedimientoActual(proc);
          _syncingActiveTab = false;
          // Read current editor text via a fresh fetch — fall back to proc text
          final ok = await procedimientosProvider.guardar(
            deTexto: proc.deTexto,
          );
          if (!mounted) return;
          if (ok) {
            _doGoBackToSearch();
          } else {
            AppToast.error(procedimientosProvider.error ?? 'Error al guardar');
          }
        }
      });
      return;
    }
    _doGoBackToSearch();
  }

  // Returns the editor's current text holder (used by save-and-exit flow)
  // ignore: unused_element
  dynamic _editorKeyFor(AppTab tab) => null;

  void _doGoBackToSearch() {
    setState(() {
      final tab = _tabs[_activeTab];
      tab.procedimiento = null;
      tab.loading = false;
      tab.isDirty = false;
    });
    procedimientosProvider.setProcedimientoActual(null);
  }

  Future<void> _compileTabProcedure(AppTab tab, String code) async {
    final proc = tab.procedimiento;
    if (proc == null) return;
    if (tab.localFilePath != null) {
      AppToast.info('Compilar no está disponible para archivos locales');
      return;
    }
    if (procedimientosProvider.cdUsuario.trim().isEmpty) {
      if (!mounted) return;
      _showUsuarioDialog(
        context,
        onSaved: () => unawaited(_compileTabProcedure(tab, code)),
      );
      throw Exception('Usuario requerido');
    }
    _syncingActiveTab = true;
    procedimientosProvider.setAmbiente(tab.ambiente);
    procedimientosProvider.setProcedimientoActual(proc);
    _syncingActiveTab = false;

    final ok = await procedimientosProvider.compilar(deTexto: code);
    if (!mounted) return;
    final compileErrors = procedimientosProvider.lastCompileErrors;
    if (!ok && compileErrors.isNotEmpty) {
      // Compilación con errores — el editor los mostrará en el panel
      return;
    }
    if (!ok) {
      final err = procedimientosProvider.error ?? 'Error al compilar';
      AppToast.error(err);
      throw Exception(err);
    }
    // Compiló OK — actualizar tab con la nueva versión guardada en el servidor
    setState(() {
      tab.procedimiento =
          procedimientosProvider.procedimientoActual ??
          proc.copyWith(deTexto: code);
      tab.isDirty = false;
    });
    AppToast.success(
      procedimientosProvider.mensaje ?? 'Compilado correctamente',
      duration: const Duration(seconds: 2),
    );
  }

  Future<void> _saveTabProcedure(AppTab tab, String code) async {
    final proc = tab.procedimiento;
    if (proc == null) return;
    if (tab.localFilePath != null) {
      try {
        await File(tab.localFilePath!).writeAsString(code);
      } on IOException {
        if (mounted) AppToast.error('No se pudo guardar el archivo en disco');
        return;
      }
      if (!mounted) return;
      setState(() {
        tab.procedimiento = proc.copyWith(deTexto: code);
        tab.isDirty = false;
      });
      AppToast.success(
        'Guardado en disco',
        duration: const Duration(seconds: 2),
      );
      return;
    }
    // Require a registered user before saving
    if (procedimientosProvider.cdUsuario.trim().isEmpty) {
      if (!mounted) return;
      _showUsuarioDialog(
        context,
        onSaved: () => unawaited(_saveTabProcedure(tab, code)),
      );
      throw Exception('Usuario requerido');
    }
    // Sync provider to this tab's context
    _syncingActiveTab = true;
    procedimientosProvider.setAmbiente(tab.ambiente);
    procedimientosProvider.setProcedimientoActual(proc);
    _syncingActiveTab = false;

    final ok = await procedimientosProvider.guardar(deTexto: code);
    if (!mounted) return;
    if (!ok) {
      final compileErrors = procedimientosProvider.lastCompileErrors;
      if (compileErrors.isNotEmpty) {
        // Compilación con errores — el editor los mostrará; no lanzar excepción
        AppToast.warning(
          '${compileErrors.length} error(es) de compilación Oracle',
          duration: const Duration(seconds: 4),
        );
        return; // _saveCurrentDocument leerá lastCompileErrors en el success path
      }
      final err = procedimientosProvider.error ?? 'Error al guardar';
      AppToast.error(err);
      throw Exception(err);
    }
    // Update cached proc with latest version from provider
    setState(() {
      tab.procedimiento =
          procedimientosProvider.procedimientoActual ??
          proc.copyWith(deTexto: code);
      tab.isDirty = false;
    });
    AppToast.success(
      procedimientosProvider.mensaje ?? 'Guardado correctamente',
      duration: const Duration(seconds: 2),
    );
  }

  void _activateTab(int index) {
    if (_activeTab == index) return;
    setState(() => _activeTab = index);
    _markTabLive(index);
    final tab = _tabs[index];
    _syncingActiveTab = true;
    procedimientosProvider.setProcedimientoActual(tab.procedimiento);
    procedimientosProvider.setAmbiente(tab.ambiente);
    _syncingActiveTab = false;
    _scheduleSaveSession();
  }

  void _closeTab(int index) {
    if (_tabs.length <= 1) return;
    final tab = _tabs[index];
    if (tab.isDirty && tab.inSourceViewMode) {
      final source = tab.sourceViewer!;
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${source.name} tiene cambios sin guardar.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Seguir editando'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Descartar y cerrar'),
            ),
          ],
        ),
      ).then((discard) {
        if (discard == true && mounted) _doCloseTab(index);
      });
      return;
    }
    if (tab.isDirty && tab.inSqlExecutorMode) {
      showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${_tabDisplayLabel(tab)} tiene cambios sin guardar.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Cancelar'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).brightness == Brightness.dark
                    ? Colors.red.shade300
                    : Colors.red.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop('discard'),
              child: const Text('Descartar y cerrar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.primary,
                foregroundColor: Theme.of(ctx).colorScheme.onPrimary,
              ),
              onPressed: () => Navigator.of(ctx).pop('save'),
              child: const Text('Guardar y cerrar'),
            ),
          ],
        ),
      ).then((action) async {
        if (action == 'discard') {
          _doCloseTab(index);
        } else if (action == 'save') {
          final code = tab.currentEditorCode ?? '';
          final savedPath = await LocalFileService.saveFile(
            content: code,
            currentPath: tab.localFilePath,
            defaultFileName: 'script.sql',
            dialogTitle: 'Guardar script',
            allowedExtensions: const ['sql', 'txt', 'pls'],
          );
          if (!mounted) return;
          if (savedPath != null) {
            tab.localFilePath = savedPath;
            tab.isDirty = false;
            _doCloseTab(index);
          }
        }
      });
      return;
    }
    final inEditor = tab.procedimiento != null;
    if (tab.isDirty && inEditor) {
      showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('${_tabDisplayLabel(tab)} tiene cambios sin guardar.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Cancelar'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).brightness == Brightness.dark
                    ? Colors.red.shade300
                    : Colors.red.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop('discard'),
              child: const Text('Descartar y cerrar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.primary,
                foregroundColor: Theme.of(ctx).colorScheme.onPrimary,
              ),
              onPressed: () => Navigator.of(ctx).pop('save'),
              child: const Text('Guardar y cerrar'),
            ),
          ],
        ),
      ).then((action) async {
        if (action == 'discard') {
          _doCloseTab(index);
        } else if (action == 'save') {
          final proc = tab.procedimiento!;
          _syncingActiveTab = true;
          procedimientosProvider.setAmbiente(tab.ambiente);
          procedimientosProvider.setProcedimientoActual(proc);
          _syncingActiveTab = false;
          final ok = await procedimientosProvider.guardar(
            deTexto: proc.deTexto,
          );
          if (!mounted) return;
          if (ok) {
            _doCloseTab(index);
          } else {
            AppToast.error(procedimientosProvider.error ?? 'Error al guardar');
          }
        }
      });
      return;
    }
    _doCloseTab(index);
  }

  void _doCloseTab(int index) {
    _tabs[index].searchState.dispose();
    _lruTabIds.remove(_tabs[index].tabId);
    setState(() {
      _tabs.removeAt(index);
      if (_activeTab >= _tabs.length) {
        _activeTab = _tabs.length - 1;
      } else if (_activeTab > index) {
        _activeTab--;
      }
    });
    final now = _tabs[_activeTab];
    procedimientosProvider.setProcedimientoActual(now.procedimiento);
    procedimientosProvider.setAmbiente(now.ambiente);

    // Actualiza la sesión guardada para no reabrir pestañas cerradas deliberadamente
    _scheduleSaveSession(delay: Duration.zero);
  }

  void _addSearchTab() {
    if (!_ensureTabSlot()) return;
    setState(() {
      _tabs.add(AppTab());
      _activeTab = _tabs.length - 1;
    });
    _markTabLive(_activeTab);
    procedimientosProvider.setProcedimientoActual(null);
    procedimientosProvider.setAmbiente(_tabs[_activeTab].ambiente);
    _scheduleSaveSession();
  }

  /// Trae la ventana principal al frente (restaura si está minimizada, muestra y enfoca).
  Future<void> _bringToFront() async {
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      await windowManager.show();
      await windowManager.focus();
    } catch (e) {
      debugPrint('[MainScreen] Error al traer ventana al frente: $e');
    }
  }

  /// Abre un documento en blanco para edición local (.txt, .yaml, etc.)
  void _openBlankDocumentTab({String extension = 'txt'}) {
    if (!_ensureTabSlot()) return;
    final ext = extension.startsWith('.') ? extension : '.$extension';
    final synthProc = Procedimiento(
      cdProcedimiento: 'NUEVO_${DateTime.now().microsecondsSinceEpoch}',
      deTexto: '',
      inConfiguracion: 'S',
      version: 0,
      stProcedimiento: '1',
    );
    final tab = AppTab(ambiente: procedimientosProvider.ambiente)
      ..procedimiento = synthProc
      ..localFilePath = 'documento$ext'
      ..currentEditorCode = '';
    setState(() {
      _tabs.add(tab);
      _activeTab = _tabs.length - 1;
    });
    _markTabLive(_activeTab);
    _scheduleSaveSession();
    unawaited(_bringToFront());
  }

  /// Abre un selector de archivos locales que admite scripts SQL, archivos YAML y texto plano.
  Future<void> _pickAndOpenLocalFile() async {
    final opened = await LocalFileService.openFile(
      dialogTitle: 'Abrir archivo local',
      allowedExtensions: const [
        'sql',
        'yaml',
        'yml',
        'txt',
        'pls',
        'pkb',
        'pks',
      ],
    );
    if (opened == null || !mounted) return;
    _openLocalFileTab(opened.path, opened.content);
  }

  /// Abre un archivo local como una nueva pestaña, sin persistir en BD:
  /// - Si es extensión .sql o .pls, abre en el Ejecutor SQL/PL-SQL.
  /// - Si es .txt, .yaml, .yml (u otro texto), abre en SimpleTextEditorPage.
  void _openLocalFileTab(String path, String content) {
    if (!_ensureTabSlot()) return;

    final lowerPath = path.toLowerCase();
    final isSql = lowerPath.endsWith('.sql') || lowerPath.endsWith('.pls');

    final AppTab tab;
    if (isSql) {
      tab = AppTab(ambiente: procedimientosProvider.ambiente)
        ..isSqlExecutor = true
        ..localFilePath = path
        ..currentEditorCode = content;
    } else {
      final synthProc = Procedimiento(
        cdProcedimiento: 'LOCAL_${DateTime.now().microsecondsSinceEpoch}',
        deTexto: content,
        inConfiguracion: 'S',
        version: 0,
        stProcedimiento: '1',
      );
      tab = AppTab(ambiente: procedimientosProvider.ambiente)
        ..procedimiento = synthProc
        ..localFilePath = path
        ..currentEditorCode = content;
    }

    setState(() {
      _tabs.add(tab);
      _activeTab = _tabs.length - 1;
    });
    _markTabLive(_activeTab);
    _scheduleSaveSession();
    unawaited(_bringToFront());
  }

  /// Restaura la sesión previa de pestañas si está habilitada la opción.
  Future<void> _restoreSavedSession() async {
    final session = await SessionService.loadSession();
    if (session == null || session.tabs.isEmpty || !mounted) return;

    final restoredTabs = session.tabs.map((t) => t.toAppTab()).toList();
    for (final tab in restoredTabs) {
      if (tab.procedimiento != null && tab.currentEditorCode != null) {
        unawaited(
          EditorDraftService.save(
            tab.procedimiento!.cdProcedimiento,
            tab.ambiente,
            tab.currentEditorCode!,
          ),
        );
      }
    }

    setState(() {
      _tabs
        ..clear()
        ..addAll(restoredTabs);
      _activeTab = session.activeTab.clamp(0, _tabs.length - 1);
    });

    for (var i = 0; i < _tabs.length; i++) {
      _markTabLive(i);
    }

    final active = _tabs[_activeTab];
    _syncingActiveTab = true;
    procedimientosProvider.setAmbiente(active.ambiente);
    procedimientosProvider.setProcedimientoActual(active.procedimiento);
    _syncingActiveTab = false;
  }

  /// Carga el archivo recibido por línea de comandos (lanzado vía "Abrir con"
  /// de Windows) en la pestaña inicial en blanco.
  Future<void> _openInitialFile(String path) async {
    try {
      final content = await File(path).readAsString();
      if (!mounted) return;
      _openLocalFileTab(path, content);
    } on IOException {
      if (mounted) AppToast.warning('No se pudo leer el archivo seleccionado');
    }
  }

  /// Pestañas de archivo local .txt/.yaml usan el editor simple en vez del
  /// editor de procedimientos dinámicos (sin lógica/toolbar de Oracle).
  bool _isPlainTextTab(AppTab tab) {
    final path = tab.localFilePath;
    if (path == null) return false;
    final name = Uri.file(path).pathSegments.last.toLowerCase();
    return name.endsWith('.txt') ||
        name.endsWith('.yaml') ||
        name.endsWith('.yml');
  }

  /// Nombre de archivo para pestañas locales; código del procedimiento o
  /// nombre del objeto Oracle para las demás (usado en diálogos de confirmación).
  String _tabDisplayLabel(AppTab tab) {
    final path = tab.localFilePath;
    if (path != null) return Uri.file(path).pathSegments.last;
    if (tab.inSourceViewMode && tab.sourceViewer != null) {
      return tab.sourceViewer!.name;
    }
    if (tab.inSqlExecutorMode) {
      return 'Ejecutor SQL (${tab.ambiente})';
    }
    return tab.procedimiento?.cdProcedimiento ?? 'Editor';
  }

  /// Abre un objeto Oracle como tab de visor de fuente.
  /// Si ya existe un tab para ese objeto+ambiente, lo activa en lugar de duplicarlo.
  void _addSourceTab({
    required String name,
    required String objectType,
    required String ambiente,
    int? initialLine,
    String? initialSearchTerm,
  }) {
    // Buscar si ya existe un tab para este objeto
    final existing = _tabs.indexWhere(
      (t) =>
          t.sourceViewer?.name == name &&
          t.sourceViewer?.objectType == objectType &&
          t.sourceViewer?.ambiente == ambiente,
    );
    if (existing >= 0) {
      if (initialLine != null || initialSearchTerm != null) {
        _tabs[existing].sourceViewer = (
          name: name,
          objectType: objectType,
          ambiente: ambiente,
          initialLine: initialLine ?? _tabs[existing].sourceViewer?.initialLine,
          initialSearchTerm:
              initialSearchTerm ??
              _tabs[existing].sourceViewer?.initialSearchTerm,
        );
      }
      _activateTab(existing);
      return;
    }
    if (!_ensureTabSlot()) return;
    final tab = AppTab(ambiente: ambiente)
      ..sourceViewer = (
        name: name,
        objectType: objectType,
        ambiente: ambiente,
        initialLine: initialLine,
        initialSearchTerm: initialSearchTerm,
      );
    setState(() {
      _tabs.add(tab);
      _activeTab = _tabs.length - 1;
    });
    _markTabLive(_activeTab);
    _scheduleSaveSession();
    // No sync provider — los tabs de fuente son independientes del editor
  }

  /// Abre o activa una pestaña del editor para un procedimiento dinámico.
  void _openDynamicProcedureTab({
    required String cdProcedimiento,
    required String ambiente,
  }) {
    final existing = _tabs.indexWhere(
      (tab) =>
          tab.procedimiento?.cdProcedimiento.toUpperCase() ==
              cdProcedimiento.toUpperCase() &&
          tab.ambiente == ambiente,
    );
    if (existing >= 0) {
      _activateTab(existing);
      return;
    }
    if (!_ensureTabSlot()) return;

    final stub = Procedimiento(
      cdProcedimiento: cdProcedimiento,
      deTexto: '',
      inConfiguracion: 'P',
      version: 0,
      stProcedimiento: '1',
    );
    final tab = AppTab(ambiente: ambiente)
      ..procedimiento = stub
      ..loading = true;
    final index = _tabs.length;
    setState(() {
      _tabs.add(tab);
      _activeTab = index;
    });
    _markTabLive(index);
    _loadingTabIndex = index;
    procedimientosProvider.setAmbiente(ambiente);
    unawaited(procedimientosProvider.seleccionar(stub));
  }

  /// Abre el Ejecutor SQL/PL-SQL en un tab nuevo opcionalmente con código inicial, snippet interactivo y ambiente.
  void _addSqlExecutorTab({
    String? initialCode,
    String? initialSnippet,
    String? ambiente,
  }) {
    if (!_ensureTabSlot()) return;
    final targetAmbiente = ambiente ?? _tabs[_activeTab].ambiente;
    final tab = AppTab(ambiente: targetAmbiente)
      ..isSqlExecutor = true
      ..currentEditorCode = initialCode
      ..initialSnippet = initialSnippet;
    setState(() {
      _tabs.add(tab);
      _activeTab = _tabs.length - 1;
    });
    _markTabLive(_activeTab);
    _scheduleSaveSession();
    // No sync provider — independiente del editor de procedimientos.
  }

  /// Abre el asistente unificado para crear nuevos objetos Oracle/SQL.
  Future<void> _openNewObjectWizard({NewObjectType? initialType}) async {
    final ambiente = _tabs[_activeTab].ambiente;
    if (initialType == NewObjectType.dynamicProcedure) {
      procedimientosProvider.setAmbiente(ambiente);
      unawaited(_showNewProcedureDialog(context));
      return;
    }
    final result = await showNewObjectDialog(
      context,
      ambiente: ambiente,
      initialType: initialType,
    );
    if (!mounted || result == null) return;

    switch (result) {
      case NewDynamicProcedureAction(:final ambiente):
        procedimientosProvider.setAmbiente(ambiente);
        unawaited(_showNewProcedureDialog(context));
        break;
      case OpenBlankSqlSheetAction(:final ambiente):
        _addSqlExecutorTab(ambiente: ambiente);
        break;
      case OpenInSqlEditorAction(
        :final code,
        :final ambiente,
        :final snippetCode,
      ):
        _addSqlExecutorTab(
          initialCode: code,
          initialSnippet: snippetCode,
          ambiente: ambiente,
        );
        break;
    }
  }

  void _onTabAmbienteChanged(AppTab tab, String newAmbiente) {
    if (tab.isDirty && tab.inSourceViewMode) {
      final source = tab.sourceViewer!;
      showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambios sin guardar'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${source.name} tiene cambios sin guardar. ¿Descartarlos y cambiar el ambiente?',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Seguir editando'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Descartar'),
            ),
          ],
        ),
      ).then((discard) {
        if (discard == true && mounted) {
          tab.isDirty = false;
          _doTabAmbienteChanged(tab, newAmbiente);
        }
      });
      return;
    }
    if (tab.isDirty && tab.procedimiento != null) {
      showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Cambiar ambiente'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${tab.procedimiento!.cdProcedimiento} tiene cambios sin guardar.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Cancelar'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop('discard'),
              child: const Text('Descartar'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.primary,
                foregroundColor: Theme.of(ctx).colorScheme.onPrimary,
              ),
              onPressed: () => Navigator.of(ctx).pop('save'),
              child: const Text('Guardar y cambiar'),
            ),
          ],
        ),
      ).then((action) async {
        final proc = tab.procedimiento;
        if (proc == null || !mounted) return;
        final oldAmbiente = tab.ambiente;
        if (action == 'discard') {
          await EditorDraftService.clear(proc.cdProcedimiento, oldAmbiente);
          if (!mounted) return;
          tab.isDirty = false;
          tab.currentEditorCode = null;
          tab.reloadRevision++;
          _doTabAmbienteChanged(tab, newAmbiente);
        } else if (action == 'save') {
          final codeToSave = tab.currentEditorCode ?? proc.deTexto;
          _syncingActiveTab = true;
          procedimientosProvider.setAmbiente(oldAmbiente);
          procedimientosProvider.setProcedimientoActual(proc);
          _syncingActiveTab = false;
          final ok = await procedimientosProvider.guardar(deTexto: codeToSave);
          if (!mounted) return;
          if (ok) {
            await EditorDraftService.clear(proc.cdProcedimiento, oldAmbiente);
            if (!mounted) return;
            tab.isDirty = false;
            tab.currentEditorCode = null;
            tab.reloadRevision++;
            _doTabAmbienteChanged(tab, newAmbiente);
          } else {
            AppToast.error(procedimientosProvider.error ?? 'Error al guardar');
          }
        }
      });
      return;
    }
    _doTabAmbienteChanged(tab, newAmbiente);
  }

  void _doTabAmbienteChanged(AppTab tab, String newAmbiente) {
    final proc = tab.procedimiento;
    setState(() {
      tab.ambiente = newAmbiente;
      if (proc != null) {
        // Evitar que SessionService persista código del ambiente anterior
        // bajo el nuevo ambiente mientras se recarga desde el servidor.
        tab.currentEditorCode = null;
      }
    });
    _scheduleSaveSession();
    if (_tabs[_activeTab].tabId != tab.tabId) return;
    procedimientosProvider.setAmbiente(newAmbiente);
    if (proc != null) {
      // Reload the open procedure from the new environment
      _loadingTabIndex = _tabs.indexOf(tab);
      setState(() => tab.loading = true);
      unawaited(procedimientosProvider.seleccionar(proc));
    } else if (tab.searchState.resultados.isNotEmpty) {
      // Re-run the active search in the new environment
      unawaited(
        tab.searchState.buscar(
          busqueda: tab.searchState.searchText,
          cfg: tab.searchState.config,
          est: tab.searchState.estado,
          ambiente: newAmbiente,
        ),
      );
    }
  }

  Future<void> _refreshTabProcedure(AppTab tab) async {
    final proc = tab.procedimiento;
    if (proc == null || tab.loading) return;
    if (tab.isDirty) {
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          titlePadding: EdgeInsets.zero,
          title: const ConstellationDialogTitle(
            child: Text('Refrescar procedimiento'),
          ),
          content: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${proc.cdProcedimiento} tiene cambios sin guardar. '
              '¿Descartarlos y cargar la versión del servidor?',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('cancel'),
              child: const Text('Cancelar'),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.orange.shade700,
              ),
              onPressed: () => Navigator.of(ctx).pop('discard'),
              child: const Text('Descartar y refrescar'),
            ),
          ],
        ),
      );
      if (action != 'discard' || !mounted) return;
    }

    final index = _tabs.indexOf(tab);
    if (index == -1) return;
    await EditorDraftService.clear(proc.cdProcedimiento, tab.ambiente);
    if (!mounted) return;
    tab.isDirty = false;
    tab.currentEditorCode = null;
    tab.reloadRevision++;
    _loadingTabIndex = index;
    setState(() => tab.loading = true);
    _syncingActiveTab = true;
    procedimientosProvider.setAmbiente(tab.ambiente);
    procedimientosProvider.setProcedimientoActual(proc);
    _syncingActiveTab = false;
    await procedimientosProvider.seleccionar(proc);
  }

  void _onTabReorder(int oldIndex, int newIndex) {
    // _tabs already mutated by _MainTabBarState._handleReorder (shared reference).
    int newActive = _activeTab;
    if (_activeTab == oldIndex) {
      newActive = newIndex;
    } else if (_activeTab > oldIndex && _activeTab <= newIndex) {
      newActive = _activeTab - 1;
    } else if (_activeTab < oldIndex && _activeTab >= newIndex) {
      newActive = _activeTab + 1;
    }
    setState(() => _activeTab = newActive);
  }

  void _cycleTab(int direction) {
    if (_tabs.length < 2) return;
    _activateTab((_activeTab + direction + _tabs.length) % _tabs.length);
  }

  Future<void> _showNewProcedureDialog(BuildContext context) async {
    // Require a registered user — open the user dialog first if missing
    if (procedimientosProvider.cdUsuario.isEmpty) {
      _showUsuarioDialog(
        context,
        onSaved: () => _showNewProcedureDialog(context),
      );
      return;
    }
    if (!_ensureTabSlot()) return;
    final ambiente = _tabs[_activeTab].ambiente;
    // Sync provider to the active tab's database before opening the dialog
    procedimientosProvider.setAmbiente(ambiente);
    final result = await showNewProcedureDialog(context, ambiente: ambiente);
    if (result != null && context.mounted) {
      AppToast.success(
        procedimientosProvider.mensaje ?? 'Creado correctamente',
        duration: const Duration(seconds: 3),
      );
      // Open the new procedure in a fresh tab
      final stub = Procedimiento(
        cdProcedimiento: result.cdProcedimiento,
        deTexto: '',
        inConfiguracion: result.inConfiguracion,
        version: 0,
        stProcedimiento: '1',
      );
      setState(() {
        _tabs.add(AppTab(ambiente: result.ambiente));
        _activeTab = _tabs.length - 1;
        _tabs[_activeTab].loading = true;
      });
      _markTabLive(_activeTab);
      procedimientosProvider.setAmbiente(result.ambiente);
      _loadingTabIndex = _tabs.length - 1;
      unawaited(
        procedimientosProvider.seleccionar(stub).catchError((Object e) {
          if (!mounted) return;
          setState(() {
            _loadingTabIndex = null;
            if (_activeTab < _tabs.length) _tabs[_activeTab].loading = false;
          });
          AppToast.error('$e', duration: const Duration(seconds: 4));
        }),
      );
    }
  }

  void _showSchemaCommandPalette(BuildContext context) {
    showSchemaCommandPalette(context, ambiente: _tabs[_activeTab].ambiente);
  }

  /// Ventana flotante para invocar cualquier objeto PL/SQL del esquema.
  ///
  /// Arranca en el ambiente de la pestaña activa; adentro se puede cambiar.
  void _showEjecutarLlamada(BuildContext context) {
    showEjecutarLlamadaWindow(
      context,
      ambiente: _tabs.isEmpty ? 'Desa' : _tabs[_activeTab].ambiente,
    );
  }

  void _showShortcutsHelp(BuildContext context) {
    showDialog(context: context, builder: (_) => const _ShortcutsDialog());
  }

  String _relativeDate(String raw) {
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    final diff = DateTime.now().difference(dt);
    if (diff.inDays == 0) return 'hoy';
    if (diff.inDays == 1) return 'ayer';
    if (diff.inDays < 7) return 'hace ${diff.inDays} días';
    if (diff.inDays < 30) return 'hace ${(diff.inDays / 7).floor()} sem.';
    if (diff.inDays < 365) return 'hace ${(diff.inDays / 30).floor()} meses';
    return 'hace ${(diff.inDays / 365).floor()} años';
  }

  Future<void> _toggleProcStatus(AppTab tab) async {
    final proc = tab.procedimiento;
    if (proc == null) return;
    if (procedimientosProvider.cdUsuario.trim().isEmpty) {
      if (!mounted) return;
      _showUsuarioDialog(
        context,
        onSaved: () => unawaited(_toggleProcStatus(tab)),
      );
      return;
    }
    // Confirmation before changing status
    final newStatus = !proc.activo;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        titlePadding: EdgeInsets.zero,
        title: ConstellationDialogTitle(
          child: Text(
            newStatus ? 'Activar procedimiento' : 'Desactivar procedimiento',
          ),
        ),
        content: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '¿Desea ${newStatus ? 'activar' : 'desactivar'} '
            '${proc.cdProcedimiento} en ${tab.ambiente}?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: newStatus
                  ? Colors.green.shade700
                  : Colors.red.shade700,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(newStatus ? 'Activar' : 'Desactivar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    // Use SirwebService directly to avoid provider state sync issues
    setState(() => _togglingTabs.add(tab.tabId));
    try {
      final svc = SirwebService();
      if (newStatus) {
        await svc.activarProcedimiento(
          cdProcedimiento: proc.cdProcedimiento,
          cdUsuario: procedimientosProvider.cdUsuario,
          ambiente: tab.ambiente,
        );
      } else {
        await svc.desactivarProcedimiento(
          cdProcedimiento: proc.cdProcedimiento,
          cdUsuario: procedimientosProvider.cdUsuario,
          ambiente: tab.ambiente,
        );
      }
      if (!mounted) return;
      setState(() {
        tab.procedimiento = proc.copyWith(
          stProcedimiento: newStatus ? '1' : '0',
        );
      });
      // Sync new status into the search results cache so the card updates immediately
      tab.searchState.updateResult(tab.procedimiento!);
      AppToast.success(
        newStatus ? 'Procedimiento activado' : 'Procedimiento desactivado',
        duration: const Duration(seconds: 2),
      );
    } catch (e) {
      if (!mounted) return;
      AppToast.error(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _togglingTabs.remove(tab.tabId));
    }
  }

  void _showUsuarioDialog(BuildContext context, {VoidCallback? onSaved}) {
    showUsuarioDialog(
      context,
      onSaved: () {
        if (procedimientosProvider.cdUsuario.isNotEmpty) {
          NotificationService.instance.updateUser(
            procedimientosProvider.cdUsuario,
          );
        }
        onSaved?.call();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return TourOverlayScope(
      onStart: (index, key) => TourService.instance.handleStepStart(index, key),
      onFinish: () => TourService.instance.handleTourFinished(),
      builder: (showcaseContext) {
        TourService.instance.attachShowcaseContext(showcaseContext);
        return SourceTabController(
          openTab: _addSourceTab,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyT, control: true):
                  _addSearchTab,
              const SingleActivator(
                LogicalKeyboardKey.keyW,
                control: true,
              ): () =>
                  _closeTab(_activeTab),
              const SingleActivator(
                LogicalKeyboardKey.tab,
                control: true,
              ): () =>
                  _cycleTab(1),
              const SingleActivator(
                LogicalKeyboardKey.tab,
                control: true,
                shift: true,
              ): () =>
                  _cycleTab(-1),
              const SingleActivator(LogicalKeyboardKey.f1): () =>
                  _showShortcutsHelp(context),
              // Invocación libre de objetos PL/SQL (procedure/function/package).
              const SingleActivator(
                LogicalKeyboardKey.keyE,
                control: true,
                shift: true,
              ): () =>
                  _showEjecutarLlamada(context),
              // Consola de la aplicación (log de compilaciones y errores).
              const SingleActivator(
                LogicalKeyboardKey.keyL,
                control: true,
                shift: true,
              ): () =>
                  showAppConsole(context),
              // Ejecutor SQL/PL-SQL en un tab nuevo.
              const SingleActivator(
                LogicalKeyboardKey.keyQ,
                control: true,
                shift: true,
              ): _addSqlExecutorTab,
              // Nueva nota adhesiva flotante desde cualquier parte
              SingleActivator(
                LogicalKeyboardKey.keyN,
                control: true,
                shift: true,
              ): () =>
                  showNewNoteWindow(context),
            },
            child: Focus(
              autofocus: true,
              child: Stack(
                children: [
                  TourWelcomeAnchor(
                    showcaseKey: _tourWelcomeKey,
                    step: TourCatalog.welcomeMainShell,
                  ),
                  // Fondo de constelación: escala con el tamaño de la ventana.
                  // Las estrellas se tiñen con los acentos del tema activo.
                  const Positioned.fill(
                    child: ConstellationBackground(
                      density: 1.1,
                      scale: 1.0,
                      intensity: 1.2,
                    ),
                  ),
                  Scaffold(
                    backgroundColor: Colors.transparent,
                    appBar: _buildAppBar(context),
                    body: ConnectionAlert(
                      child: Row(
                        children: [
                          SchemaSidebar(
                            isOpen: _schemaSidebarOpen,
                            onToggle: () => setState(
                              () => _schemaSidebarOpen = !_schemaSidebarOpen,
                            ),
                            ambiente: _tabs[_activeTab].ambiente,
                            width: _sidebarWidth,
                          ),
                          // Drag handle — visible only when sidebar is open
                          if (_schemaSidebarOpen)
                            GestureDetector(
                              onHorizontalDragUpdate: (d) {
                                setState(() {
                                  _sidebarWidth = (_sidebarWidth + d.delta.dx)
                                      .clamp(_minSidebarW, _maxSidebarW);
                                });
                              },
                              child: MouseRegion(
                                cursor: SystemMouseCursors.resizeColumn,
                                child: Container(
                                  width: 5,
                                  color: Colors.transparent,
                                  child: Center(
                                    child: Container(
                                      width: 1,
                                      color: Theme.of(context).dividerColor,
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            SchemaSidebarToggle(
                              onToggle: () =>
                                  setState(() => _schemaSidebarOpen = true),
                            ),
                          Expanded(
                            child: Stack(
                              children: [
                                Column(
                                  children: [
                                    GuidedShowcase(
                                      showcaseKey: _tourTabBarKey,
                                      step: TourCatalog.mainTabBar,
                                      targetPadding: EdgeInsets.zero,
                                      child: _MainTabBar(
                                        tabs: _tabs,
                                        activeTab: _activeTab,
                                        onActivate: _activateTab,
                                        onClose: _closeTab,
                                        onAdd: _addSearchTab,
                                        canAdd: _canAddTab,
                                        maxTabs: _maxTabs,
                                        onReorder: _onTabReorder,
                                      ),
                                    ),
                                    Expanded(
                                      child: IndexedStack(
                                        index: _activeTab,
                                        children: [
                                          for (final tab in _tabs)
                                            _TabFadeIn(
                                              key: ValueKey(tab.tabId),
                                              child: _isLive(tab)
                                                  ? _buildTabContent(tab)
                                                  : SizedBox.shrink(
                                                      key: ValueKey(
                                                        'dead_${tab.tabId}',
                                                      ),
                                                    ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const Positioned(
                                  left: 12,
                                  bottom: 12,
                                  child: SchemaStatusOverlay(),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ), // Focus
          ), // CallbackShortcuts
        ); // SourceTabController
      },
    ); // ShowCaseWidget
  }

  Widget _buildTabContent(AppTab tab) {
    final isActive =
        _activeTab >= 0 &&
        _activeTab < _tabs.length &&
        _tabs[_activeTab].tabId == tab.tabId;
    void registerTour(VoidCallback? starter) {
      if (starter == null) {
        _tabTourStarters.remove(tab.tabId);
      } else {
        _tabTourStarters[tab.tabId] = starter;
      }
    }

    // ── Ejecutor SQL/PL-SQL ──────────────────────────────────────────────────
    if (tab.inSqlExecutorMode) {
      final initialSnippet = tab.initialSnippet;
      // Consumir el snippet para que no se re-dispare en remounts posteriores
      tab.initialSnippet = null;
      return SqlExecutorPage(
        key: ValueKey('sql_${tab.tabId}'),
        ambiente: tab.ambiente,
        initialSql: tab.currentEditorCode ?? '',
        initialSnippet: initialSnippet,
        initialFilePath: tab.localFilePath,
        isActiveTab: isActive,
        onRegisterTourStarter: registerTour,
        onCodeChanged: (code) {
          tab.currentEditorCode = code;
          _scheduleSaveSession();
        },
        onFilePathChanged: (newPath) {
          setState(() {
            tab.localFilePath = newPath;
          });
          _scheduleSaveSession();
        },
        onDirtyChanged: (dirty) {
          if (tab.isDirty != dirty) {
            setState(() => tab.isDirty = dirty);
          }
        },
        onAmbienteChanged: (v) => _onTabAmbienteChanged(tab, v),
      );
    }

    // ── Visor de código fuente Oracle ────────────────────────────────────────
    if (tab.inSourceViewMode) {
      final sv = tab.sourceViewer!;
      return ObjectSourcePage(
        // Incluir ambiente en el key fuerza un remount (→ recarga desde Oracle)
        // cada vez que el usuario cambia el ambiente.
        key: ValueKey(
          'src_${tab.tabId}_${sv.ambiente}_${sv.initialLine ?? 0}_${sv.initialSearchTerm ?? ''}',
        ),
        name: sv.name,
        objectType: sv.objectType,
        ambiente: sv.ambiente,
        initialLine: sv.initialLine,
        initialSearchTerm: sv.initialSearchTerm,
        onDirtyChanged: (dirty) {
          if (tab.isDirty != dirty) {
            setState(() => tab.isDirty = dirty);
          }
        },
        onAmbienteChanged: (newAmbiente) {
          setState(() {
            tab.sourceViewer = (
              name: sv.name,
              objectType: sv.objectType,
              ambiente: newAmbiente,
              initialLine: sv.initialLine,
              initialSearchTerm: sv.initialSearchTerm,
            );
            tab.ambiente = newAmbiente; // actualiza la badge del tab bar
          });
        },
      );
    }

    if (tab.inSearchMode) {
      return SearchTabView(
        key: ValueKey('s_${tab.tabId}'),
        state: tab.searchState,
        ambiente: tab.ambiente,
        isActiveTab: isActive,
        onRegisterTourStarter: registerTour,
        onAmbienteChanged: (v) => _onTabAmbienteChanged(tab, v),
        onNewProcedure: () => _showNewProcedureDialog(context),
        onOpenBlank: () => _openBlankDocumentTab(extension: 'txt'),
        onOpenNewDocument: () => unawaited(_openNewObjectWizard()),
        onOpenSqlExecutor: _addSqlExecutorTab,
        onBatchTransfer: () =>
            showBatchTransferWindow(context, ambiente: tab.ambiente),
        onDeployTickets: () => showDeployTicketsBrowser(context),
        onNewNote: () => showNotesManager(context),
        onCompare: _openPasteDiff,
        onOpenInNewTab: (Procedimiento proc) async {
          if (!mounted) return;
          if (!_ensureTabSlot()) return;
          final newTab = AppTab(ambiente: tab.ambiente);
          final newIndex = _tabs.length;
          setState(() {
            _tabs.add(newTab);
            _activeTab = newIndex;
            newTab.procedimiento = proc;
            newTab.loading = true;
          });
          _markTabLive(newIndex);
          procedimientosProvider.setAmbiente(newTab.ambiente);
          await procedimientosProvider.seleccionar(proc);
          if (!mounted) return;
          if (newIndex >= _tabs.length || _tabs[newIndex] != newTab) return;
          final result = procedimientosProvider.procedimientoActual;
          final err = procedimientosProvider.error;
          setState(() {
            newTab.procedimiento = result;
            newTab.loading = false;
          });
          if (result == null && err != null && context.mounted) {
            AppToast.error(
              '${proc.cdProcedimiento} no existe en ${newTab.ambiente}',
              duration: const Duration(seconds: 4),
            );
          }
        },
        onSelect: (Procedimiento proc) async {
          if (!mounted) return;
          final tabIndex = _tabs.indexOf(tab);
          setState(() {
            tab.procedimiento = proc;
            tab.loading = true;
          });
          await procedimientosProvider.seleccionar(proc);
          if (!mounted) return;
          if (tabIndex >= _tabs.length || _tabs[tabIndex] != tab) return;
          final result = procedimientosProvider.procedimientoActual;
          final err = procedimientosProvider.error;
          setState(() {
            tab.procedimiento = result;
            tab.loading = false;
          });
          if (result == null && err != null) {
            AppToast.error(
              '${proc.cdProcedimiento} no existe en ${tab.ambiente}',
              duration: const Duration(seconds: 4),
            );
          }
        },
      );
    }
    return _EditorFadeIn(
      // La key NO incluye el procedimiento: mantenerla estable por tab evita
      // remontar el subárbol (y con él el WebView2 de Monaco) en cada apertura.
      // El re-fade se consigue con fadeTrigger.
      key: ValueKey('e_${tab.tabId}'),
      fadeTrigger: tab.procedimiento?.cdProcedimiento,
      child: Column(
        key: ValueKey('e_col_${tab.tabId}'),
        children: [
          _buildEditorNav(tab),
          if (tab.ambiente == 'Prod')
            Container(
              width: double.infinity,
              color: Colors.red.shade900.withValues(alpha: 0.85),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 13,
                    color: Colors.orange.shade300,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'PRODUCCIÓN — Los cambios afectan datos reales',
                    style: TextStyle(
                      color: Colors.orange.shade200,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.3,
                    ),
                  ),
                ],
              ),
            ),
          // El editor se mantiene montado durante la carga y el spinner se
          // superpone. Desmontarlo (como antes) obligaba a recrear el WebView2
          // de Monaco y a repetir todo el arranque de `_onReady`.
          Expanded(
            child: _suspendedTabs.contains(tab.tabId)
                ? Center(
                    child: CircularProgressIndicator(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  )
                : Stack(
                    fit: StackFit.expand,
                    children: [
                      if (tab.procedimiento != null && _isPlainTextTab(tab))
                        SimpleTextEditorPage(
                          key: ValueKey('txt_${tab.tabId}'),
                          filePath: tab.localFilePath!,
                          initialText: tab.procedimiento!.deTexto,
                          ambiente: tab.ambiente,
                          onDirtyChanged: (dirty) {
                            if (tab.isDirty != dirty) {
                              setState(() => tab.isDirty = dirty);
                            }
                          },
                          onSave: (code) => _saveTabProcedure(tab, code),
                          onCodeChanged: (code) {
                            tab.currentEditorCode = code;
                            _scheduleSaveSession();
                          },
                          onOpenLocalFile: _openLocalFileTab,
                          onFilePathChanged: (newPath) {
                            setState(() {
                              tab.localFilePath = newPath;
                            });
                            _scheduleSaveSession();
                          },
                        )
                      else if (tab.procedimiento != null)
                        CodeEditorPanel(
                          reloadRevision: tab.reloadRevision,
                          key: ValueKey('editor_${tab.tabId}'),
                          procedimiento: tab.procedimiento!,
                          ambiente: tab.ambiente,
                          currentFilePath: tab.localFilePath,
                          isActiveTab: isActive,
                          onRegisterTourStarter: registerTour,
                          onDirtyChanged: (dirty) {
                            if (tab.isDirty != dirty) {
                              setState(() => tab.isDirty = dirty);
                            }
                          },
                          onSave: (code) => _saveTabProcedure(tab, code),
                          onCompile: (code) => _compileTabProcedure(tab, code),
                          onCodeChanged: (code) {
                            tab.currentEditorCode = code;
                            _scheduleSaveSession();
                          },
                          onOpenLocalFile: _openLocalFileTab,
                          onFilePathChanged: (newPath) {
                            setState(() {
                              tab.localFilePath = newPath;
                            });
                            _scheduleSaveSession();
                          },
                        ),
                      if (tab.loading)
                        _EditorLoadingOverlay(
                          cdProcedimiento: tab.procedimiento?.cdProcedimiento,
                          opaque: tab.procedimiento == null,
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorNav(AppTab tab) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final mutedColor = cs.onSurfaceVariant;
    final boldColor = cs.onSurface;
    final borderColor = cs.outlineVariant;
    const newColor = Color(0xFF107C10);

    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: isDark ? cs.surfaceContainerLow : cs.surface,
        border: Border(bottom: BorderSide(color: borderColor)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          InkWell(
            onTap: _goBackToSearch,
            borderRadius: BorderRadius.circular(3),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.arrow_back_ios, size: 11, color: mutedColor),
                  const SizedBox(width: 2),
                  Text(
                    'Buscar',
                    style: TextStyle(fontSize: 11, color: mutedColor),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Icon(Icons.chevron_right, size: 14, color: mutedColor),
          ),
          if (tab.procedimiento != null) ...[
            ConfigBadge(
              config: tab.procedimiento!.inConfiguracion,
              small: true,
            ),
            const SizedBox(width: 6),
            if (tab.isDirty)
              Tooltip(
                message: 'Cambios sin guardar — Ctrl+S para guardar',
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Icon(
                    Icons.circle,
                    size: 7,
                    color: Colors.orange.shade400,
                  ),
                ),
              ),
            Text(
              tab.procedimiento!.cdProcedimiento,
              style: TextStyle(
                fontSize: 12,
                color: boldColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            // Botón copiar nombre
            Tooltip(
              message: 'Copiar nombre',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () {
                  Clipboard.setData(
                    ClipboardData(text: tab.procedimiento!.cdProcedimiento),
                  );
                  AppToast.success(
                    'Nombre copiado: ${tab.procedimiento!.cdProcedimiento}',
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 4,
                  ),
                  child: Icon(
                    Icons.copy_rounded,
                    size: 12,
                    color: mutedColor.withValues(alpha: 0.5),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Tooltip(
              message: 'Refrescar procedimiento',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: tab.loading ? null : () => _refreshTabProcedure(tab),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 3,
                    vertical: 4,
                  ),
                  child: tab.loading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 1.5),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 15,
                          color: mutedColor,
                        ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            // version badge with rich tooltip
            Tooltip(
              message: [
                'Versión guardada: ${tab.procedimiento!.version}',
                if (tab.procedimiento!.feModificacion != null)
                  _relativeDate(tab.procedimiento!.feModificacion!),
                if (tab.procedimiento!.cdUsuario != null)
                  tab.procedimiento!.cdUsuario!,
              ].join(' · '),
              child: Text(
                'v${tab.procedimiento!.version}',
                style: const TextStyle(
                  fontSize: 11,
                  color: Color(0xFF569CD6),
                  fontFamily: 'Consolas',
                ),
              ),
            ),
            const SizedBox(width: 8),
            // active/inactive switch
            if (_togglingTabs.contains(tab.tabId))
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              )
            else
              Tooltip(
                message: tab.procedimiento!.activo
                    ? 'Activo — clic para desactivar'
                    : 'Inactivo — clic para activar',
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      tab.procedimiento!.activo ? 'Activo' : 'Inactivo',
                      style: TextStyle(
                        fontSize: 10,
                        color: tab.procedimiento!.activo
                            ? Colors.green.shade400
                            : Colors.red.shade400,
                      ),
                    ),
                    SizedBox(
                      height: 20,
                      width: 38,
                      child: FittedBox(
                        fit: BoxFit.contain,
                        child: Switch(
                          value: tab.procedimiento!.activo,
                          onChanged: (_) => _toggleProcStatus(tab),
                          thumbColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade400
                                : Colors.red.shade400,
                          ),
                          trackColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade700.withValues(alpha: 0.4)
                                : Colors.red.shade700.withValues(alpha: 0.4),
                          ),
                          trackOutlineColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.green.shade700
                                : Colors.red.shade700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          // Separator between proc-info group and env/user group
          const SizedBox(width: 8),
          SizedBox(
            height: 20,
            child: VerticalDivider(
              width: 1,
              color: Colors.grey.withValues(alpha: 0.3),
            ),
          ),
          const SizedBox(width: 8),
          const Spacer(),
          // Active user indicator
          Observer(
            builder: (_) {
              final user = procedimientosProvider.cdUsuario;
              if (user.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.person_outline,
                      size: 12,
                      color: mutedColor.withValues(alpha: 0.6),
                    ),
                    const SizedBox(width: 3),
                    Text(
                      user,
                      style: TextStyle(
                        fontSize: 11,
                        color: mutedColor.withValues(alpha: 0.6),
                        fontFamily: 'Consolas',
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          AmbienteSelector(
            value: tab.ambiente,
            onChanged: (v) => _onTabAmbienteChanged(tab, v),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 20,
            child: VerticalDivider(
              width: 1,
              color: Colors.grey.withValues(alpha: 0.3),
            ),
          ),
          const SizedBox(width: 8),
          // Create new procedure for the current tab's database
          InkWell(
            onTap: () => _showNewProcedureDialog(context),
            borderRadius: BorderRadius.circular(4),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: newColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: newColor.withValues(alpha: 0.35)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add, size: 13, color: newColor),
                  SizedBox(width: 4),
                  Text(
                    'Nuevo',
                    style: TextStyle(
                      fontSize: 11,
                      color: newColor,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: 'Abrir comparador pegando texto de origen y destino',
            child: TextButton.icon(
              onPressed: _openPasteDiff,
              icon: const Icon(Icons.content_paste_go_outlined, size: 15),
              label: const Text('Diff pegado'),
              style: TextButton.styleFrom(
                foregroundColor: cs.primary,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                minimumSize: const Size(0, 26),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (tab.procedimiento != null) _buildActionsMenu(tab),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  // ── ⋮ Acciones menu ────────────────────────────────────────────────────────

  Widget _buildActionsMenu(AppTab tab) {
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<_EditorAction>(
      tooltip: 'Más acciones',
      padding: EdgeInsets.zero,
      icon: Icon(Icons.more_vert, size: 16, color: cs.onSurfaceVariant),
      onSelected: (action) => unawaited(_handleEditorAction(action, tab)),
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: _EditorAction.pasteDiff,
          child: _MenuRow(
            icon: Icons.content_paste_go_outlined,
            label: 'Diff desde texto pegado',
            subtitle: 'Compara dos textos editables',
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _EditorAction.transfer,
          child: _MenuRow(
            icon: Icons.send_rounded,
            label: 'Transferir a ambiente…',
            subtitle: 'Copia el código a otro servidor',
          ),
        ),
        const PopupMenuItem(
          value: _EditorAction.compare,
          child: _MenuRow(
            icon: Icons.compare_arrows,
            label: 'Comparar con ambiente…',
            subtitle: 'Diff del código entre ambientes',
          ),
        ),
        const PopupMenuItem(
          value: _EditorAction.envStatus,
          child: _MenuRow(
            icon: Icons.dns_outlined,
            label: 'Estado en ambientes…',
            subtitle: 'Ver y activar/desactivar en todos los ambientes',
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: _EditorAction.backup,
          child: _MenuRow(
            icon: Icons.save_alt,
            label: 'Exportar backup (.sql)',
            subtitle: 'Guarda el código actual en disco',
          ),
        ),
        const PopupMenuItem(
          value: _EditorAction.restore,
          child: _MenuRow(
            icon: Icons.restore,
            label: 'Restaurar desde backup…',
            subtitle: 'Reemplaza el código con un .sql guardado',
          ),
        ),
      ],
    );
  }

  Future<void> _handleEditorAction(_EditorAction action, AppTab tab) async {
    if (action == _EditorAction.pasteDiff) {
      _openPasteDiff();
      return;
    }
    final proc = tab.procedimiento;
    if (proc == null) return;

    switch (action) {
      case _EditorAction.pasteDiff:
        return;
      case _EditorAction.transfer:
        if (procedimientosProvider.cdUsuario.trim().isEmpty) {
          _showUsuarioDialog(
            context,
            onSaved: () => unawaited(_handleEditorAction(action, tab)),
          );
          return;
        }
        try {
          await showDialog<void>(
            context: context,
            builder: (_) => TransferDialog(
              sourceProc: proc,
              sourceCode: tab.currentEditorCode ?? proc.deTexto,
              sourceAmbiente: tab.ambiente,
              cdUsuario: procedimientosProvider.cdUsuario,
              onBeforePush: () async {
                // Save draft and remove Monaco WebView2 so only one exists during diff
                await EditorDraftService.save(
                  proc.cdProcedimiento,
                  tab.ambiente,
                  tab.currentEditorCode ?? proc.deTexto,
                );
                if (mounted) setState(() => _suspendedTabs.add(tab.tabId));
                await Future<void>.delayed(const Duration(milliseconds: 80));
              },
              onAfterReturn: () {
                if (mounted) setState(() => _suspendedTabs.remove(tab.tabId));
              },
            ),
          );
        } catch (e) {
          if (mounted) {
            AppToast.error(e.toString().replaceFirst('Exception: ', ''));
          }
        } finally {
          // Imprescindible: si el diálogo falla o se cancela sin push, la tab
          // quedaría suspendida (sin editor Monaco) y parecería congelada.
          if (mounted) setState(() => _suspendedTabs.remove(tab.tabId));
        }

      case _EditorAction.compare:
        try {
          // Save draft and remove Monaco WebView2 so only one exists during diff
          await EditorDraftService.save(
            proc.cdProcedimiento,
            tab.ambiente,
            tab.currentEditorCode ?? proc.deTexto,
          );
          if (mounted) setState(() => _suspendedTabs.add(tab.tabId));
          await Future<void>.delayed(const Duration(milliseconds: 80));
          if (!mounted) return;
          await Navigator.of(context).push(
            PageRouteBuilder<void>(
              pageBuilder: (_, _, _) => EnvDiffPage(
                sourceProc: proc,
                sourceAmbiente: tab.ambiente,
                cdUsuario: procedimientosProvider.cdUsuario,
                currentSourceCode: tab.currentEditorCode ?? proc.deTexto,
              ),
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
            ),
          );
        } catch (e) {
          if (mounted) {
            AppToast.error(e.toString().replaceFirst('Exception: ', ''));
          }
        } finally {
          if (mounted) setState(() => _suspendedTabs.remove(tab.tabId));
        }

      case _EditorAction.envStatus:
        await showProcedureEnvStatusDialog(
          context,
          cdProcedimiento: proc.cdProcedimiento,
          initialAmbiente: tab.ambiente,
          onStatusChanged: (ambiente, activo) {
            if (!mounted) return;
            final newSt = activo ? '1' : '0';
            setState(() {
              for (final t in _tabs) {
                final tProc = t.procedimiento;
                if (tProc != null &&
                    tProc.cdProcedimiento == proc.cdProcedimiento &&
                    t.ambiente == ambiente) {
                  final updated = tProc.copyWith(stProcedimiento: newSt);
                  t.procedimiento = updated;
                  t.searchState.updateResult(updated);
                }
              }
            });
            final current = procedimientosProvider.procedimientoActual;
            if (current != null &&
                current.cdProcedimiento == proc.cdProcedimiento &&
                procedimientosProvider.ambiente == ambiente) {
              _syncingActiveTab = true;
              procedimientosProvider.setProcedimientoActual(
                current.copyWith(stProcedimiento: newSt),
              );
              _syncingActiveTab = false;
            }
          },
        );

      case _EditorAction.backup:
        if (procedimientosProvider.cdUsuario.trim().isEmpty) {
          _showUsuarioDialog(
            context,
            onSaved: () => unawaited(_handleEditorAction(action, tab)),
          );
          return;
        }
        await _exportDynamicBackup(tab, proc);

      case _EditorAction.restore:
        await _restoreFromBackup(tab);
    }
  }

  Future<void> _exportDynamicBackup(AppTab tab, Procedimiento proc) async {
    final effectiveProc = proc.copyWith(
      deTexto: tab.currentEditorCode ?? proc.deTexto,
    );
    await showDynamicBackupDialog(
      context,
      procedimiento: effectiveProc,
      ambiente: tab.ambiente,
      cdUsuario: procedimientosProvider.cdUsuario,
    );
  }

  void _openPasteDiff() {
    showPasteDiff(context);
  }

  Future<void> _restoreFromBackup(AppTab tab) async {
    final data = await BackupService.importar();
    if (data == null || !mounted) return;

    if (data.cdProcedimiento != tab.procedimiento!.cdProcedimiento) {
      AppToast.warning(
        'El backup es de ${data.cdProcedimiento} pero el editor tiene ${tab.procedimiento!.cdProcedimiento}',
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        titlePadding: EdgeInsets.zero,
        title: const ConstellationDialogTitle(
          child: Text('Restaurar desde backup'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Theme.of(ctx).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Theme.of(ctx).colorScheme.outlineVariant,
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.source_rounded,
                    size: 18,
                    color: Color(0xFF569CD6),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          data.cdProcedimiento,
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AmbienteSelector.colorForAmbiente(
                                  data.ambiente,
                                ).withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(3),
                                border: Border.all(
                                  color: AmbienteSelector.colorForAmbiente(
                                    data.ambiente,
                                  ),
                                  width: 0.8,
                                ),
                              ),
                              child: Text(
                                data.ambiente,
                                style: TextStyle(
                                  color: AmbienteSelector.colorForAmbiente(
                                    data.ambiente,
                                  ),
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'v${data.version}',
                              style: const TextStyle(
                                color: Color(0xFF569CD6),
                                fontSize: 11,
                                fontFamily: 'Consolas',
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              'El código del editor será reemplazado por el del backup. ¿Continuar?',
              style: TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Restaurar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    if (procedimientosProvider.cdUsuario.trim().isEmpty) {
      _showUsuarioDialog(
        context,
        onSaved: () => unawaited(_restoreFromBackup(tab)),
      );
      return;
    }

    _syncingActiveTab = true;
    procedimientosProvider.setAmbiente(tab.ambiente);
    procedimientosProvider.setProcedimientoActual(tab.procedimiento);
    _syncingActiveTab = false;

    final ok = await procedimientosProvider.guardar(deTexto: data.deTexto);
    if (!mounted) return;
    if (ok) {
      setState(() {
        tab.procedimiento =
            procedimientosProvider.procedimientoActual ??
            tab.procedimiento!.copyWith(deTexto: data.deTexto);
        tab.isDirty = false;
      });
      AppToast.success('Backup restaurado correctamente');
    } else {
      AppToast.error(procedimientosProvider.error ?? 'Error al restaurar');
    }
  }

  AppBar _buildAppBar(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final appBarBg = theme.appBarTheme.backgroundColor ?? cs.surface;
    // Color de primer plano de la barra: lo calcula la paleta del tema
    // (blanco sobre barras oscuras, negro sobre barras claras).
    final barFg = theme.appBarTheme.iconTheme?.color ?? cs.onSurface;
    final barFgSoft = barFg.withValues(alpha: 0.7);
    final barIsDark = appBarBg.computeLuminance() < 0.45;

    return AppBar(
      titleSpacing: 16,
      // Translúcido + blur suave y constelación propia dentro de la barra.
      backgroundColor: appBarBg.withValues(alpha: 0.55),
      foregroundColor: barFg,
      flexibleSpace: ConstellationAppBarBackground(
        onDark: barIsDark,
        density: 2.8,
        linkDistance: 100,
      ),
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Container(
          height: 1,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                cs.primary.withValues(alpha: 0.15),
                cs.primary,
                cs.primary.withValues(alpha: 0.15),
              ],
            ),
          ),
        ),
      ),
      title: Row(
        children: [
          Text(
            'Sirweb Studio',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: barFg,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GuidedShowcase(
                      showcaseKey: _tourConnectionKey,
                      step: TourCatalog.mainConnection,
                      targetPadding: const EdgeInsets.all(4),
                      child: ConnectionIndicator(onlineLabelColor: barFgSoft),
                    ),
                    const SizedBox(width: 4),

                    // --- Grupo 1: Explorador de Esquema & Búsqueda ---
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GuidedShowcase(
                          showcaseKey: _tourSchemaTreeKey,
                          step: TourCatalog.mainSchemaTree,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: _schemaSidebarOpen
                                ? 'Cerrar explorador de esquema'
                                : 'Explorador de esquema (árbol de objetos)',
                            icon: _schemaSidebarOpen
                                ? Icons.menu_open_rounded
                                : Icons.account_tree_outlined,
                            isActive: _schemaSidebarOpen,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => setState(
                              () => _schemaSidebarOpen = !_schemaSidebarOpen,
                            ),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourSchemaQuickSearchKey,
                          step: TourCatalog.mainSchemaQuickSearch,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Búsqueda rápida de esquema',
                            shortcutText: 'Ctrl+K',
                            icon: Icons.manage_search_rounded,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => _showSchemaCommandPalette(context),
                          ),
                        ),
                      ],
                    ),

                    _AppBarDivider(color: barFg),

                    // --- Grupo 2: Herramientas de Base de Datos y Código ---
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GuidedShowcase(
                          showcaseKey: _tourDocumentMenuKey,
                          step: TourCatalog.mainDocumentMenu,
                          targetPadding: const EdgeInsets.all(4),
                          child: _DocumentActionMenu(
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onOpenWizard: _openNewObjectWizard,
                            onOpenDynamicProcedure: () =>
                                _showNewProcedureDialog(context),
                            onOpenBlank: (ext) =>
                                _openBlankDocumentTab(extension: ext),
                            onOpenSqlSheet: _addSqlExecutorTab,
                            onOpenFile: () =>
                                unawaited(_pickAndOpenLocalFile()),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourNewObjectWizardKey,
                          step: TourCatalog.mainNewObjectWizard,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Nuevo objeto o plantilla Oracle / SQL',
                            icon: Icons.library_add_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => unawaited(_openNewObjectWizard()),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourExecutePlsqlKey,
                          step: TourCatalog.mainExecutePlsql,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Ejecutar objeto PL/SQL',
                            shortcutText: 'Ctrl+Shift+E',
                            icon: Icons.play_circle_outline_rounded,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => _showEjecutarLlamada(context),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourSqlExecutorKey,
                          step: TourCatalog.mainSqlExecutor,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Ejecutor de sentencias SQL / PL-SQL',
                            icon: Icons.dataset_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: _addSqlExecutorTab,
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourBatchTransferKey,
                          step: TourCatalog.mainBatchTransfer,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip:
                                'Transferencia por lote a uno o varios ambientes',
                            icon: Icons.sync_alt_rounded,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => showBatchTransferWindow(
                              context,
                              ambiente: _tabs[_activeTab].ambiente,
                            ),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourBulkBackupKey,
                          step: TourCatalog.mainBulkBackup,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Backup masivo de objetos',
                            icon: Icons.cloud_download_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => showBulkBackupWindow(
                              context,
                              ambiente: _tabs[_activeTab].ambiente,
                            ),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourPasteDiffKey,
                          step: TourCatalog.mainPasteDiff,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip:
                                'Comparar texto de origen y destino (Paste Diff)',
                            icon: Icons.difference_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: _openPasteDiff,
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourDeployTicketsKey,
                          step: TourCatalog.mainDeployTickets,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip:
                                'Mantenimiento de tickets de pase / despliegue (Git index.txt)',
                            icon: Icons.confirmation_number_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => showDeployTicketsBrowser(context),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourTemplatesCatalogKey,
                          step: TourCatalog.mainTemplatesCatalog,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip:
                                'Catálogo de plantillas de código predefinidas',
                            icon: Icons.auto_awesome_motion_rounded,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => showPlantillasBrowser(context),
                          ),
                        ),
                      ],
                    ),

                    _AppBarDivider(color: barFg),

                    // --- Grupo 3: Colaboración y Diagnóstico ---
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GuidedShowcase(
                          showcaseKey: _tourNotesKey,
                          step: TourCatalog.mainNotes,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Notas y documentación markdown',
                            shortcutText: 'Ctrl+Shift+N',
                            icon: Icons.sticky_note_2_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => showNotesManager(context),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourNotificationsKey,
                          step: TourCatalog.mainNotifications,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarWrapper(
                            child: NotificationsMenuButton(color: barFgSoft),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourAppConsoleKey,
                          step: TourCatalog.mainAppConsole,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarWrapper(
                            child: AppConsoleButton(color: barFgSoft),
                          ),
                        ),
                        const SizedBox(width: 4),
                        GuidedShowcase(
                          showcaseKey: _tourUserKey,
                          step: TourCatalog.mainUser,
                          targetPadding: const EdgeInsets.all(4),
                          child: Observer(
                            builder: (_) => _UsuarioButton(
                              cdUsuario: procedimientosProvider.cdUsuario,
                              onTap: () => _showUsuarioDialog(context),
                              foreground: barFg,
                            ),
                          ),
                        ),
                      ],
                    ),

                    _AppBarDivider(color: barFg),

                    // --- Grupo 4: Sistema, Sesión & Configuración ---
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GuidedShowcase(
                          showcaseKey: _tourSessionRestoreKey,
                          step: TourCatalog.mainSessionRestore,
                          targetPadding: const EdgeInsets.all(4),
                          child: FutureBuilder<bool>(
                            future: SessionService.isRestoreEnabled(),
                            builder: (context, snapshot) {
                              final restoreOn = snapshot.data ?? true;
                              return _AppBarActionBtn(
                                tooltip: restoreOn
                                    ? 'Restaurar pestañas al iniciar: Activado'
                                    : 'Restaurar pestañas al iniciar: Desactivado',
                                icon: restoreOn
                                    ? Icons.tab_rounded
                                    : Icons.tab_unselected_rounded,
                                isActive: restoreOn,
                                activeColor: Theme.of(
                                  context,
                                ).colorScheme.primary,
                                fgColor: barFg,
                                fgSoftColor: barFgSoft,
                                onPressed: () async {
                                  final newValue = !restoreOn;
                                  await SessionService.setRestoreEnabled(
                                    newValue,
                                  );
                                  if (newValue) {
                                    await SessionService.saveSession(
                                      tabs: _tabs,
                                      activeTab: _activeTab,
                                    );
                                    AppToast.success(
                                      'Restauración de sesión activada (las pestañas se conservarán al salir)',
                                      duration: const Duration(seconds: 3),
                                    );
                                  } else {
                                    AppToast.info(
                                      'Restauración de sesión desactivada',
                                      duration: const Duration(seconds: 3),
                                    );
                                  }
                                  if (mounted) setState(() {});
                                },
                              );
                            },
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourThemeSelectorKey,
                          step: TourCatalog.mainThemeSelector,
                          targetPadding: const EdgeInsets.all(4),
                          child: ListenableBuilder(
                            listenable: editorThemeStore,
                            builder: (context, _) {
                              final meta = editorThemeStore.currentMeta;
                              String? cat;
                              final items = <PopupMenuEntry<String>>[];
                              for (final t in kEditorThemes) {
                                if (t.category != cat) {
                                  if (cat != null) {
                                    items.add(
                                      const PopupMenuDivider(height: 6),
                                    );
                                  }
                                  items.add(
                                    PopupMenuItem<String>(
                                      enabled: false,
                                      height: 26,
                                      child: Text(
                                        t.category.toUpperCase(),
                                        style: const TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.8,
                                        ),
                                      ),
                                    ),
                                  );
                                  cat = t.category;
                                }
                                final active = editorThemeStore.themeId == t.id;
                                items.add(
                                  PopupMenuItem<String>(
                                    value: t.id,
                                    height: 36,
                                    child: Row(
                                      children: [
                                        ThemeSwatch(
                                          bg: t.swatch,
                                          accent: t.accent,
                                          size: 14,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          t.name,
                                          style: const TextStyle(fontSize: 13),
                                        ),
                                        if (active) ...[
                                          const Spacer(),
                                          const Icon(Icons.check, size: 14),
                                        ],
                                      ],
                                    ),
                                  ),
                                );
                              }
                              return _AppBarActionWrapper(
                                tooltip: 'Tema de editor: ${meta.name}',
                                child: PopupMenuButton<String>(
                                  tooltip: '',
                                  padding: EdgeInsets.zero,
                                  offset: const Offset(0, 36),
                                  constraints: const BoxConstraints(
                                    minWidth: 220,
                                    maxWidth: 280,
                                    maxHeight: 520,
                                  ),
                                  onSelected: editorThemeStore.setTheme,
                                  itemBuilder: (_) => items,
                                  child: Center(
                                    child: Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        Icon(
                                          Icons.palette_outlined,
                                          color: barFgSoft,
                                          size: 17,
                                        ),
                                        Positioned(
                                          right: -2,
                                          bottom: -2,
                                          child: Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: meta.swatch,
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: barFg,
                                                width: 1,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourServerConfigKey,
                          step: TourCatalog.mainServerConfig,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Configurar servidor y ambientes Oracle',
                            icon: Icons.dns_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => ServerConfigDialog.show(
                              context,
                              onServerConfigChanged: () {
                                AppToast.info(
                                  'Dirección del servidor actualizada',
                                );
                              },
                            ),
                          ),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourGitConfigKey,
                          step: TourCatalog.mainGitConfig,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Configurar repositorio Git',
                            icon: Icons.source_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => GitRepositoryConfigDialog.show(
                              context,
                              onConfigChanged: () {
                                AppToast.info(
                                  'Configuración de repositorio Git actualizada',
                                );
                              },
                            ),
                          ),
                        ),
                        _AppBarActionBtn(
                          tooltip: 'Configurar GitHub Copilot Empresarial',
                          icon: Icons.auto_awesome_outlined,
                          fgColor: barFg,
                          fgSoftColor: barFgSoft,
                          onPressed: () => CopilotConfigDialog.show(context),
                        ),
                        GuidedShowcase(
                          showcaseKey: _tourShortcutsKey,
                          step: TourCatalog.mainShortcuts,
                          targetPadding: const EdgeInsets.all(4),
                          child: _AppBarActionBtn(
                            tooltip: 'Atajos de teclado',
                            shortcutText: 'F1',
                            icon: Icons.keyboard_outlined,
                            fgColor: barFg,
                            fgSoftColor: barFgSoft,
                            onPressed: () => _showShortcutsHelp(context),
                          ),
                        ),
                      ],
                    ),
                    GuidedShowcase(
                      showcaseKey: _tourHelpKey,
                      step: TourCatalog.mainHelpButton,
                      targetPadding: const EdgeInsets.all(4),
                      child: _AppBarActionWrapper(
                        tooltip: 'Ayuda guiada de la barra principal',
                        child: PopupMenuButton<String>(
                          tooltip: '',
                          padding: EdgeInsets.zero,
                          offset: const Offset(0, 36),
                          onSelected: (value) async {
                            switch (value) {
                              case 'main':
                                _startMainShellTour(isAuto: false);
                                break;
                              case 'reset':
                                await TourService.instance.resetAll();
                                if (mounted) {
                                  AppToast.info(
                                    'Guías reiniciadas. Se mostrarán nuevamente al abrir cada pantalla o módulo.',
                                  );
                                }
                                break;
                              case 'shortcuts':
                                _showShortcutsHelp(context);
                                break;
                            }
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem<String>(
                              value: 'main',
                              height: 36,
                              child: Row(
                                children: [
                                  Icon(Icons.play_lesson_outlined, size: 16),
                                  SizedBox(width: 8),
                                  Text(
                                    'Guía de la barra principal',
                                    style: TextStyle(fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuDivider(height: 6),
                            PopupMenuItem<String>(
                              value: 'reset',
                              height: 36,
                              child: Row(
                                children: [
                                  Icon(Icons.restart_alt_rounded, size: 16),
                                  SizedBox(width: 8),
                                  Text(
                                    'Reiniciar todas las guías',
                                    style: TextStyle(fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem<String>(
                              value: 'shortcuts',
                              height: 36,
                              child: Row(
                                children: [
                                  Icon(Icons.keyboard_outlined, size: 16),
                                  SizedBox(width: 8),
                                  Text(
                                    'Atajos de teclado (F1)',
                                    style: TextStyle(fontSize: 13),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          child: Center(
                            child: Icon(
                              Icons.help_outline_rounded,
                              color: barFgSoft,
                              size: 17,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Widgets auxiliares para la barra superior (Toolbar AppBar)
// ---------------------------------------------------------------------------

class _AppBarActionBtn extends StatefulWidget {
  final String tooltip;
  final String? shortcutText;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool isActive;
  final Color? activeColor;
  final Color fgColor;
  final Color fgSoftColor;

  const _AppBarActionBtn({
    required this.tooltip,
    this.shortcutText,
    required this.icon,
    required this.onPressed,
    this.isActive = false,
    this.activeColor,
    required this.fgColor,
    required this.fgSoftColor,
  });

  @override
  State<_AppBarActionBtn> createState() => _AppBarActionBtnState();
}

class _AppBarActionBtnState extends State<_AppBarActionBtn> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final effectiveActiveColor =
        widget.activeColor ?? Theme.of(context).colorScheme.primary;
    final iconColor = widget.isActive
        ? effectiveActiveColor
        : (_isHovered ? widget.fgColor : widget.fgSoftColor);

    Widget btnContent = AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      width: 32,
      height: 32,
      decoration: BoxDecoration(
        color: widget.isActive
            ? effectiveActiveColor.withValues(alpha: 0.18)
            : (_isHovered
                  ? widget.fgColor.withValues(alpha: 0.10)
                  : Colors.transparent),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(
          color: widget.isActive
              ? effectiveActiveColor.withValues(alpha: 0.45)
              : (_isHovered
                    ? widget.fgColor.withValues(alpha: 0.18)
                    : Colors.transparent),
          width: 1,
        ),
      ),
      child: InkWell(
        onTap: widget.onPressed,
        hoverColor: Colors.transparent,
        splashColor: widget.fgColor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(7),
        child: Center(child: Icon(widget.icon, size: 17, color: iconColor)),
      ),
    );

    return _buildRichTooltip(
      tooltip: widget.tooltip,
      shortcutText: widget.shortcutText,
      child: MouseRegion(
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: SizedBox(width: 32, height: 32, child: btnContent),
        ),
      ),
    );
  }
}

/// Contenedor estilizado para elementos interactivos como menús popup dentro del AppBar
class _AppBarActionWrapper extends StatefulWidget {
  final Widget child;
  final String tooltip;

  const _AppBarActionWrapper({required this.child, required this.tooltip});

  @override
  State<_AppBarActionWrapper> createState() => _AppBarActionWrapperState();
}

class _AppBarActionWrapperState extends State<_AppBarActionWrapper> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg =
        theme.appBarTheme.iconTheme?.color ?? theme.colorScheme.onSurface;

    return _buildRichTooltip(
      tooltip: widget.tooltip,
      child: MouseRegion(
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOut,
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: _isHovered
                  ? fg.withValues(alpha: 0.10)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(
                color: _isHovered
                    ? fg.withValues(alpha: 0.18)
                    : Colors.transparent,
                width: 1,
              ),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(7),
              clipBehavior: Clip.antiAlias,
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

/// Crea un tooltip moderno con soporte para atajos de teclado (Kbd chip).
Widget _buildRichTooltip({
  required String tooltip,
  String? shortcutText,
  required Widget child,
}) {
  if (shortcutText == null || shortcutText.isEmpty) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 350),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E24),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.12),
          width: 0.8,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 8,
            offset: Offset(0, 3),
          ),
        ],
      ),
      textStyle: const TextStyle(
        color: Colors.white,
        fontSize: 12,
        fontWeight: FontWeight.w400,
      ),
      child: child,
    );
  }

  return Tooltip(
    richMessage: TextSpan(
      children: [
        TextSpan(
          text: '$tooltip  ',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.w400,
          ),
        ),
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.3),
                width: 0.8,
              ),
            ),
            child: Text(
              shortcutText,
              style: const TextStyle(
                color: Color(0xFF90CAF9),
                fontSize: 10,
                fontWeight: FontWeight.w700,
                fontFamily: 'Consolas',
                letterSpacing: 0.4,
              ),
            ),
          ),
        ),
      ],
    ),
    waitDuration: const Duration(milliseconds: 350),
    decoration: BoxDecoration(
      color: const Color(0xFF1E1E24),
      borderRadius: BorderRadius.circular(6),
      border: Border.all(
        color: Colors.white.withValues(alpha: 0.12),
        width: 0.8,
      ),
      boxShadow: const [
        BoxShadow(
          color: Color(0x66000000),
          blurRadius: 8,
          offset: Offset(0, 3),
        ),
      ],
    ),
    child: child,
  );
}

class _AppBarDivider extends StatelessWidget {
  final Color color;
  const _AppBarDivider({required this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Center(
        child: Container(
          width: 1,
          height: 18,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                color.withValues(alpha: 0.04),
                color.withValues(alpha: 0.22),
                color.withValues(alpha: 0.04),
              ],
            ),
            borderRadius: BorderRadius.circular(0.5),
          ),
        ),
      ),
    );
  }
}

class _AppBarWrapper extends StatelessWidget {
  final Widget child;
  const _AppBarWrapper({required this.child});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: SizedBox(width: 32, height: 32, child: Center(child: child)),
    );
  }
}

enum _EditorAction { pasteDiff, transfer, compare, envStatus, backup, restore }

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String label;
  final String? subtitle;
  const _MenuRow({
    required this.icon,
    this.iconColor,
    required this.label,
    this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(
      children: [
        Icon(icon, size: 16, color: iconColor ?? cs.onSurfaceVariant),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: const TextStyle(fontSize: 13)),
              if (subtitle != null)
                Text(
                  subtitle!,
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

enum _DocMenuAction {
  wizardAll,
  newFunction,
  newProcedure,
  newDynamicProcedure,
  newPackage,
  newTrigger,
  newType,
  sqlSheet,
  blankText,
  blankYaml,
  openLocal,
}

class _DocumentActionMenu extends StatelessWidget {
  final Color fgColor;
  final Color fgSoftColor;
  final void Function({NewObjectType? initialType}) onOpenWizard;
  final VoidCallback onOpenDynamicProcedure;
  final void Function(String ext) onOpenBlank;
  final VoidCallback onOpenSqlSheet;
  final VoidCallback onOpenFile;

  const _DocumentActionMenu({
    required this.fgColor,
    required this.fgSoftColor,
    required this.onOpenWizard,
    required this.onOpenDynamicProcedure,
    required this.onOpenBlank,
    required this.onOpenSqlSheet,
    required this.onOpenFile,
  });

  @override
  Widget build(BuildContext context) {
    return _AppBarWrapper(
      child: PopupMenuButton<_DocMenuAction>(
        tooltip: 'Nuevo documento / objeto (Ctrl+O para abrir)',
        offset: const Offset(0, 38),
        icon: Icon(Icons.note_add_outlined, size: 18, color: fgSoftColor),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.3),
          ),
        ),
        onSelected: (action) {
          switch (action) {
            case _DocMenuAction.wizardAll:
              onOpenWizard();
              break;
            case _DocMenuAction.newFunction:
              onOpenWizard(initialType: NewObjectType.function);
              break;
            case _DocMenuAction.newProcedure:
              onOpenWizard(initialType: NewObjectType.procedure);
              break;
            case _DocMenuAction.newDynamicProcedure:
              onOpenDynamicProcedure();
              break;
            case _DocMenuAction.newPackage:
              onOpenWizard(initialType: NewObjectType.package);
              break;
            case _DocMenuAction.newTrigger:
              onOpenWizard(initialType: NewObjectType.trigger);
              break;
            case _DocMenuAction.newType:
              onOpenWizard(initialType: NewObjectType.type);
              break;
            case _DocMenuAction.sqlSheet:
              onOpenSqlSheet();
              break;
            case _DocMenuAction.blankText:
              onOpenBlank('txt');
              break;
            case _DocMenuAction.blankYaml:
              onOpenBlank('yaml');
              break;
            case _DocMenuAction.openLocal:
              onOpenFile();
              break;
          }
        },
        itemBuilder: (ctx) => [
          const PopupMenuItem(
            value: _DocMenuAction.newFunction,
            child: _MenuRow(
              icon: Icons.functions_rounded,
              iconColor: Color(0xFF5C2D91),
              label: 'Nueva Función',
              subtitle: 'Función PL/SQL escalar o pipelined',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.newProcedure,
            child: _MenuRow(
              icon: Icons.terminal_rounded,
              iconColor: Color(0xFF107C41),
              label: 'Nuevo Procedimiento',
              subtitle: 'Procedimiento almacenado estándar',
            ),
          ),
          PopupMenuItem(
            value: _DocMenuAction.newDynamicProcedure,
            child: _MenuRow(
              icon: Icons.flash_on_rounded,
              iconColor: Theme.of(context).colorScheme.primary,
              label: 'Nuevo Procedimiento Dinámico',
              subtitle: 'Regla de negocio o cálculo SirWeb',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.newPackage,
            child: _MenuRow(
              icon: Icons.folder_zip_rounded,
              iconColor: Color(0xFF8E44AD),
              label: 'Nuevo Package',
              subtitle: 'Especificación y cuerpo de paquete',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.newTrigger,
            child: _MenuRow(
              icon: Icons.bolt_rounded,
              iconColor: Color(0xFFFF8C00),
              label: 'Nuevo Trigger',
              subtitle: 'Disparador de eventos en tabla',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.newType,
            child: _MenuRow(
              icon: Icons.category_rounded,
              iconColor: Color(0xFF0288D1),
              label: 'Nuevo Type',
              subtitle: 'Tipo objeto estructurado Oracle',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.sqlSheet,
            child: _MenuRow(
              icon: Icons.dataset_outlined,
              iconColor: Color(0xFF607D8B),
              label: 'Documento en blanco (SQL)',
              subtitle: 'Hoja limpia para consultas y scripts',
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _DocMenuAction.blankText,
            child: _MenuRow(
              icon: Icons.description_outlined,
              label: 'Documento de texto plano (.txt)',
              subtitle: 'Notas rápidas o borradores temporales',
            ),
          ),
          const PopupMenuItem(
            value: _DocMenuAction.blankYaml,
            child: _MenuRow(
              icon: Icons.integration_instructions_outlined,
              label: 'Documento YAML (.yaml)',
              subtitle: 'Configuraciones y especificaciones',
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _DocMenuAction.openLocal,
            child: Row(
              children: [
                Icon(Icons.folder_open_outlined, size: 15),
                SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Abrir archivo local…',
                        style: TextStyle(fontSize: 13),
                      ),
                      Text(
                        '.sql, .yaml, .yml, .txt, .pls',
                        style: TextStyle(fontSize: 11, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                Text(
                  'Ctrl+O',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

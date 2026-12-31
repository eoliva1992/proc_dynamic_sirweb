import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:showcaseview/showcaseview.dart';

import '../widgets/guided_tour/tour_overlay_scope.dart';

/// Pantallas / ámbitos cubiertos por el sistema de ayuda guiada.
///
/// Para agregar una nueva pantalla o ventana flotante en el futuro, basta con
/// añadir su valor aquí, registrar sus textos en `tour_catalog.dart` y envolver
/// sus widgets objetivo con `GuidedShowcase`.
enum TourScope {
  mainShell('main_shell', 'Barra principal y navegación'),
  search('search', 'Buscador de procedimientos'),
  procedureEditor('procedure_editor', 'Editor de procedimientos'),
  sqlExecutor('sql_executor', 'Ejecutor SQL / PL-SQL'),
  objectSource('object_source', 'Visor / Editor de objetos Oracle'),
  simpleTextEditor('simple_text_editor', 'Editor de texto y archivos locales'),
  schemaSidebar('schema_sidebar', 'Explorador de esquema lateral'),
  newObjectWizard('new_object_wizard', 'Nuevo objeto o plantilla Oracle'),
  newProcedureDialog('new_procedure_dialog', 'Nuevo procedimiento dinámico'),
  executePlsql('execute_plsql', 'Ejecutar objeto PL/SQL'),
  executeDynamicProc('execute_dynamic_proc', 'Ejecutar procedimiento dinámico'),
  batchTransfer('batch_transfer', 'Transferencia por lote'),
  bulkBackup('bulk_backup', 'Backup masivo de objetos'),
  pasteDiff('paste_diff', 'Comparar texto (Paste Diff)'),
  schemaObjectDiff(
    'schema_object_diff',
    'Comparador de objetos de esquema (Schema Diff)',
  ),
  reverseSqlConfig('reverse_sql_config', 'Configuración Reverse SQL (.yaml)'),
  deployTickets('deploy_tickets', 'Tickets de pase / despliegue'),
  serverConfig('server_config', 'Configuración de servidor y ambientes'),
  plantillasBrowser('plantillas_browser', 'Catálogo de plantillas'),
  plantillaEditor('plantilla_editor', 'Editor de plantilla de código'),
  notesManager('notes_manager', 'Gestor de notas Markdown'),
  schemaCommandPalette('schema_command_palette', 'Búsqueda rápida de esquema'),
  gitConfig('git_config', 'Configuración de repositorio Git'),
  copilotWorkItem('copilot_work_item', 'Chat de Copilot para Work Item');

  final String key;
  final String label;

  const TourScope(this.key, this.label);
}

/// Servicio centralizado que coordina el ciclo de vida de los recorridos
/// guiados (`showcaseview`), su persistencia en [SharedPreferences] y el estado
/// [isTourActive] utilizado por los editores Monaco/WebView2 y atajos globales.
class TourService extends ChangeNotifier {
  static const String _seenPrefix = 'guided_tour_seen_v1_';
  static const String _autoShowKey = 'guided_tour_auto_show_v1';

  final Set<TourScope> _seenScopes = <TourScope>{};
  final Set<TourScope> _autoTriggeredThisSession = <TourScope>{};
  final List<BuildContext> _showcaseContexts = <BuildContext>[];

  bool _loaded = false;
  bool _autoShowEnabled = true;
  bool _isTourActive = false;
  TourScope? _activeScope;
  int _activeStepIndex = 0;
  int _activeTotalSteps = 0;
  BuildContext? _activeShowcaseContext;

  /// Instancia compartida por toda la aplicación.
  static final TourService instance = TourService();

  bool get isLoaded => _loaded;
  bool get autoShowEnabled => _autoShowEnabled;
  bool get isTourActive => _isTourActive;
  TourScope? get activeScope => _activeScope;
  int get activeStepIndex => _activeStepIndex;
  int get activeTotalSteps => _activeTotalSteps;

  /// Carga las preferencias persistidas desde [SharedPreferences].
  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    _seenScopes.clear();
    for (final scope in TourScope.values) {
      if (prefs.getBool('$_seenPrefix${scope.key}') == true) {
        _seenScopes.add(scope);
      }
    }
    _autoShowEnabled = prefs.getBool(_autoShowKey) ?? true;
    _loaded = true;
    notifyListeners();
  }

  /// Registra un [BuildContext] descendiente de un [ShowCaseWidget] (raíz o
  /// de una ventana flotante / modal envuelta en `TourHost`).
  void attachShowcaseContext(BuildContext context) {
    _showcaseContexts.removeWhere((c) => !c.mounted || identical(c, context));
    _showcaseContexts.add(context);
  }

  /// Desregistra un [BuildContext] cuando su `TourHost` / modal se desmonta.
  /// Si ese contexto era el del tour activo, limpia el estado del tour para
  /// evitar dejar `isTourActive == true` bloqueado.
  void detachShowcaseContext(BuildContext context) {
    _showcaseContexts.removeWhere((c) => !c.mounted || identical(c, context));
    if (identical(_activeShowcaseContext, context)) {
      _activeShowcaseContext = null;
      if (_isTourActive) {
        _isTourActive = false;
        _activeScope = null;
        _activeStepIndex = 0;
        _activeTotalSteps = 0;
        notifyListeners();
      }
    }
  }

  bool hasSeen(TourScope scope) => _seenScopes.contains(scope);

  bool shouldAutoStart(TourScope scope) {
    if (!_loaded || !_autoShowEnabled || _isTourActive) return false;
    if (_seenScopes.contains(scope)) return false;
    if (_autoTriggeredThisSession.contains(scope)) return false;
    return true;
  }

  /// Marca un ámbito como visto (en memoria y en disco).
  Future<void> markSeen(TourScope scope) async {
    final added = _seenScopes.add(scope);
    _autoTriggeredThisSession.add(scope);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_seenPrefix${scope.key}', true);
    if (added) notifyListeners();
  }

  /// Activa o desactiva el disparo automático de recorridos en primera visita.
  Future<void> setAutoShowEnabled(bool enabled) async {
    if (_autoShowEnabled == enabled) return;
    _autoShowEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoShowKey, enabled);
    notifyListeners();
  }

  /// Reinicia un ámbito específico para que pueda volver a dispararse.
  Future<void> resetScope(TourScope scope) async {
    _seenScopes.remove(scope);
    _autoTriggeredThisSession.remove(scope);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_seenPrefix${scope.key}');
    notifyListeners();
  }

  /// Reinicia todos los recorridos y vuelve a habilitar el auto-inicio.
  Future<void> resetAll() async {
    _seenScopes.clear();
    _autoTriggeredThisSession.clear();
    _autoShowEnabled = true;
    final prefs = await SharedPreferences.getInstance();
    for (final scope in TourScope.values) {
      await prefs.remove('$_seenPrefix${scope.key}');
    }
    await prefs.setBool(_autoShowKey, true);
    notifyListeners();
  }

  /// Inicia un recorrido guiado filtrando únicamente las claves montadas
  /// actualmente en el árbol (evita fallos cuando algún botón condicional
  /// no está renderizado, por ejemplo COMMIT/ROLLBACK sin cambios pendientes).
  bool startTour({
    required TourScope scope,
    required List<GlobalKey> keys,
    BuildContext? context,
    bool isAuto = false,
  }) {
    if (isAuto && !shouldAutoStart(scope)) return false;
    if (_isTourActive) {
      if (isAuto) return false;
      // En un disparo manual (botón `?` de otra ventana), cerrar el tour
      // previo limpiamente para iniciar el solicitado.
      dismissTour();
    }

    final mountedKeys = keys
        .where((k) => k.currentContext != null && k.currentContext!.mounted)
        .toList();
    if (mountedKeys.isEmpty) return false;

    final resolved = _resolveTourHost(context);
    if (resolved == null) return false;

    if (isAuto) {
      _autoTriggeredThisSession.add(scope);
    }

    _activeScope = scope;
    _activeStepIndex = 0;
    _activeTotalSteps = mountedKeys.length;
    _activeShowcaseContext = resolved.$1;
    _isTourActive = true;
    notifyListeners();

    if (resolved.$2 != null) {
      resolved.$2!.startTour(mountedKeys);
    } else {
      resolved.$3!.startShowCase(mountedKeys);
    }
    return true;
  }

  /// Llamado desde `TourOverlayScope.onStart` / `ShowCaseWidget.onStart`.
  void handleStepStart(int? index, GlobalKey key) {
    if (index != null) {
      _activeStepIndex = index;
    }
    if (!_isTourActive) {
      _isTourActive = true;
    }
    notifyListeners();
  }

  /// Llamado desde `TourOverlayScope.onFinish` / `ShowCaseWidget.onFinish`.
  void handleTourFinished() {
    final finishedScope = _activeScope;
    _isTourActive = false;
    _activeScope = null;
    _activeStepIndex = 0;
    _activeTotalSteps = 0;
    _activeShowcaseContext = null;
    notifyListeners();
    if (finishedScope != null) {
      markSeen(finishedScope);
    }
  }

  /// Avanza al siguiente paso del tour activo.
  void nextStep([BuildContext? context]) {
    final host = _resolveTourHost(context);
    if (host == null || !_isTourActive) return;
    if (host.$2 != null) {
      host.$2!.next();
    } else {
      host.$3!.next();
    }
  }

  /// Retrocede al paso anterior del tour activo.
  void previousStep([BuildContext? context]) {
    final host = _resolveTourHost(context);
    if (host == null || !_isTourActive) return;
    if (_activeStepIndex > 0) {
      if (host.$2 != null) {
        host.$2!.previous();
      } else {
        host.$3!.previous();
      }
    }
  }

  /// Cierra / omite el recorrido activo y lo marca como visto.
  void dismissTour([BuildContext? context, bool disableAutoShow = false]) {
    final dismissedScope = _activeScope;
    final host = _resolveTourHost(context);
    if (host != null) {
      if (host.$2 != null) {
        host.$2!.dismiss();
      } else {
        host.$3!.dismiss();
      }
    }

    _isTourActive = false;
    _activeScope = null;
    _activeStepIndex = 0;
    _activeTotalSteps = 0;
    _activeShowcaseContext = null;
    notifyListeners();

    if (dismissedScope != null) {
      markSeen(dismissedScope);
    }
    if (disableAutoShow) {
      setAutoShowEnabled(false);
    }
  }

  (BuildContext, TourOverlayScopeState?, ShowCaseWidgetState?)?
  _resolveTourHost(BuildContext? context) {
    (BuildContext, TourOverlayScopeState?, ShowCaseWidgetState?)? check(
      BuildContext ctx,
    ) {
      if (!ctx.mounted) return null;
      final overlayState = TourOverlayScope.maybeOf(ctx);
      if (overlayState != null) return (ctx, overlayState, null);
      final legacyState = ctx.findAncestorStateOfType<ShowCaseWidgetState>();
      if (legacyState != null) return (ctx, null, legacyState);
      return null;
    }

    if (context != null) {
      final hit = check(context);
      if (hit != null) return hit;
    }
    if (_activeShowcaseContext != null) {
      final hit = check(_activeShowcaseContext!);
      if (hit != null) return hit;
    }
    _showcaseContexts.removeWhere((c) => !c.mounted);
    for (int i = _showcaseContexts.length - 1; i >= 0; i--) {
      final hit = check(_showcaseContexts[i]);
      if (hit != null) return hit;
    }
    return null;
  }

  /// Restablece el estado en memoria (útil para pruebas unitarias).
  @visibleForTesting
  void resetMemoryForTest() {
    _seenScopes.clear();
    _autoTriggeredThisSession.clear();
    _showcaseContexts.clear();
    _loaded = false;
    _autoShowEnabled = true;
    _isTourActive = false;
    _activeScope = null;
    _activeStepIndex = 0;
    _activeTotalSteps = 0;
    _activeShowcaseContext = null;
  }
}

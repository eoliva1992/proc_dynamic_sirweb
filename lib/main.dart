import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:appflowy_editor/appflowy_editor.dart'
    show AppFlowyEditorLocalizations;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:toastification/toastification.dart';
import 'package:window_manager/window_manager.dart';
import 'app_navigator.dart';
import 'providers/theme_provider.dart';
import 'screens/main_screen.dart';
import 'services/app_log.dart';
import 'services/copilot_config_service.dart';
import 'services/favorites_service.dart';
import 'services/file_association_service.dart';
import 'services/schema_service.dart';
import 'services/server_config_service.dart';
import 'services/single_instance_service.dart';
import 'services/editor_cursor_store.dart';
import 'widgets/_editor_themes.dart';
import 'widgets/code_editor_panel.dart';
import 'widgets/object_source_page.dart';

bool _isKnownWindowsAltRawKeyboardAssertion(Object exception) {
  final msg = exception.toString();
  return msg.contains('event is! RawKeyDownEvent || _keysPressed.isNotEmpty') &&
      msg.contains('RawKeyEventDataWindows');
}

Future<void> main(List<String> args) async {
  // ── Sub-window: visor de código fuente (proceso OS independiente) ──────────
  // Lanzado desde source_float_window.dart via Process.start.
  // Al ser un proceso separado, exit(0) solo termina ESTA ventana, no la principal.
  // Args: ['multi_window', <placeholder>, argumentsJson]
  if (args.firstOrNull == 'multi_window') {
    // Para la sub-ventana se inicializa el binding aquí, fuera de runZonedGuarded,
    // lo cual es correcto porque runApp también se llama aquí (misma zona).
    WidgetsFlutterBinding.ensureInitialized();

    // Captura errores de Flutter en el proceso hijo y los imprime (visibles en
    // debug porque el proceso ya no es DETACHED_PROCESS).
    FlutterError.onError = (details) {
      if (_isKnownWindowsAltRawKeyboardAssertion(details.exception)) return;
      FlutterError.presentError(details);
      debugPrint(
        '[sub-window] FlutterError: ${details.exception}\n${details.stack}',
      );
    };

    // ── Estrategia pre-resize (sin hide/show) ───────────────────────────────
    // Llamamos setSize ANTES de runApp, cuando la superficie de render aún no
    // existe. Flutter la crea directamente al tamaño correcto → sin flash
    // blanco ni reinicios de superficie.
    try {
      await windowManager.ensureInitialized();
      await windowManager.setSize(const Size(1060, 700));
      await windowManager.center();
    } catch (e) {
      debugPrint('[sub-window] windowManager init error: $e');
    }

    final argumentsJson = args.length > 2 ? args[2] : '';
    final data = argumentsJson.isNotEmpty
        ? jsonDecode(argumentsJson) as Map<String, dynamic>
        : <String, dynamic>{};

    final subName = data['name'] as String? ?? '';
    try {
      await windowManager.setTitle(
        subName.isNotEmpty ? '$subName — Código fuente' : 'Sirweb Studio',
      );
    } catch (_) {}

    try {
      await editorThemeStore.loadFromPrefs();
      await editorCursorStore.loadFromPrefs();
    } catch (e) {
      debugPrint('[sub-window] loadFromPrefs error: $e');
    }

    runApp(
      SourceViewerApp(
        name: subName,
        objectType: data['objectType'] as String? ?? '',
        ambiente: data['ambiente'] as String? ?? '',
      ),
    );

    // Solo enfocamos después del primer frame.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await windowManager.focus();
      } catch (_) {}
    });

    return;
  }

  // ── Ventana principal ────────────────────────────────────────────────────────
  // Se inicializa TODO dentro de runZonedGuarded para evitar el "Zone mismatch"
  // de Flutter 3.13+: ensureInitialized y runApp deben estar en la misma zona.
  // Args: cuando Windows lanza vía "Abrir con", llega la ruta del archivo elegido.
  final initialFilePath = args.isNotEmpty && File(args.first).existsSync()
      ? args.first
      : null;

  // Si ya hay una instancia corriendo, se le reenvía el archivo (si lo hay)
  // y este proceso termina sin crear una segunda ventana.
  final isPrimaryInstance = await SingleInstanceService.acquireOrForward(
    initialFilePath,
  );
  if (!isPrimaryInstance) {
    exit(0);
  }

  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();

      // Graceful exit on Ctrl+C / flutter run stop
      ProcessSignal.sigint.watch().listen((_) => exit(0));

      await windowManager.ensureInitialized();
      await windowManager.setTitle('Sirweb Studio');
      await themeStore.loadFromPrefs();
      await editorThemeStore.loadFromPrefs();
      await editorCursorStore.loadFromPrefs();
      await FavoritesService.load();
      unawaited(ServerConfigService().getBaseUrl());
      unawaited(SchemaService.instance.loadMetadata());
      unawaited(CopilotConfigService.instance.loadConfig());
      unawaited(FileAssociationService.registerOpenWithIfNeeded());

      // Catch any unhandled Flutter framework errors: show on-screen instead of closing
      FlutterError.onError = (details) {
        if (_isKnownWindowsAltRawKeyboardAssertion(details.exception)) return;
        FlutterError.presentError(details);
        debugPrint('FlutterError: ${details.exception}\n${details.stack}');
        AppLog.instance.exception(
          details.context?.toString() ?? 'Error de la interfaz',
          details.exception,
          stack: details.stack,
          source: 'Flutter',
          datos: {'Librería': details.library},
        );
      };

      // Diagnóstico solo-debug: `ext.sirweb.evalJs` permite evaluar JS dentro
      // del WebView2 de Monaco desde el VM service.
      CodeEditorPanel.registerDebugEvalExtension();

      runApp(ProcDynamicApp(initialFilePath: initialFilePath));
    },
    (error, stack) {
      debugPrint('Unhandled error: $error\n$stack');
      AppLog.instance.exception('Error no controlado', error, stack: stack);
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack),
      );
    },
  );
}

class ProcDynamicApp extends StatelessWidget {
  final String? initialFilePath;

  const ProcDynamicApp({super.key, this.initialFilePath});

  // ── Theme builder ───────────────────────────────────────────────────────
  //
  // Una sola implementación para claro y oscuro: los colores vienen de la
  // AppPalette declarada junto al tema en `_editor_themes.dart`.

  static ThemeData _fromPalette(AppPalette p, {required bool isDark}) {
    final primaryContainer = isDark
        ? Color.lerp(p.surfaceContainerHigh, p.primary, 0.30)!
        : Color.lerp(p.surface, p.primary, 0.16)!;
    final onPrimaryContainer = AppPalette.ensureMinContrast(
      p.onSurface,
      against: [primaryContainer],
      toward: AppPalette.contrastOn(primaryContainer),
      minRatio: 4.5,
    );
    final secondaryContainer = isDark
        ? Color.lerp(p.surfaceContainerHigh, p.primary, 0.24)!
        : Color.lerp(p.surface, p.primary, 0.14)!;
    final onSecondaryContainer = AppPalette.ensureMinContrast(
      p.onSurface,
      against: [secondaryContainer],
      toward: AppPalette.contrastOn(secondaryContainer),
      minRatio: 4.5,
    );
    final tertiaryContainer = isDark
        ? Color.lerp(p.surfaceContainerHigh, p.tertiary, 0.24)!
        : Color.lerp(p.surface, p.tertiary, 0.14)!;
    final onTertiaryContainer = AppPalette.ensureMinContrast(
      p.onSurface,
      against: [tertiaryContainer],
      toward: AppPalette.contrastOn(tertiaryContainer),
      minRatio: 4.5,
    );
    final errorColor = isDark
        ? const Color(0xFFF28B82)
        : const Color(0xFFC62828);
    final onErrorColor = AppPalette.contrastOn(errorColor);
    final errorContainer = isDark
        ? const Color(0xFF5C1919)
        : const Color(0xFFFFDAD6);
    final onErrorContainer = isDark
        ? const Color(0xFFFFDAD6)
        : const Color(0xFF410002);

    final cs = isDark
        ? ColorScheme.dark(
            primary: p.primary,
            onPrimary: p.onPrimary,
            primaryContainer: primaryContainer,
            onPrimaryContainer: onPrimaryContainer,
            secondary: p.secondary,
            onSecondary: AppPalette.contrastOn(p.secondary),
            secondaryContainer: secondaryContainer,
            onSecondaryContainer: onSecondaryContainer,
            tertiary: p.tertiary,
            onTertiary: AppPalette.contrastOn(p.tertiary),
            tertiaryContainer: tertiaryContainer,
            onTertiaryContainer: onTertiaryContainer,
            error: errorColor,
            onError: onErrorColor,
            errorContainer: errorContainer,
            onErrorContainer: onErrorContainer,
            surface: p.surface,
            surfaceContainer: p.surfaceContainer,
            surfaceContainerLow: p.surfaceContainerLow,
            surfaceContainerHigh: p.surfaceContainerHigh,
            surfaceContainerHighest: p.surfaceContainerHighest,
            onSurface: p.onSurface,
            onSurfaceVariant: p.onSurfaceVariant,
            outline: p.outline,
            outlineVariant: p.outlineVariant,
          )
        : ColorScheme.light(
            primary: p.primary,
            onPrimary: p.onPrimary,
            primaryContainer: primaryContainer,
            onPrimaryContainer: onPrimaryContainer,
            secondary: p.secondary,
            onSecondary: AppPalette.contrastOn(p.secondary),
            secondaryContainer: secondaryContainer,
            onSecondaryContainer: onSecondaryContainer,
            tertiary: p.tertiary,
            onTertiary: AppPalette.contrastOn(p.tertiary),
            tertiaryContainer: tertiaryContainer,
            onTertiaryContainer: onTertiaryContainer,
            error: errorColor,
            onError: onErrorColor,
            errorContainer: errorContainer,
            onErrorContainer: onErrorContainer,
            surface: p.surface,
            surfaceContainer: p.surfaceContainer,
            surfaceContainerLow: p.surfaceContainerLow,
            surfaceContainerHigh: p.surfaceContainerHigh,
            surfaceContainerHighest: p.surfaceContainerHighest,
            onSurface: p.onSurface,
            onSurfaceVariant: p.onSurfaceVariant,
            outline: p.outline,
            outlineVariant: p.outlineVariant,
          );

    final base = isDark ? ThemeData.dark() : ThemeData.light();
    final readableTextButtonFg = AppPalette.ensureMinContrast(
      cs.primary,
      against: [cs.surface, p.scaffoldBg],
      toward: cs.onSurface,
      minRatio: 4.5,
    );

    return base.copyWith(
      colorScheme: cs,
      scaffoldBackgroundColor: p.scaffoldBg,
      appBarTheme: AppBarTheme(
        backgroundColor: p.appBarBg,
        foregroundColor: p.onAppBar,
        elevation: isDark ? 0 : 1,
        iconTheme: IconThemeData(color: p.onAppBar),
        actionsIconTheme: IconThemeData(color: p.onAppBar),
        titleTextStyle: TextStyle(
          color: p.onAppBar,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
      ),
      cardTheme: CardThemeData(color: cs.surface, elevation: isDark ? 0 : 1),
      dialogTheme: DialogThemeData(
        backgroundColor: cs.surface,
        titleTextStyle: TextStyle(
          color: cs.onSurface,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: TextStyle(color: cs.onSurface, fontSize: 13),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: ButtonStyle(
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return cs.onSurface.withValues(alpha: 0.42);
            }
            return null;
          }),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return cs.onSurface.withValues(alpha: 0.12);
            }
            return null;
          }),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cs.onSurface,
          side: BorderSide(color: cs.outline),
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.42),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: readableTextButtonFg,
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.42),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: cs.surfaceContainerHigh,
          foregroundColor: cs.onSurface,
          disabledForegroundColor: cs.onSurface.withValues(alpha: 0.42),
          disabledBackgroundColor: cs.onSurface.withValues(alpha: 0.12),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: isDark
            ? cs.surfaceContainerHigh
            : cs.surfaceContainerHighest,
        selectedColor: cs.secondaryContainer,
        labelStyle: TextStyle(color: cs.onSurface, fontSize: 12),
        secondaryLabelStyle: TextStyle(
          color: cs.onSecondaryContainer,
          fontSize: 12,
        ),
        checkmarkColor: cs.onSecondaryContainer,
        side: BorderSide(color: cs.outlineVariant),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark ? cs.surfaceContainerHighest : const Color(0xFF2B2D30),
          borderRadius: BorderRadius.circular(6),
          border: isDark ? Border.all(color: cs.outline) : null,
        ),
        textStyle: TextStyle(
          color: isDark ? cs.onSurface : Colors.white,
          fontSize: 11.5,
        ),
      ),
      dividerColor: cs.outlineVariant,
      progressIndicatorTheme: ProgressIndicatorThemeData(color: p.primary),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: cs.surfaceContainerHighest,
        contentPadding: const EdgeInsets.symmetric(vertical: 9),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: cs.outline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(4),
          borderSide: BorderSide(color: cs.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: const BorderRadius.all(Radius.circular(4)),
          borderSide: BorderSide(color: p.primary, width: 1.5),
        ),
        hintStyle: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
        prefixIconColor: cs.onSurfaceVariant,
        suffixIconColor: cs.onSurfaceVariant,
      ),
    );
  }

  // ── Per-theme definitions ───────────────────────────────────────────────
  //
  // La paleta de cada tema vive junto a su definición Monaco en
  // `widgets/_editor_themes.dart` (fuente única). Aquí solo se resuelve el id.

  static ThemeData buildThemeFor(String id) {
    final meta = kEditorThemeById[id] ?? kEditorThemes.first;
    return _fromPalette(meta.palette, isDark: meta.isDark);
  }

  static Map<ShortcutActivator, Intent> buildAppShortcuts() {
    return <ShortcutActivator, Intent>{
      ...WidgetsApp.defaultShortcuts,
      // Respaldo para el Historial del Portapapeles de Windows (Win + V):
      // si el evento Ctrl+V sintetizado llega mientras HardwareKeyboard aún
      // conserva la tecla Meta presionada, ejecuta igualmente PasteTextIntent.
      const SingleActivator(LogicalKeyboardKey.keyV, control: true, meta: true):
          const PasteTextIntent(SelectionChangedCause.keyboard),
    };
  }

  @override
  Widget build(BuildContext context) {
    return ToastificationWrapper(
      child: ListenableBuilder(
        listenable: editorThemeStore,
        builder: (_, _) => MaterialApp(
          title: 'Sirweb Studio',
          debugShowCheckedModeBanner: false,
          navigatorKey: rootNavigatorKey,
          theme: ProcDynamicApp.buildThemeFor(editorThemeStore.themeId),
          shortcuts: ProcDynamicApp.buildAppShortcuts(),
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            AppFlowyEditorLocalizations.delegate,
          ],
          home: MainScreen(initialFilePath: initialFilePath),
        ),
      ),
    );
  }
}

// ── Ventana secundaria: visor de código fuente ────────────────────────────────

class SourceViewerApp extends StatelessWidget {
  final String name;
  final String objectType;
  final String ambiente;

  const SourceViewerApp({
    super.key,
    required this.name,
    required this.objectType,
    required this.ambiente,
  });

  @override
  Widget build(BuildContext context) {
    return ToastificationWrapper(
      child: ListenableBuilder(
        listenable: editorThemeStore,
        builder: (_, child) => MaterialApp(
          title: '$name — Código fuente',
          debugShowCheckedModeBanner: false,
          theme: ProcDynamicApp.buildThemeFor(editorThemeStore.themeId),
          shortcuts: ProcDynamicApp.buildAppShortcuts(),
          home: ObjectSourcePage(
            name: name,
            objectType: objectType,
            ambiente: ambiente,
          ),
        ),
      ),
    );
  }
}

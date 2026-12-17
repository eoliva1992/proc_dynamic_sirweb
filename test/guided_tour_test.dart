import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/screens/schema_object_diff_page.dart';
import 'package:proc_dynamic_sirweb/services/tour_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/reverse_sql_config_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/git_repository_config_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/guided_tour/tour_catalog.dart';
import 'package:proc_dynamic_sirweb/widgets/guided_tour/tour_host.dart';
import 'package:proc_dynamic_sirweb/widgets/guided_tour/tour_tooltip_card.dart';
import 'package:proc_dynamic_sirweb/widgets/plantillas/plantilla_editor_window.dart';
import 'package:proc_dynamic_sirweb/widgets/plantillas/plantillas_browser_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/server_config_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:showcaseview/showcaseview.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('TourTooltipCard renders title, description, shortcut and step', (
    tester,
  ) async {
    final service = TourService();
    await service.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(useMaterial3: true),
        home: Scaffold(
          body: TourTooltipCard(
            step: TourCatalog.mainSchemaQuickSearch,
            service: service,
          ),
        ),
      ),
    );

    expect(find.text(TourCatalog.mainSchemaQuickSearch.title), findsOneWidget);
    expect(
      find.text(TourCatalog.mainSchemaQuickSearch.description),
      findsOneWidget,
    );
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.text('Omitir'), findsOneWidget);
    expect(find.text('Finalizar'), findsOneWidget);
  });

  test(
    'TourCatalog.mainShellSteps defines all 23 individual main controls',
    () {
      expect(TourCatalog.mainShellSteps.length, 23);
      final titles = <String>{};
      for (final step in TourCatalog.mainShellSteps) {
        expect(step.title.trim(), isNotEmpty);
        expect(step.description.trim(), isNotEmpty);
        expect(
          titles.add(step.title),
          isTrue,
          reason: 'Duplicate title: ${step.title}',
        );
      }
    },
  );

  testWidgets('GuidedShowcase advances steps and marks scope seen on finish', (
    tester,
  ) async {
    final service = TourService();
    await service.load();

    final key1 = GlobalKey();
    final key2 = GlobalKey();

    await tester.pumpWidget(
      MaterialApp(
        home: ShowCaseWidget(
          onStart: (index, key) => service.handleStepStart(index, key),
          onFinish: () => service.handleTourFinished(),
          disableMovingAnimation: true,
          builder: (showcaseCtx) {
            service.attachShowcaseContext(showcaseCtx);
            return Scaffold(
              body: Column(
                children: [
                  GuidedShowcase(
                    showcaseKey: key1,
                    step: TourCatalog.searchAmbiente,
                    service: service,
                    child: const Text('Target 1'),
                  ),
                  const SizedBox(height: 24),
                  GuidedShowcase(
                    showcaseKey: key2,
                    step: TourCatalog.searchInput,
                    service: service,
                    child: const Text('Target 2'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );

    final started = service.startTour(
      scope: TourScope.search,
      keys: [key1, key2],
    );
    expect(started, isTrue);
    expect(service.isTourActive, isTrue);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text(TourCatalog.searchAmbiente.title), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('Siguiente'), findsOneWidget);

    await tester.tap(find.text('Siguiente'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text(TourCatalog.searchInput.title), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('Anterior'), findsOneWidget);
    expect(find.text('Finalizar'), findsOneWidget);

    await tester.tap(find.text('Finalizar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(service.isTourActive, isFalse);
    expect(service.hasSeen(TourScope.search), isTrue);
  });

  testWidgets('TourHost auto-starts on first visit and allows manual replay', (
    tester,
  ) async {
    final service = TourService.instance;
    await service.load();
    await service.resetScope(TourScope.gitConfig);

    final key1 = GlobalKey();
    VoidCallback? manualTrigger;

    await tester.pumpWidget(
      MaterialApp(
        home: TourHost(
          scope: TourScope.gitConfig,
          autoStartDelay: const Duration(milliseconds: 50),
          keysProvider: () => [key1],
          builder: (showcaseCtx, startTour) {
            manualTrigger = startTour;
            return Scaffold(
              body: Column(
                children: [
                  TourHelpButton(
                    onPressed: startTour,
                    tooltip: 'Ver guía Git',
                    style: TourHelpButtonStyle.toolbar,
                  ),
                  GuidedShowcase(
                    showcaseKey: key1,
                    step: TourCatalog.gitConfigFields,
                    child: const Text('Git Repo Field'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );

    // Wait for auto-start delay + showcase animation.
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 350));

    expect(service.isTourActive, isTrue);
    expect(find.text(TourCatalog.gitConfigFields.title), findsOneWidget);

    // Finish auto-started tour -> scope is marked seen.
    await tester.tap(find.text('Finalizar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(service.isTourActive, isFalse);
    expect(service.hasSeen(TourScope.gitConfig), isTrue);

    // Tapping TourHelpButton replays the tour even though scope is already seen.
    expect(manualTrigger, isNotNull);
    await tester.tap(find.byType(TourHelpButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(service.isTourActive, isTrue);
    expect(find.text(TourCatalog.gitConfigFields.title), findsOneWidget);

    // Dismiss cleanly before test ends.
    await tester.tap(find.text('Finalizar'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(service.isTourActive, isFalse);
  });

  test(
    'TourCatalog.welcomeForScope covers all 22 scopes with welcome cards',
    () {
      expect(
        TourCatalog.welcomeForScope(TourScope.schemaObjectDiff),
        TourCatalog.welcomeSchemaDiff,
      );
      expect(
        TourCatalog.welcomeForScope(TourScope.reverseSqlConfig),
        TourCatalog.welcomeReverseSql,
      );
      for (final scope in TourScope.values) {
        final welcome = TourCatalog.welcomeForScope(scope);
        expect(
          welcome.isWelcome,
          isTrue,
          reason: 'Scope ${scope.name} must have isWelcome=true',
        );
        expect(welcome.title.trim(), isNotEmpty);
        expect(welcome.description.trim(), isNotEmpty);
        expect(
          welcome.highlights,
          isNotEmpty,
          reason: 'Scope ${scope.name} must have highlights',
        );
      }
    },
  );

  testWidgets(
    'TourTooltipCard renders welcome badge, highlights and Comenzar CTA',
    (tester) async {
      final service = TourService();
      await service.load();
      service.handleStepStart(0, GlobalKey());

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: TourTooltipCard(
              step: TourCatalog.welcomeMainShell,
              service: service,
            ),
          ),
        ),
      );

      expect(find.text('BIENVENIDA'), findsOneWidget);
      expect(find.text(TourCatalog.welcomeMainShell.title), findsOneWidget);
      for (final item in TourCatalog.welcomeMainShell.highlights) {
        expect(find.text(item), findsOneWidget);
      }
      expect(find.text('Omitir'), findsOneWidget);
    },
  );

  testWidgets(
    'TourHost with welcomeStep starts on Welcome and advances to Step 2',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.resetScope(TourScope.gitConfig);

      final key1 = GlobalKey();
      final unmountedKey = GlobalKey();

      await tester.pumpWidget(
        MaterialApp(
          home: TourHost(
            scope: TourScope.gitConfig,
            welcomeStep: TourCatalog.welcomeGitConfig,
            autoStartDelay: const Duration(milliseconds: 50),
            keysProvider: () => [unmountedKey, key1],
            builder: (showcaseCtx, startTour) {
              return Scaffold(
                body: GuidedShowcase(
                  showcaseKey: key1,
                  step: TourCatalog.gitConfigFields,
                  child: const Text('Git Repo Field'),
                ),
              );
            },
          ),
        ),
      );

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 350));

      expect(service.isTourActive, isTrue);
      expect(find.text('BIENVENIDA'), findsOneWidget);
      expect(find.text(TourCatalog.welcomeGitConfig.title), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.text('Comenzar'), findsOneWidget);

      await tester.tap(find.text('Comenzar'));
      await tester.pump();
      // A mitad de la transición el overlay sigue montado sin desaparecer.
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.byType(TourTooltipCard), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 260));

      expect(find.text(TourCatalog.gitConfigFields.title), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.text('Finalizar'), findsOneWidget);

      await tester.tap(find.text('Finalizar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(service.isTourActive, isFalse);
    },
  );

  testWidgets(
    'TourHost auto-switches tabs via onBeforeStart/onStepChanged and restores on finish',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.resetScope(TourScope.deployTickets);

      final tab0Key = GlobalKey();
      final tab1Key = GlobalKey();
      var activeTab = 0;
      var tab1Mounted = false;
      int? initialTabBeforeTour;
      late VoidCallback triggerTour;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              return TourHost(
                scope: TourScope.deployTickets,
                welcomeStep: TourCatalog.welcomeDeployTickets,
                autoStart: false,
                onBeforeStart: () {
                  initialTabBeforeTour = activeTab;
                  if (!tab1Mounted) {
                    setState(() => tab1Mounted = true);
                  }
                },
                onStepChanged: (_, key) {
                  if (key == tab1Key && activeTab != 1) {
                    setState(() => activeTab = 1);
                  } else if (key == tab0Key && activeTab != 0) {
                    setState(() => activeTab = 0);
                  }
                },
                onTourFinished: () {
                  if (initialTabBeforeTour != null &&
                      activeTab != initialTabBeforeTour) {
                    setState(() => activeTab = initialTabBeforeTour!);
                  }
                },
                onTourDismissed: () {
                  if (initialTabBeforeTour != null &&
                      activeTab != initialTabBeforeTour) {
                    setState(() => activeTab = initialTabBeforeTour!);
                  }
                },
                keysProvider: () => [tab0Key, tab1Key],
                builder: (showcaseCtx, startTour) {
                  triggerTour = startTour;
                  return Scaffold(
                    body: IndexedStack(
                      index: activeTab,
                      children: [
                        GuidedShowcase(
                          showcaseKey: tab0Key,
                          step: TourCatalog.deployTicketsList,
                          child: const Text('Tickets Tab'),
                        ),
                        if (tab1Mounted)
                          GuidedShowcase(
                            showcaseKey: tab1Key,
                            step: TourCatalog.deployCandidatesToolbar,
                            child: const Text('Candidates Tab'),
                          )
                        else
                          const SizedBox.shrink(),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      );

      // Inicia el tour manualmente desde el tab 0 con el tab 1 aún sin montar.
      triggerTour();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(tab1Mounted, isTrue);
      expect(service.isTourActive, isTrue);
      expect(find.text('BIENVENIDA'), findsOneWidget);
      expect(find.text('1 / 3'), findsOneWidget);

      // Paso 1 -> Paso 2 (Tab Tickets)
      await tester.tap(find.text('Comenzar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(activeTab, 0);
      expect(find.text(TourCatalog.deployTicketsList.title), findsOneWidget);
      expect(find.text('2 / 3'), findsOneWidget);

      // Paso 2 -> Paso 3 (cambio automático al Tab Candidatos)
      await tester.tap(find.text('Siguiente'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.byType(TourTooltipCard), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(activeTab, 1);
      expect(
        find.text(TourCatalog.deployCandidatesToolbar.title),
        findsOneWidget,
      );
      expect(find.text('3 / 3'), findsOneWidget);

      // Paso 3 -> Anterior (regresa automáticamente al Tab Tickets)
      await tester.tap(find.text('Anterior'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(activeTab, 0);
      expect(find.text(TourCatalog.deployTicketsList.title), findsOneWidget);

      // Avanza al final y finaliza -> restaura tab inicial (0)
      await tester.tap(find.text('Siguiente'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(activeTab, 1);

      await tester.tap(find.text('Finalizar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(service.isTourActive, isFalse);
      expect(activeTab, 0);
    },
  );

  testWidgets(
    'SchemaObjectDiffPage renders TourHelpButton and starts guided tour',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.markSeen(TourScope.schemaObjectDiff);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SchemaObjectDiffPage(
              objectName: 'SP_TEST_DEMO',
              objectType: 'PROCEDURE',
              sourceAmbiente: 'DESA',
              onClose: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(TourHelpButton), findsOneWidget);
      expect(service.isTourActive, isFalse);

      // Lanza la guía manualmente desde el botón de ayuda del header
      await tester.tap(find.byType(TourHelpButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(service.isTourActive, isTrue);
      expect(find.text(TourCatalog.welcomeSchemaDiff.title), findsOneWidget);
      expect(find.text('1 / 4'), findsOneWidget);

      // Avanza al paso de Ambientes
      await tester.tap(find.text('Comenzar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      expect(find.text(TourCatalog.schemaDiffAmbientes.title), findsOneWidget);

      // Cierra la guía limpiamente
      await tester.tap(find.text('Omitir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(service.isTourActive, isFalse);
    },
  );

  testWidgets(
    'ReverseSqlConfigDialog renders TourHelpButton and walks through tour',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.markSeen(TourScope.reverseSqlConfig);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReverseSqlConfigDialog(ambiente: 'Desa', onClose: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(TourHelpButton), findsOneWidget);
      expect(service.isTourActive, isFalse);
      // Inicialmente la primera tabla está colapsada (no muestra selector DML)
      expect(find.text('Operación DML'), findsNothing);

      // Lanza la guía desde el botón de ayuda del header
      await tester.tap(find.byType(TourHelpButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(service.isTourActive, isTrue);
      expect(find.text(TourCatalog.welcomeReverseSql.title), findsOneWidget);
      // Bienvenida + 5 zonas del modal + 15 controles de la tabla MERGE = 21 pasos
      expect(find.text('1 / 21'), findsOneWidget);
      // La primera tabla se expandió automáticamente para el recorrido
      expect(find.text('Operación DML'), findsOneWidget);

      Future<void> advanceStep(String buttonLabel) async {
        await tester.tap(find.text(buttonLabel));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
      }

      // Recorre los pasos del modal y los controles de la tabla
      await advanceStep('Comenzar');
      expect(find.text(TourCatalog.reverseSqlScriptName.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlModeToggle.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlHeaderActions.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlVisualArea.title), findsOneWidget);

      // Cabecera + fila de identidad de la tabla
      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableHeader.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableDml.description),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlTableName.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlTablePkAdd.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableSplitFile.title),
        findsOneWidget,
      );

      // Sub-pestaña 0: Filtros & Valores
      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableFilters.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlTableIns.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableNotIns.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableSetColumns.title),
        findsOneWidget,
      );

      // Sub-pestaña 1: SQL & Subconsultas (cambio automático de pestaña)
      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableExists.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlTableSql.title), findsOneWidget);

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableIgnorePk.description),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableColumns.title),
        findsOneWidget,
      );

      // Sub-pestaña 2: Orden & Límite (cambio automático de pestaña)
      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlTableOrderBy.title),
        findsOneWidget,
      );

      await advanceStep('Siguiente');
      expect(find.text(TourCatalog.reverseSqlTableLimit.title), findsOneWidget);

      // Footer
      await advanceStep('Siguiente');
      expect(
        find.text(TourCatalog.reverseSqlFooterApply.title),
        findsOneWidget,
      );

      // Finaliza la guía y verifica restauración del estado colapsado
      await tester.tap(find.text('Finalizar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(service.isTourActive, isFalse);
      expect(find.text('Operación DML'), findsNothing);
    },
  );

  testWidgets(
    'ServerConfigDialog tour navigates automatically across all 4 tabs and restores initial tab',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.setAutoShowEnabled(false);

      tester.view.physicalSize = const Size(1400, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: const Scaffold(body: ServerConfigDialog()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      // Selecciona inicialmente la pestaña 3 (Editor de Código) para verificar restauración.
      await tester.tap(find.text('Editor de Código'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      final tabBar = tester.widget<TabBar>(find.byType(TabBar));
      expect(tabBar.controller!.index, 3);

      // Inicia el recorrido guiado desde TourHelpButton.
      // El header tiene onDoubleTap, por lo que el tap se resuelve tras kDoubleTapTimeout (300ms).
      await tester.tap(find.byType(TourHelpButton));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(service.isTourActive, isTrue);
      final tab2 = tester.widget<TabBar>(find.byType(TabBar));
      expect(tab2.controller!.index, 0);
      expect(find.text(TourCatalog.welcomeServerConfig.title), findsOneWidget);

      Future<void> advance(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      // Recorre pasos avanzando por las 4 pestañas.
      final visitedTabs = <int>{tabBar.controller!.index};
      await advance('Comenzar');
      visitedTabs.add(tabBar.controller!.index);

      for (var safety = 0; safety < 20; safety++) {
        if (find.text('Finalizar').evaluate().isNotEmpty) {
          break;
        }
        await advance('Siguiente');
        visitedTabs.add(tabBar.controller!.index);
      }

      expect(visitedTabs, containsAll(<int>[0, 1, 2, 3]));
      expect(tabBar.controller!.index, 3);
      expect(find.text(TourCatalog.serverEditorCursor.title), findsOneWidget);

      await advance('Finalizar');
      expect(service.isTourActive, isFalse);
      expect(tabBar.controller!.index, 3);
    },
  );

  testWidgets(
    'GitRepositoryConfigDialog tour navigates across Token PAT, Sistema GCM and SSH Local modes',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.setAutoShowEnabled(false);

      tester.view.physicalSize = const Size(1400, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: const Scaffold(body: GitRepositoryConfigDialog()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byType(TourHelpButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 450));

      expect(service.isTourActive, isTrue);
      expect(find.text(TourCatalog.welcomeGitConfig.title), findsOneWidget);

      Future<void> advance(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      await advance('Comenzar');
      expect(find.text(TourCatalog.gitConfigRemoteUrl.title), findsOneWidget);

      await advance('Siguiente');
      expect(find.text(TourCatalog.gitConfigLocalPath.title), findsOneWidget);

      await advance('Siguiente');
      expect(
        find.text(TourCatalog.gitConfigAuthSelector.title),
        findsOneWidget,
      );

      await advance('Siguiente');
      expect(find.text(TourCatalog.gitConfigAuthToken.title), findsOneWidget);

      await advance('Siguiente');
      expect(find.text(TourCatalog.gitConfigAuthSystem.title), findsOneWidget);

      await advance('Siguiente');
      expect(find.text(TourCatalog.gitConfigAuthSsh.title), findsOneWidget);

      await advance('Siguiente');
      expect(find.text(TourCatalog.gitConfigActions.title), findsOneWidget);

      await advance('Finalizar');
      expect(service.isTourActive, isFalse);
    },
  );

  testWidgets(
    'PlantillasBrowserDialog tour opens sidebar step and restores initial state',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.setAutoShowEnabled(false);

      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: Scaffold(body: PlantillasBrowserDialog(close: ([_]) {})),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byType(TourHelpButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 450));

      expect(service.isTourActive, isTrue);
      expect(find.text(TourCatalog.welcomePlantillas.title), findsOneWidget);

      Future<void> advance(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      var sawSidebarStep = false;
      await advance('Comenzar');
      for (var safety = 0; safety < 10; safety++) {
        if (find
            .text(TourCatalog.plantillasSidebar.title)
            .evaluate()
            .isNotEmpty) {
          sawSidebarStep = true;
        }
        if (find.text('Finalizar').evaluate().isNotEmpty) {
          break;
        }
        await advance('Siguiente');
      }

      expect(sawSidebarStep, isTrue);
      await advance('Finalizar');
      expect(service.isTourActive, isFalse);
    },
  );

  testWidgets(
    'Plantilla editor window renders TourHelpButton and completes guided tour',
    (tester) async {
      final service = TourService.instance;
      await service.load();
      await service.setAutoShowEnabled(false);

      tester.view.physicalSize = const Size(1400, 960);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(useMaterial3: true),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => showPlantillaEditorWindow(ctx),
                child: const Text('Abrir nueva plantilla'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir nueva plantilla'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(TourHelpButton), findsOneWidget);

      await tester.tap(find.byType(TourHelpButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 450));

      expect(service.isTourActive, isTrue);
      expect(
        find.text(TourCatalog.welcomePlantillaEditor.title),
        findsOneWidget,
      );

      Future<void> advance(String label) async {
        await tester.tap(find.text(label));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      await advance('Comenzar');
      expect(
        find.text(TourCatalog.plantillaEditorMetadata.title),
        findsOneWidget,
      );

      await advance('Siguiente');
      expect(
        find.text(TourCatalog.plantillaEditorCategory.title),
        findsOneWidget,
      );

      await advance('Siguiente');
      expect(
        find.text(TourCatalog.plantillaEditorPlaceholders.title),
        findsOneWidget,
      );

      await advance('Siguiente');
      expect(find.text(TourCatalog.plantillaEditorCode.title), findsOneWidget);

      await advance('Siguiente');
      expect(
        find.text(TourCatalog.plantillaEditorActions.title),
        findsOneWidget,
      );

      await advance('Finalizar');
      expect(service.isTourActive, isFalse);
    },
  );

  testWidgets('TourHelpButton renders all three visual styles', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              TourHelpButton(
                onPressed: () => tapped++,
                style: TourHelpButtonStyle.toolbar,
              ),
              TourHelpButton(
                onPressed: () => tapped++,
                style: TourHelpButtonStyle.headerDark,
              ),
              TourHelpButton(
                onPressed: () => tapped++,
                style: TourHelpButtonStyle.headerAdaptive,
                color: Colors.indigo,
              ),
            ],
          ),
        ),
      ),
    );

    final buttons = find.byType(TourHelpButton);
    expect(buttons, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      await tester.tap(buttons.at(i));
    }
    expect(tapped, 3);
  });
}

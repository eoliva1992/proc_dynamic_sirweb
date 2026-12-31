import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/object_source/object_source_package_nav.dart';
import 'package:proc_dynamic_sirweb/widgets/plsql_symbols.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(body: child),
  );
}

void main() {
  group('ObjectSourcePackageNav — sección VARIABLES con tipo de dato', () {
    const sampleSubprograms = [
      (name: 'PR_CALCULAR', kind: 'PROCEDURE', line: 10),
      (name: 'FN_TOTAL', kind: 'FUNCTION', line: 35),
    ];

    const sampleBodyVars = [
      PlSqlSymbol(
        name: 'g_contador',
        kind: PlSqlSymbolKind.variable,
        dataType: 'NUMBER(10)',
        line: 4,
      ),
      PlSqlSymbol(
        name: 'c_estado_activo',
        kind: PlSqlSymbolKind.constant,
        dataType: 'VARCHAR2(20)',
        line: 5,
      ),
      PlSqlSymbol(
        name: 'v_poliza',
        kind: PlSqlSymbolKind.variable,
        dataType: 'POLIZA.CD_POLIZA%TYPE',
        scope: 'PR_CALCULAR',
        line: 12,
      ),
    ];

    const sampleSpecVars = [
      PlSqlSymbol(
        name: 'g_version',
        kind: PlSqlSymbolKind.constant,
        dataType: 'VARCHAR2(10)',
        line: 3,
      ),
    ];

    testWidgets('muestra el tipo de dato debajo del nombre de cada variable', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          ObjectSourcePackageNav(
            subprograms: sampleSubprograms,
            specSubprograms: sampleSubprograms,
            variables: sampleBodyVars,
            activeSubprogram: null,
            objectType: 'PACKAGE',
            objectName: 'PCK_PRUEBA',
            ambiente: 'Desa',
            isDark: true,
            specCtrl: null,
            tabCtrl: null,
            onSubprogramSelected: (_) {},
          ),
        ),
      );

      expect(find.text('SUBPROGRAMAS'), findsOneWidget);
      expect(find.text('VARIABLES'), findsOneWidget);

      expect(find.text('g_contador'), findsOneWidget);
      expect(find.text('NUMBER(10)'), findsOneWidget);

      expect(find.text('c_estado_activo'), findsOneWidget);
      expect(find.text('VARCHAR2(20)'), findsOneWidget);

      expect(find.text('v_poliza'), findsOneWidget);
      expect(find.text('POLIZA.CD_POLIZA%TYPE'), findsOneWidget);

      // Badges V / C
      expect(find.text('V'), findsNWidgets(2));
      expect(find.text('C'), findsOneWidget);
    });

    testWidgets('filtra variables por nombre y también por tipo de dato', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          ObjectSourcePackageNav(
            subprograms: sampleSubprograms,
            specSubprograms: sampleSubprograms,
            variables: sampleBodyVars,
            activeSubprogram: null,
            objectType: 'PACKAGE',
            objectName: 'PCK_PRUEBA',
            ambiente: 'Desa',
            isDark: true,
            specCtrl: null,
            tabCtrl: null,
            onSubprogramSelected: (_) {},
          ),
        ),
      );

      // Filtrar por tipo de dato (%TYPE)
      await tester.enterText(find.byType(TextField), '%type');
      await tester.pump();

      expect(find.text('v_poliza'), findsOneWidget);
      expect(find.text('POLIZA.CD_POLIZA%TYPE'), findsOneWidget);
      expect(find.text('g_contador'), findsNothing);
      expect(find.text('c_estado_activo'), findsNothing);
      expect(find.text('PR_CALCULAR'), findsNothing);
    });

    testWidgets('permite colapsar y expandir la sección VARIABLES', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          ObjectSourcePackageNav(
            subprograms: sampleSubprograms,
            specSubprograms: sampleSubprograms,
            variables: sampleBodyVars,
            activeSubprogram: null,
            objectType: 'PACKAGE',
            objectName: 'PCK_PRUEBA',
            ambiente: 'Desa',
            isDark: true,
            specCtrl: null,
            tabCtrl: null,
            onSubprogramSelected: (_) {},
          ),
        ),
      );

      expect(find.text('g_contador'), findsOneWidget);

      await tester.tap(find.text('VARIABLES'));
      await tester.pump();

      expect(find.text('g_contador'), findsNothing);
      expect(find.text('NUMBER(10)'), findsNothing);

      await tester.tap(find.text('VARIABLES'));
      await tester.pump();

      expect(find.text('g_contador'), findsOneWidget);
      expect(find.text('NUMBER(10)'), findsOneWidget);
    });

    testWidgets(
      'cambia entre variables de Spec y Body según el TabController',
      (tester) async {
        final tabCtrl = TabController(length: 2, vsync: const TestVSync());
        addTearDown(tabCtrl.dispose);

        await tester.pumpWidget(
          _wrap(
            ObjectSourcePackageNav(
              subprograms: sampleSubprograms,
              specSubprograms: sampleSubprograms,
              variables: sampleBodyVars,
              specVariables: sampleSpecVars,
              activeSubprogram: null,
              objectType: 'PACKAGE',
              objectName: 'PCK_PRUEBA',
              ambiente: 'Desa',
              isDark: true,
              specCtrl: null,
              tabCtrl: tabCtrl,
              onSubprogramSelected: (_) {},
            ),
          ),
        );

        // Pestaña 0 = Spec
        expect(find.text('g_version'), findsOneWidget);
        expect(find.text('VARCHAR2(10)'), findsOneWidget);
        expect(find.text('g_contador'), findsNothing);

        // Cambiar a Pestaña 1 = Body
        tabCtrl.index = 1;
        await tester.pump();

        expect(find.text('g_contador'), findsOneWidget);
        expect(find.text('NUMBER(10)'), findsOneWidget);
        expect(find.text('g_version'), findsNothing);
      },
    );
  });
}

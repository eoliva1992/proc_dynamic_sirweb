import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/artifact_list_editor.dart';

void main() {
  testWidgets('ArtifactListEditor agrega elemento con Enter', (tester) async {
    List<String> items = ['PROC_1'];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return ArtifactListEditor(
                title: 'Procedimientos',
                hintText: 'Ingresa procedimiento',
                icon: Icons.bolt,
                color: Colors.blue,
                items: items,
                onChanged: (updated) => setState(() => items = updated),
              );
            },
          ),
        ),
      ),
    );

    expect(find.text('PROC_1'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);

    // Escribir un nuevo ítem
    final textField = find.byType(TextField);
    await tester.enterText(textField, 'PROC_2');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(items, contains('PROC_2'));
    expect(find.text('PROC_2'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('ArtifactListEditor parsea y separa texto con comas al pegar', (
    tester,
  ) async {
    List<String> items = [];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return ArtifactListEditor(
                title: 'Reglas de Negocio',
                hintText: 'Ingresa regla',
                icon: Icons.rule,
                color: Colors.amber,
                items: items,
                initiallyExpanded: true,
                onChanged: (updated) => setState(() => items = updated),
              );
            },
          ),
        ),
      ),
    );

    // Ingresar string con comas
    final textField = find.byType(TextField);
    await tester.enterText(textField, 'RN_A, RN_B, RN_C, RN_A');
    await tester.pump();
    await tester.tap(find.text('Agregar'));
    await tester.pumpAndSettle();

    // Comprobar que agregó los 3 elementos sin duplicados
    expect(items.length, 3);
    expect(items, ['RN_A', 'RN_B', 'RN_C']);
    expect(find.text('RN_A'), findsOneWidget);
    expect(find.text('RN_B'), findsOneWidget);
    expect(find.text('RN_C'), findsOneWidget);
  });

  testWidgets(
    'ArtifactListEditor elimina elementos con botón (x) y limpiar todo',
    (tester) async {
      List<String> items = ['ITEM_1', 'ITEM_2'];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ArtifactListEditor(
                  title: 'Scripts SQL',
                  hintText: 'Ingresa script',
                  icon: Icons.code,
                  color: Colors.teal,
                  items: items,
                  onChanged: (updated) => setState(() => items = updated),
                );
              },
            ),
          ),
        ),
      );

      expect(find.text('ITEM_1'), findsOneWidget);
      expect(find.text('ITEM_2'), findsOneWidget);

      // Eliminar el primer chip haciendo clic en su botón de cerrar
      final closeIcons = find.byIcon(Icons.close_rounded);
      expect(closeIcons, findsNWidgets(2));
      await tester.tap(closeIcons.first);
      await tester.pumpAndSettle();

      expect(items, ['ITEM_2']);

      // Clic en Limpiar
      final clearBtn = find.text('Limpiar');
      expect(clearBtn, findsOneWidget);
      await tester.tap(clearBtn);
      await tester.pumpAndSettle();

      expect(items, isEmpty);
      expect(find.text('Limpiar'), findsNothing);
    },
  );

  testWidgets(
    'ArtifactListEditor inicia colapsado cuando items esta vacio y se expande al tocar la cabecera',
    (tester) async {
      List<String> items = [];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ArtifactListEditor(
                  title: 'Procedimientos',
                  hintText: 'Ingresa procedimiento',
                  icon: Icons.code,
                  color: Colors.blue,
                  items: items,
                  onChanged: (updated) => setState(() => items = updated),
                );
              },
            ),
          ),
        ),
      );

      // Al estar vacio, por defecto inicia colapsado (no se ve el TextField)
      expect(find.byType(TextField), findsNothing);

      // Tocar la cabecera para expandir
      await tester.tap(find.text('Procedimientos'));
      await tester.pumpAndSettle();

      // Ahora el campo de texto es visible
      expect(find.byType(TextField), findsOneWidget);

      // Tocar el chevron para colapsar nuevamente
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down_rounded));
      await tester.pumpAndSettle();

      // Vuelve a estar colapsado
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets('ArtifactListEditor copia nombre individual y copia todos', (
    tester,
  ) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final items = ['PKG_A', 'PKG_B'];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ArtifactListEditor(
            title: 'Paquetes',
            hintText: 'Ingresa paquete',
            icon: Icons.folder_zip_outlined,
            color: Colors.blue,
            items: items,
            onChanged: (_) {},
          ),
        ),
      ),
    );

    // Copiar un elemento individual
    await tester.tap(find.byIcon(Icons.content_copy_rounded).first);
    await tester.pumpAndSettle();
    expect(copiedText, 'PKG_A');

    // Copiar todos los elementos
    await tester.tap(find.text('Copiar'));
    await tester.pumpAndSettle();
    expect(copiedText, 'PKG_A, PKG_B');
  });

  testWidgets(
    'ArtifactListEditor permite renombrar un chip con doble clic y dispara onItemRenamed',
    (tester) async {
      List<String> items = ['RN_OLD', 'RN_KEEP'];
      String? renamedFrom;
      String? renamedTo;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ArtifactListEditor(
                  title: 'Reglas de Negocio',
                  hintText: 'Ingresa regla',
                  icon: Icons.bolt,
                  color: Colors.amber,
                  items: items,
                  onChanged: (updated) => setState(() => items = updated),
                  onItemRenamed: (oldName, newName) => setState(() {
                    renamedFrom = oldName;
                    renamedTo = newName;
                    items = items
                        .map((e) => e == oldName ? newName : e)
                        .toList();
                  }),
                );
              },
            ),
          ),
        ),
      );

      // Doble clic sobre el primer chip
      final chipText = find.text('RN_OLD');
      await tester.tap(chipText);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(chipText);
      await tester.pumpAndSettle();

      // Aparece el TextField inline con el valor actual
      final editField = find.byType(TextField).last;
      await tester.enterText(editField, 'RN_NEW');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(renamedFrom, 'RN_OLD');
      expect(renamedTo, 'RN_NEW');
      expect(items, ['RN_NEW', 'RN_KEEP']);
      expect(find.text('RN_NEW'), findsOneWidget);
      expect(find.text('RN_OLD'), findsNothing);
    },
  );

  testWidgets(
    'ArtifactListEditor rechaza duplicados y permite cancelar edicion inline',
    (tester) async {
      List<String> items = ['TRG_1', 'TRG_2'];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return ArtifactListEditor(
                  title: 'Triggers',
                  hintText: 'Ingresa trigger',
                  icon: Icons.alarm_on_rounded,
                  color: Colors.orange,
                  items: items,
                  onChanged: (updated) => setState(() => items = updated),
                );
              },
            ),
          ),
        ),
      );

      // Doble clic sobre TRG_1 e intentar renombrarlo a TRG_2 (duplicado)
      final chipText = find.text('TRG_1');
      await tester.tap(chipText);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(chipText);
      await tester.pumpAndSettle();

      final editField = find.byType(TextField).last;
      await tester.enterText(editField, 'TRG_2');
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pumpAndSettle();

      // No debe cambiar porque es duplicado
      expect(items, ['TRG_1', 'TRG_2']);

      // Doble clic de nuevo y cancelar con el botón X
      await tester.tap(find.text('TRG_1'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('TRG_1'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, 'TRG_OTRO');
      await tester.tap(find.byTooltip('Cancelar (Esc)'));
      await tester.pumpAndSettle();

      expect(items, ['TRG_1', 'TRG_2']);
      expect(find.text('TRG_1'), findsOneWidget);
    },
  );
}

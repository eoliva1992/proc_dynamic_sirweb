import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_attachment_preview_dialog.dart';

void main() {
  group('Attachment / Local File Preview Search Bar', () {
    late Directory tempDir;
    late File sqlFile;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('preview_search_test_');
      sqlFile = File('${tempDir.path}${Platform.pathSeparator}pase_prima.sql')
        ..writeAsStringSync('''
-- Script de pase
SELECT CD_PROCEDIMIENTO FROM PROCEDIMIENTO WHERE ST_PROCEDIMIENTO = 1;
UPDATE PRODUCTO SET CD_PROCEDIMIENTO = 'P_PRIMA' WHERE CD_PRODUCTO = 10;
SELECT COUNT(*) FROM PROCEDIMIENTO;
COMMIT;
''');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    testWidgets(
      'Botón lupa abre buscador, cuenta coincidencias, navega Anterior/Siguiente y Esc cierra solo la barra',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showLocalFilePreviewDialog(
                        context,
                        filePath: sqlFile.path,
                        fileName: 'pase_prima.sql',
                      );
                    },
                    child: const Text('Abrir visor'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir visor'));
        await tester.pumpAndSettle();

        // Barra oculta inicialmente, botón lupa visible
        expect(
          find.byKey(const ValueKey('attachment_preview_search_bar')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('attachment_preview_search_toggle')),
          findsOneWidget,
        );

        // Abrir con botón lupa
        await tester.tap(
          find.byKey(const ValueKey('attachment_preview_search_toggle')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('attachment_preview_search_bar')),
          findsOneWidget,
        );

        // Buscar 'PROCEDIMIENTO' (aparece 5 veces en el script:
        // CD_PROCEDIMIENTO, FROM PROCEDIMIENTO, ST_PROCEDIMIENTO, CD_PROCEDIMIENTO, FROM PROCEDIMIENTO)
        await tester.enterText(
          find.byKey(const ValueKey('attachment_preview_search_field')),
          'procedimiento',
        );
        await tester.pumpAndSettle();

        expect(find.text('1 / 5'), findsOneWidget);

        // Siguiente coincidencia
        await tester.tap(
          find.byKey(const ValueKey('attachment_preview_search_next')),
        );
        await tester.pumpAndSettle();
        expect(find.text('2 / 5'), findsOneWidget);

        // Coincidencia anterior
        await tester.tap(
          find.byKey(const ValueKey('attachment_preview_search_prev')),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 / 5'), findsOneWidget);

        // Término inexistente -> Sin resultados
        await tester.enterText(
          find.byKey(const ValueKey('attachment_preview_search_field')),
          'NO_EXISTE_XYZ',
        );
        await tester.pumpAndSettle();
        expect(find.text('Sin resultados'), findsOneWidget);

        // Escape cierra solo la barra de búsqueda y deja abierto el visor
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('attachment_preview_search_bar')),
          findsNothing,
        );
        expect(find.text('pase_prima.sql'), findsOneWidget);
      },
    );

    testWidgets(
      'Ctrl+F abre la barra de búsqueda y funciona en modo Cambios (Diff)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showLocalFilePreviewDialog(
                        context,
                        filePath: sqlFile.path,
                        fileName: 'pase_prima.sql',
                        diffLabel: 'Ver cambios del chat',
                        diffLoader: () async => const LocalFileDiffData(
                          origText: 'SELECT 1 FROM DUAL;\nCOMMIT;\n',
                          modText:
                              'SELECT 1 FROM DUAL;\nSELECT TASA FROM PRIMA;\nSELECT TASA FROM PRIMA_HIST;\nCOMMIT;\n',
                          origLabel: 'Antes',
                          modLabel: 'Actual',
                        ),
                      );
                    },
                    child: const Text('Abrir diff'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Abrir diff'));
        await tester.pumpAndSettle();

        // Abrir con Ctrl+F
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('attachment_preview_search_bar')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('attachment_preview_search_field')),
          'TASA',
        );
        await tester.pumpAndSettle();

        expect(find.text('1 / 2'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('attachment_preview_search_next')),
        );
        await tester.pumpAndSettle();
        expect(find.text('2 / 2'), findsOneWidget);
      },
    );
  });
}

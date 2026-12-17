import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_export_progress_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tempDir;
  late DeployTicketExporterService exporter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('export_dialog_test_');
    exporter = DeployTicketExporterService();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  DeployTicket buildSampleTicket() => DeployTicket(
    id: 'ticket-ui-1',
    numeroSolicitud: '555',
    usuarioCrea: 'eoliva',
    autoriza: 'jefe',
    sql: [
      DeployTicketScript(nombre: 'script_a', contenido: 'SELECT 1 FROM DUAL;'),
      DeployTicketScript(nombre: 'script_b', contenido: 'SELECT 2 FROM DUAL;'),
    ],
    bloqueLogico: [DeployTicketScript(nombre: 'blk_uno', contenido: 'NULL;')],
  );

  testWidgets(
    'permite filtrar, seleccionar/deseleccionar artefactos y toggles Excel/Auditoría antes de exportar',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DeployTicketExportProgressDialog(
              ticket: buildSampleTicket(),
              exporterService: exporter,
              initialTargetDirectory: tempDir.path,
              directoryPicker: (_) async => tempDir.path,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Estado inicial: 3/3 artefactos seleccionados + Excel y Auditoría activos
      expect(find.text('Archivos / Scripts a exportar (3/3):'), findsOneWidget);
      expect(find.text('script_a'), findsOneWidget);
      expect(find.text('script_b'), findsOneWidget);
      expect(find.text('blk_uno'), findsOneWidget);

      // Botón Exportar habilitado
      final exportBtnFinder = find.byKey(const ValueKey('export_start_btn'));
      expect(tester.widget<FilledButton>(exportBtnFinder).onPressed, isNotNull);

      // Filtrar por categoría BLK
      await tester.tap(find.text('BLK (1)'));
      await tester.pumpAndSettle();
      expect(find.text('blk_uno'), findsOneWidget);
      expect(find.text('script_a'), findsNothing);

      // Volver a Todos
      await tester.tap(find.text('Todos (3)'));
      await tester.pumpAndSettle();

      // Deseleccionar todos los scripts, Excel y Auditoría -> Exportar deshabilitado
      await tester.tap(find.text('Deseleccionar todos'));
      await tester.pumpAndSettle();
      expect(find.text('Archivos / Scripts a exportar (0/3):'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('export_include_excel_checkbox')),
      );
      await tester.tap(
        find.byKey(const ValueKey('export_include_audit_checkbox')),
      );
      await tester.pumpAndSettle();

      expect(tester.widget<FilledButton>(exportBtnFinder).onPressed, isNull);

      // Marcar solo script_b y exportar (sin Excel ni Auditoría)
      await tester.tap(
        find.byKey(const ValueKey('export_artifact_checkbox_SQL::script_b')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Archivos / Scripts a exportar (1/3):'), findsOneWidget);
      expect(tester.widget<FilledButton>(exportBtnFinder).onPressed, isNotNull);

      await tester.runAsync(() async {
        await tester.tap(exportBtnFinder);
        for (var i = 0; i < 60; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final dirs = tempDir.listSync().whereType<Directory>().toList();
          if (dirs.isNotEmpty && dirs.first.listSync().isNotEmpty) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            break;
          }
        }
      });
      await tester.pumpAndSettle();

      // Verificar resumen dinámico: 1 script, 0 XLSX, 0 Auditoría
      expect(find.text('Archivos generados correctamente'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('0'), findsNWidgets(2));
      expect(find.textContaining('script_b'), findsOneWidget);
      expect(find.textContaining('script_a'), findsNothing);
      expect(find.textContaining('pase_archivo_'), findsNothing);
      expect(find.textContaining('pase_script_'), findsNothing);
    },
  );
}

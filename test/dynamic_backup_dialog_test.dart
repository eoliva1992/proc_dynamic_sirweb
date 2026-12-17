import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/providers/procedimientos_provider.dart';
import 'package:proc_dynamic_sirweb/widgets/dynamic_backup_dialog.dart';
import 'package:proc_dynamic_sirweb/widgets/procedure_card.dart';

void main() {
  const sampleProc = Procedimiento(
    cdProcedimiento: 'RN_CALCULO_PRIMA',
    deTexto: 'BEGIN NULL; END;',
    inConfiguracion: 'D',
    version: 3,
    stProcedimiento: '1',
    cdUsuario: 'EOLIVA',
  );

  String? copiedText;

  setUp(() {
    copiedText = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<dynamic, dynamic>;
            copiedText = args['text'] as String?;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('renderiza título, procedimiento/ambiente y cierra con Cancelar', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showDynamicBackupDialog(
                ctx,
                procedimiento: sampleProc,
                ambiente: 'QA',
                cdUsuario: 'EOLIVA',
              ),
              child: const Text('Abrir'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Abrir'));
    await tester.pumpAndSettle();

    expect(find.text('Generar script de regla de negocio'), findsOneWidget);
    expect(find.text('RN_CALCULO_PRIMA (QA)'), findsOneWidget);
    expect(find.text('MERGE'), findsOneWidget);
    expect(find.text('INSERT'), findsOneWidget);
    expect(find.text('UPDATE'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();

    expect(find.text('Generar script de regla de negocio'), findsNothing);
    expect(copiedText, isNull);
  });

  testWidgets('copia script MERGE, INSERT y UPDATE según el modo seleccionado', (
    tester,
  ) async {
    Future<void> openAndCopy(String? modeLabel) async {
      await tester.tap(find.text('Abrir'));
      await tester.pumpAndSettle();
      if (modeLabel != null) {
        await tester.tap(find.text(modeLabel));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Copiar script'));
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () => showDynamicBackupDialog(
                ctx,
                procedimiento: sampleProc,
                ambiente: 'Desa',
                cdUsuario: 'EOLIVA',
              ),
              child: const Text('Abrir'),
            ),
          ),
        ),
      ),
    );

    // Por defecto: MERGE
    await openAndCopy(null);
    expect(copiedText, isNotNull);
    expect(copiedText, contains('MERGE INTO SIR.PROCEDIMIENTODINAMICO'));
    expect(copiedText, contains('RN_CALCULO_PRIMA'));

    // INSERT
    await openAndCopy('INSERT');
    expect(copiedText, contains('INSERT INTO SIR.PROCEDIMIENTODINAMICO'));
    expect(copiedText, isNot(contains('MERGE INTO')));

    // UPDATE
    await openAndCopy('UPDATE');
    expect(copiedText, contains('UPDATE SIR.PROCEDIMIENTODINAMICO'));
    expect(copiedText, isNot(contains('MERGE INTO')));
  });

  testWidgets('ProcedureCard abre el generador de backup con su ambiente', (
    tester,
  ) async {
    final prevUser = procedimientosProvider.cdUsuario;
    procedimientosProvider.setCdUsuario('EOLIVA');
    addTearDown(() => procedimientosProvider.setCdUsuario(prevUser));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProcedureCard(
            procedimiento: sampleProc,
            ambiente: 'Replica',
            onTap: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Backup a .sql'));
    await tester.pumpAndSettle();

    expect(find.text('Generar script de regla de negocio'), findsOneWidget);
    expect(find.text('RN_CALCULO_PRIMA (REPLICA)'), findsOneWidget);

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
  });
}

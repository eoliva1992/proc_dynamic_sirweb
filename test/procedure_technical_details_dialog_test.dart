import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/models/uso_procedimiento.dart';
import 'package:proc_dynamic_sirweb/models/variable_dinamica.dart';
import 'package:proc_dynamic_sirweb/widgets/procedure_technical_details_dialog.dart';

void main() {
  final sampleProc = Procedimiento(
    cdProcedimiento: 'PR_REGLA_DEMO',
    deTexto: '''
DECLARE
  v_total NUMBER := 0;
BEGIN
  SELECT c.nu_cotizacion
    INTO v_total
    FROM sir.cotizacion c
   WHERE c.cd_producto = g_cd_producto;
  pkg_motor.evaluar(v_total);
END;
''',
    inConfiguracion: 'B',
    version: 5,
    stProcedimiento: '1',
    feModificacion: '2026-04-15 10:30:00',
    cdUsuario: 'EOLIVA',
  );

  final sampleVars = const [
    VariableDinamica(
      cdVariable: 'G_CD_PRODUCTO',
      deVariable: 'Código de producto activo',
      inConfiguracion: 'B',
    ),
  ];

  Widget buildHarness({
    required FetchUsosProcedimientoFn fetchUsos,
    bool hasUnsavedChanges = false,
    VoidCallback? onOpenInEditor,
    VoidCallback? onClose,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 1000,
          height: 800,
          child: ProcedureTechnicalDetailsDialog(
            procedimiento: sampleProc,
            ambiente: 'Desa',
            hasUnsavedChanges: hasUnsavedChanges,
            onOpenInEditor: onOpenInEditor,
            onClose: onClose ?? () {},
            fetchUsos: fetchUsos,
            knownVariables: sampleVars,
          ),
        ),
      ),
    );
  }

  testWidgets('renders metadata, analysis tab, and DB usages tab', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var editorOpened = false;

    await tester.pumpWidget(
      buildHarness(
        hasUnsavedChanges: true,
        onOpenInEditor: () => editorOpened = true,
        fetchUsos: (cd, {String? ambiente}) async => const UsosProcedimiento(
          usos: [
            UsoProcedimiento(
              tabla: 'PRODUCTO',
              columna: 'CD_PROCEDIMIENTO',
              entidades: [
                EntidadUso(
                  tipo: 'Producto',
                  codigo: '100',
                  descripcion: 'Auto Total',
                ),
              ],
              sql: 'SELECT * FROM SIR.PRODUCTO WHERE CD_PRODUCTO = 100',
            ),
          ],
          sqlOtrasTablas: [],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Header & Resumen tab
    expect(find.text('PR_REGLA_DEMO'), findsWidgets);
    expect(find.text('Desa'), findsWidgets);
    expect(find.text('EOLIVA'), findsOneWidget);
    expect(find.text('2026-04-15 10:30:00'), findsOneWidget);
    expect(find.text('Borrador sin guardar'), findsOneWidget);
    expect(find.text('SIR.PROCEDIMIENTODINAMICO'), findsOneWidget);

    // Switch to Análisis tab
    await tester.tap(find.textContaining('Análisis'));
    await tester.pumpAndSettle();

    expect(find.text('COTIZACION'), findsOneWidget);
    expect(find.text('G_CD_PRODUCTO'), findsOneWidget);
    expect(find.text('PKG_MOTOR.EVALUAR'), findsOneWidget);

    // Switch to Usos en BD tab
    await tester.tap(find.text('Usos en BD (1)'));
    await tester.pumpAndSettle();

    expect(find.text('PRODUCTO.CD_PROCEDIMIENTO'), findsOneWidget);
    expect(find.textContaining('Auto Total'), findsOneWidget);

    // Footer action: Abrir en editor
    await tester.tap(find.text('Abrir en editor'));
    await tester.pump();
    expect(editorOpened, isTrue);
  });

  testWidgets('shows error state and retry button when DB usages fail', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var attempts = 0;

    await tester.pumpWidget(
      buildHarness(
        fetchUsos: (cd, {String? ambiente}) async {
          attempts++;
          if (attempts == 1) {
            throw Exception('Timeout de conexión');
          }
          return const UsosProcedimiento(usos: [], sqlOtrasTablas: []);
        },
      ),
    );
    await tester.pumpAndSettle();

    // Switch to Usos en BD tab
    await tester.tap(find.text('Usos en BD (!)'));
    await tester.pumpAndSettle();

    expect(
      find.text('No se pudieron consultar los usos en BD'),
      findsOneWidget,
    );
    expect(find.text('Timeout de conexión'), findsOneWidget);

    // Retry
    await tester.tap(find.text('Reintentar'));
    await tester.pumpAndSettle();

    expect(attempts, equals(2));
    expect(find.text('Usos en BD (0)'), findsOneWidget);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/procedimiento.dart';
import 'package:proc_dynamic_sirweb/providers/procedimientos_provider.dart';
import 'package:proc_dynamic_sirweb/services/sirweb_service.dart';
import 'package:proc_dynamic_sirweb/widgets/procedure_env_status_dialog.dart';

Procedimiento _makeProc({
  required String id,
  required String st,
  int version = 1,
}) {
  return Procedimiento(
    cdProcedimiento: id,
    deTexto: 'BEGIN NULL; END;',
    inConfiguracion: 'D',
    version: version,
    stProcedimiento: st,
    cdUsuario: 'EOLIVA',
  );
}

void main() {
  setUp(() {
    procedimientosProvider.setCdUsuario('EOLIVA');
  });

  testWidgets(
    'displays active, inactive, notFound, and error states across all environments',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showProcedureEnvStatusDialog(
                      context,
                      cdProcedimiento: 'PR_REGLA_TEST',
                      initialAmbiente: 'Desa',
                      fetchProcedimiento: (id, {ambiente}) async {
                        return switch (ambiente) {
                          'Desa' => _makeProc(id: id, st: '1', version: 3),
                          'Demo' => _makeProc(id: id, st: '0', version: 2),
                          'QA' => throw Exception('Procedimiento no encontrado'),
                          'Replica' => throw SirwebConnectionException(
                            'Timeout de prueba',
                          ),
                          _ => _makeProc(id: id, st: '1', version: 1),
                        };
                      },
                    );
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Estado en todos los ambientes'), findsOneWidget);
      expect(find.text('PR_REGLA_TEST'), findsOneWidget);

      // All 5 environments rendered
      for (final amb in ['Desa', 'Demo', 'QA', 'Replica', 'Prod']) {
        expect(find.text(amb), findsOneWidget);
      }

      // Statuses rendered
      expect(find.text('Activo'), findsNWidgets(2)); // Desa & Prod
      expect(find.text('Inactivo'), findsOneWidget); // Demo
      expect(find.text('No existe en este ambiente'), findsOneWidget); // QA
      expect(find.text('Timeout de prueba'), findsOneWidget); // Replica
      expect(find.byTooltip('Reintentar'), findsOneWidget);
      expect(find.text('2/3 activos'), findsOneWidget);
    },
  );

  testWidgets(
    'toggles status after confirmation and calls onStatusChanged',
    (tester) async {
      String? activatedAmb;
      String? changedAmb;
      bool? changedActivo;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    showProcedureEnvStatusDialog(
                      context,
                      cdProcedimiento: 'PR_REGLA_TOGGLE',
                      initialAmbiente: 'Demo',
                      fetchProcedimiento: (id, {ambiente}) async {
                        if (ambiente == 'Demo') {
                          return _makeProc(id: id, st: '0', version: 4);
                        }
                        throw Exception('Procedimiento no encontrado');
                      },
                      activateProcedimiento: ({
                        required cdProcedimiento,
                        required cdUsuario,
                        ambiente,
                      }) async {
                        activatedAmb = ambiente;
                      },
                      onStatusChanged: (ambiente, activo) {
                        changedAmb = ambiente;
                        changedActivo = activo;
                      },
                    );
                  },
                  child: const Text('Abrir'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Inactivo'), findsOneWidget);
      expect(find.byType(Switch), findsOneWidget);

      // Tap the switch to activate Demo
      await tester.tap(find.byType(Switch));
      await tester.pump();

      // Confirmation dialog appears above the modal
      expect(find.text('Activar procedimiento'), findsOneWidget);
      expect(
        find.text('¿Desea activar PR_REGLA_TOGGLE en Demo?'),
        findsOneWidget,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Activar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(activatedAmb, 'Demo');
      expect(changedAmb, 'Demo');
      expect(changedActivo, isTrue);
      expect(find.text('Activo'), findsOneWidget);
      expect(find.text('1/1 activos'), findsOneWidget);
    },
  );
}

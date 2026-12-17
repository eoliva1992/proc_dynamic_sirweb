import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/artifact_list_editor.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_artifact_opener.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/deploy_ticket_order_tab.dart';

void main() {
  group('resolveDeployTicketArtifactAmbiente', () {
    test('normaliza la BD origen configurada en el ticket', () {
      expect(resolveDeployTicketArtifactAmbiente('DESA'), 'Desa');
      expect(resolveDeployTicketArtifactAmbiente('qa'), 'QA');
      expect(resolveDeployTicketArtifactAmbiente('DEMO'), 'Demo');
      expect(resolveDeployTicketArtifactAmbiente('Replica'), 'Replica');
      expect(resolveDeployTicketArtifactAmbiente('PROD'), 'Prod');
    });

    test(
      'usa el ambiente de fallback cuando el ticket no define BD origen',
      () {
        expect(
          resolveDeployTicketArtifactAmbiente(null, fallbackAmbiente: 'QA'),
          'QA',
        );
        expect(
          resolveDeployTicketArtifactAmbiente('   ', fallbackAmbiente: 'demo'),
          'Demo',
        );
      },
    );
  });

  group('normalizeDeployTicketArtifactName', () {
    test('limpia espacios, comillas, extensión .sql y prefijo OWNER.', () {
      expect(
        normalizeDeployTicketArtifactName('  pr_calcula_prima  '),
        'PR_CALCULA_PRIMA',
      );
      expect(
        normalizeDeployTicketArtifactName('SIR.FN_GET_TASA.sql'),
        'FN_GET_TASA',
      );
      expect(
        normalizeDeployTicketArtifactName('"PKG_COTIZADOR_AUTO".SQL'),
        'PKG_COTIZADOR_AUTO',
      );
      expect(normalizeDeployTicketArtifactName('   '), '');
    });
  });

  group(
    'canOpenDeployTicketArtifact & defaultOracleObjectTypeForDeployCategory',
    () {
      test('identifica categorías abribles y sus tipos Oracle por defecto', () {
        for (final cat in ['RN', 'PROC', 'FUN', 'PCK', 'OBJ', 'TRG']) {
          expect(canOpenDeployTicketArtifact(cat), isTrue);
          expect(canOpenDeployTicketArtifact(cat.toLowerCase()), isTrue);
        }
        for (final cat in ['SQL', 'RSQL', 'BLK', 'OTHER']) {
          expect(canOpenDeployTicketArtifact(cat), isFalse);
        }

        expect(defaultOracleObjectTypeForDeployCategory('PROC'), 'PROCEDURE');
        expect(defaultOracleObjectTypeForDeployCategory('FUN'), 'FUNCTION');
        expect(defaultOracleObjectTypeForDeployCategory('PCK'), 'PACKAGE');
        expect(defaultOracleObjectTypeForDeployCategory('OBJ'), 'TYPE');
        expect(defaultOracleObjectTypeForDeployCategory('TRG'), 'TRIGGER');
        expect(defaultOracleObjectTypeForDeployCategory('RN'), isNull);
      });
    },
  );

  group('ArtifactListEditor shortcut button', () {
    testWidgets('muestra botón de abrir y dispara onItemTap al pulsarlo', (
      tester,
    ) async {
      String? opened;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArtifactListEditor(
              title: 'Procedimientos (PROC)',
              hintText: 'Ej. PR_TEST',
              icon: Icons.data_usage_rounded,
              color: Colors.deepOrange,
              items: const ['PR_TEST'],
              onChanged: (_) {},
              onItemTap: (item) => opened = item,
            ),
          ),
        ),
      );

      final openIcon = find.byIcon(Icons.open_in_new_rounded);
      expect(openIcon, findsOneWidget);

      await tester.tap(openIcon);
      await tester.pump();
      expect(opened, 'PR_TEST');
    });

    testWidgets('no muestra botón de abrir cuando onItemTap es null', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ArtifactListEditor(
              title: 'Procedimientos (PROC)',
              hintText: 'Ej. PR_TEST',
              icon: Icons.data_usage_rounded,
              color: Colors.deepOrange,
              items: const ['PR_TEST'],
              onChanged: (_) {},
            ),
          ),
        ),
      );

      expect(find.byIcon(Icons.open_in_new_rounded), findsNothing);
    });
  });

  group('DeployTicketOrderTab shortcut button', () {
    testWidgets('dispara onOpenItem al pulsar el acceso directo de una fila', (
      tester,
    ) async {
      DeployTicketOrderItem? opened;
      const items = [
        DeployTicketOrderItem(
          categoria: 'PROC',
          nombre: 'PR_VALIDA_POLIZA',
          nuOrden: 1,
        ),
        DeployTicketOrderItem(
          categoria: 'FUN',
          nombre: 'FN_CALCULA_EDAD',
          nuOrden: 2,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 900,
              height: 500,
              child: DeployTicketOrderTab(
                items: items,
                isDark: false,
                onChanged: (_) {},
                onResetDefaultOrder: () {},
                onOpenItem: (item) => opened = item,
              ),
            ),
          ),
        ),
      );

      final openButtons = find.byIcon(Icons.open_in_new_rounded);
      expect(openButtons, findsNWidgets(2));

      await tester.tap(openButtons.at(1));
      await tester.pump();
      expect(opened?.categoria, 'FUN');
      expect(opened?.nombre, 'FN_CALCULA_EDAD');
    });
  });
}

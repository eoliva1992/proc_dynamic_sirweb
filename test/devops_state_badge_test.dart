import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_service.dart';
import 'package:proc_dynamic_sirweb/utils/devops_state_style.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/azure_devops_pases_views.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
  });

  tearDown(() {
    AzureDevOpsService.instance.clearMetadataCacheForTesting();
    AzureDevOpsService.setHttpClientForTesting(null);
  });

  group('parseDevOpsHexColor', () {
    test('parsea formatos RGB y ARGB con o sin #', () {
      expect(parseDevOpsHexColor('007acc'), const Color(0xFF007ACC));
      expect(parseDevOpsHexColor('#339933'), const Color(0xFF339933));
      expect(parseDevOpsHexColor('80107c10'), const Color(0x80107C10));
      expect(parseDevOpsHexColor('#FF107C10'), const Color(0xFF107C10));
      expect(parseDevOpsHexColor(''), isNull);
      expect(parseDevOpsHexColor('xyz'), isNull);
    });
  });

  group('resolveDevOpsStateStyle', () {
    const sampleStates = [
      AzureDevOpsWorkItemStateOption(
        name: 'Nuevo',
        color: 'b2b2b2',
        category: 'Proposed',
      ),
      AzureDevOpsWorkItemStateOption(
        name: 'Prueba',
        color: '007acc',
        category: 'InProgress',
      ),
      AzureDevOpsWorkItemStateOption(
        name: 'Certificado',
        color: '339933',
        category: 'Resolved',
      ),
      AzureDevOpsWorkItemStateOption(
        name: 'Hecho',
        color: '107c10',
        category: 'Completed',
      ),
    ];

    test('usa el color hexadecimal real de stateOptions', () {
      final prueba = resolveDevOpsStateStyle(
        'Prueba',
        stateOptions: sampleStates,
        brightness: Brightness.light,
      );
      final certificado = resolveDevOpsStateStyle(
        'Certificado',
        stateOptions: sampleStates,
        brightness: Brightness.light,
      );
      final hecho = resolveDevOpsStateStyle(
        'Hecho',
        stateOptions: sampleStates,
        brightness: Brightness.light,
      );

      expect(prueba.color, const Color(0xFF007ACC));
      expect(prueba.icon, Icons.play_circle_filled_rounded);
      expect(certificado.color, const Color(0xFF339933));
      expect(certificado.icon, Icons.check_circle_rounded);
      expect(hecho.color, const Color(0xFF107C10));
      expect(hecho.icon, Icons.check_circle_rounded);
    });

    test('ajusta contraste de colores extremos segun el brillo del tema', () {
      // #b2b2b2 es muy claro para tema claro -> se oscurece
      final nuevoLight = resolveDevOpsStateStyle(
        'Nuevo',
        stateOptions: sampleStates,
        brightness: Brightness.light,
      );
      expect(HSLColor.fromColor(nuevoLight.color).lightness, lessThan(0.55));

      // #107c10 es muy oscuro para tema oscuro -> se aclara
      final hechoDark = resolveDevOpsStateStyle(
        'Hecho',
        stateOptions: sampleStates,
        brightness: Brightness.dark,
      );
      expect(HSLColor.fromColor(hechoDark.color).lightness, greaterThan(0.50));
    });

    test('usa fallback por categoria cuando falta color hexadecimal', () {
      const noColorStates = [
        AzureDevOpsWorkItemStateOption(
          name: 'Validación Custom',
          category: 'Resolved',
        ),
        AzureDevOpsWorkItemStateOption(
          name: 'En Espera Custom',
          category: 'InProgress',
        ),
      ];

      final resolved = resolveDevOpsStateStyle(
        'Validación Custom',
        stateOptions: noColorStates,
      );
      final inProgress = resolveDevOpsStateStyle(
        'En Espera Custom',
        stateOptions: noColorStates,
      );

      expect(resolved.color, const Color(0xFF2E9E5B));
      expect(resolved.icon, Icons.check_circle_rounded);
      expect(inProgress.color, const Color(0xFF0078D4));
      expect(inProgress.icon, Icons.play_circle_filled_rounded);
    });

    test('usa fallback semantico unificado sin metadata ni cache', () {
      expect(resolveDevOpsStateStyle('Certificado').color, Colors.green);
      expect(resolveDevOpsStateStyle('Prueba').color, const Color(0xFF0078D4));
      expect(resolveDevOpsStateStyle('Bloqueado').color, Colors.redAccent);
      expect(resolveDevOpsStateStyle('Nuevo').color, Colors.blueGrey);
    });

    test(
      'consulta la cache en memoria de AzureDevOpsService cuando no se pasan stateOptions',
      () async {
        AzureDevOpsService.setHttpClientForTesting(
          MockClient((request) async {
            if (request.url.path.endsWith('/workitem-states')) {
              return http.Response(
                jsonEncode({
                  'ok': true,
                  'data': [
                    {
                      'name': 'Certificado',
                      'color': '8e44ad',
                      'category': 'Resolved',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response('{}', 404);
          }),
        );

        await AzureDevOpsService.instance.getWorkItemStates(project: 'SirWeb');

        final cached = AzureDevOpsService.instance.resolveCachedStateOption(
          'Certificado',
          project: 'SirWeb',
        );
        expect(cached, isNotNull);
        expect(cached!.color, '8e44ad');

        final style = resolveDevOpsStateStyle(
          'Certificado',
          project: 'SirWeb',
          brightness: Brightness.light,
        );
        expect(style.color, const Color(0xFF8E44AD));
      },
    );
  });

  group('DevOpsStateBadge widget', () {
    const states = [
      AzureDevOpsWorkItemStateOption(
        name: 'Prueba',
        color: '007acc',
        category: 'InProgress',
      ),
      AzureDevOpsWorkItemStateOption(
        name: 'Certificado',
        color: '339933',
        category: 'Resolved',
      ),
      AzureDevOpsWorkItemStateOption(
        name: 'Rechazado',
        color: 'cc293d',
        category: 'Removed',
      ),
    ];

    testWidgets('actualiza el color del chip al cambiar de estado', (
      tester,
    ) async {
      String currentState = 'Prueba';
      late StateSetter setHostState;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return DevOpsStateBadge(
                  state: currentState,
                  stateOptions: states,
                );
              },
            ),
          ),
        ),
      );

      Text textWidget() => tester.widget<Text>(find.byType(Text));
      Icon iconWidget() => tester.widget<Icon>(find.byType(Icon));

      expect(textWidget().data, 'Prueba');
      expect(textWidget().style?.color, const Color(0xFF007ACC));
      expect(iconWidget().color, const Color(0xFF007ACC));

      // Cambiar a Certificado -> debe asumir #339933
      setHostState(() => currentState = 'Certificado');
      await tester.pump();
      expect(textWidget().data, 'Certificado');
      expect(textWidget().style?.color, const Color(0xFF339933));
      expect(iconWidget().color, const Color(0xFF339933));

      // Cambiar a Rechazado -> debe asumir #CC293D
      setHostState(() => currentState = 'Rechazado');
      await tester.pump();
      expect(textWidget().data, 'Rechazado');
      expect(textWidget().style?.color, const Color(0xFFCC293D));
      expect(iconWidget().color, const Color(0xFFCC293D));
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/copilot_usage.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_quota_service.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/copilot_quota_indicator.dart';

void main() {
  group('CopilotAccountQuota.fromCopilotInternalUserJson', () {
    test('parsea cuota mensual limitada con snapshots de premium y chat', () {
      final quota = CopilotAccountQuota.fromCopilotInternalUserJson(
        <String, dynamic>{
          'copilot_plan': 'enterprise',
          'quota_reset_date_utc': '2027-01-01T00:00:00Z',
          'quota_snapshots': <String, dynamic>{
            'premium_interactions': <String, dynamic>{
              'entitlement': 300,
              'remaining': 185,
              'percent_remaining': 61.67,
              'unlimited': false,
            },
            'chat': <String, dynamic>{
              'entitlement': 0,
              'remaining': 0,
              'unlimited': true,
            },
          },
        },
      );

      expect(quota.isAvailable, isTrue);
      expect(quota.hasPremiumQuota, isTrue);
      expect(quota.planName, 'enterprise');
      expect(quota.premiumEntitlement, 300);
      expect(quota.premiumRemaining, 185);
      expect(quota.premiumUsed, 115);
      expect(quota.effectivePercentRemaining, closeTo(61.67, 0.01));
      expect(quota.premiumUnlimited, isFalse);
      expect(quota.chatUnlimited, isTrue);
      expect(quota.resetDate, isNotNull);
    });

    test('parsea cuota ilimitada correctamente', () {
      final quota = CopilotAccountQuota.fromCopilotInternalUserJson(
        <String, dynamic>{
          'copilot_plan': 'business',
          'quota_snapshots': <String, dynamic>{
            'premium_interactions': <String, dynamic>{'unlimited': true},
          },
        },
      );

      expect(quota.isAvailable, isTrue);
      expect(quota.hasPremiumQuota, isTrue);
      expect(quota.premiumUnlimited, isTrue);
      expect(quota.effectivePercentRemaining, 100);
    });

    test('tolera JSON sin snapshots usando fallback plano', () {
      final quota = CopilotAccountQuota.fromCopilotInternalUserJson(
        <String, dynamic>{
          'copilot_plan': 'free',
          'limited_user_quotas': <String, dynamic>{'chat': 20},
          'monthly_quotas': <String, dynamic>{'chat': 50},
        },
      );

      expect(quota.isAvailable, isTrue);
      expect(quota.premiumRemaining, 20);
      expect(quota.premiumEntitlement, 50);
      expect(quota.effectivePercentRemaining, closeTo(40.0, 0.01));
    });
  });

  group('CopilotQuotaService', () {
    tearDown(() {
      CopilotQuotaService.instance.setProcessRunnerForTesting(null);
    });

    test('consulta gh api, cachea resultado y respeta forceRefresh', () async {
      var calls = 0;
      CopilotQuotaService.instance.setProcessRunnerForTesting((
        exe,
        args, {
        required timeout,
      }) async {
        calls++;
        expect(exe, 'gh');
        expect(args, const <String>['api', '/copilot_internal/user']);
        return QuotaCommandOutput(
          exitCode: 0,
          stdout: jsonEncode(<String, dynamic>{
            'copilot_plan': 'pro',
            'quota_snapshots': <String, dynamic>{
              'premium_interactions': <String, dynamic>{
                'entitlement': 300,
                'remaining': 300 - calls,
                'unlimited': false,
              },
            },
          }),
          stderr: '',
        );
      });

      final q1 = await CopilotQuotaService.instance.fetchQuota();
      final q2 = await CopilotQuotaService.instance.fetchQuota();
      final q3 = await CopilotQuotaService.instance.fetchQuota(
        forceRefresh: true,
      );

      expect(calls, 2);
      expect(q1.premiumRemaining, 299);
      expect(q2.premiumRemaining, 299);
      expect(q3.premiumRemaining, 298);
    });

    test('clasifica gh no instalado cuando lanza ProcessException', () async {
      CopilotQuotaService.instance.setProcessRunnerForTesting((
        exe,
        args, {
        required timeout,
      }) async {
        throw const ProcessException('gh', <String>[], 'No such file', 2);
      });

      final q = await CopilotQuotaService.instance.fetchQuota(
        forceRefresh: true,
      );
      expect(q.isAvailable, isFalse);
      expect(q.unavailableReason, CopilotQuotaUnavailableReason.ghNotInstalled);
    });

    test('clasifica gh no autenticado cuando stderr indica login', () async {
      CopilotQuotaService.instance.setProcessRunnerForTesting((
        exe,
        args, {
        required timeout,
      }) async {
        return const QuotaCommandOutput(
          exitCode: 1,
          stdout: '',
          stderr: 'You are not logged into any GitHub hosts. Run gh auth login',
        );
      });

      final q = await CopilotQuotaService.instance.fetchQuota(
        forceRefresh: true,
      );
      expect(q.isAvailable, isFalse);
      expect(
        q.unavailableReason,
        CopilotQuotaUnavailableReason.ghNotAuthenticated,
      );
    });
  });

  group('CopilotCliEventParser usage', () {
    test(
      'extrae usage desde result y evita doble conteo con eventos por turno',
      () {
        final parser = CopilotCliEventParser();
        parser.processStdoutLine(
          jsonEncode(<String, dynamic>{
            'type': 'assistant.usage',
            'data': <String, dynamic>{
              'inputTokens': 800,
              'outputTokens': 200,
              'cachedInputTokens': 100,
            },
          }),
        );
        parser.processStdoutLine(
          jsonEncode(<String, dynamic>{
            'type': 'result',
            'data': <String, dynamic>{
              'exitCode': 0,
              'usage': <String, dynamic>{
                'inputTokens': 1200,
                'outputTokens': 350,
                'premiumRequests': 1,
              },
            },
          }),
        );

        final u = parser.usage;
        expect(u, isNotNull);
        // Prioriza totales agregados de `result` y complementa cachedInputTokens.
        expect(u!.inputTokens, 1200);
        expect(u.outputTokens, 350);
        expect(u.cachedInputTokens, 100);
        expect(u.totalTokens, 1550);
        expect(u.premiumRequests, 1.0);
      },
    );

    test('acumula usage por turno cuando result no incluye tokens', () {
      final parser = CopilotCliEventParser();
      parser.processStdoutLine(
        jsonEncode(<String, dynamic>{
          'type': 'model.call_finished',
          'data': <String, dynamic>{
            'outcome': 'success',
            'usage': <String, dynamic>{
              'input_tokens': 500,
              'output_tokens': 120,
            },
          },
        }),
      );
      parser.processStdoutLine(
        jsonEncode(<String, dynamic>{
          'type': 'assistant.message',
          'data': <String, dynamic>{
            'content': 'Listo.',
            'usage': <String, dynamic>{
              'input_tokens': 300,
              'output_tokens': 80,
            },
          },
        }),
      );
      parser.processStdoutLine(
        jsonEncode(<String, dynamic>{
          'type': 'result',
          'data': <String, dynamic>{'exitCode': 0},
        }),
      );

      final u = parser.usage;
      expect(u, isNotNull);
      expect(u!.inputTokens, 800);
      expect(u.outputTokens, 200);
      expect(u.totalTokens, 1000);
    });
  });

  group('CopilotQuotaIndicator widget', () {
    testWidgets(
      'muestra cuota restante, abre popover con detalle y ejecuta onRefresh',
      (tester) async {
        var refreshCount = 0;
        final quota = CopilotAccountQuota(
          planName: 'enterprise',
          resetDate: DateTime(2027, 1, 1),
          premiumEntitlement: 300,
          premiumRemaining: 185,
          premiumPercentRemaining: 61.7,
          fetchedAt: DateTime(2026, 12, 24),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: CopilotQuotaIndicator(
                  quota: quota,
                  sessionUsage: const CopilotTurnUsage(
                    inputTokens: 3200,
                    outputTokens: 1000,
                    premiumRequests: 1,
                  ),
                  onRefresh: () => refreshCount++,
                ),
              ),
            ),
          ),
        );

        expect(find.text('185/300 req (62%)'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('copilot_quota_indicator_chip')),
        );
        await tester.pumpAndSettle();

        expect(find.text('Cuota y consumo Copilot'), findsOneWidget);
        expect(find.text('185 / 300 rest.'), findsOneWidget);
        expect(find.text('115 req'), findsOneWidget);
        expect(find.text('4.2k'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('copilot_quota_refresh_btn')),
        );
        await tester.pump();
        expect(refreshCount, 1);
      },
    );

    testWidgets('degrada a tokens de sesión cuando gh no está autenticado', (
      tester,
    ) async {
      final quota = CopilotAccountQuota.unavailable(
        reason: CopilotQuotaUnavailableReason.ghNotAuthenticated,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: CopilotQuotaIndicator(
                quota: quota,
                sessionUsage: const CopilotTurnUsage(
                  inputTokens: 10000,
                  outputTokens: 2400,
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Sesión: 12.4k tok'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('copilot_quota_indicator_chip')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('gh auth login'), findsAtLeastNWidgets(1));
    });
  });
}

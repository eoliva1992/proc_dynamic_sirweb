import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/services/tour_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:showcaseview/showcaseview.dart';

void main() {
  group('TourService', () {
    late TourService service;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      service = TourService();
    });

    test('load initializes unseen scopes and autoShowEnabled=true', () async {
      await service.load();

      expect(service.isLoaded, isTrue);
      expect(service.autoShowEnabled, isTrue);
      expect(service.isTourActive, isFalse);
      for (final scope in TourScope.values) {
        expect(service.hasSeen(scope), isFalse);
        expect(service.shouldAutoStart(scope), isTrue);
      }
    });

    test('markSeen persists scope and prevents shouldAutoStart', () async {
      await service.load();

      await service.markSeen(TourScope.search);

      expect(service.hasSeen(TourScope.search), isTrue);
      expect(service.shouldAutoStart(TourScope.search), isFalse);
      expect(service.shouldAutoStart(TourScope.mainShell), isTrue);

      // Reload into a fresh instance to verify SharedPreferences persistence.
      final reloaded = TourService();
      await reloaded.load();
      expect(reloaded.hasSeen(TourScope.search), isTrue);
      expect(reloaded.hasSeen(TourScope.mainShell), isFalse);
    });

    test('setAutoShowEnabled disables and re-enables auto start', () async {
      await service.load();

      await service.setAutoShowEnabled(false);
      expect(service.autoShowEnabled, isFalse);
      expect(service.shouldAutoStart(TourScope.mainShell), isFalse);

      final reloaded = TourService();
      await reloaded.load();
      expect(reloaded.autoShowEnabled, isFalse);
      expect(reloaded.shouldAutoStart(TourScope.mainShell), isFalse);

      await reloaded.setAutoShowEnabled(true);
      expect(reloaded.shouldAutoStart(TourScope.mainShell), isTrue);
    });

    test('resetScope and resetAll restore unseen state', () async {
      await service.load();
      await service.markSeen(TourScope.mainShell);
      await service.markSeen(TourScope.sqlExecutor);
      await service.setAutoShowEnabled(false);

      await service.resetScope(TourScope.sqlExecutor);
      expect(service.hasSeen(TourScope.sqlExecutor), isFalse);
      expect(service.hasSeen(TourScope.mainShell), isTrue);

      await service.resetAll();
      expect(service.autoShowEnabled, isTrue);
      for (final scope in TourScope.values) {
        expect(service.hasSeen(scope), isFalse);
        expect(service.shouldAutoStart(scope), isTrue);
      }
    });

    test(
      'handleStepStart and handleTourFinished update state cleanly',
      () async {
        await service.load();
        expect(service.isTourActive, isFalse);

        service.handleStepStart(2, GlobalKey());
        expect(service.isTourActive, isTrue);
        expect(service.activeStepIndex, 2);

        service.handleTourFinished();
        expect(service.isTourActive, isFalse);
        expect(service.activeStepIndex, 0);
        expect(service.activeTotalSteps, 0);
      },
    );

    test(
      'all 23 TourScope values have unique non-empty storage keys and labels',
      () {
        expect(TourScope.values.length, 23);
        final keys = <String>{};
        final labels = <String>{};
        for (final scope in TourScope.values) {
          expect(scope.key.trim(), isNotEmpty);
          expect(scope.label.trim(), isNotEmpty);
          expect(
            keys.add(scope.key),
            isTrue,
            reason: 'Duplicate key: ${scope.key}',
          );
          expect(
            labels.add(scope.label),
            isTrue,
            reason: 'Duplicate label: ${scope.label}',
          );
        }
      },
    );

    testWidgets(
      'multi-context stack attaches, detaches, and resets active tour on modal close',
      (tester) async {
        await service.load();
        late BuildContext parentCtx;
        late BuildContext modalCtx;
        final modalKey = GlobalKey();

        await tester.pumpWidget(
          MaterialApp(
            home: ShowCaseWidget(
              builder: (ctx1) {
                parentCtx = ctx1;
                service.attachShowcaseContext(ctx1);
                return ShowCaseWidget(
                  builder: (ctx2) {
                    modalCtx = ctx2;
                    service.attachShowcaseContext(ctx2);
                    return Scaffold(
                      body: Showcase(
                        key: modalKey,
                        description: 'Modal target',
                        child: const Text('Modal'),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        );

        final started = service.startTour(
          scope: TourScope.gitConfig,
          keys: [modalKey],
          context: modalCtx,
        );
        expect(started, isTrue);
        expect(service.isTourActive, isTrue);

        // Detaching the modal context mid-tour clears active state and
        // restores the parent context underneath.
        service.detachShowcaseContext(modalCtx);
        expect(service.isTourActive, isFalse);
        expect(service.activeStepIndex, 0);

        // Detaching parent context cleanly empties the stack.
        service.detachShowcaseContext(parentCtx);
        expect(service.isTourActive, isFalse);
      },
    );
  });
}

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Win + V clipboard history paste fallback shortcut', () {
    const String pastedValue = 'HISTORICO_PORTAPAPELES_123';

    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.getData') {
              return <String, dynamic>{'text': pastedValue};
            }
            if (call.method == 'Clipboard.hasStrings') {
              return <String, dynamic>{'value': true};
            }
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    testWidgets(
      'TextField pastes clipboard text even when MetaLeft remains stuck from Win+V',
      (tester) async {
        final controller = TextEditingController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          MaterialApp(
            shortcuts: ProcDynamicApp.buildAppShortcuts(),
            home: Scaffold(
              body: TextField(autofocus: true, controller: controller),
            ),
          ),
        );
        await tester.pump();

        // Simulate Win key pressed to open Windows Clipboard History (Win + V)
        // and left stuck down because focus moved to TextInputHost.exe before
        // WM_KEYUP arrived, followed by Windows injecting Ctrl + V.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        expect(controller.text, pastedValue);
      },
    );
  });
}

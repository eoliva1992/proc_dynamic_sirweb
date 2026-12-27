import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/widgets/monaco_snippets.dart';

void main() {
  group('Monaco snippet navigator Tab / Shift+Tab handling', () {
    test('dispatches outdent on Shift+Tab and tab on Tab when idle', () {
      const js = monacoSnippetNavigatorJsForTesting;

      expect(
        js,
        contains(
          "var hasShift = !!(e.shiftKey || (e.browserEvent && e.browserEvent.shiftKey));",
        ),
      );
      expect(
        js,
        contains("ed.trigger('keyboard', hasShift ? 'outdent' : 'tab', null);"),
      );
    });

    test('does not intercept Tab when Ctrl/Meta or Alt modifier is pressed', () {
      const js = monacoSnippetNavigatorJsForTesting;

      expect(
        js,
        contains(
          "var hasAlt = !!(e.altKey || (e.browserEvent && e.browserEvent.altKey));",
        ),
      );
      expect(js, contains('if (hasCtrl || hasAlt) {'));
    });

    test(
      'preserves Shift+Tab backward jump for active snippet placeholders',
      () {
        const js = monacoSnippetNavigatorJsForTesting;

        expect(js, contains('nav.jump(hasShift ? -1 : 1);'));
      },
    );
  });
}

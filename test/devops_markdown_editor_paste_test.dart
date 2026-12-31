import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/main.dart';
import 'package:proc_dynamic_sirweb/services/clipboard_image_service.dart';
import 'package:proc_dynamic_sirweb/widgets/deploy_ticket/devops_markdown_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? mockClipboardText;

  setUp(() {
    mockClipboardText = null;
    ClipboardImageService.setImageReaderForTesting(null);
    ClipboardImageService.setHasImageReaderForTesting(null);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            if (mockClipboardText == null) return null;
            return <String, dynamic>{'text': mockClipboardText};
          }
          if (call.method == 'Clipboard.hasStrings') {
            return <String, dynamic>{
              'value':
                  mockClipboardText != null && mockClipboardText!.isNotEmpty,
            };
          }
          return null;
        });
  });

  tearDown(() {
    ClipboardImageService.setImageReaderForTesting(null);
    ClipboardImageService.setHasImageReaderForTesting(null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets(
    'Al pegar texto plano (hasImage == false) pega inmediatamente sin mostrar indicador ni llamar a readImage',
    (tester) async {
      mockClipboardText = 'Hola comentario de prueba';
      var readImageCalls = 0;
      ClipboardImageService.setHasImageReaderForTesting(() async => false);
      ClipboardImageService.setImageReaderForTesting(() async {
        readImageCalls++;
        return null;
      });

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://example.com/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
      expect(find.text('Leyendo imagen del portapapeles...'), findsNothing);

      await tester.pumpAndSettle();

      expect(readImageCalls, 0);
      expect(controller.text, 'Hola comentario de prueba');
    },
  );

  testWidgets(
    'Al pegar imagen (hasImage == true) muestra progreso, sube la imagen e inserta Markdown aunque también haya texto',
    (tester) async {
      mockClipboardText = 'https://ejemplo.com/no-pegar-como-texto';
      final readCompleter = Completer<ClipboardImagePayload?>();
      final uploadCompleter = Completer<String?>();
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () => readCompleter.future,
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) => uploadCompleter.future,
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.text('Leyendo imagen del portapapeles...'),
        ),
        findsOneWidget,
      );

      readCompleter.complete(
        ClipboardImagePayload(
          fileName: 'captura.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );
      await tester.pump();

      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.text('Subiendo imagen...'),
        ),
        findsOneWidget,
      );

      uploadCompleter.complete('https://dev.azure.com/org/_apis/att/1');
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
      expect(
        controller.text.trim(),
        '![captura.png](https://dev.azure.com/org/_apis/att/1)',
      );
    },
  );

  testWidgets(
    'Permite pegar texto plano mientras una imagen anterior sigue subiendo',
    (tester) async {
      final uploadCompleter = Completer<String?>();
      var hasImage = true;
      ClipboardImageService.setHasImageReaderForTesting(() async => hasImage);
      ClipboardImageService.setImageReaderForTesting(
        () async => ClipboardImagePayload(
          fileName: 'primera.png',
          bytes: Uint8List.fromList([137, 80, 78, 71]),
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) => uploadCompleter.future,
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      // 1. Pegar imagen (queda en progreso de subida)
      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('devops_md_image_progress')),
          matching: find.text('Subiendo imagen...'),
        ),
        findsOneWidget,
      );

      // 2. Ahora el portapapeles tiene texto plano: pegar no debe bloquearse
      hasImage = false;
      mockClipboardText = 'Nota escrita mientras sube';
      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pump();
      await tester.pump();

      expect(controller.text, 'Nota escrita mientras sube');

      // 3. Al terminar la subida se inserta la imagen sin perder el texto
      uploadCompleter.complete('https://dev.azure.com/org/_apis/att/2');
      await tester.pumpAndSettle();

      expect(controller.text, contains('Nota escrita mientras sube'));
      expect(
        controller.text,
        contains('![primera.png](https://dev.azure.com/org/_apis/att/2)'),
      );
    },
  );

  testWidgets(
    'Hace fallback a texto plano si hasImage es true pero readImage devuelve null',
    (tester) async {
      mockClipboardText = 'Texto de respaldo';
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(() async => null);

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://example.com/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();

      expect(controller.text, 'Texto de respaldo');
      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Maneja ClipboardImageException (imagen demasiado grande) sin lanzar error no controlado ni pegar texto falso',
    (tester) async {
      mockClipboardText = 'No debe pegarse si la imagen excede el límite';
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () async => throw const ClipboardImageException(
          code: 'IMAGE_TOO_LARGE',
          message: 'La imagen supera 25 MB.',
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://example.com/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();

      expect(controller.text, isEmpty);
      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Teclado real Ctrl+V pega e inserta imagen desde el portapapeles',
    (tester) async {
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () async => ClipboardImagePayload(
          fileName: 'ctrl_v.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          shortcuts: ProcDynamicApp.buildAppShortcuts(),
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://dev.azure.com/org/_apis/att/$fileName',
            ),
          ),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        controller.text.trim(),
        '![ctrl_v.png](https://dev.azure.com/org/_apis/att/ctrl_v.png)',
      );
    },
  );

  testWidgets(
    'Teclado real Win+V (MetaLeft atascada + Ctrl+V) pega e inserta imagen',
    (tester) async {
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () async => ClipboardImagePayload(
          fileName: 'win_v.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          shortcuts: ProcDynamicApp.buildAppShortcuts(),
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://dev.azure.com/org/_apis/att/$fileName',
            ),
          ),
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(
        controller.text.trim(),
        '![win_v.png](https://dev.azure.com/org/_apis/att/win_v.png)',
      );
    },
  );

  testWidgets(
    'Clic derecho muestra opción Pegar incluso sin texto en portapapeles y pega imagen',
    (tester) async {
      // Portapapeles solo tiene imagen (hasStrings == false)
      mockClipboardText = null;
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () async => ClipboardImagePayload(
          fileName: 'menu_ctx.png',
          bytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://dev.azure.com/org/_apis/att/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      // Clic derecho sobre el editor
      await tester.tap(textField, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();

      final pasteBtn = find.text('Paste');
      expect(pasteBtn, findsOneWidget);

      await tester.tap(pasteBtn);
      await tester.pumpAndSettle();

      expect(
        controller.text.trim(),
        '![menu_ctx.png](https://dev.azure.com/org/_apis/att/menu_ctx.png)',
      );
    },
  );

  testWidgets(
    'Si el canal nativo no está disponible (CHANNEL_UNAVAILABLE) igual permite pegar texto plano',
    (tester) async {
      mockClipboardText = 'Texto pegado con fallback';
      ClipboardImageService.setHasImageReaderForTesting(
        () async => throw const ClipboardImageException(
          code: 'CHANNEL_UNAVAILABLE',
          message: 'Canal no disponible.',
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://example.com/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();

      expect(controller.text, 'Texto pegado con fallback');
    },
  );

  testWidgets(
    'Maneja CLIPBOARD_BUSY sin lanzar excepción no controlada ni pegar texto falso',
    (tester) async {
      mockClipboardText = 'No debe pegarse';
      ClipboardImageService.setHasImageReaderForTesting(() async => true);
      ClipboardImageService.setImageReaderForTesting(
        () async => throw const ClipboardImageException(
          code: 'CLIPBOARD_BUSY',
          message: 'El portapapeles está ocupado.',
        ),
      );

      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DevOpsMarkdownEditor(
              title: 'Nuevo comentario',
              hintText: 'Escribe...',
              controller: controller,
              onUploadImage: (fileName, bytes) async =>
                  'https://example.com/$fileName',
            ),
          ),
        ),
      );

      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pump();

      Actions.invoke(
        tester.element(textField),
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
      await tester.pumpAndSettle();

      expect(controller.text, isEmpty);
      expect(
        find.byKey(const ValueKey('devops_md_image_progress')),
        findsNothing,
      );
    },
  );
}

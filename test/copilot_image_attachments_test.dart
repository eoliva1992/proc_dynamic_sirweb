import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/copilot_models.dart';
import 'package:proc_dynamic_sirweb/services/clipboard_image_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_attachment_store.dart';
import 'package:proc_dynamic_sirweb/services/copilot_cli_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_config_service.dart';
import 'package:proc_dynamic_sirweb/services/copilot_conversation_store.dart';
import 'package:proc_dynamic_sirweb/widgets/copilot/work_item_copilot_dialog.dart';

void main() {
  group('CopilotImageAttachment & CopilotAttachmentStore', () {
    late Directory tempDir;
    Directory? prevOverride;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      CopilotConversationStore.instance.resetInMemoryState();
      tempDir = await Directory.systemTemp.createTemp('copilot_att_store_');
      prevOverride = CopilotAttachmentStore.instance.rootDirectoryOverride;
      CopilotAttachmentStore.instance.rootDirectoryOverride = tempDir;
    });

    tearDown(() async {
      CopilotAttachmentStore.instance.rootDirectoryOverride = prevOverride;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'serializa y deserializa CopilotChatMessage con y sin attachments',
      () {
        final legacy = CopilotChatMessage.fromJson(<String, dynamic>{
          'id': 'm1',
          'role': 'user',
          'content': 'Mensaje previo sin adjuntos',
          'timestamp': DateTime(2026, 1, 1).toIso8601String(),
        });
        expect(legacy.attachments, isEmpty);
        expect(legacy.toJson().containsKey('attachments'), isFalse);

        const att = CopilotImageAttachment(
          id: 'img_1',
          fileName: 'captura.png',
          mimeType: 'image/png',
          localPath: r'C:\tmp\captura.png',
          sizeBytes: 2048,
        );
        final withAtt = CopilotChatMessage(
          id: 'm2',
          role: CopilotChatRole.user,
          content: 'Analiza esta pantalla',
          timestamp: DateTime(2026, 1, 2),
          attachments: const <CopilotImageAttachment>[att],
        );

        final roundTrip = CopilotChatMessage.fromJson(withAtt.toJson());
        expect(roundTrip.attachments, hasLength(1));
        expect(roundTrip.attachments.first.id, 'img_1');
        expect(roundTrip.attachments.first.fileName, 'captura.png');
        expect(roundTrip.attachments.first.mimeType, 'image/png');
        expect(roundTrip.attachments.first.localPath, r'C:\tmp\captura.png');
        expect(roundTrip.attachments.first.sizeBytes, 2048);
      },
    );

    test('valida formatos, archivo vacío y tamaño máximo al guardar', () async {
      final store = CopilotAttachmentStore.instance;

      await expectLater(
        store.saveImage(
          workItemId: 10,
          fileName: 'vacio.png',
          bytes: Uint8List(0),
        ),
        throwsA(isA<CopilotAttachmentException>()),
      );

      await expectLater(
        store.saveImage(
          workItemId: 10,
          fileName: 'documento.pdf',
          bytes: Uint8List.fromList(<int>[1, 2, 3]),
        ),
        throwsA(isA<CopilotAttachmentException>()),
      );

      await expectLater(
        store.saveImage(
          workItemId: 10,
          fileName: 'gigante.png',
          bytes: Uint8List(CopilotAttachmentStore.maxImageBytes + 1),
        ),
        throwsA(isA<CopilotAttachmentException>()),
      );
    });

    test(
      'persiste imágenes en disco, las lee de vuelta y las elimina al borrar la conversación',
      () async {
        final store = CopilotAttachmentStore.instance;
        final convStore = CopilotConversationStore.instance;
        final bytes = Uint8List.fromList(<int>[
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ]);

        final saved = await store.saveImage(
          workItemId: 4242,
          fileName: 'mi captura (1).png',
          bytes: bytes,
        );

        expect(saved.isValid, isTrue);
        expect(saved.mimeType, 'image/png');
        expect(saved.sizeBytes, bytes.length);
        expect(File(saved.localPath).existsSync(), isTrue);

        final readBack = await store.readBytes(saved);
        expect(readBack, bytes);

        await convStore.saveMessages(4242, <CopilotChatMessage>[
          CopilotChatMessage(
            id: 'u1',
            role: CopilotChatRole.user,
            content: 'Ver adjunto',
            timestamp: DateTime.now(),
            attachments: <CopilotImageAttachment>[saved],
          ),
        ], user: 'tester');

        final loaded = await convStore.loadMessages(
          4242,
          user: 'tester',
          forceReload: true,
        );
        expect(loaded, hasLength(1));
        expect(loaded.first.attachments, hasLength(1));
        expect(loaded.first.attachments.first.localPath, saved.localPath);

        await convStore.deleteConversation(4242, user: 'tester');
        expect(File(saved.localPath).existsSync(), isFalse);
        expect(store.resolveConversationDirectory(4242).existsSync(), isFalse);
      },
    );

    testWidgets(
      'WorkItemCopilotDialog intercepta Ctrl+V en el compositor y adjunta imagen del portapapeles',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        CopilotCliService.setInstanceForTesting(
          CopilotCliService.forTesting(
            (
              executable,
              arguments, {
              stdinText,
              workingDirectory,
              required timeout,
              cancelToken,
            }) async => const CopilotProcessOutput(
              exitCode: 0,
              stdout: '0.0.1',
              stderr: '',
            ),
          ),
        );
        CopilotConfigService.instance.setStatus(
          CopilotCliStatus(
            cliPath: 'copilot',
            installed: true,
            authenticated: true,
            checkedAt: DateTime(2026, 1, 1),
          ),
        );
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          ClipboardImageService.setImageReaderForTesting(null);
          ClipboardImageService.setHasImageReaderForTesting(null);
          CopilotCliService.setInstanceForTesting(null);
        });

        // PNG válido de 1x1 píxel transparente.
        final png1x1 = Uint8List.fromList(<int>[
          0x89,
          0x50,
          0x4E,
          0x47,
          0x0D,
          0x0A,
          0x1A,
          0x0A,
          0x00,
          0x00,
          0x00,
          0x0D,
          0x49,
          0x48,
          0x44,
          0x52,
          0x00,
          0x00,
          0x00,
          0x01,
          0x00,
          0x00,
          0x00,
          0x01,
          0x08,
          0x06,
          0x00,
          0x00,
          0x00,
          0x1F,
          0x15,
          0xC4,
          0x89,
          0x00,
          0x00,
          0x00,
          0x0A,
          0x49,
          0x44,
          0x41,
          0x54,
          0x78,
          0x9C,
          0x63,
          0x00,
          0x01,
          0x00,
          0x00,
          0x05,
          0x00,
          0x01,
          0x0D,
          0x0A,
          0x2D,
          0xB4,
          0x00,
          0x00,
          0x00,
          0x00,
          0x49,
          0x45,
          0x4E,
          0x44,
          0xAE,
          0x42,
          0x60,
          0x82,
        ]);

        ClipboardImageService.setHasImageReaderForTesting(() async => true);
        ClipboardImageService.setImageReaderForTesting(
          () async => ClipboardImagePayload(
            fileName: 'captura_test.png',
            bytes: png1x1,
          ),
        );

        const detail = AzureDevOpsWorkItemDetail(
          summary: AzureDevOpsWorkItemSummary(
            id: 5555,
            title: 'Prueba Ctrl+V',
            workItemType: 'Task',
            state: 'En Curso',
            rev: 1,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: WorkItemCopilotDialog(
                detail: detail,
                autoStartIfEmpty: false,
                onClose: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Enfocar el TextField del compositor y presionar Ctrl+V.
        await tester.tap(find.byType(TextField));
        await tester.pump();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          find.byKey(const ValueKey('work_item_copilot_pending_img_pending_1')),
          findsOneWidget,
        );

        // Desmontar y avanzar reloj para drenar timers de carga de modelos.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 25));
      },
    );

    test(
      'saveFile persiste archivos SQL y PDF, extrae texto inline solo para texto pequeño y valida tamaño',
      () async {
        final store = CopilotAttachmentStore.instance;

        final sqlBytes = Uint8List.fromList(
          'SELECT * FROM PRODUCTO WHERE CD_PRODUCTO = 10;'.codeUnits,
        );
        final savedSql = await store.saveFile(
          workItemId: 6001,
          fileName: 'consulta_prima.sql',
          bytes: sqlBytes,
        );
        expect(savedSql.isImage, isFalse);
        expect(savedSql.extension, 'sql');
        expect(savedSql.mimeType, 'application/sql');
        expect(File(savedSql.localPath).existsSync(), isTrue);

        final inlineSql = await store.readInlineText(savedSql);
        expect(inlineSql, contains('SELECT * FROM PRODUCTO'));

        final pdfBytes = Uint8List.fromList(<int>[
          0x25,
          0x50,
          0x44,
          0x46,
          0x00,
        ]);
        final savedPdf = await store.saveFile(
          workItemId: 6001,
          fileName: 'especificacion.pdf',
          bytes: pdfBytes,
        );
        expect(savedPdf.isImage, isFalse);
        expect(savedPdf.mimeType, 'application/pdf');
        expect(await store.readInlineText(savedPdf), isNull);

        await expectLater(
          store.saveFile(
            workItemId: 6001,
            fileName: 'enorme.zip',
            bytes: Uint8List(CopilotAttachmentStore.maxFileBytes + 1),
          ),
          throwsA(isA<CopilotAttachmentException>()),
        );
      },
    );

    test(
      'saveMessages poda automáticamente adjuntos huérfanos en disco tras rewind o recorte',
      () async {
        final store = CopilotAttachmentStore.instance;
        final convStore = CopilotConversationStore.instance;

        final keptAtt = await store.saveFile(
          workItemId: 6002,
          fileName: 'conservado.sql',
          bytes: Uint8List.fromList('SELECT 1 FROM DUAL;'.codeUnits),
        );
        final orphanAtt = await store.saveFile(
          workItemId: 6002,
          fileName: 'descartado.sql',
          bytes: Uint8List.fromList('SELECT 2 FROM DUAL;'.codeUnits),
        );

        expect(File(keptAtt.localPath).existsSync(), isTrue);
        expect(File(orphanAtt.localPath).existsSync(), isTrue);

        // Guardar la conversación solo con el primer adjunto (simulando rewind).
        await convStore.saveMessages(6002, <CopilotChatMessage>[
          CopilotChatMessage(
            id: 'm1',
            role: CopilotChatRole.user,
            content: 'Solo conservado',
            timestamp: DateTime(2026, 1, 1),
            attachments: <CopilotImageAttachment>[keptAtt],
          ),
        ], user: 'tester');

        expect(File(keptAtt.localPath).existsSync(), isTrue);
        expect(File(orphanAtt.localPath).existsSync(), isFalse);
      },
    );
  });
}

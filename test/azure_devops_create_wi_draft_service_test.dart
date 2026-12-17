import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/services/azure_devops_create_wi_draft_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('create_wi_draft_test_');
    AzureDevOpsCreateWorkItemDraftService.instance.setStorageDirectoryForTesting(
      tempDir,
    );
  });

  tearDown(() async {
    AzureDevOpsCreateWorkItemDraftService.instance.setStorageDirectoryForTesting(
      null,
    );
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('AzureDevOpsCreateWorkItemDraftService', () {
    test('retorna null cuando no existe borrador guardado', () async {
      final loaded = await AzureDevOpsCreateWorkItemDraftService.instance
          .load();
      expect(loaded, isNull);
    });

    test(
      'guarda y restaura campos de los 5 pasos, imágenes inline y adjuntos',
      () async {
        final inlineBytes = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3, 4]);
        final attBytes = Uint8List.fromList([37, 80, 68, 70, 5, 6, 7, 8, 9]);

        final inlineStorage =
            AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
              'inline',
              'img_1',
              'captura pantalla.png',
            );
        final attStorage =
            AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
              'att',
              'att_1',
              'evidencia.pdf',
            );

        final draft = AzureDevOpsCreateWorkItemDraft(
          savedAt: DateTime(2026, 4, 10, 14, 35),
          currentStep: 3,
          project: 'ProyectoX',
          workItemType: 'Bug',
          title: 'Error en cálculo de prima',
          initialState: 'Active',
          description: 'Ver captura ![img](draft-image://img_1)',
          parentId: '9876',
          assignedTo: 'juan.perez@empresa.com',
          priority: 1,
          tags: 'urgente, sirweb',
          iterationPath: r'ProyectoX\Sprint 12',
          areaPath: r'ProyectoX\Emision',
          inlineImages: [
            DraftInlineImageEntry(
              uri: 'draft-image://img_1',
              fileName: 'captura pantalla.png',
              storageFileName: inlineStorage,
            ),
          ],
          draftImageSeq: 1,
          attachments: [
            DraftAttachmentEntry(
              id: 'att_1',
              fileName: 'evidencia.pdf',
              comment: 'Log completo del error',
              storageFileName: attStorage,
            ),
          ],
          attachmentSeq: 1,
          customFieldsJson: '{"Custom.Modulo": "Emision"}',
          comentario: 'Comentario inicial de prueba',
          notificarInvolucrados: false,
          createLocalTicket: true,
        );

        await AzureDevOpsCreateWorkItemDraftService.instance.save(
          draft,
          inlineImageBytes: {'draft-image://img_1': inlineBytes},
          attachmentBytes: {'att_1': attBytes},
        );

        final loaded = await AzureDevOpsCreateWorkItemDraftService.instance
            .load();
        expect(loaded, isNotNull);
        expect(loaded!.currentStep, 3);
        expect(loaded.project, 'ProyectoX');
        expect(loaded.workItemType, 'Bug');
        expect(loaded.title, 'Error en cálculo de prima');
        expect(loaded.initialState, 'Active');
        expect(loaded.description, 'Ver captura ![img](draft-image://img_1)');
        expect(loaded.parentId, '9876');
        expect(loaded.assignedTo, 'juan.perez@empresa.com');
        expect(loaded.priority, 1);
        expect(loaded.tags, 'urgente, sirweb');
        expect(loaded.iterationPath, r'ProyectoX\Sprint 12');
        expect(loaded.areaPath, r'ProyectoX\Emision');
        expect(loaded.customFieldsJson, '{"Custom.Modulo": "Emision"}');
        expect(loaded.comentario, 'Comentario inicial de prueba');
        expect(loaded.notificarInvolucrados, isFalse);
        expect(loaded.createLocalTicket, isTrue);
        expect(loaded.draftImageSeq, 1);
        expect(loaded.attachmentSeq, 1);
        expect(loaded.missingBinaryCount, 0);

        expect(loaded.inlineImages, hasLength(1));
        expect(loaded.inlineImageBytes['draft-image://img_1'], inlineBytes);

        expect(loaded.attachments, hasLength(1));
        expect(loaded.attachments.first.comment, 'Log completo del error');
        expect(loaded.attachmentBytes['att_1'], attBytes);
      },
    );

    test(
      'tolera binarios faltantes en disco y reporta missingBinaryCount',
      () async {
        final attStorage =
            AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
              'att',
              'att_1',
              'borrado.bin',
            );
        final draft = AzureDevOpsCreateWorkItemDraft(
          savedAt: DateTime(2026, 4, 10, 15, 0),
          currentStep: 1,
          project: 'SirWeb',
          workItemType: 'Task',
          title: 'Tarea con adjunto faltante',
          attachments: [
            DraftAttachmentEntry(
              id: 'att_1',
              fileName: 'borrado.bin',
              comment: '',
              storageFileName: attStorage,
            ),
          ],
          attachmentSeq: 1,
        );

        await AzureDevOpsCreateWorkItemDraftService.instance.save(
          draft,
          attachmentBytes: {'att_1': Uint8List.fromList([1, 2, 3])},
        );

        // Simula que el archivo fue eliminado externamente
        final file = File('${tempDir.path}${Platform.pathSeparator}$attStorage');
        expect(await file.exists(), isTrue);
        await file.delete();

        final loaded = await AzureDevOpsCreateWorkItemDraftService.instance
            .load();
        expect(loaded, isNotNull);
        expect(loaded!.title, 'Tarea con adjunto faltante');
        expect(loaded.attachments, isEmpty);
        expect(loaded.missingBinaryCount, 1);
      },
    );

    test('elimina archivos huérfanos al guardar nueva versión y limpia todo con clear()', () async {
      final storage1 =
          AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
            'att',
            'att_1',
            'primero.txt',
          );
      final storage2 =
          AzureDevOpsCreateWorkItemDraftService.buildStorageFileName(
            'att',
            'att_2',
            'segundo.txt',
          );

      await AzureDevOpsCreateWorkItemDraftService.instance.save(
        AzureDevOpsCreateWorkItemDraft(
          savedAt: DateTime.now(),
          currentStep: 0,
          project: 'SirWeb',
          workItemType: 'Bug',
          title: 'V1',
          attachments: [
            DraftAttachmentEntry(
              id: 'att_1',
              fileName: 'primero.txt',
              comment: '',
              storageFileName: storage1,
            ),
          ],
          attachmentSeq: 1,
        ),
        attachmentBytes: {'att_1': Uint8List.fromList([10, 20])},
      );

      final f1 = File('${tempDir.path}${Platform.pathSeparator}$storage1');
      expect(await f1.exists(), isTrue);

      // Reemplaza por att_2
      await AzureDevOpsCreateWorkItemDraftService.instance.save(
        AzureDevOpsCreateWorkItemDraft(
          savedAt: DateTime.now(),
          currentStep: 0,
          project: 'SirWeb',
          workItemType: 'Bug',
          title: 'V2',
          attachments: [
            DraftAttachmentEntry(
              id: 'att_2',
              fileName: 'segundo.txt',
              comment: '',
              storageFileName: storage2,
            ),
          ],
          attachmentSeq: 2,
        ),
        attachmentBytes: {'att_2': Uint8List.fromList([30, 40])},
      );

      final f2 = File('${tempDir.path}${Platform.pathSeparator}$storage2');
      expect(await f1.exists(), isFalse);
      expect(await f2.exists(), isTrue);

      await AzureDevOpsCreateWorkItemDraftService.instance.clear();
      expect(await AzureDevOpsCreateWorkItemDraftService.instance.load(), isNull);
      expect(await f2.exists(), isFalse);
    });

    test('tolera JSON corrupto en SharedPreferences devolviendo null', () async {
      SharedPreferences.setMockInitialValues({
        AzureDevOpsCreateWorkItemDraftService.prefKey: '{json-invalido',
      });
      final loaded = await AzureDevOpsCreateWorkItemDraftService.instance
          .load();
      expect(loaded, isNull);
    });
  });
}

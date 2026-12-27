import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/pinned_items_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PinnedItemsService.resetForTesting();
  });

  tearDown(() {
    PinnedItemsService.resetForTesting();
  });

  DeployTicket makeTicket({
    required String id,
    required String numeroSolicitud,
    String autoriza = 'ARTORRES',
    String tipoSolicitud = 'Normal',
    String database = 'DESA',
  }) {
    final now = DateTime.utc(2026, 4, 10, 12, 30);
    return DeployTicket(
      id: id,
      version: 2,
      autoriza: autoriza,
      url: 'https://dev.azure.com/org/Sirweb/_workitems/edit/4201',
      tipoSolicitud: tipoSolicitud,
      numeroSolicitud: numeroSolicitud,
      reglasNegocio: const ['RN_01'],
      procedimientos: const ['SP_CALC'],
      sql: const [
        DeployTicketScript(
          nombre: '01_test.sql',
          contenido: 'SELECT 1 FROM DUAL;',
        ),
      ],
      reverseSql: const [
        DeployTicketScript(
          nombre: '01_reverse.sql',
          contenido: 'SELECT 0 FROM DUAL;',
        ),
      ],
      bloqueLogico: const [
        DeployTicketScript(
          nombre: '01_bloque.sql',
          contenido: 'BEGIN NULL; END;',
        ),
      ],
      ordenEjecucion: const [
        DeployTicketOrderItem(
          nuOrden: 1,
          categoria: 'SQL',
          nombre: '01_test.sql',
        ),
      ],
      noteIds: const ['note-1'],
      database: database,
      databaseDestino: 'QA',
      usuarioCrea: 'EOLIVA',
      fechaCreacion: now,
      fechaModificacion: now,
    );
  }

  AzureDevOpsWorkItemSummary makeWorkItem({
    required int id,
    String title = 'WI de prueba',
    String state = 'Desarrollo',
    String project = 'Sirweb',
  }) {
    return AzureDevOpsWorkItemSummary(
      id: id,
      rev: 3,
      title: title,
      state: state,
      workItemType: 'User Story',
      project: project,
      assignedTo: 'Edison Oliva',
      assignedToEmail: 'eoliva@empresa.com',
      iterationPath: r'Sirweb\Sprint 10',
      areaPath: r'Sirweb\Core',
      tags: const ['Pase', 'QA'],
      webUrl: 'https://dev.azure.com/org/Sirweb/_workitems/edit/$id',
      changedDate: '2026-04-11T09:15:00Z',
      priority: 2,
      tieneTicketDespliegueLocal: true,
      ticketsDespliegueIds: const ['tk-1'],
    );
  }

  group('Model JSON round-trip', () {
    test('DeployTicket.toJson / fromJson preserva campos principales', () {
      final original = makeTicket(
        id: 'tk-100',
        numeroSolicitud: 'SOL-100',
        autoriza: 'MRODRIGUEZ',
      );

      final parsed = DeployTicket.fromJson(original.toJson());

      expect(parsed.id, original.id);
      expect(parsed.version, original.version);
      expect(parsed.numeroSolicitud, original.numeroSolicitud);
      expect(parsed.autoriza, original.autoriza);
      expect(parsed.tipoSolicitud, original.tipoSolicitud);
      expect(parsed.database, original.database);
      expect(parsed.databaseDestino, original.databaseDestino);
      expect(parsed.reglasNegocio, original.reglasNegocio);
      expect(parsed.procedimientos, original.procedimientos);
      expect(parsed.noteIds, original.noteIds);
      expect(parsed.sql.length, 1);
      expect(parsed.sql.first.nombre, '01_test.sql');
      expect(parsed.reverseSql.first.nombre, '01_reverse.sql');
      expect(parsed.bloqueLogico.first.nombre, '01_bloque.sql');
      expect(parsed.ordenEjecucion.length, 1);
      expect(parsed.ordenEjecucion.first.nombre, '01_test.sql');
      expect(parsed.ordenEjecucion.first.nuOrden, 1);
    });

    test(
      'AzureDevOpsWorkItemSummary.toJson / fromJson preserva campos principales',
      () {
        final original = makeWorkItem(
          id: 9001,
          title: 'Migración de pólizas',
          state: 'Prueba',
        );

        final parsed = AzureDevOpsWorkItemSummary.fromJson(original.toJson());

        expect(parsed.id, original.id);
        expect(parsed.rev, original.rev);
        expect(parsed.title, original.title);
        expect(parsed.state, original.state);
        expect(parsed.workItemType, original.workItemType);
        expect(parsed.project, original.project);
        expect(parsed.assignedTo, original.assignedTo);
        expect(parsed.assignedToEmail, original.assignedToEmail);
        expect(parsed.iterationPath, original.iterationPath);
        expect(parsed.areaPath, original.areaPath);
        expect(parsed.tags, original.tags);
        expect(parsed.priority, original.priority);
        expect(parsed.webUrl, original.webUrl);
        expect(parsed.tieneTicketDespliegueLocal, isTrue);
        expect(parsed.ticketsDespliegueIds, ['tk-1']);
      },
    );
  });

  group('PinnedItemsService', () {
    test(
      'ancla, persiste en SharedPreferences, recarga y desancla tickets',
      () async {
        final t1 = makeTicket(id: 'tk-1', numeroSolicitud: 'SOL-001');
        final t2 = makeTicket(id: 'tk-2', numeroSolicitud: 'SOL-002');

        await PinnedItemsService.load();
        expect(PinnedItemsService.pinnedTicketIds, isEmpty);

        final pinned1 = await PinnedItemsService.toggleTicketPin(t1);
        final pinned2 = await PinnedItemsService.toggleTicketPin(t2);
        expect(pinned1, isTrue);
        expect(pinned2, isTrue);
        expect(PinnedItemsService.pinnedTicketIds, ['tk-1', 'tk-2']);
        expect(PinnedItemsService.isTicketPinned('tk-1'), isTrue);
        expect(
          PinnedItemsService.getTicketSnapshot('tk-1')?.numeroSolicitud,
          'SOL-001',
        );

        // Simular reinicio de memoria y recarga desde SharedPreferences
        PinnedItemsService.resetForTesting();
        expect(PinnedItemsService.pinnedTicketIds, isEmpty);

        await PinnedItemsService.load(force: true);
        expect(PinnedItemsService.pinnedTicketIds, ['tk-1', 'tk-2']);
        expect(
          PinnedItemsService.getTicketSnapshot('tk-2')?.numeroSolicitud,
          'SOL-002',
        );

        // Actualizar snapshot
        final updatedT1 = makeTicket(
          id: 'tk-1',
          numeroSolicitud: 'SOL-001',
          autoriza: 'NUEVO_APROBADOR',
        );
        await PinnedItemsService.updateTicketSnapshot(updatedT1);
        expect(
          PinnedItemsService.getTicketSnapshot('tk-1')?.autoriza,
          'NUEVO_APROBADOR',
        );

        // Desanclar
        final stillPinned = await PinnedItemsService.toggleTicketPin(t1);
        expect(stillPinned, isFalse);
        expect(PinnedItemsService.pinnedTicketIds, ['tk-2']);
        expect(PinnedItemsService.getTicketSnapshot('tk-1'), isNull);
      },
    );

    test(
      'ancla, persiste en SharedPreferences, recarga y desancla work items',
      () async {
        final w1 = makeWorkItem(id: 101, title: 'WI 101');
        final w2 = makeWorkItem(id: 202, title: 'WI 202');

        await PinnedItemsService.load();
        expect(await PinnedItemsService.toggleWorkItemPin(w1), isTrue);
        expect(await PinnedItemsService.toggleWorkItemPin(w2), isTrue);
        expect(PinnedItemsService.pinnedWorkItemIds, [101, 202]);

        PinnedItemsService.resetForTesting();
        await PinnedItemsService.load(force: true);
        expect(PinnedItemsService.pinnedWorkItemIds, [101, 202]);
        expect(PinnedItemsService.getWorkItemSnapshot(202)?.title, 'WI 202');

        await PinnedItemsService.unpinWorkItem(101);
        expect(PinnedItemsService.pinnedWorkItemIds, [202]);
        expect(PinnedItemsService.isWorkItemPinned(101), isFalse);
        expect(PinnedItemsService.getWorkItemSnapshot(101), isNull);
      },
    );
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/azure_devops_models.dart';
import 'package:proc_dynamic_sirweb/models/mesa_ayuda_closure_info.dart';

void main() {
  group('isMesaDeAyudaWorkItemType', () {
    test('detecta variantes de Mesa de Ayuda y Help Desk sin tildes/case', () {
      expect(isMesaDeAyudaWorkItemType('Mesa de Ayuda'), isTrue);
      expect(isMesaDeAyudaWorkItemType('Solicitud Mesa de Ayuda'), isTrue);
      expect(isMesaDeAyudaWorkItemType('Solicitud Mesa Ayuda'), isTrue);
      expect(isMesaDeAyudaWorkItemType('MESA DE AYUDA'), isTrue);
      expect(isMesaDeAyudaWorkItemType('Help Desk'), isTrue);
      expect(isMesaDeAyudaWorkItemType('HelpDesk'), isTrue);
    });

    test('descarta otros tipos de Work Item', () {
      expect(isMesaDeAyudaWorkItemType('Task'), isFalse);
      expect(isMesaDeAyudaWorkItemType('Bug'), isFalse);
      expect(isMesaDeAyudaWorkItemType('Product Backlog Item'), isFalse);
      expect(isMesaDeAyudaWorkItemType(''), isFalse);
      expect(isMesaDeAyudaWorkItemType(null), isFalse);
    });
  });

  group('isClosedOrDoneState', () {
    test('detecta Cerrado, Hecho y Done en distintas variantes', () {
      expect(isClosedOrDoneState('Cerrado'), isTrue);
      expect(isClosedOrDoneState('Cerrada'), isTrue);
      expect(isClosedOrDoneState('Hecho'), isTrue);
      expect(isClosedOrDoneState('Done'), isTrue);
      expect(isClosedOrDoneState('Closed'), isTrue);
      expect(isClosedOrDoneState('  HECHO  '), isTrue);
    });

    test('descarta estados no finales', () {
      expect(isClosedOrDoneState('Nuevo'), isFalse);
      expect(isClosedOrDoneState('En Curso'), isFalse);
      expect(isClosedOrDoneState('Prueba'), isFalse);
      expect(isClosedOrDoneState('Certificado'), isFalse);
      expect(isClosedOrDoneState(''), isFalse);
      expect(isClosedOrDoneState(null), isFalse);
    });
  });

  group('hasMesaAyudaClosureText', () {
    test('retorna false cuando System Info esta vacio o con otro texto', () {
      expect(hasMesaAyudaClosureText(null), isFalse);
      expect(hasMesaAyudaClosureText(''), isFalse);
      expect(
        hasMesaAyudaClosureText('<p>Servidor QA · Oracle 19c</p>'),
        isFalse,
      );
    });

    test('detecta plantilla en HTML y en Markdown/texto plano', () {
      final html = buildMesaAyudaClosureHtml(
        const MesaAyudaClosureData(
          causaTecnica: 'Timeout en query',
          solucionTecnica: 'Se agregó índice',
          tipoSolucion: 'Definitivo',
          seTocaronObjetos: 'Si',
          cambioEnBd: 'Si',
        ),
      );
      expect(hasMesaAyudaClosureText(html), isTrue);

      final md = buildMesaAyudaClosureMarkdown(
        const MesaAyudaClosureData(
          causaTecnica: 'Configuración vencida',
          solucionTecnica: 'Renovación de certificado',
        ),
      );
      expect(hasMesaAyudaClosureText(md), isTrue);
    });
  });

  group('appendMesaAyudaClosureToSystemInfo', () {
    const sample = MesaAyudaClosureData(
      causaTecnica: 'Error en cálculo de prima',
      solucionTecnica: 'Ajuste en procedimiento dinámico',
      tipoSolucion: 'Definitivo',
      seTocaronObjetos: 'Si',
      cambioEnBd: 'No',
    );

    test('anexa debajo del contenido HTML existente sin borrarlo', () {
      final merged = appendMesaAyudaClosureToSystemInfo(
        existingRaw: '<p>Ambiente: PROD · Módulo Emisión</p>',
        data: sample,
        asHtml: true,
      );
      expect(merged, startsWith('<p>Ambiente: PROD · Módulo Emisión</p><hr/>'));
      expect(merged, contains('Causa técnica:'));
      expect(merged, contains('Error en cálculo de prima'));
      expect(merged, contains('Definitivo'));
      expect(merged, contains('Algún cambio en BD:'));
      expect(hasMesaAyudaClosureText(merged), isTrue);
    });

    test('anexa debajo del contenido texto plano en modo Markdown', () {
      final merged = appendMesaAyudaClosureToSystemInfo(
        existingRaw: 'Nota previa del cliente',
        data: sample,
        asHtml: false,
      );
      expect(merged, startsWith('Nota previa del cliente\n\n---\n\n'));
      expect(merged, contains('**Causa técnica:** Error en cálculo de prima'));
      expect(merged, contains('**Algún cambio en BD:** No'));
    });

    test('genera bloque limpio cuando System Info estaba vacío', () {
      final html = appendMesaAyudaClosureToSystemInfo(
        existingRaw: '',
        data: sample,
        asHtml: true,
      );
      expect(html.startsWith('<div>'), isTrue);
      expect(html.contains('<hr/>'), isFalse);
    });
  });

  group('AzureDevOpsWorkItemTypeMetadata field resolvers', () {
    test('resuelve systemInfoField y reproStepsField dinámicamente', () {
      final meta = AzureDevOpsWorkItemTypeMetadata.fromJson({
        'workItemType': 'Mesa de Ayuda',
        'project': 'SirWeb',
        'states': const [],
        'fields': [
          {
            'referenceName': 'Microsoft.VSTS.TCM.SystemInfo',
            'name': 'System Info',
            'type': 'html',
          },
          {
            'referenceName': 'Microsoft.VSTS.TCM.ReproSteps',
            'name': 'Repro Steps',
            'type': 'html',
          },
        ],
      });

      expect(
        meta.systemInfoField?.referenceName,
        'Microsoft.VSTS.TCM.SystemInfo',
      );
      expect(
        meta.reproStepsField?.referenceName,
        'Microsoft.VSTS.TCM.ReproSteps',
      );
      expect(meta.acceptanceCriteriaField, isNull);
      expect(meta.hasField('Microsoft.VSTS.TCM.SystemInfo'), isTrue);
      expect(
        meta.hasField('Microsoft.VSTS.Common.AcceptanceCriteria'),
        isFalse,
      );
    });
  });
}

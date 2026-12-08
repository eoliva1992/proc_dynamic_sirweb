import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/models/reverse_sql_config.dart';

void main() {
  group('DeployTicket', () {
    test('fromJson y toJsonForCreate / toJsonForUpdate', () {
      final jsonSample = {
        'id': 'abc-123',
        'version': 1,
        'autoriza': 'ARTORRES',
        'url': '//dev.azure.com/humanoseguros/SirWeb/_workitems/edit/331974',
        'tipoSolicitud': 'Freshserver',
        'numeroSolicitud': 'INC-56430',
        'reglasNegocio': ['RN_CALCULO', 'RN_EMISION'],
        'procedimientos': ['PR_ACTUALIZA'],
        'paquetes': ['PKG_COTIZA'],
        'funciones': ['FN_VALIDA'],
        'sql': [
          {
            'id': 'sql-1',
            'nombre': 'script22102026',
            'contenido': 'ALTER TABLE TEST ADD COL NUMBER;',
            'createdAt': '2026-10-26T12:23:22.962Z',
          },
        ],
        'reverseSql': [
          {
            'id': 'rsql-1',
            'nombre': 'rev_insert.yaml',
            'contenido':
                'dbconfig:\n  tables:\n    - dml: merge\n      name: test',
          },
        ],
        'objetos': ['TY_DATOS'],
        'triggers': ['TRG_AUDIT'],
        'bloqueLogico': [
          {'id': 'blk-1', 'nombre': 'BLK_1', 'contenido': 'BEGIN NULL; END;'},
        ],
        'database': 'DESA',
        'databaseDestino': 'PROD',
        'rutaDirectorioLocal': 'C:\\Proyectos\\Scripts',
        'rutaRepositorio': 'C:\\Proyectos\\Repo',
        'usuarioCrea': 'EOLIVA',
        'usuarioActualiza': 'ARTORRES',
        'fechaCreacion': '2026-10-26T00:55:34.718Z',
        'fechaModificacion': '2026-10-26T01:10:00.000Z',
      };

      final ticket = DeployTicket.fromJson(jsonSample);

      expect(ticket.id, 'abc-123');
      expect(ticket.autoriza, 'ARTORRES');
      expect(ticket.tipoSolicitud, 'Freshserver');
      expect(ticket.numeroSolicitud, 'INC-56430');
      expect(ticket.rutaDirectorioLocal, 'C:\\Proyectos\\Scripts');
      expect(ticket.rutaRepositorio, 'C:\\Proyectos\\Repo');
      expect(ticket.reglasNegocio, ['RN_CALCULO', 'RN_EMISION']);
      expect(ticket.procedimientos, ['PR_ACTUALIZA']);
      expect(ticket.paquetes, ['PKG_COTIZA']);
      expect(ticket.sqlNames, ['script22102026']);
      expect(ticket.sql.first.contenido, 'ALTER TABLE TEST ADD COL NUMBER;');
      expect(ticket.reverseSqlNames, ['rev_insert.yaml']);
      expect(ticket.bloqueLogicoNames, ['BLK_1']);
      expect(ticket.bloqueLogico.first.contenido, 'BEGIN NULL; END;');
      expect(ticket.database, 'DESA');
      expect(ticket.databaseDestino, 'PROD');
      expect(ticket.isPersisted, isTrue);

      final createJson = ticket.toJsonForCreate();
      expect(createJson['id'], isNull);
      expect(createJson['autoriza'], 'ARTORRES');
      expect(createJson['rutaDirectorioLocal'], 'C:\\Proyectos\\Scripts');
      expect(createJson['rutaRepositorio'], 'C:\\Proyectos\\Repo');
      expect(createJson['reglasNegocio'], 'RN_CALCULO,RN_EMISION');
      expect(createJson['procedimientos'], 'PR_ACTUALIZA');
      expect(createJson['usuarioCrea'], 'EOLIVA');
      expect(createJson['sql'], [
        {
          'id': 'sql-1',
          'nombre': 'script22102026',
          'contenido': 'ALTER TABLE TEST ADD COL NUMBER;',
        },
      ]);
      expect(createJson['reverseSql'], [
        {
          'id': 'rsql-1',
          'nombre': 'rev_insert.yaml',
          'contenido':
              'dbconfig:\n  tables:\n    - dml: merge\n      name: test',
        },
      ]);
      expect(createJson['bloqueLogico'], [
        {'id': 'blk-1', 'nombre': 'BLK_1', 'contenido': 'BEGIN NULL; END;'},
      ]);

      final updateJson = ticket.toJsonForUpdate();
      expect(updateJson['autoriza'], 'ARTORRES');
      expect(updateJson['usuarioActualiza'], 'ARTORRES');
      expect(updateJson['database'], 'DESA');
      expect(updateJson['rutaDirectorioLocal'], 'C:\\Proyectos\\Scripts');
      expect(updateJson['rutaRepositorio'], 'C:\\Proyectos\\Repo');
      expect(updateJson['databaseDestino'], 'PROD');
      expect(updateJson['reglasNegocio'], 'RN_CALCULO,RN_EMISION');
      expect(updateJson['procedimientos'], 'PR_ACTUALIZA');
      expect(updateJson['sql'], [
        {
          'id': 'sql-1',
          'nombre': 'script22102026',
          'contenido': 'ALTER TABLE TEST ADD COL NUMBER;',
        },
      ]);
      expect(updateJson['bloqueLogico'], [
        {'id': 'blk-1', 'nombre': 'BLK_1', 'contenido': 'BEGIN NULL; END;'},
      ]);
    });

    test(
      'parseIndexTxt procesa un archivo index.txt real con comentarios y saltos',
      () {
        const indexContent = '''
# ARCHIVO DE CONFIGURACION PARA PASES POR GIT SIRWEB 
# Claves reservadas:
# V, AUT, URL, TPSOL, NUSOL, RN, PROC, PCK, FUN, SQL, RSQL, OBJ, TRG, BLK, DB, DBD
V:1
AUT:ARTORRES
URL://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/331974
TPSOL:Freshserver
NUSOL:INC-56430
SQL:script22102026
RN:PR_REGLA_1, PR_REGLA_2
PROC:PR_REGLA_3
PCK:PKG_TEST
DB:DESA
DBD:PROD
''';

        final ticket = DeployTicket.parseIndexTxt(
          indexContent,
          currentUser: 'EOLIVA',
        );

        expect(ticket.version, 1);
        expect(ticket.autoriza, 'ARTORRES');
        expect(
          ticket.url,
          '//dev.azure.com/humanoseguros/SirWeb/_workitems/edit/331974',
        );
        expect(ticket.tipoSolicitud, 'Freshserver');
        expect(ticket.numeroSolicitud, 'INC-56430');
        expect(ticket.sqlNames, ['script22102026']);
        expect(ticket.reglasNegocio, ['PR_REGLA_1', 'PR_REGLA_2']);
        expect(ticket.procedimientos, ['PR_REGLA_3']);
        expect(ticket.paquetes, ['PKG_TEST']);
        expect(ticket.database, 'DESA');
        expect(ticket.databaseDestino, 'PROD');
        expect(ticket.usuarioCrea, 'EOLIVA');

        final generated = ticket.toIndexTxt();
        expect(generated.contains('V:1'), isTrue);
        expect(generated.contains('AUT:ARTORRES'), isTrue);
        expect(generated.contains('TPSOL:Freshserver'), isTrue);
        expect(generated.contains('NUSOL:INC-56430'), isTrue);
        expect(generated.contains('SQL:script22102026'), isTrue);
        expect(generated.contains('RN:PR_REGLA_1,PR_REGLA_2'), isTrue);
        expect(generated.contains('PROC:PR_REGLA_3'), isTrue);
      },
    );

    test(
      'toIndexTxt remueve extensiones .sql y .pls de las líneas SQL y BLK',
      () {
        const ticket = DeployTicket(
          version: 2,
          autoriza: 'JP',
          sql: [
            DeployTicketScript(nombre: 'fix_poliza.sql'),
            DeployTicketScript(nombre: 'ajuste_cartera.PLS'),
            DeployTicketScript(nombre: 'script_sin_ext'),
          ],
          bloqueLogico: [
            DeployTicketScript(nombre: 'BLK1.sql'),
            DeployTicketScript(nombre: 'BLK2'),
          ],
        );

        final text = ticket.toIndexTxt();
        expect(
          text.contains('SQL:fix_poliza,ajuste_cartera,script_sin_ext'),
          isTrue,
        );
        expect(text.contains('BLK:BLK1,BLK2'), isTrue);
        // Garantizar que no quedó ningún .sql en SQL: ni en BLK:
        expect(text.contains('.sql'), isFalse);
        expect(text.contains('.pls'), isFalse);
      },
    );

    test(
      'suggestedFolderName extrae número de ticket de URL de Azure DevOps o tipo de solicitud',
      () {
        // 1. URL con workitems/edit/331974
        const ticketAzure = DeployTicket(
          url:
              'https://dev.azure.com/humanoseguros/SirWeb/_workitems/edit/331974',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1305',
        );
        expect(
          DeployTicket.extractAzureTicketIdFromUrl(ticketAzure.url),
          '331974',
        );
        expect(ticketAzure.suggestedFolderName, '331974_1305');

        // 2. URL con query param id=88421
        const ticketParam = DeployTicket(
          url: 'https://dev.azure.com/org/proj/_workitems?id=88421',
          tipoSolicitud: 'Requerimiento',
          numeroSolicitud: '702',
        );
        expect(ticketParam.suggestedFolderName, '88421_702');

        // 3. Sin URL: toma tipoSolicitud
        const ticketSinUrl = DeployTicket(
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1305',
        );
        expect(ticketSinUrl.suggestedFolderName, 'Matriz_1305');

        // 4. Con caracteres especiales en tipoSolicitud y numeroSolicitud
        const ticketEspecial = DeployTicket(
          tipoSolicitud: 'Matriz / Pase*',
          numeroSolicitud: 'SOL:99?',
        );
        expect(ticketEspecial.suggestedFolderName, 'Matriz  Pase_SOL99');

        // 5. Sin numeroSolicitud
        const ticketSinNum = DeployTicket(
          url: '//dev.azure.com/org/proj/12345',
          tipoSolicitud: 'Fix',
        );
        expect(ticketSinNum.suggestedFolderName, '12345');
      },
    );

    test(
      'ordenEjecucion serializa en JSON, index.txt y resolvedExecutionOrder preserva orden y agrega nuevos al final',
      () {
        const ticket = DeployTicket(
          version: 1,
          autoriza: 'ARTORRES',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1305',
          reglasNegocio: ['RN_1'],
          sql: [DeployTicketScript(nombre: '01_alter.sql')],
          objetos: ['TY_ITEM'],
          ordenEjecucion: [
            DeployTicketOrderItem(
              categoria: 'SQL',
              nombre: '01_alter.sql',
              nuOrden: 1,
            ),
            DeployTicketOrderItem(categoria: 'RN', nombre: 'RN_1', nuOrden: 2),
          ],
        );

        final resolved = ticket.resolvedExecutionOrder();
        expect(resolved.length, 3);
        expect(resolved[0].categoria, 'SQL');
        expect(resolved[0].nombre, '01_alter.sql');
        expect(resolved[0].nuOrden, 1);
        expect(resolved[1].categoria, 'RN');
        expect(resolved[1].nombre, 'RN_1');
        expect(resolved[1].nuOrden, 2);
        expect(resolved[2].categoria, 'OBJ');
        expect(resolved[2].nombre, 'TY_ITEM');
        expect(resolved[2].nuOrden, 3);

        final jsonPayload = ticket.toJsonForCreate();
        expect(jsonPayload['ordenEjecucion'], isA<List>());
        expect((jsonPayload['ordenEjecucion'] as List).length, 3);

        final parsedFromJson = DeployTicket.fromJson({
          ...jsonPayload,
          'sql': ['01_alter.sql'],
        });
        expect(parsedFromJson.ordenEjecucion.length, 3);
        expect(parsedFromJson.ordenEjecucion.first.categoria, 'SQL');

        final indexTxt = ticket.toIndexTxt();
        expect(
          indexTxt.contains('ORDEN:SQL|01_alter,RN|RN_1,OBJ|TY_ITEM'),
          isTrue,
        );

        final parsedIndex = DeployTicket.parseIndexTxt(indexTxt);
        expect(parsedIndex.ordenEjecucion.length, 3);
        expect(parsedIndex.ordenEjecucion[0].categoria, 'SQL');
        expect(parsedIndex.ordenEjecucion[1].categoria, 'RN');
        expect(parsedIndex.ordenEjecucion[2].categoria, 'OBJ');
        // Y al resolver sobre el ticket original empata sin importar extensión .sql
        final roundTripResolved = ticket
            .copyWith(ordenEjecucion: parsedIndex.ordenEjecucion)
            .resolvedExecutionOrder();
        expect(
          roundTripResolved.map((e) => '${e.categoria}:${e.nombre}').toList(),
          ['SQL:01_alter.sql', 'RN:RN_1', 'OBJ:TY_ITEM'],
        );
      },
    );

    test(
      'permite intercalar libremente PROC, SQL, RSQL (.yaml) y RN en cualquier orden global',
      () {
        const ticket = DeployTicket(
          version: 1,
          autoriza: 'ARTORRES',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1500',
          procedimientos: ['PR_UNO', 'PR_DOS'],
          sql: [DeployTicketScript(nombre: 'script_1.sql')],
          reverseSql: [
            DeployTicketScript(nombre: 'script_2.yaml'),
            DeployTicketScript(nombre: 'script_3.yaml'),
          ],
          reglasNegocio: ['RN_4'],
          ordenEjecucion: [
            DeployTicketOrderItem(
              categoria: 'PROC',
              nombre: 'PR_UNO',
              nuOrden: 1,
            ),
            DeployTicketOrderItem(
              categoria: 'PROC',
              nombre: 'PR_DOS',
              nuOrden: 2,
            ),
            DeployTicketOrderItem(
              categoria: 'SQL',
              nombre: 'script_1',
              nuOrden: 3,
            ),
            DeployTicketOrderItem(
              categoria: 'RSQL',
              nombre: 'script_2.yaml',
              nuOrden: 4,
            ),
            DeployTicketOrderItem(
              categoria: 'RSQL',
              nombre: 'script_3.yaml',
              nuOrden: 5,
            ),
            DeployTicketOrderItem(categoria: 'RN', nombre: 'RN_4', nuOrden: 6),
          ],
        );

        final resolved = ticket.resolvedExecutionOrder();
        expect(resolved.map((e) => '${e.categoria}:${e.nombre}').toList(), [
          'PROC:PR_UNO',
          'PROC:PR_DOS',
          'SQL:script_1.sql',
          'RSQL:script_2.yaml',
          'RSQL:script_3.yaml',
          'RN:RN_4',
        ]);
        expect(resolved.map((e) => e.nuOrden).toList(), [1, 2, 3, 4, 5, 6]);
      },
    );

    test(
      'ReverseSqlConfig.fileGroups calcula grupos independientes y conteo de split_file',
      () {
        const emptyCfg = ReverseSqlConfig();
        expect(emptyCfg.fileGroups, isEmpty);
        expect(emptyCfg.splitFileCount, 0);
        expect(emptyCfg.generatedFileCount, 1);

        final mixed = ReverseSqlConfig.parseYaml('''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_A
    - dml: merge
      name: TABLA_B
    - dml: insert
      name: TABLA_SPLIT_1
      split_file: true
    - dml: update
      name: TABLA_SPLIT_2
      split_file: true
    - dml: merge
      name: TABLA_C
''');

        expect(mixed.splitFileCount, 2);
        expect(mixed.generatedFileCount, 4);
        expect(mixed.fileGroups.length, 4);
        expect(mixed.fileGroups[0].map((t) => t.name).toList(), [
          'TABLA_A',
          'TABLA_B',
        ]);
        expect(mixed.fileGroups[1].map((t) => t.name).toList(), [
          'TABLA_SPLIT_1',
        ]);
        expect(mixed.fileGroups[2].map((t) => t.name).toList(), [
          'TABLA_SPLIT_2',
        ]);
        expect(mixed.fileGroups[3].map((t) => t.name).toList(), ['TABLA_C']);
      },
    );

    test(
      'defaultExecutionOrder y resolvedExecutionOrder expanden RSQL con split_file en items independientes reordenables',
      () {
        const yamlConSplit = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_UNO
    - dml: insert
      name: TABLA_DOS
      split_file: true
    - dml: update
      name: TABLA_TRES
      split_file: true
''';

        const ticket = DeployTicket(
          version: 1,
          autoriza: 'ARTORRES',
          tipoSolicitud: 'Matriz',
          numeroSolicitud: '1700',
          sql: [DeployTicketScript(nombre: '01_script.sql')],
          reverseSql: [
            DeployTicketScript(nombre: 'datos.yaml', contenido: yamlConSplit),
          ],
          procedimientos: ['PR_FIN'],
        );

        final defaults = ticket.defaultExecutionOrder();
        expect(defaults.length, 5);
        expect(defaults.map((e) => e.identityKey).toList(), [
          'SQL::01_script',
          'RSQL::datos#P1',
          'RSQL::datos#P2',
          'RSQL::datos#P3',
          'PROC::pr_fin',
        ]);
        expect(defaults.map((e) => e.splitPart).toList(), [
          null,
          1,
          2,
          3,
          null,
        ]);

        // Reordenar P2 antes del SQL y PR_FIN entre P1 y P3
        final customOrder = [
          const DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 1,
            splitPart: 2,
          ),
          const DeployTicketOrderItem(
            categoria: 'SQL',
            nombre: '01_script.sql',
            nuOrden: 2,
          ),
          const DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 3,
            splitPart: 1,
          ),
          const DeployTicketOrderItem(
            categoria: 'PROC',
            nombre: 'PR_FIN',
            nuOrden: 4,
          ),
          const DeployTicketOrderItem(
            categoria: 'RSQL',
            nombre: 'datos.yaml',
            nuOrden: 5,
            splitPart: 3,
          ),
        ];

        final orderedTicket = ticket.copyWith(ordenEjecucion: customOrder);
        final resolved = orderedTicket.resolvedExecutionOrder();
        expect(resolved.map((e) => e.identityKey).toList(), [
          'RSQL::datos#P2',
          'SQL::01_script',
          'RSQL::datos#P1',
          'PROC::pr_fin',
          'RSQL::datos#P3',
        ]);

        // Roundtrip JSON preserva splitPart
        final jsonMap = orderedTicket.toJsonForUpdate();
        final fromJson = DeployTicket.fromJson({
          ...jsonMap,
          'reverseSql': [
            {'nombre': 'datos.yaml', 'contenido': yamlConSplit},
          ],
          'sql': [
            {'nombre': '01_script.sql', 'contenido': ''},
          ],
        });
        expect(
          fromJson.resolvedExecutionOrder().map((e) => e.identityKey).toList(),
          [
            'RSQL::datos#P2',
            'SQL::01_script',
            'RSQL::datos#P1',
            'PROC::pr_fin',
            'RSQL::datos#P3',
          ],
        );

        // Roundtrip index.txt serializa #P1/#P2/#P3 y lo vuelve a parsear
        final indexTxt = orderedTicket.toIndexTxt();
        expect(
          indexTxt,
          contains(
            'ORDEN:RSQL|datos.yaml#P2,SQL|01_script,RSQL|datos.yaml#P1,PROC|PR_FIN,RSQL|datos.yaml#P3',
          ),
        );
        final parsed = DeployTicket.parseIndexTxt(indexTxt);
        expect(parsed.ordenEjecucion.map((e) => e.splitPart).toList(), [
          2,
          null,
          1,
          null,
          3,
        ]);
        expect(parsed.ordenEjecucion.first.nombre, 'datos.yaml');

        // Retrocompatibilidad: orden antiguo sin splitPart se expande en esa posición
        final legacyTicket = ticket.copyWith(
          ordenEjecucion: const [
            DeployTicketOrderItem(
              categoria: 'PROC',
              nombre: 'PR_FIN',
              nuOrden: 1,
            ),
            DeployTicketOrderItem(
              categoria: 'RSQL',
              nombre: 'datos.yaml',
              nuOrden: 2,
            ),
            DeployTicketOrderItem(
              categoria: 'SQL',
              nombre: '01_script.sql',
              nuOrden: 3,
            ),
          ],
        );
        expect(
          legacyTicket
              .resolvedExecutionOrder()
              .map((e) => e.identityKey)
              .toList(),
          [
            'PROC::pr_fin',
            'RSQL::datos#P1',
            'RSQL::datos#P2',
            'RSQL::datos#P3',
            'SQL::01_script',
          ],
        );
      },
    );
  });
}

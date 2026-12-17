import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/reverse_sql_config.dart';

void main() {
  group('ReverseSqlConfig', () {
    const sampleYaml = '''
#Debe llevar las reglas de la configuración Yaml. Para mas información https://www.redhat.com/es/topics/automation/what-is-yaml 
dbconfig:
  tables:
    - dml: merge #merge | insert | update | delete, (required | string)
      name: procedimientodinamico #TableName, (required | string)
      pk_add: true #Completa la PrimaryKey, (opcional | bool)
      filters: #Representación del Where y And
        cd_procedimiento: "= 'SUGIERE_DIRECCION_MATRIZ_TRP'"

    - dml: update #merge | insert | update | delete, (required | string)
      name: productobiendato #TableName, (required | string)
      columns: cd_procedimiento_antes,in_matriz_certificado #Especificar columnas (Solo para update), (opcional | string)
      pk_add: true #Completa la PrimaryKey, (opcional | bool)
      filters: #Representación del Where y And
        cd_producto: "= 380100"
        cd_dato: "= 830059"
''';

    test('parseYaml extrae las tablas y filtros correctamente', () {
      final config = ReverseSqlConfig.parseYaml(sampleYaml);

      expect(config.tables.length, 2);

      final t1 = config.tables[0];
      expect(t1.dml, ReverseSqlDml.merge);
      expect(t1.name, 'procedimientodinamico');
      expect(t1.pkAdd, true);
      expect(
        t1.filters['cd_procedimiento'],
        "= 'SUGIERE_DIRECCION_MATRIZ_TRP'",
      );

      final t2 = config.tables[1];
      expect(t2.dml, ReverseSqlDml.update);
      expect(t2.name, 'productobiendato');
      expect(t2.columns, 'cd_procedimiento_antes,in_matriz_certificado');
      expect(t2.filters['cd_producto'], '= 380100');
      expect(t2.filters['cd_dato'], '= 830059');
    });

    test('toYaml y parseYaml mantienen roundtrip', () {
      final original = ReverseSqlConfig.parseYaml(sampleYaml);
      final generatedYaml = original.toYaml();
      final roundtrip = ReverseSqlConfig.parseYaml(generatedYaml);

      expect(roundtrip.tables.length, original.tables.length);
      expect(roundtrip.tables[0].name, original.tables[0].name);
      expect(roundtrip.tables[0].dml, original.tables[0].dml);
      expect(roundtrip.tables[1].columns, original.tables[1].columns);
    });

    test('plantilla vacía genera estructura inicial comentada', () {
      const emptyConfig = ReverseSqlConfig(tables: []);
      final yaml = emptyConfig.toYaml();

      expect(yaml.contains('dbconfig:'), isTrue);
      expect(yaml.contains('tables:'), isTrue);
      expect(yaml.contains('https://www.redhat.com'), isTrue);
    });

    test('toYaml omite claves de filtro vacías generadas durante edición', () {
      const config = ReverseSqlConfig(
        tables: [
          ReverseSqlTableConfig(
            dml: ReverseSqlDml.merge,
            name: 'procedimientodinamico',
            filters: {
              'cd_procedimiento': "= 'TEST'",
              '': "= 'VALOR_EN_EDICION'",
              '   ': "= 'OTRO'",
            },
          ),
        ],
      );
      final yaml = config.toYaml();
      expect(yaml.contains('cd_procedimiento: "= \'TEST\'"'), isTrue);
      expect(yaml.contains('VALOR_EN_EDICION'), isFalse);
    });

    test(
      'toYaml y parseYaml preservan el bloque ins como lista YAML estándar',
      () {
        const config = ReverseSqlConfig(
          tables: [
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.insert,
              name: 'tabla_prueba',
              ins: {
                'cd_ramo': '1, 2, 3',
                'cd_subramo':
                    "'AUT_540100_ROBO_FIDELIDAD', 'AUT_540100_ROBO_FIDELIDAD'",
              },
            ),
          ],
        );

        final yaml = config.toYaml();
        expect(yaml.contains('ins:'), isTrue);
        // Debe emitir lista YAML estándar con guiones
        expect(yaml.contains('cd_ramo:'), isTrue);
        expect(yaml.contains('- 1'), isTrue);
        expect(yaml.contains('- 2'), isTrue);
        expect(yaml.contains('- 3'), isTrue);
        expect(yaml.contains('cd_subramo:'), isTrue);
        expect(yaml.contains("- 'AUT_540100_ROBO_FIDELIDAD'"), isTrue);

        final parsed = ReverseSqlConfig.parseYaml(yaml);
        expect(parsed.tables.length, 1);
        expect(parsed.tables.first.ins['cd_ramo'], '1, 2, 3');
        expect(
          parsed.tables.first.ins['cd_subramo'],
          "'AUT_540100_ROBO_FIDELIDAD', 'AUT_540100_ROBO_FIDELIDAD'",
        );
      },
    );

    test(
      'parseYaml convierte lista YAML de strings a formato SQL con comillas simples',
      () {
        const yamlConLista = '''
dbconfig:
  tables:
    - dml: merge
      name: procedimientodinamico
      ins:
        cd_procedimiento:
          - AUT_540100_ROBO_FIDELIDAD
          - AUT_540100_ROBO_FIDELIDAD_2
        cd_ramo:
          - 1
          - 2
''';
        final parsed = ReverseSqlConfig.parseYaml(yamlConLista);
        expect(parsed.tables.length, 1);
        final table = parsed.tables.first;
        // Los strings deben tener comillas simples de SQL ('val1', 'val2')
        expect(
          table.ins['cd_procedimiento'],
          "'AUT_540100_ROBO_FIDELIDAD', 'AUT_540100_ROBO_FIDELIDAD_2'",
        );
        // Los números deben quedar sin comillas (1, 2)
        expect(table.ins['cd_ramo'], '1, 2');
      },
    );

    test(
      'parsea dos tablas consecutivas con ins sin que la segunda contamine la primera',
      () {
        const yamlMultiTabla = '''
dbconfig:
  tables:
    - dml: merge #merge | insert | update | delete, (required | string)
      name: procedimientodinamico #TableName, (required | string)
      pk_add: true #Completa la PrimaryKey, (opcional | bool)
      ins: #Representación del IN (optional | string)
        cd_procedimiento:
          - AUT_540100_ROBO_FIDELIDAD
          - AUT_540100_ROBO_FIDELIDAD
    - dml: merge
      name: autorizacion
      pk_add: true
      filters: #Representación del Where y And
        cd_autorizacion_operacion: "= 540016"
''';
        final parsed = ReverseSqlConfig.parseYaml(yamlMultiTabla);

        // Deben existir exactamente 2 tablas
        expect(parsed.tables.length, 2);

        // Tabla 1: procedimientodinamico
        final t1 = parsed.tables[0];
        expect(t1.name, 'procedimientodinamico');
        expect(t1.dml, ReverseSqlDml.merge);
        expect(t1.pkAdd, true);
        expect(
          t1.ins['cd_procedimiento'],
          "'AUT_540100_ROBO_FIDELIDAD', 'AUT_540100_ROBO_FIDELIDAD'",
        );
        // t1 NO debe contener 'name', 'dml' ni 'pk_add' dentro de ins
        expect(t1.ins.containsKey('name'), isFalse);
        expect(t1.ins.containsKey('dml'), isFalse);
        expect(t1.ins.containsKey('pk_add'), isFalse);

        // Tabla 2: autorizacion
        final t2 = parsed.tables[1];
        expect(t2.name, 'autorizacion');
        expect(t2.dml, ReverseSqlDml.merge);
        expect(t2.pkAdd, true);
        expect(t2.filters['cd_autorizacion_operacion'], '= 540016');
        expect(t2.ins.isEmpty, isTrue);

        // Roundtrip toYaml -> parseYaml
        final regeneratedYaml = parsed.toYaml();
        final roundtrip = ReverseSqlConfig.parseYaml(regeneratedYaml);
        expect(roundtrip.tables.length, 2);
        expect(roundtrip.tables[0].name, 'procedimientodinamico');
        expect(roundtrip.tables[1].name, 'autorizacion');
      },
    );

    test(
      'preserva comillas simples explícitas escritas por el usuario en YAML',
      () {
        const yamlConComillas = '''
dbconfig:
  tables:
    - dml: merge
      name: mi_tabla
      ins:
        codigo:
          - '0123'
          - '0456'
''';
        final parsed = ReverseSqlConfig.parseYaml(yamlConComillas);
        expect(parsed.tables.first.ins['codigo'], "'0123', '0456'");

        final regenerated = parsed.toYaml();
        expect(regenerated.contains("- '0123'"), isTrue);
        expect(regenerated.contains("- '0456'"), isTrue);
      },
    );

    test(
      'parsea y serializa correctamente not_ins, betweens, exists, order_by y limit',
      () {
        const fullYaml = '''
dbconfig:
  tables:
    - dml: merge
      name: procedimientodinamico
      pk_add: true
      ins:
        cd_ramo:
          - 1
          - 2
      not_ins:
        cd_procedimiento:
          - 'AUT_DEPRECADO'
          - 'AUT_TEST'
      betweens:
        fe_alta: "'2026-01-01' AND '2026-12-31'"
      exists:
        - "SELECT 1 FROM autorizacion a WHERE a.cd_autorizacion = procedimientodinamico.cd_autorizacion"
      order_by: "fe_alta DESC, cd_procedimiento ASC"
      limit: 50
      filters:
        in_activo: "= 1"
      set_columns:
        cd_ambiente: "'PROD'"
        fe_modificacion: SYSDATE
        in_activo: 1
''';
        final parsed = ReverseSqlConfig.parseYaml(fullYaml);
        expect(parsed.tables.length, 1);
        final t = parsed.tables.first;
        expect(t.name, 'procedimientodinamico');
        expect(t.dml, ReverseSqlDml.merge);
        expect(t.ins['cd_ramo'], '1, 2');
        expect(t.notIns['cd_procedimiento'], "'AUT_DEPRECADO', 'AUT_TEST'");
        expect(t.betweens['fe_alta'], "'2026-01-01' AND '2026-12-31'");
        expect(t.exists.length, 1);
        expect(t.exists.first, contains('SELECT 1 FROM autorizacion'));
        expect(t.orderBy, 'fe_alta DESC, cd_procedimiento ASC');
        expect(t.limit, 50);
        expect(t.filters['in_activo'], '= 1');
        expect(t.setColumns['cd_ambiente'], "'PROD'");
        expect(t.setColumns['fe_modificacion'], 'SYSDATE');
        expect(t.setColumns['in_activo'], '1');

        // Roundtrip
        final regenerated = parsed.toYaml();
        final roundtrip = ReverseSqlConfig.parseYaml(regenerated);
        expect(roundtrip.tables.length, 1);
        final rt = roundtrip.tables.first;
        expect(rt.name, 'procedimientodinamico');
        expect(rt.notIns['cd_procedimiento'], "'AUT_DEPRECADO', 'AUT_TEST'");
        expect(rt.betweens['fe_alta'], "'2026-01-01' AND '2026-12-31'");
        expect(rt.exists.length, 1);
        expect(rt.orderBy, 'fe_alta DESC, cd_procedimiento ASC');
        expect(rt.limit, 50);
        expect(rt.setColumns['cd_ambiente'], "'PROD'");
        expect(rt.setColumns['fe_modificacion'], 'SYSDATE');
        expect(rt.setColumns['in_activo'], '1');
      },
    );

    test(
      'resolveColumnScopes genera alcances identificables para cada IN, filters, not_ins, exists y sql y soporta roundtrip de columns_by_scope',
      () {
        const table = ReverseSqlTableConfig(
          dml: ReverseSqlDml.merge,
          name: 'PRODUCTO',
          columns: 'de_producto',
          columnsByScope: {
            'in:cd_ramo=1': 'de_producto, in_activo',
            'in:cd_ramo=2': 'nu_orden',
            'filters': 'de_producto',
            'not_ins': 'in_activo',
            'exists': 'nu_orden',
            'sql': 'de_producto, nu_orden',
          },
          ins: {'cd_ramo': '1, 2, 3'},
          filters: {'cd_estado': "= 'A'"},
          notIns: {'cd_tipo': '99'},
          exists: ['SELECT 1 FROM otra o WHERE o.id = PRODUCTO.id'],
          sql: 'SELECT * FROM PRODUCTO WHERE CD_RAMO IN (1,2,3)',
        );

        final scopes = table.resolveColumnScopes();
        expect(
          scopes.map((s) => s.scopeKey).toList(),
          equals([
            'in:cd_ramo=1',
            'in:cd_ramo=2',
            'in:cd_ramo=3',
            'filters',
            'not_ins',
            'exists',
            'sql',
          ]),
        );
        expect(scopes[0].kind, ReverseSqlScopeKind.inValue);
        expect(scopes[0].label, 'cd_ramo = 1');
        expect(scopes[1].label, 'cd_ramo = 2');
        expect(scopes[2].label, 'cd_ramo = 3');
        expect(scopes[3].kind, ReverseSqlScopeKind.filters);
        expect(scopes[4].kind, ReverseSqlScopeKind.notIns);
        expect(scopes[5].kind, ReverseSqlScopeKind.exists);
        expect(scopes[6].kind, ReverseSqlScopeKind.sql);

        // Verificar buildScopedTable para un valor específico de IN
        final scoped2 = scopes[1].buildScopedTable(table);
        expect(scoped2.ins['cd_ramo'], '2');

        // Roundtrip YAML
        final yaml = const ReverseSqlConfig(tables: [table]).toYaml();
        expect(yaml, contains('columns_by_scope:'));
        expect(yaml, contains('"in:cd_ramo=1": "de_producto, in_activo"'));
        expect(yaml, contains('"in:cd_ramo=2": "nu_orden"'));
        expect(yaml, contains('filters: "de_producto"'));

        final parsed = ReverseSqlConfig.parseYaml(yaml);
        expect(parsed.tables.length, 1);
        final rt = parsed.tables.first;
        expect(rt.columnsForScope('in:cd_ramo=1'), 'de_producto, in_activo');
        expect(rt.columnsForScope('in:cd_ramo=2'), 'nu_orden');
        expect(rt.columnsForScope('filters'), 'de_producto');
        expect(rt.columnsForScope('not_ins'), 'in_activo');
        expect(rt.columnsForScope('exists'), 'nu_orden');
        expect(rt.columnsForScope('sql'), 'de_producto, nu_orden');
      },
    );

    test('toYaml y parseYaml soportan split_file: true correctamente', () {
      const config = ReverseSqlConfig(
        tables: [
          ReverseSqlTableConfig(
            dml: ReverseSqlDml.merge,
            name: 'tabla_principal',
            splitFile: false,
          ),
          ReverseSqlTableConfig(
            dml: ReverseSqlDml.insert,
            name: 'tabla_separada',
            splitFile: true,
          ),
        ],
      );

      final yaml = config.toYaml();
      expect(yaml.contains('split_file: true'), isTrue);

      final parsed = ReverseSqlConfig.parseYaml(yaml);
      expect(parsed.tables.length, 2);
      expect(parsed.tables[0].name, 'tabla_principal');
      expect(parsed.tables[0].splitFile, isFalse);
      expect(parsed.tables[1].name, 'tabla_separada');
      expect(parsed.tables[1].splitFile, isTrue);
    });

    test(
      'serializa y parsea pk_columns cuando pk_add es false para merge, update y delete, y omite pk_add/pk_columns/ignore_pk en insert',
      () {
        const config = ReverseSqlConfig(
          tables: [
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.insert,
              name: 'tabla_insert',
              pkAdd: false,
              pkColumns: 'CD_RAMO, CD_PRODUCTO',
              ignorePk: 'CD_EMPRESA',
              filters: {'CD_RAMO': '= 1'},
            ),
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.update,
              name: 'tabla_update',
              pkAdd: false,
              pkColumns: 'CD_RAMO, CD_PRODUCTO, COL_EXTRA',
              filters: {'CD_EMPRESA': '= 1'},
            ),
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.merge,
              name: 'tabla_merge',
              pkAdd: false,
              pkColumns: 'CD_RAMO, COL_EXTRA',
              filters: {'CD_EMPRESA': '= 1'},
            ),
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.delete,
              name: 'tabla_delete',
              pkAdd: false,
              pkColumns: 'CD_RAMO',
              filters: {'CD_EMPRESA': '= 1'},
            ),
            ReverseSqlTableConfig(
              dml: ReverseSqlDml.merge,
              name: 'tabla_merge_pk_add_true',
              pkAdd: true,
              pkColumns: 'CD_RAMO',
              filters: {'CD_EMPRESA': '= 1'},
            ),
          ],
        );

        final yaml = config.toYaml();
        final parsed = ReverseSqlConfig.parseYaml(yaml);
        expect(parsed.tables.length, 5);

        // INSERT no debe emitir ni pk_add ni pk_columns ni ignore_pk
        final tInsert = parsed.tables[0];
        expect(tInsert.dml, ReverseSqlDml.insert);
        expect(tInsert.pkAdd, isNull);
        expect(tInsert.pkColumns, isNull);
        expect(tInsert.ignorePk, isNull);

        // UPDATE, MERGE y DELETE preservan pk_add: false y pk_columns
        final tUpdate = parsed.tables[1];
        expect(tUpdate.dml, ReverseSqlDml.update);
        expect(tUpdate.pkAdd, isFalse);
        expect(tUpdate.pkColumns, 'CD_RAMO, CD_PRODUCTO, COL_EXTRA');
        expect(tUpdate.parsedPkColumns, [
          'CD_RAMO',
          'CD_PRODUCTO',
          'COL_EXTRA',
        ]);

        final tMerge = parsed.tables[2];
        expect(tMerge.dml, ReverseSqlDml.merge);
        expect(tMerge.pkAdd, isFalse);
        expect(tMerge.pkColumns, 'CD_RAMO, COL_EXTRA');

        final tDelete = parsed.tables[3];
        expect(tDelete.dml, ReverseSqlDml.delete);
        expect(tDelete.pkAdd, isFalse);
        expect(tDelete.pkColumns, 'CD_RAMO');

        // Cuando pk_add es true, pk_columns no se serializa
        final tMergePkAddTrue = parsed.tables[4];
        expect(tMergePkAddTrue.pkAdd, isTrue);
        expect(tMergePkAddTrue.pkColumns, isNull);
      },
    );

    group('Reordenamiento de tablas', () {
      const reorderYaml = '''
dbconfig:
  tables:
    - dml: insert
      name: tabla_padre
      filters:
        id: "= 1"
    - dml: merge
      name: tabla_hijo
      filters:
        id_padre: "= 1"
    - dml: update
      name: tabla_nieto
      filters:
        id_hijo: "= 1"
''';

      test('moveTableDown intercambia una tabla con su sucesor', () {
        final config = ReverseSqlConfig.parseYaml(reorderYaml);
        expect(config.tables.map((t) => t.name).toList(), [
          'tabla_padre',
          'tabla_hijo',
          'tabla_nieto',
        ]);

        final moved = config.moveTableDown(0);
        expect(moved.tables.map((t) => t.name).toList(), [
          'tabla_hijo',
          'tabla_padre',
          'tabla_nieto',
        ]);

        // toYaml debe reflejar la nueva secuencia en el texto generado
        final yaml = moved.toYaml();
        final idxHijo = yaml.indexOf('name: tabla_hijo');
        final idxPadre = yaml.indexOf('name: tabla_padre');
        expect(idxHijo < idxPadre, isTrue);
      });

      test('moveTableUp intercambia una tabla con su predecesor', () {
        final config = ReverseSqlConfig.parseYaml(reorderYaml);
        final moved = config.moveTableUp(2);
        expect(moved.tables.map((t) => t.name).toList(), [
          'tabla_padre',
          'tabla_nieto',
          'tabla_hijo',
        ]);
      });

      test(
        'moveTableUp y moveTableDown en los extremos no alteran la lista',
        () {
          final config = ReverseSqlConfig.parseYaml(reorderYaml);
          expect(config.moveTableUp(0).tables, config.tables);
          expect(config.moveTableDown(2).tables, config.tables);
        },
      );

      test(
        'reorderTable reubica tablas según el protocolo ReorderableListView',
        () {
          final config = ReverseSqlConfig.parseYaml(reorderYaml);

          // Mover tabla_padre (0) al final (índice destino 3 según ReorderableListView)
          final movedEnd = config.reorderTable(0, 3);
          expect(movedEnd.tables.map((t) => t.name).toList(), [
            'tabla_hijo',
            'tabla_nieto',
            'tabla_padre',
          ]);

          // Mover tabla_nieto (1 en movedEnd) a la primera posición (0)
          final movedFront = movedEnd.reorderTable(1, 0);
          expect(movedFront.tables.map((t) => t.name).toList(), [
            'tabla_nieto',
            'tabla_hijo',
            'tabla_padre',
          ]);
        },
      );
    });

    group('EventoValorReverseSqlRules', () {
      test('detecta EVENTOVALOR con o sin esquema y rechaza otras tablas', () {
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('eventovalor'),
          isTrue,
        );
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('EVENTOVALOR'),
          isTrue,
        );
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('SIR.EVENTOVALOR'),
          isTrue,
        );
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('"SIR"."EVENTOVALOR"'),
          isTrue,
        );
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('EVENTO'),
          isFalse,
        );
        expect(
          EventoValorReverseSqlRules.isEventoValorTable('EVENTOVALOR_HIST'),
          isFalse,
        );
        expect(EventoValorReverseSqlRules.isEventoValorTable(''), isFalse);
        expect(EventoValorReverseSqlRules.isEventoValorTable(null), isFalse);
      });

      test(
        'buildDefaultIncludedColumns y buildRecommendedPreset incluyen todas menos las 4 excluidas',
        () {
          const original = ReverseSqlTableConfig(
            dml: ReverseSqlDml.merge,
            name: 'SIR.EVENTOVALOR',
            setColumns: {
              'FE_INICIO_REGISTRO': 'SYSDATE',
              'CD_USUARIO': "'ADMIN'",
            },
          );

          final preset = EventoValorReverseSqlRules.buildRecommendedPreset(
            original,
          );
          expect(preset.dml, ReverseSqlDml.merge);
          expect(preset.setColumns.containsKey('FE_INICIO_REGISTRO'), isFalse);
          expect(preset.setColumns['CD_USUARIO'], "'ADMIN'");

          final cols = preset.columns!
              .split(',')
              .map((c) => c.trim().toUpperCase())
              .toSet();
          expect(
            cols.length,
            EventoValorReverseSqlRules.canonicalColumns.length - 4,
          );
          for (final excluded
              in EventoValorReverseSqlRules.recommendedExcludedColumns) {
            expect(cols.contains(excluded), isFalse);
          }
          for (final req in EventoValorReverseSqlRules.requiredColumns) {
            expect(cols.contains(req), isTrue);
          }
        },
      );

      test(
        'detectIssues advierte DML no recomendado, columnas excluidas incluidas y obligatorias faltantes',
        () {
          const badConfig = ReverseSqlTableConfig(
            dml: ReverseSqlDml.update,
            name: 'EVENTOVALOR',
            columns: 'CD_EVENTO, FE_INICIO_REGISTRO',
            setColumns: {'DE_INDICE_EVENTO': "'X'"},
          );
          final issues = EventoValorReverseSqlRules.detectIssues(badConfig);
          final codes = issues.map((i) => i.code).toSet();
          expect(codes, contains('dml_not_recommended'));
          expect(codes, contains('excluded_col_in_columns'));
          expect(codes, contains('excluded_col_in_set_columns'));

          const missingReq = ReverseSqlTableConfig(
            dml: ReverseSqlDml.merge,
            name: 'EVENTOVALOR',
            columns: 'CD_EVENTO, VA_COMPONENTE',
          );
          final missingIssues = EventoValorReverseSqlRules.detectIssues(
            missingReq,
          );
          expect(
            missingIssues.map((i) => i.code),
            contains('missing_required_col'),
          );
        },
      );

      test(
        'utilidades de fecha sugieren fecha posterior y parsean expresiones Oracle',
        () {
          final vigentePasada = DateTime(2026, 12, 10);
          final now = DateTime(2026, 12, 17, 14, 30);
          expect(
            EventoValorReverseSqlRules.suggestNextEffectiveDate(
              vigentePasada,
              now: now,
            ),
            DateTime(2026, 12, 17),
          );

          final vigenteHoy = DateTime(2026, 12, 17);
          expect(
            EventoValorReverseSqlRules.suggestNextEffectiveDate(
              vigenteHoy,
              now: now,
            ),
            DateTime(2026, 12, 18),
          );

          expect(
            EventoValorReverseSqlRules.tryParseOracleDateExpr(
              "TO_DATE('2026-12-20', 'YYYY-MM-DD')",
            ),
            DateTime(2026, 12, 20),
          );
          expect(
            EventoValorReverseSqlRules.tryParseOracleDateExpr(
              'TRUNC(SYSDATE)',
              now: now,
            ),
            DateTime(2026, 12, 17),
          );
          expect(
            EventoValorReverseSqlRules.formatOracleDateExpr(
              DateTime(2026, 12, 18),
            ),
            "TO_DATE('2026-12-18', 'YYYY-MM-DD')",
          );
        },
      );

      test(
        'roundtrip YAML preserva columns en DML MERGE e INSERT con comentario adecuado',
        () {
          final preset = EventoValorReverseSqlRules.buildRecommendedPreset(
            const ReverseSqlTableConfig(
              dml: ReverseSqlDml.update,
              name: 'EVENTOVALOR',
              filters: {'CD_EVENTO': '= 123'},
            ),
          );
          final yaml = ReverseSqlConfig(tables: [preset]).toYaml();
          expect(yaml, contains('dml: merge'));
          final parsed = ReverseSqlConfig.parseYaml(yaml);
          expect(parsed.tables.first.dml, ReverseSqlDml.merge);
          expect(parsed.tables.first.columns, preset.columns);

          final insertCfg = preset.copyWith(dml: ReverseSqlDml.insert);
          final insertYaml = ReverseSqlConfig(tables: [insertCfg]).toYaml();
          expect(
            insertYaml,
            contains('Especificar columnas a incluir en INSERT'),
          );
        },
      );

      test(
        'construye subquery dinámico en tiempo de ejecución y parsea token SUBQUERY_VIGENCIA',
        () {
          expect(
            EventoValorReverseSqlRules.isDynamicSubqueryMode(null),
            isTrue,
          );
          expect(EventoValorReverseSqlRules.isDynamicSubqueryMode(''), isTrue);
          expect(
            EventoValorReverseSqlRules.isDynamicSubqueryMode(
              'SUBQUERY_VIGENCIA(TRUNC(SYSDATE))',
            ),
            isTrue,
          );
          expect(
            EventoValorReverseSqlRules.isDynamicSubqueryMode(
              "TO_DATE('2026-12-18', 'YYYY-MM-DD')",
            ),
            isFalse,
          );

          expect(
            EventoValorReverseSqlRules.extractSubqueryBaseExpr(
              'SUBQUERY_VIGENCIA(TRUNC(SYSDATE))',
            ),
            'TRUNC(SYSDATE)',
          );
          expect(
            EventoValorReverseSqlRules.extractSubqueryBaseExpr(
              "SUBQUERY_VIGENCIA(TO_DATE('2026-12-20', 'YYYY-MM-DD'))",
            ),
            "TO_DATE('2026-12-20', 'YYYY-MM-DD')",
          );
          expect(EventoValorReverseSqlRules.formatDynamicSubqueryToken(''), '');
          expect(
            EventoValorReverseSqlRules.formatDynamicSubqueryToken(
              'TRUNC(SYSDATE)',
            ),
            'SUBQUERY_VIGENCIA(TRUNC(SYSDATE))',
          );

          // Modo MERGE (defecto): mismo día conserva MAX(FE_EFECTIVA_EVENTO) para UPDATE
          final sqlMergeSameDay =
              EventoValorReverseSqlRules.buildRuntimeEffectiveDateSubquery(
                tableName: 'SIR.EVENTOVALOR',
                baseDateExpr: "TO_DATE('2026-12-01', 'YYYY-MM-DD')",
                cdEventoSql: '550',
                deIndiceEventoSql: "'IDX_A'",
              );
          expect(
            sqlMergeSameDay,
            "NVL((SELECT CASE "
            "WHEN TRUNC(MAX(FE_EFECTIVA_EVENTO)) = TRUNC(TO_DATE('2026-12-01', 'YYYY-MM-DD')) "
            "THEN MAX(FE_EFECTIVA_EVENTO) "
            "ELSE GREATEST(TO_DATE('2026-12-01', 'YYYY-MM-DD'), MAX(FE_EFECTIVA_EVENTO) + 1) "
            "END FROM SIR.EVENTOVALOR WHERE CD_EVENTO = 550 AND DE_INDICE_EVENTO = 'IDX_A'), "
            "TO_DATE('2026-12-01', 'YYYY-MM-DD'))",
          );

          // Modo INSERT puro (reuseSameDayForMerge: false)
          final sqlNullIndex =
              EventoValorReverseSqlRules.buildRuntimeEffectiveDateSubquery(
                tableName: 'EVENTOVALOR',
                baseDateExpr: 'TRUNC(SYSDATE)',
                cdEventoSql: '550',
                deIndiceEventoSql: 'NULL',
                deIndiceIsNull: true,
                reuseSameDayForMerge: false,
              );
          expect(
            sqlNullIndex,
            'NVL((SELECT GREATEST(TRUNC(SYSDATE), MAX(FE_EFECTIVA_EVENTO) + 1) '
            'FROM EVENTOVALOR WHERE CD_EVENTO = 550 AND DE_INDICE_EVENTO IS NULL), '
            'TRUNC(SYSDATE))',
          );

          const cfg = ReverseSqlConfig(
            tables: [
              ReverseSqlTableConfig(
                dml: ReverseSqlDml.insert,
                name: 'SIR.EVENTOVALOR',
                setColumns: {
                  'FE_EFECTIVA_EVENTO': 'SUBQUERY_VIGENCIA(TRUNC(SYSDATE))',
                },
              ),
            ],
          );
          final parsed = ReverseSqlConfig.parseYaml(cfg.toYaml());
          expect(
            parsed.tables.first.setColumns['FE_EFECTIVA_EVENTO'],
            'SUBQUERY_VIGENCIA(TRUNC(SYSDATE))',
          );
        },
      );
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:proc_dynamic_sirweb/models/deploy_script_config.dart';
import 'package:proc_dynamic_sirweb/services/deploy_script_config_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DeployScriptConfig & DeployScriptTypeConfig', () {
    test(
      'ordena comandos en Inicio/Final respecto a Header y Footer libres',
      () {
        var typeCfg = DeployScriptTypeConfig.empty();
        typeCfg = typeCfg
            .withDirective(
              SqlScriptDirectivesCatalog.idDefine,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.off,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idSqlBlankLines,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.on,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idCommit,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.end,
              ),
            )
            .withDirective(
              SqlScriptDirectivesCatalog.idDefine,
              const ScriptDirectiveSetting(
                enabled: true,
                placement: ScriptCommandPlacement.start,
                mode: DirectiveValueMode.off,
              ),
            )
            .copyWith(
              customHeader: '-- HEADER PERSONALIZADO',
              customFooter: '-- FOOTER PERSONALIZADO',
            );

        final result = typeCfg.applyToScript(
          "SELECT 'OK' FROM DUAL;",
          DeployScriptArtifactType.sql,
        );

        expect(
          result,
          'SET DEFINE OFF\n'
          'SET SQLBLANKLINES ON\n'
          '-- HEADER PERSONALIZADO\n'
          "SELECT 'OK' FROM DUAL;\n"
          '-- FOOTER PERSONALIZADO\n'
          'COMMIT;\n',
        );
      },
    );

    test(
      'permite mover cualquier comando al Final (ej. SET DEFINE ON al final)',
      () {
        var typeCfg = DeployScriptTypeConfig.empty();
        typeCfg = typeCfg.withDirective(
          SqlScriptDirectivesCatalog.idDefine,
          const ScriptDirectiveSetting(
            enabled: true,
            placement: ScriptCommandPlacement.end,
            mode: DirectiveValueMode.on,
          ),
        );

        final result = typeCfg.applyToScript(
          'SELECT 1 FROM DUAL;',
          DeployScriptArtifactType.sql,
        );

        expect(result, 'SELECT 1 FROM DUAL;\nSET DEFINE ON\n');
      },
    );

    test(
      'SET SQLTERMINATOR OFF elimina ";" externo y agrega "/" respetando strings',
      () {
        var typeCfg = DeployScriptTypeConfig.empty().withDirective(
          SqlScriptDirectivesCatalog.idSqlTerminator,
          const ScriptDirectiveSetting(
            enabled: true,
            placement: ScriptCommandPlacement.start,
            mode: DirectiveValueMode.off,
          ),
        );

        const body = "INSERT INTO T (A) VALUES ('a;b');\nUPDATE T SET A = 'c';";
        final result = typeCfg.applyToScript(
          body,
          DeployScriptArtifactType.sql,
        );

        expect(
          result,
          'SET SQLTERMINATOR OFF\n'
          "INSERT INTO T (A) VALUES ('a;b')\n/\n"
          "UPDATE T SET A = 'c'\n/\n",
        );
      },
    );

    test(
      'SET SQLTERMINATOR con carácter "~" reemplaza ";" externo por "~"',
      () {
        var typeCfg = DeployScriptTypeConfig.empty().withDirective(
          SqlScriptDirectivesCatalog.idSqlTerminator,
          const ScriptDirectiveSetting(
            enabled: true,
            placement: ScriptCommandPlacement.start,
            mode: DirectiveValueMode.custom,
            customChar: '~',
          ),
        );

        const body = "INSERT INTO T (A) VALUES ('x;y');\nDELETE FROM T;";
        final result = typeCfg.applyToScript(
          body,
          DeployScriptArtifactType.rsql,
        );

        expect(
          result,
          'SET SQLTERMINATOR ~\n'
          "INSERT INTO T (A) VALUES ('x;y')~\n"
          'DELETE FROM T~\n',
        );
      },
    );

    test(
      'SET SQLTERMINATOR en RN preserva ";" igual que BLK (supportsSqlTerminatorTransform = false)',
      () {
        var typeCfg = DeployScriptTypeConfig.empty().withDirective(
          SqlScriptDirectivesCatalog.idSqlTerminator,
          const ScriptDirectiveSetting(
            enabled: true,
            placement: ScriptCommandPlacement.start,
            mode: DirectiveValueMode.off,
          ),
        );

        const body = '''DECLARE
  v_texto CLOB;
BEGIN
  v_texto := q'[RETURN 1;]';
  MERGE INTO SIR.PROCEDIMIENTODINAMICO T
  USING DUAL ON (T.CD_PROCEDIMIENTO = 'PR_1')
  WHEN MATCHED THEN UPDATE SET T.DE_TEXTO = v_texto;
END;
/
COMMIT;''';

        expect(
          DeployScriptArtifactType.rn.supportsSqlTerminatorTransform,
          isFalse,
        );

        final result = typeCfg.applyToScript(body, DeployScriptArtifactType.rn);

        expect(result, startsWith('SET SQLTERMINATOR OFF\n'));
        expect(result, contains('v_texto CLOB;'));
        expect(
          result,
          contains('WHEN MATCHED THEN UPDATE SET T.DE_TEXTO = v_texto;'),
        );
        expect(result, contains('END;\n/'));
        expect(result, endsWith('COMMIT;\n'));
      },
    );

    test('serializa y deserializa JSON preservando configuración por tipo', () {
      final config = DeployScriptConfig.empty()
          .copyWithType(
            DeployScriptArtifactType.rn,
            DeployScriptTypeConfig.empty()
                .withDirective(
                  SqlScriptDirectivesCatalog.idDefine,
                  const ScriptDirectiveSetting(
                    enabled: true,
                    placement: ScriptCommandPlacement.start,
                    mode: DirectiveValueMode.off,
                  ),
                )
                .copyWith(customHeader: '-- RN HDR', customFooter: '-- RN FTR'),
          )
          .copyWithType(
            DeployScriptArtifactType.pck,
            DeployScriptTypeConfig.empty().copyWith(customHeader: '-- PCK HDR'),
          );

      final jsonStr = config.toJsonString();
      final restored = DeployScriptConfig.fromJsonString(jsonStr);

      final rnCfg = restored.configFor(DeployScriptArtifactType.rn);
      expect(
        rnCfg.settingFor(SqlScriptDirectivesCatalog.idDefine).enabled,
        isTrue,
      );
      expect(rnCfg.customHeader, '-- RN HDR');
      expect(rnCfg.customFooter, '-- RN FTR');

      final pckCfg = restored.configFor(DeployScriptArtifactType.pck);
      expect(pckCfg.customHeader, '-- PCK HDR');
      expect(
        pckCfg.settingFor(SqlScriptDirectivesCatalog.idDefine).enabled,
        isFalse,
      );
    });

    test(
      'DeployScriptConfigService persiste y recarga en SharedPreferences',
      () async {
        SharedPreferences.setMockInitialValues({});
        final service = DeployScriptConfigService.instance;
        await service.resetAll();

        final custom = DeployScriptConfig.empty().copyWithType(
          DeployScriptArtifactType.sql,
          DeployScriptTypeConfig.empty()
              .withDirective(
                SqlScriptDirectivesCatalog.idSqlBlankLines,
                const ScriptDirectiveSetting(
                  enabled: true,
                  placement: ScriptCommandPlacement.start,
                  mode: DirectiveValueMode.on,
                ),
              )
              .copyWith(customHeader: '-- TEST HEADER'),
        );

        await service.save(custom);
        final reloaded = await service.ensureLoaded(forceReload: true);
        final sqlCfg = reloaded.configFor(DeployScriptArtifactType.sql);
        expect(sqlCfg.customHeader, '-- TEST HEADER');
        expect(
          sqlCfg.settingFor(SqlScriptDirectivesCatalog.idSqlBlankLines).enabled,
          isTrue,
        );
      },
    );

    test(
      'DeployScriptConfig.defaults() activa comandos por defecto para RN, SQL y RSQL',
      () {
        final defaults = DeployScriptConfig.defaults();

        for (final type in [
          DeployScriptArtifactType.sql,
          DeployScriptArtifactType.rsql,
        ]) {
          final result = defaults
              .configFor(type)
              .applyToScript("INSERT INTO T (A) VALUES ('x&y');", type);
          expect(
            result,
            'SET DEFINE OFF\n'
            'SET SQLTERMINATOR OFF\n'
            'SET SQLBLANKLINES ON\n'
            "INSERT INTO T (A) VALUES ('x&y')\n/\n"
            'SET SQLTERMINATOR ON\n',
            reason: 'Falló para $type',
          );
        }

        // RN tiene directivas por defecto activas, pero sin transformación de ";" (igual que BLK)
        final rnResult = defaults
            .configFor(DeployScriptArtifactType.rn)
            .applyToScript("BEGIN NULL; END;\n/", DeployScriptArtifactType.rn);
        expect(
          rnResult,
          'SET DEFINE OFF\n'
          'SET SQLTERMINATOR OFF\n'
          'SET SQLBLANKLINES ON\n'
          'BEGIN NULL; END;\n/\n'
          'SET SQLTERMINATOR ON\n',
        );

        // Otros tipos (ej. BLK) no tienen directivas activadas por defecto
        expect(
          defaults.configFor(DeployScriptArtifactType.blk).hasAnyActiveRule,
          isFalse,
        );
      },
    );

    test(
      'no duplica comandos si el Script SQL ya los contiene y respeta SET SQLTERMINATOR embebido',
      () {
        final defaults = DeployScriptConfig.defaults();
        const body = '''SET DEFINE OFF
SET SQLTERMINATOR OFF
SET SQLBLANKLINES ON
INSERT INTO T (A) VALUES ('1');
UPDATE T SET A = '2';
SET SQLTERMINATOR ON
SELECT 1 FROM DUAL;''';

        final result = defaults
            .configFor(DeployScriptArtifactType.sql)
            .applyToScript(body, DeployScriptArtifactType.sql);

        // No debe duplicar SET DEFINE OFF, SET SQLTERMINATOR OFF, SET SQLBLANKLINES ON ni SET SQLTERMINATOR ON
        expect('SET DEFINE OFF'.allMatches(result).length, 1);
        expect('SET SQLTERMINATOR OFF'.allMatches(result).length, 1);
        expect('SET SQLBLANKLINES ON'.allMatches(result).length, 1);
        expect('SET SQLTERMINATOR ON'.allMatches(result).length, 1);

        // Entre SET SQLTERMINATOR OFF y SET SQLTERMINATOR ON debe transformar ';' a '\n/'
        // Después de SET SQLTERMINATOR ON debe conservar ';'
        expect(
          result,
          'SET DEFINE OFF\n'
          'SET SQLTERMINATOR OFF\n'
          'SET SQLBLANKLINES ON\n'
          "INSERT INTO T (A) VALUES ('1')\n/\n"
          "UPDATE T SET A = '2'\n/\n"
          'SET SQLTERMINATOR ON\n'
          'SELECT 1 FROM DUAL;',
        );
      },
    );

    test(
      'si el script ya contiene solo SET SQLTERMINATOR OFF sin config activa, transforma ";" en "\\n/"',
      () {
        final emptyCfg = DeployScriptTypeConfig.empty();
        const body = '''SET SQLTERMINATOR OFF
INSERT INTO T (A) VALUES ('1');''';

        final result = emptyCfg.applyToScript(
          body,
          DeployScriptArtifactType.sql,
        );

        expect(
          result,
          'SET SQLTERMINATOR OFF\n'
          "INSERT INTO T (A) VALUES ('1')\n/",
        );
      },
    );
  });
}

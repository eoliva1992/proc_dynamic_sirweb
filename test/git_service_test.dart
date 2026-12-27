import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:proc_dynamic_sirweb/models/deploy_ticket.dart';
import 'package:proc_dynamic_sirweb/services/deploy_ticket_exporter_service.dart';
import 'package:proc_dynamic_sirweb/services/git_repository_config_service.dart';
import 'package:proc_dynamic_sirweb/services/git_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GitService - Formato de Rama Hotfix', () {
    test(
      'formatHotfixBranchName limpia caracteres especiales y formatea yymmdd',
      () {
        final date = DateTime(2026, 10, 27);
        expect(
          GitService.formatHotfixBranchName(
            numeroSolicitud: 'INC-330701',
            date: date,
          ),
          equals('hf_INC330701_261027'),
        );

        expect(
          GitService.formatHotfixBranchName(
            numeroSolicitud: '12345/ABC',
            date: date,
          ),
          equals('hf_12345ABC_261027'),
        );
      },
    );

    test(
      'evaluateHotfixBranchForTicket valida pertenencia por número de solicitud ignorando la fecha',
      () {
        final date = DateTime(2026, 12, 22);

        // Mismo ticket con fecha distinta -> pertenece al ticket actual, no alerta
        final sameTicketDiffDate = GitService.evaluateHotfixBranchForTicket(
          branchName: 'hf_INC330701_260101',
          numeroSolicitud: 'INC-330701',
          date: date,
        );
        expect(sameTicketDiffDate.belongsToCurrentTicket, isTrue);
        expect(sameTicketDiffDate.belongsToOtherTicket, isFalse);
        expect(
          sameTicketDiffDate.detectedBranchTicketToken,
          equals('INC330701'),
        );
        expect(
          sameTicketDiffDate.suggestedBranchName,
          equals('hf_INC330701_261222'),
        );

        // Case-insensitive -> no alerta
        final sameTicketLower = GitService.evaluateHotfixBranchForTicket(
          branchName: 'hf_inc330701_261027',
          numeroSolicitud: 'INC-330701',
          date: date,
        );
        expect(sameTicketLower.belongsToCurrentTicket, isTrue);
        expect(sameTicketLower.belongsToOtherTicket, isFalse);

        // Rama hotfix de otro ticket -> alerta y expone token detectado
        final otherTicket = GitService.evaluateHotfixBranchForTicket(
          branchName: 'hf_INC999999_261027',
          numeroSolicitud: 'INC-330701',
          date: date,
        );
        expect(otherTicket.belongsToCurrentTicket, isFalse);
        expect(otherTicket.belongsToOtherTicket, isTrue);
        expect(otherTicket.detectedBranchTicketToken, equals('INC999999'));
        expect(otherTicket.suggestedBranchName, equals('hf_INC330701_261222'));

        // Prefijo origin/ y hotfix/ también se normalizan
        final remoteOther = GitService.evaluateHotfixBranchForTicket(
          branchName: 'origin/hf_88888_261201',
          numeroSolicitud: '12345/ABC',
          date: date,
        );
        expect(remoteOther.belongsToOtherTicket, isTrue);
        expect(remoteOther.detectedBranchTicketToken, equals('88888'));

        final slashHotfixOther = GitService.evaluateHotfixBranchForTicket(
          branchName: 'hotfix/99999-fix',
          numeroSolicitud: '12345',
          date: date,
        );
        expect(slashHotfixOther.belongsToOtherTicket, isTrue);
        expect(slashHotfixOther.detectedBranchTicketToken, equals('99999'));

        // Rama no-hotfix personalizada -> no se marca como de otro ticket
        final customBranch = GitService.evaluateHotfixBranchForTicket(
          branchName: 'feature/ajustes-generales',
          numeroSolicitud: 'INC-330701',
          date: date,
        );
        expect(customBranch.belongsToOtherTicket, isFalse);
        expect(customBranch.detectedBranchTicketToken, isNull);

        // Número de solicitud vacío -> no alerta
        final emptyTicket = GitService.evaluateHotfixBranchForTicket(
          branchName: 'hf_INC999999_261027',
          numeroSolicitud: '   ',
          date: date,
        );
        expect(emptyTicket.belongsToOtherTicket, isFalse);
      },
    );

    test(
      'parseBranchList unifica locales y remotas, excluye master/main y prioriza rama chequeada',
      () {
        final branches = GitService.parseBranchList(
          localOutput: '''
master
main
hf_1001_261215
feature/ajustes
''',
          remoteOutput: '''
origin/HEAD
origin/master
origin/MAIN
origin/hf_1001_261215
origin/hf_remota_solo
''',
          currentBranch: 'feature/ajustes',
        );

        expect(
          branches.map((b) => b.name).toList(),
          equals(['feature/ajustes', 'hf_1001_261215', 'hf_remota_solo']),
        );
        expect(branches[0].isCurrent, isTrue);
        expect(branches[0].isLocal, isTrue);
        expect(branches[0].isRemote, isFalse);
        expect(branches[0].scopeLabel, equals('local'));

        expect(branches[1].isCurrent, isFalse);
        expect(branches[1].isLocal, isTrue);
        expect(branches[1].isRemote, isTrue);
        expect(branches[1].scopeLabel, equals('local + remota'));

        expect(branches[2].isCurrent, isFalse);
        expect(branches[2].isLocal, isFalse);
        expect(branches[2].isRemote, isTrue);
        expect(branches[2].scopeLabel, equals('remota'));
      },
    );

    test(
      'cleanRemoteErrorMessage traduce adecuadamente los errores de git ls-remote',
      () {
        expect(
          GitService.cleanRemoteErrorMessage('fatal: repository not found'),
          contains('El repositorio no existe'),
        );
        expect(
          GitService.cleanRemoteErrorMessage(
            'fatal: Authentication failed for ...',
          ),
          contains('Error de autenticación'),
        );
        expect(
          GitService.cleanRemoteErrorMessage(
            'fatal: could not read Username for ...',
          ),
          contains('Error de autenticación'),
        );
        expect(
          GitService.cleanRemoteErrorMessage(
            'fatal: Permission denied (publickey)',
          ),
          contains('Permiso denegado'),
        );
        expect(
          GitService.cleanRemoteErrorMessage(
            'fatal: unable to access \'https://foo\': Connection refused',
          ),
          contains('Conexión rechazada'),
        );
      },
    );

    test(
      'validateRemoteAccessToken valida inputs vacíos sin ejecutar proceso',
      () async {
        final res1 = await GitService.validateRemoteAccessToken(
          remoteUrl: '',
          personalAccessToken: 'token',
        );
        expect(res1.isValid, isFalse);
        expect(res1.message, contains('URL del repositorio'));

        final res2 = await GitService.validateRemoteAccessToken(
          remoteUrl: 'https://dev.azure.com/repo',
          personalAccessToken: '',
        );
        expect(res2.isValid, isFalse);
        expect(res2.message, contains('Personal Access Token'));
      },
    );

    test(
      'buildWebRepositoryUrl limpia credenciales, convierte SSH y agrega rama',
      () {
        expect(
          GitService.buildWebRepositoryUrl(
            remoteUrl:
                'https://humanoseguros@dev.azure.com/humanoseguros/SirWeb/_git/SirwebDB',
          ),
          equals('https://dev.azure.com/humanoseguros/SirWeb/_git/SirwebDB'),
        );
        expect(
          GitService.buildWebRepositoryUrl(
            remoteUrl:
                'https://humanoseguros@dev.azure.com/humanoseguros/SirWeb/_git/SirwebDB',
            branchName: 'hf_55101_14042026',
          ),
          equals(
            'https://dev.azure.com/humanoseguros/SirWeb/_git/SirwebDB?version=GBhf_55101_14042026',
          ),
        );
        expect(
          GitService.buildWebRepositoryUrl(
            remoteUrl: 'git@ssh.dev.azure.com:v3/org/proj/repo',
            branchName: 'main',
          ),
          equals('https://dev.azure.com/org/proj/_git/repo?version=GBmain'),
        );
        expect(
          GitService.buildWebRepositoryUrl(
            remoteUrl: 'git@github.com:org/repo.git',
            branchName: 'hf_100',
          ),
          equals('https://github.com/org/repo/tree/hf_100'),
        );
        expect(GitService.buildWebRepositoryUrl(remoteUrl: '   '), isEmpty);
      },
    );
  });

  group('GitRepositoryConfigService', () {
    test('guarda y recupera rutas de configuración y autenticación', () async {
      SharedPreferences.setMockInitialValues({});
      final service = GitRepositoryConfigService();

      var config = await service.getConfig();
      expect(config.isConfigured, isFalse);
      expect(config.isPushReady, isFalse);

      await service.saveConfig(
        rutaRepositorio: 'https://dev.azure.com/org/proj/_git/repo',
        rutaDirectorioLocal: 'C:\\Git\\Sirweb',
        authType: GitAuthType.token,
        personalAccessToken: 'my_pat_secret',
      );

      config = await service.getConfig();
      expect(config.isConfigured, isTrue);
      expect(config.isPushReady, isTrue);
      expect(
        config.rutaRepositorio,
        'https://dev.azure.com/org/proj/_git/repo',
      );
      expect(config.rutaDirectorioLocal, 'C:\\Git\\Sirweb');
      expect(config.authType, GitAuthType.token);
      expect(config.personalAccessToken, 'my_pat_secret');

      await service.clearConfig();
      config = await service.getConfig();
      expect(config.isConfigured, isFalse);
      expect(config.isPushReady, isFalse);
    });

    test(
      'persiste GitAuthType.system, gitUsername y saveAuthCredentials sin perder ruta local',
      () async {
        SharedPreferences.setMockInitialValues({});
        final service = GitRepositoryConfigService();

        await service.saveConfig(
          rutaRepositorio: 'https://dev.azure.com/org/proj/_git/repo',
          rutaDirectorioLocal: 'C:\\Git\\SirwebRepo',
          authType: GitAuthType.system,
          gitUsername: 'eoliva',
          personalAccessToken: '',
        );

        var config = await service.getConfig();
        expect(config.authType, GitAuthType.system);
        expect(config.gitUsername, 'eoliva');
        expect(config.isPushReady, isTrue);

        await service.saveAuthCredentials(
          authType: GitAuthType.token,
          gitUsername: 'eoliva_pat',
          personalAccessToken: 'secret_pat_999',
        );

        config = await service.getConfig();
        expect(config.rutaDirectorioLocal, 'C:\\Git\\SirwebRepo');
        expect(config.authType, GitAuthType.token);
        expect(config.gitUsername, 'eoliva_pat');
        expect(config.personalAccessToken, 'secret_pat_999');
      },
    );

    test(
      'resolveEffectiveLocalRepo ignora carpeta de archivos del ticket sin .git y prioriza ruta Git global u override por ticket',
      () async {
        SharedPreferences.setMockInitialValues({});
        final service = GitRepositoryConfigService();

        final exportFolder = await Directory.systemTemp.createTemp(
          'ticket_export_files_',
        );
        final globalGitRepo = await Directory.systemTemp.createTemp(
          'global_git_clone_',
        );
        final customTicketGitRepo = await Directory.systemTemp.createTemp(
          'ticket_git_clone_',
        );

        try {
          await Directory('${globalGitRepo.path}/.git').create();
          await Directory('${customTicketGitRepo.path}/.git').create();

          await service.saveConfig(
            rutaRepositorio: 'https://dev.azure.com/org/proj/_git/repo',
            rutaDirectorioLocal: globalGitRepo.path,
            authType: GitAuthType.system,
            personalAccessToken: '',
          );

          // Ticket cuya rutaDirectorioLocal apunta a carpeta de archivos (sin .git)
          final ticket = DeployTicket(
            id: 'tkt-101',
            numeroSolicitud: '101',
            tipoSolicitud: 'Hotfix',
            rutaDirectorioLocal: exportFolder.path,
          );

          // 1) Sin override por ticket -> debe tomar globalGitRepo y NO exportFolder
          var resolved = await service.resolveEffectiveLocalRepo(ticket);
          expect(resolved.path, equals(globalGitRepo.path));
          expect(resolved.isTicketOverride, isFalse);

          // 2) Con override por ticket -> debe tomar customTicketGitRepo sin tocar ticket.rutaDirectorioLocal
          await service.saveTicketLocalRepoOverride(
            'tkt-101',
            customTicketGitRepo.path,
          );
          resolved = await service.resolveEffectiveLocalRepo(ticket);
          expect(resolved.path, equals(customTicketGitRepo.path));
          expect(resolved.isTicketOverride, isTrue);
          expect(ticket.rutaDirectorioLocal, equals(exportFolder.path));

          // 3) Al limpiar override -> regresa a globalGitRepo
          await service.clearTicketLocalRepoOverride('tkt-101');
          resolved = await service.resolveEffectiveLocalRepo(ticket);
          expect(resolved.path, equals(globalGitRepo.path));
          expect(resolved.isTicketOverride, isFalse);
        } finally {
          if (await exportFolder.exists()) {
            await exportFolder.delete(recursive: true);
          }
          if (await globalGitRepo.exists()) {
            await globalGitRepo.delete(recursive: true);
          }
          if (await customTicketGitRepo.exists()) {
            await customTicketGitRepo.delete(recursive: true);
          }
        }
      },
    );

    test(
      'isAuthenticationError detecta mensajes comunes de fallo de credenciales Git',
      () {
        expect(
          GitService.isAuthenticationError(
            'fatal: Authentication failed for \'https://dev.azure.com/...\'',
          ),
          isTrue,
        );
        expect(
          GitService.isAuthenticationError(
            'fatal: could not read Username for \'https://github.com\': terminal prompts disabled',
          ),
          isTrue,
        );
        expect(
          GitService.isAuthenticationError(
            'TF400813: The user is not authorized to access this resource.',
          ),
          isTrue,
        );
        expect(
          GitService.isAuthenticationError(
            'git@github.com: Permission denied (publickey).',
          ),
          isTrue,
        );
        expect(
          GitService.isAuthenticationError('Everything up-to-date'),
          isFalse,
        );
      },
    );
  });

  group('GitService - Cancelación, Timeout y Sync con master', () {
    Future<void> runGitCmd(String cwd, List<String> args) async {
      final res = await Process.run('git', args, workingDirectory: cwd);
      expect(
        res.exitCode,
        equals(0),
        reason: 'git ${args.join(' ')} falló: ${res.stderr} ${res.stdout}',
      );
    }

    test(
      'GitCancelToken cancelado impide ejecutar comando y devuelve error limpio',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'git_cancel_test_',
        );
        try {
          final token = GitCancelToken()..cancel();
          final git = GitService(
            workingDirectory: tempDir.path,
            cancelToken: token,
          );
          final res = await git.runGit(['--version']);
          expect(res.isSuccess, isFalse);
          expect(res.exitCode, equals(-1));
          expect(res.stderr, contains('cancelada por el usuario'));
        } finally {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'detecta commits nuevos en origin/master y los integra en hotfix con merge --no-edit',
      () async {
        final root = await Directory.systemTemp.createTemp('git_sync_master_');
        final bareDir = Directory(
          '${root.path}${Platform.pathSeparator}remote.git',
        );
        final devADir = Directory('${root.path}${Platform.pathSeparator}devA');
        final devBDir = Directory('${root.path}${Platform.pathSeparator}devB');

        try {
          await bareDir.create();
          await runGitCmd(bareDir.path, ['init', '--bare']);

          await runGitCmd(root.path, ['clone', bareDir.path, devADir.path]);
          await runGitCmd(devADir.path, [
            'config',
            'user.email',
            'test@sirweb.local',
          ]);
          await runGitCmd(devADir.path, ['config', 'user.name', 'Test User']);
          await runGitCmd(devADir.path, ['checkout', '-b', 'master']);

          File(
            '${devADir.path}${Platform.pathSeparator}base.txt',
          ).writeAsStringSync('v1\n');
          await runGitCmd(devADir.path, ['add', '.']);
          await runGitCmd(devADir.path, ['commit', '-m', 'init master']);
          await runGitCmd(devADir.path, ['push', '-u', 'origin', 'master']);

          // Crear rama hotfix en devA
          await runGitCmd(devADir.path, ['checkout', '-b', 'hf_123_261215']);
          File(
            '${devADir.path}${Platform.pathSeparator}hotfix.sql',
          ).writeAsStringSync('SELECT 1 FROM DUAL;\n');
          await runGitCmd(devADir.path, ['add', '.']);
          await runGitCmd(devADir.path, ['commit', '-m', 'hotfix inicial']);

          // Otro desarrollador (devB) sube un cambio nuevo a master
          await runGitCmd(root.path, ['clone', bareDir.path, devBDir.path]);
          await runGitCmd(devBDir.path, [
            'config',
            'user.email',
            'other@sirweb.local',
          ]);
          await runGitCmd(devBDir.path, ['config', 'user.name', 'Other User']);
          await runGitCmd(devBDir.path, ['checkout', 'master']);
          File(
            '${devBDir.path}${Platform.pathSeparator}nuevo_master.sql',
          ).writeAsStringSync('SELECT 2 FROM DUAL;\n');
          await runGitCmd(devBDir.path, ['add', '.']);
          await runGitCmd(devBDir.path, ['commit', '-m', 'cambio en master']);
          await runGitCmd(devBDir.path, ['push', 'origin', 'master']);

          // En devA (en rama hotfix), GitService hace fetch de master, detecta 1 commit pendiente y hace merge
          final git = GitService(workingDirectory: devADir.path);
          final fetchRes = await git.fetch(
            branch: 'master',
            authType: GitAuthType.system,
          );
          expect(fetchRes.isSuccess, isTrue, reason: fetchRes.stderr);

          final pending = await git.countCommitsBetween(
            'HEAD',
            'origin/master',
          );
          expect(pending, equals(1));

          final mergeRes = await git.merge('origin/master', noEdit: true);
          expect(mergeRes.isSuccess, isTrue, reason: mergeRes.output);

          final pendingAfter = await git.countCommitsBetween(
            'HEAD',
            'origin/master',
          );
          expect(pendingAfter, equals(0));
          expect(
            File(
              '${devADir.path}${Platform.pathSeparator}nuevo_master.sql',
            ).existsSync(),
            isTrue,
          );
        } finally {
          if (await root.exists()) {
            await root.delete(recursive: true);
          }
        }
      },
    );

    test(
      'merge con conflicto falla y abortMerge deja el repositorio limpio',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'git_conflict_master_',
        );
        final bareDir = Directory(
          '${root.path}${Platform.pathSeparator}remote.git',
        );
        final devADir = Directory('${root.path}${Platform.pathSeparator}devA');
        final devBDir = Directory('${root.path}${Platform.pathSeparator}devB');

        try {
          await bareDir.create();
          await runGitCmd(bareDir.path, ['init', '--bare']);

          await runGitCmd(root.path, ['clone', bareDir.path, devADir.path]);
          await runGitCmd(devADir.path, [
            'config',
            'user.email',
            'test@sirweb.local',
          ]);
          await runGitCmd(devADir.path, ['config', 'user.name', 'Test User']);
          await runGitCmd(devADir.path, ['checkout', '-b', 'master']);

          File(
            '${devADir.path}${Platform.pathSeparator}shared.sql',
          ).writeAsStringSync('LINEA_ORIGINAL\n');
          await runGitCmd(devADir.path, ['add', '.']);
          await runGitCmd(devADir.path, ['commit', '-m', 'init']);
          await runGitCmd(devADir.path, ['push', '-u', 'origin', 'master']);

          await runGitCmd(devADir.path, ['checkout', '-b', 'hf_conflict']);
          File(
            '${devADir.path}${Platform.pathSeparator}shared.sql',
          ).writeAsStringSync('CAMBIO_HOTFIX\n');
          await runGitCmd(devADir.path, ['add', '.']);
          await runGitCmd(devADir.path, ['commit', '-m', 'cambio hotfix']);

          await runGitCmd(root.path, ['clone', bareDir.path, devBDir.path]);
          await runGitCmd(devBDir.path, [
            'config',
            'user.email',
            'other@sirweb.local',
          ]);
          await runGitCmd(devBDir.path, ['config', 'user.name', 'Other User']);
          await runGitCmd(devBDir.path, ['checkout', 'master']);
          File(
            '${devBDir.path}${Platform.pathSeparator}shared.sql',
          ).writeAsStringSync('CAMBIO_MASTER\n');
          await runGitCmd(devBDir.path, ['add', '.']);
          await runGitCmd(devBDir.path, ['commit', '-m', 'cambio master']);
          await runGitCmd(devBDir.path, ['push', 'origin', 'master']);

          final git = GitService(workingDirectory: devADir.path);
          expect(
            (await git.fetch(
              branch: 'master',
              authType: GitAuthType.system,
            )).isSuccess,
            isTrue,
          );

          final mergeRes = await git.merge('origin/master', noEdit: true);
          expect(mergeRes.isSuccess, isFalse);

          final abortRes = await git.abortMerge();
          expect(abortRes.isSuccess, isTrue, reason: abortRes.output);

          final statusRes = await git.status();
          expect(statusRes.stdout.trim(), isEmpty);
        } finally {
          if (await root.exists()) {
            await root.delete(recursive: true);
          }
        }
      },
    );
  });

  group('DeployTicketExporterService - exportarScriptsHotfix', () {
    test(
      'exporta scripts directos sin generar .xlsx ni paseambientescript',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('hotfix_test_');

        try {
          final ticket = DeployTicket(
            numeroSolicitud: '99999',
            tipoSolicitud: 'Hotfix',
            version: 1,
            sql: [
              DeployTicketScript(
                nombre: 'crear_columna',
                contenido: 'ALTER TABLE TEST ADD COL_A VARCHAR2(10);',
              ),
            ],
            bloqueLogico: [
              DeployTicketScript(
                nombre: 'actualizar_flag',
                contenido: 'UPDATE TEST SET COL_A = 1;',
              ),
            ],
          );

          final exporter = DeployTicketExporterService.instance;
          final exported = await exporter.exportarScriptsHotfix(
            ticket: ticket,
            targetDirectoryPath: tempDir.path,
          );

          expect(exported.length, equals(2));

          final fileNames = exported.map((f) => f.nombreArchivo).toList();
          expect(fileNames.any((n) => n.endsWith('.xlsx')), isFalse);
          expect(fileNames.any((n) => n.startsWith('pase_script_')), isFalse);
          expect(fileNames.any((n) => n.contains('crear_columna')), isTrue);
          expect(fileNames.any((n) => n.contains('actualizar_flag')), isTrue);

          // Comprobar que los archivos existen en disco
          for (final item in exported) {
            expect(File(item.rutaCompleta).existsSync(), isTrue);
          }
        } finally {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test(
      'exportarScriptsHotfix limpia extensiones .yml, .yaml y .sql en RSQL, SQL y BLK (con y sin split_file)',
      () async {
        final tempDir = await Directory.systemTemp.createTemp(
          'hotfix_rsql_ext_test_',
        );

        try {
          final now = DateTime.now();
          final fechaDdmmyyyy = DeployTicketExporterService.formatDateDdmmyyyy(
            now,
          );
          final fechaYmd = DeployTicketExporterService.formatDateYmd(now);

          const splitYaml = '''
dbconfig:
  tables:
    - dml: merge
      name: TABLA_A
      split_file: true
    - dml: insert
      name: TABLA_B
      split_file: true
''';

          final ticket = DeployTicket(
            numeroSolicitud: '10025',
            tipoSolicitud: 'Hotfix',
            version: 1,
            usuarioCrea: 'EOLIVA',
            sql: const [
              DeployTicketScript(
                nombre: 'migracion inicial.SQL',
                contenido: 'SELECT 1 FROM DUAL;',
              ),
            ],
            reverseSql: const [
              DeployTicketScript(nombre: 'config.yml', contenido: ''),
              DeployTicketScript(nombre: 'DATOS.YAML', contenido: splitYaml),
            ],
            bloqueLogico: const [
              DeployTicketScript(
                nombre: 'ajuste final.sql',
                contenido: 'NULL;',
              ),
            ],
          );

          final exporter = DeployTicketExporterService.instance;
          final exported = await exporter.exportarScriptsHotfix(
            ticket: ticket,
            targetDirectoryPath: tempDir.path,
          );

          final fileNames = exported.map((f) => f.nombreArchivo).toList();

          // Ningún nombre debe conservar .yml/.yaml ni doble .sql
          expect(
            fileNames.any((n) => n.toLowerCase().contains('.yml')),
            isFalse,
          );
          expect(
            fileNames.any((n) => n.toLowerCase().contains('.yaml')),
            isFalse,
          );
          expect(
            fileNames.any((n) => n.toLowerCase().contains('.sql-')),
            isFalse,
          );

          expect(
            fileNames,
            contains('01-eoliva-migracion_inicial-$fechaDdmmyyyy-V1.sql'),
          );
          expect(
            fileNames,
            contains('02-eoliva-configReverse$fechaDdmmyyyy-$fechaYmd-V1.sql'),
          );
          expect(
            fileNames,
            contains('03-eoliva-DATOSReverse$fechaDdmmyyyy-$fechaYmd-V1.sql'),
          );
          expect(
            fileNames,
            contains(
              '04-eoliva-DATOSReverse${fechaDdmmyyyy}P2-$fechaYmd-V1.sql',
            ),
          );
          expect(
            fileNames,
            contains(
              'block-eoliva-ajuste_final$fechaDdmmyyyy-$fechaYmd-V1.sql',
            ),
          );
        } finally {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        }
      },
    );

    test('createAndCheckoutBranch y resolveDefaultBaseBranch', () async {
      final tempDir = await Directory.systemTemp.createTemp('git_test_');
      try {
        final git = GitService(workingDirectory: tempDir.path);
        await git.runGit(['init', '-b', 'master']);
        await git.runGit(['config', 'user.name', 'Tester']);
        await git.runGit(['config', 'user.email', 'tester@example.com']);

        // Crear commit inicial en master
        final dummyFile = File('${tempDir.path}/README.md');
        await dummyFile.writeAsString('# Test Repo');
        await git.add('README.md');
        await git.commit('initial commit');

        final baseBranch = await git.resolveDefaultBaseBranch();
        expect(baseBranch, equals('master'));

        // Crear rama hotfix desde master
        final branchRes = await git.createAndCheckoutBranch(
          'hf_test_1',
          startPoint: baseBranch,
        );
        expect(branchRes.isSuccess, isTrue);

        final current = await git.getCurrentBranch();
        expect(current, equals('hf_test_1'));
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  });
}

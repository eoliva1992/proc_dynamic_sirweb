import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'app_log.dart';
import 'git_repository_config_service.dart';

/// Resultado de la ejecución de un comando Git
class GitCommandResult {
  final int exitCode;
  final String stdout;
  final String stderr;
  final String command;

  const GitCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.command,
  });

  bool get isSuccess => exitCode == 0;

  String get output => stdout.isNotEmpty ? stdout : stderr;

  @override
  String toString() =>
      'GitCommandResult(cmd: $command, exitCode: $exitCode, out: $stdout, err: $stderr)';
}

/// Registro estructurado de un comando Git ejecutado con fines de trazabilidad y consola
class GitCommandLog {
  final DateTime timestamp;
  final String command;
  final String? description;
  final int exitCode;
  final String stdout;
  final String stderr;
  final bool isSuccess;

  const GitCommandLog({
    required this.timestamp,
    required this.command,
    this.description,
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.isSuccess,
  });

  String get output => stdout.isNotEmpty ? stdout : stderr;
}

/// Callback para notificar comandos ejecutados por GitService
typedef GitCommandLogCallback = void Function(GitCommandLog log);

/// Servicio que encapsula operaciones Git mediante CLI local (`Process.run`).
///
/// Todas las operaciones se ejecutan dentro del directorio raíz local del repositorio
/// (`workingDirectory: rutaDirectorioLocal`).
class GitService {
  final String workingDirectory;
  final GitCommandLogCallback? onCommandLog;

  const GitService({required this.workingDirectory, this.onCommandLog});

  /// Ejecuta un comando git con los argumentos especificados
  Future<GitCommandResult> runGit(
    List<String> args, {
    Map<String, String>? environment,
    String? description,
  }) async {
    // Sanitizar token para que no aparezca en texto claro en logs ni consolas
    final sanitizedArgs = args.map((arg) {
      if (arg.contains('Authorization: Basic')) {
        return 'http.extraHeader=Authorization: Basic [REDACTED]';
      }
      return arg;
    }).toList();
    final cmdStr = 'git ${sanitizedArgs.join(' ')}';
    try {
      final env = <String, String>{'GIT_TERMINAL_PROMPT': '0', ...?environment};

      final result = await Process.run(
        'git',
        args,
        workingDirectory: workingDirectory,
        runInShell: true,
        environment: env,
      );

      final stdoutText = (result.stdout ?? '').toString().trim();
      final stderrText = (result.stderr ?? '').toString().trim();

      final cmdResult = GitCommandResult(
        exitCode: result.exitCode,
        stdout: stdoutText,
        stderr: stderrText,
        command: cmdStr,
      );

      final logEntry = GitCommandLog(
        timestamp: DateTime.now(),
        command: cmdStr,
        description: description,
        exitCode: result.exitCode,
        stdout: stdoutText,
        stderr: stderrText,
        isSuccess: cmdResult.isSuccess,
      );
      onCommandLog?.call(logEntry);

      if (!cmdResult.isSuccess) {
        AppLog.instance.warning(
          'Git fallo ($cmdStr): ${cmdResult.stderr}',
          source: 'GitService',
        );
      } else {
        AppLog.instance.info(
          'Git ok ($cmdStr): ${cmdResult.stdout}',
          source: 'GitService',
        );
      }
      return cmdResult;
    } catch (e) {
      final logEntry = GitCommandLog(
        timestamp: DateTime.now(),
        command: cmdStr,
        description: description,
        exitCode: -1,
        stdout: '',
        stderr: e.toString(),
        isSuccess: false,
      );
      onCommandLog?.call(logEntry);

      AppLog.instance.error(
        'Excepción al ejecutar $cmdStr: $e',
        source: 'GitService',
      );
      return GitCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: e.toString(),
        command: cmdStr,
      );
    }
  }

  /// Verifica si la CLI de Git está disponible en el PATH del sistema
  static Future<bool> isGitInstalled() async {
    try {
      final res = await Process.run('git', ['--version'], runInShell: true);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Verifica de forma síncrona si una ruta en disco contiene un repositorio Git (`.git`)
  static bool hasDotGitSync(String path) =>
      GitRepositoryConfigService.hasDotGitSync(path);

  /// Determina si la salida o stderr de un comando Git corresponde a un error de autenticación / credenciales.
  static bool isAuthenticationError(String outputOrStderr) {
    final lower = outputOrStderr.toLowerCase();
    if (lower.isEmpty) return false;
    const indicators = <String>[
      'authentication failed',
      'could not read username',
      'could not read password',
      'terminal prompts disabled',
      'invalid credentials',
      'bad credentials',
      'logon failed',
      'permission denied (publickey)',
      'permission denied, please try again',
      'host key verification failed',
      'http basic: access denied',
      'the requested url returned error: 401',
      'the requested url returned error: 403',
      'status code 401',
      'status code 403',
      'tf400813',
      'unauthorized',
      'error de autenticación',
    ];
    for (final marker in indicators) {
      if (lower.contains(marker)) return true;
    }
    if (RegExp(r'\b(401|403)\b').hasMatch(lower) &&
        (lower.contains('fatal:') ||
            lower.contains('remote:') ||
            lower.contains('http') ||
            lower.contains('auth'))) {
      return true;
    }
    return false;
  }

  static String _buildBasicAuthHeader({
    required String token,
    String? username,
  }) {
    final cleanUser = (username ?? '').trim().isEmpty
        ? 'pat'
        : username!.trim();
    final cleanPat = token.trim();
    final basicAuth = base64Encode(utf8.encode('$cleanUser:$cleanPat'));
    return 'http.extraHeader=Authorization: Basic $basicAuth';
  }

  /// Valida si el directorio configurado es un repositorio Git válido
  Future<bool> isGitRepository() async {
    if (workingDirectory.trim().isEmpty) return false;
    final dir = Directory(workingDirectory);
    if (!dir.existsSync()) return false;

    final res = await runGit(['rev-parse', '--is-inside-work-tree']);
    return res.isSuccess && res.stdout.toLowerCase().contains('true');
  }

  /// Obtiene la rama actual activa
  Future<String?> getCurrentBranch() async {
    final res = await runGit(['rev-parse', '--abbrev-ref', 'HEAD']);
    if (res.isSuccess && res.stdout.isNotEmpty) {
      return res.stdout.trim();
    }
    return null;
  }

  /// Verifica si una rama ya existe localmente
  Future<bool> branchExists(String branchName) async {
    final res = await runGit(['branch', '--list', branchName]);
    return res.isSuccess && res.stdout.trim().isNotEmpty;
  }

  /// Determina si la rama base principal local es `master` o `main`
  Future<String> resolveDefaultBaseBranch() async {
    if (await branchExists('master')) return 'master';
    if (await branchExists('main')) return 'main';
    // Si ninguna existe con list, probar rev-parse
    final resMaster = await runGit(['rev-parse', '--verify', 'master']);
    if (resMaster.isSuccess) return 'master';
    final resMain = await runGit(['rev-parse', '--verify', 'main']);
    if (resMain.isSuccess) return 'main';
    return 'master';
  }

  /// Cambia a una rama existente
  Future<GitCommandResult> checkout(
    String branchName, {
    String? description,
  }) async {
    return runGit([
      'checkout',
      branchName,
    ], description: description ?? 'Cambiando a la rama $branchName');
  }

  /// Crea una nueva rama y se posiciona en ella (`git checkout -b <branchName>`)
  ///
  /// Opcionalmente permite especificar [startPoint] (por ejemplo 'master' o 'main').
  Future<GitCommandResult> createAndCheckoutBranch(
    String branchName, {
    String? startPoint,
    String? description,
  }) async {
    final args = ['checkout', '-b', branchName];
    if (startPoint != null && startPoint.trim().isNotEmpty) {
      args.add(startPoint.trim());
    }
    final desc =
        description ??
        (startPoint != null && startPoint.trim().isNotEmpty
            ? 'Creando y posicionando en rama $branchName desde $startPoint'
            : 'Creando y posicionando en rama $branchName');
    return runGit(args, description: desc);
  }

  /// Agrega archivos al staging (`git add <path>`)
  Future<GitCommandResult> add(String path, {String? description}) async {
    return runGit([
      'add',
      path,
    ], description: description ?? 'Añadiendo archivos al staging ($path)');
  }

  /// Agrega una lista de archivos individuales al staging
  Future<GitCommandResult> addFiles(
    List<String> relativePaths, {
    String? description,
  }) async {
    return runGit(
      ['add', '--', ...relativePaths],
      description:
          description ??
          'Añadiendo ${relativePaths.length} archivo(s) al commit (git add)',
    );
  }

  /// Realiza un commit con el mensaje indicado
  Future<GitCommandResult> commit(String message, {String? description}) async {
    return runGit([
      'commit',
      '-m',
      message,
    ], description: description ?? 'Creando commit con los cambios preparados');
  }

  /// Configura o actualiza la URL del remoto `origin` si se proporciona `remoteUrl`
  Future<GitCommandResult> syncRemoteOrigin(
    String remoteUrl, {
    String? description,
  }) async {
    final cleanUrl = remoteUrl.trim();
    if (cleanUrl.isEmpty) {
      return GitCommandResult(
        exitCode: 0,
        stdout: 'No remoteUrl specified',
        stderr: '',
        command: 'syncRemoteOrigin',
      );
    }

    final remotes = await runGit(['remote']);
    final hasOrigin = remotes.stdout.split(RegExp(r'\r?\n')).contains('origin');

    if (hasOrigin) {
      return runGit(
        ['remote', 'set-url', 'origin', cleanUrl],
        description:
            description ?? 'Actualizando URL del repositorio remoto origin',
      );
    } else {
      return runGit([
        'remote',
        'add',
        'origin',
        cleanUrl,
      ], description: description ?? 'Configurando repositorio remoto origin');
    }
  }

  /// Ejecuta un pull desde el remoto (`git pull <remote> <branch>`) con soporte
  /// para autenticación segura (PAT / SSH / Sistema GCM).
  Future<GitCommandResult> pull({
    String remote = 'origin',
    String? branch,
    String? remoteUrl,
    GitAuthType authType = GitAuthType.token,
    String? username,
    String? token,
    String? description,
  }) async {
    if (remoteUrl != null && remoteUrl.trim().isNotEmpty) {
      await syncRemoteOrigin(remoteUrl.trim());
    }

    final args = <String>[];
    final env = <String, String>{'GIT_TERMINAL_PROMPT': '0'};

    if (authType == GitAuthType.token &&
        token != null &&
        token.trim().isNotEmpty) {
      args.addAll([
        '-c',
        _buildBasicAuthHeader(token: token, username: username),
      ]);
    } else if (authType == GitAuthType.ssh) {
      env['GIT_SSH_COMMAND'] = 'ssh -o BatchMode=yes';
    } else if (authType == GitAuthType.system) {
      env['GIT_TERMINAL_PROMPT'] = '1';
      env['GCM_INTERACTIVE'] = 'always';
    }

    args.addAll(['pull', remote]);
    if (branch != null && branch.trim().isNotEmpty) {
      args.add(branch.trim());
    }

    final desc =
        description ??
        (branch != null
            ? 'Realizando actualización a la rama $branch ($remote)'
            : 'Realizando actualización desde el remoto $remote (git pull)');

    return runGit(args, environment: env, description: desc);
  }

  /// Hace push de la rama actual o especificada al remoto (`git push -u origin <branchName>`)
  ///
  /// Soporta autorización mediante:
  /// - `GitAuthType.token` (Personal Access Token): inyecta un encabezado HTTP efímero
  ///   `Authorization: Basic <base64>` sin exponer el token de forma permanente en .git/config.
  /// - `GitAuthType.ssh`: ejecuta con `GIT_SSH_COMMAND: 'ssh -o BatchMode=yes'` para evitar prompts.
  /// - `GitAuthType.system`: permite a Git Credential Manager / navegador abrir login interactivo.
  Future<GitCommandResult> push({
    required String branchName,
    String remote = 'origin',
    String? remoteUrl,
    GitAuthType authType = GitAuthType.token,
    String? username,
    String? token,
    String? description,
  }) async {
    // Si se especificó una URL remota, sincronizarla previamente con el remoto
    if (remoteUrl != null && remoteUrl.trim().isNotEmpty) {
      await syncRemoteOrigin(remoteUrl.trim());
    }

    final args = <String>[];
    final env = <String, String>{'GIT_TERMINAL_PROMPT': '0'};

    if (authType == GitAuthType.token &&
        token != null &&
        token.trim().isNotEmpty) {
      args.addAll([
        '-c',
        _buildBasicAuthHeader(token: token, username: username),
      ]);
    } else if (authType == GitAuthType.ssh) {
      env['GIT_SSH_COMMAND'] = 'ssh -o BatchMode=yes';
    } else if (authType == GitAuthType.system) {
      env['GIT_TERMINAL_PROMPT'] = '1';
      env['GCM_INTERACTIVE'] = 'always';
    }

    args.addAll(['push', '-u', remote, branchName]);
    final desc =
        description ??
        'Subiendo rama hotfix $branchName al servidor remoto origin (git push)';
    return runGit(args, environment: env, description: desc);
  }

  /// Obtiene el estado resumido del repositorio (`git status --short`)
  Future<GitCommandResult> status() async {
    return runGit(['status', '--short']);
  }

  /// Sanitiza el número de solicitud y genera el nombre oficial sugerido:
  /// `hf_{numeroSolicitud_sanitizado}_{yymmdd}`
  static String formatHotfixBranchName({
    required String numeroSolicitud,
    DateTime? date,
  }) {
    final sanitizedSol = numeroSolicitud
        .replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')
        .trim();
    final d = date ?? DateTime.now();
    final yy = (d.year % 100).toString().padLeft(2, '0');
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    final dateStr = '$yy$mm$dd';

    final base = sanitizedSol.isNotEmpty ? sanitizedSol : 'ticket';
    return 'hf_${base}_$dateStr';
  }

  /// Construye una URL web navegable para abrir el repositorio remoto en el navegador,
  /// limpiando credenciales embebidas o formatos SSH y apuntando opcionalmente a [branchName].
  static String buildWebRepositoryUrl({
    required String remoteUrl,
    String? branchName,
  }) {
    var raw = remoteUrl.trim();
    if (raw.isEmpty) return '';

    // 1. Convertir formatos SSH comunes a HTTPS
    final azureSsh = RegExp(
      r'^(?:ssh://)?git@ssh\.dev\.azure\.com:v3/([^/]+)/([^/]+)/(.+?)(?:\.git)?$',
      caseSensitive: false,
    ).firstMatch(raw);
    if (azureSsh != null) {
      raw =
          'https://dev.azure.com/${azureSsh.group(1)}/${azureSsh.group(2)}/_git/${azureSsh.group(3)}';
    } else {
      final scpSsh = RegExp(r'^git@([^:]+):(.+?)(?:\.git)?$').firstMatch(raw);
      if (scpSsh != null) {
        raw = 'https://${scpSsh.group(1)}/${scpSsh.group(2)}';
      } else if (raw.startsWith('ssh://')) {
        final sshUri = Uri.tryParse(raw);
        if (sshUri != null && sshUri.host.isNotEmpty) {
          final cleanPath = sshUri.path.replaceFirst(RegExp(r'\.git$'), '');
          raw = 'https://${sshUri.host}$cleanPath';
        }
      }
    }

    if (!raw.startsWith('http://') && !raw.startsWith('https://')) {
      raw = 'https://$raw';
    }

    // 2. Limpiar userInfo (ej: https://humanoseguros@dev.azure.com/...) y sufijos .git / barras finales
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.host.isEmpty) return '';

    var cleanPath = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    if (!cleanPath.contains('/_git/')) {
      cleanPath = cleanPath.replaceFirst(RegExp(r'\.git$'), '');
    }

    final baseUri = Uri(
      scheme: parsed.scheme,
      host: parsed.host,
      port: parsed.hasPort ? parsed.port : null,
      path: cleanPath,
    );

    final cleanBranch = branchName?.trim() ?? '';
    if (cleanBranch.isEmpty) {
      return baseUri.toString();
    }

    final hostLower = parsed.host.toLowerCase();
    if (hostLower.contains('dev.azure.com') ||
        hostLower.contains('visualstudio.com') ||
        cleanPath.contains('/_git/')) {
      return baseUri
          .replace(queryParameters: {'version': 'GB$cleanBranch'})
          .toString();
    }
    if (hostLower.contains('github.com')) {
      final encodedBranch = cleanBranch
          .split('/')
          .map(Uri.encodeComponent)
          .join('/');
      return '${baseUri.toString()}/tree/$encodedBranch';
    }
    if (hostLower.contains('gitlab')) {
      final encodedBranch = cleanBranch
          .split('/')
          .map(Uri.encodeComponent)
          .join('/');
      return '${baseUri.toString()}/-/tree/$encodedBranch';
    }

    return baseUri.toString();
  }

  /// Limpia y traduce un mensaje de error devuelto por `git ls-remote`
  static String cleanRemoteErrorMessage(String stderr) {
    final lower = stderr.toLowerCase();
    if (lower.contains('repository not found') || lower.contains('not found')) {
      return 'El repositorio no existe o no se tiene acceso a la URL proporcionada.';
    }
    if (lower.contains('authentication failed') ||
        lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('could not read username')) {
      return 'Error de autenticación. El token (PAT) o credencial es inválido o no tiene permisos.';
    }
    if (lower.contains('permission denied')) {
      return 'Permiso denegado por el servidor remoto.';
    }
    if (lower.contains('could not resolve host') ||
        lower.contains('name or service not known')) {
      return 'No se pudo resolver el host del servidor. Comprueba la conexión o la URL.';
    }
    if (lower.contains('connection timed out') || lower.contains('timed out')) {
      return 'Tiempo de espera agotado al conectar con el servidor remoto.';
    }
    if (lower.contains('connection refused')) {
      return 'Conexión rechazada por el servidor remoto.';
    }
    if (lower.contains('unable to access')) {
      // Extraer fragmento útil si existe
      final match = RegExp(
        r"unable to access '.*?': (.*)",
        caseSensitive: false,
      ).firstMatch(stderr);
      if (match != null && match.groupCount >= 1) {
        return 'No se pudo acceder al remoto: ${match.group(1)?.trim()}';
      }
      return 'No se pudo acceder a la URL del repositorio.';
    }

    // Si tiene líneas fatal: extraer la línea
    final fatalLine = stderr
        .split(RegExp(r'\r?\n'))
        .firstWhere(
          (l) => l.trim().toLowerCase().startsWith('fatal:'),
          orElse: () => '',
        );
    if (fatalLine.isNotEmpty) {
      return fatalLine
          .replaceFirst(RegExp(r'fatal:\s*', caseSensitive: false), '')
          .trim();
    }

    final trimmed = stderr.trim();
    return trimmed.isNotEmpty
        ? trimmed
        : 'Error desconocido al validar acceso al repositorio.';
  }

  /// Valida la validez de un Personal Access Token (PAT) o credenciales contra un repositorio remoto
  /// ejecutando `git ls-remote --heads <url>` sin necesidad de que el repositorio esté clonado previamente.
  static Future<GitRemoteValidationResult> validateRemoteAccessToken({
    required String remoteUrl,
    required String personalAccessToken,
    String? username,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedUrl = remoteUrl.trim();
    final trimmedPat = personalAccessToken.trim();

    if (trimmedUrl.isEmpty) {
      return const GitRemoteValidationResult(
        isValid: false,
        message: 'La URL del repositorio remoto no puede estar vacía.',
      );
    }

    if (trimmedPat.isEmpty) {
      return const GitRemoteValidationResult(
        isValid: false,
        message: 'El Personal Access Token (PAT) no puede estar vacío.',
      );
    }

    final args = <String>[
      '-c',
      _buildBasicAuthHeader(token: trimmedPat, username: username),
      'ls-remote',
      '--heads',
      trimmedUrl,
    ];

    return _executeLsRemote(
      args: args,
      environment: const {'GIT_TERMINAL_PROMPT': '0'},
      timeout: timeout,
    );
  }

  /// Valida acceso al repositorio remoto mediante clave SSH local (`BatchMode=yes`).
  static Future<GitRemoteValidationResult> validateSshAccess({
    required String remoteUrl,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final trimmedUrl = remoteUrl.trim();
    if (trimmedUrl.isEmpty) {
      return const GitRemoteValidationResult(
        isValid: false,
        message: 'La URL SSH del repositorio remoto no puede estar vacía.',
      );
    }

    return _executeLsRemote(
      args: ['ls-remote', '--heads', trimmedUrl],
      environment: const {
        'GIT_TERMINAL_PROMPT': '0',
        'GIT_SSH_COMMAND': 'ssh -o BatchMode=yes',
      },
      timeout: timeout,
    );
  }

  /// Lanza autenticación interactiva usando el gestor de credenciales del sistema
  /// (Git Credential Manager / ventana OAuth de navegador en Windows) mediante `git ls-remote`.
  static Future<GitRemoteValidationResult> authenticateInteractiveWithSystem({
    required String remoteUrl,
    Duration timeout = const Duration(minutes: 2),
  }) async {
    final trimmedUrl = remoteUrl.trim();
    if (trimmedUrl.isEmpty) {
      return const GitRemoteValidationResult(
        isValid: false,
        message: 'La URL del repositorio remoto no puede estar vacía.',
      );
    }

    return _executeLsRemote(
      args: ['ls-remote', '--heads', trimmedUrl],
      environment: const {
        'GIT_TERMINAL_PROMPT': '1',
        'GCM_INTERACTIVE': 'always',
      },
      timeout: timeout,
    );
  }

  static Future<GitRemoteValidationResult> _executeLsRemote({
    required List<String> args,
    required Map<String, String> environment,
    required Duration timeout,
  }) async {
    try {
      final processResult = await Process.run(
        'git',
        args,
        runInShell: true,
        environment: environment,
      ).timeout(timeout);

      final isSuccess = processResult.exitCode == 0;
      final stdout = (processResult.stdout ?? '').toString();
      final stderr = (processResult.stderr ?? '').toString();

      if (isSuccess) {
        final branches = stdout
            .split(RegExp(r'\r?\n'))
            .where((l) => l.contains('refs/heads/'))
            .map((l) => l.split('refs/heads/').last.trim())
            .where((b) => b.isNotEmpty)
            .toList();

        final branchSummary = branches.isNotEmpty
            ? 'Conexión verificada (${branches.length} rama${branches.length == 1 ? '' : 's'} disponible${branches.length == 1 ? '' : 's'})'
            : 'Conexión verificada con éxito.';

        return GitRemoteValidationResult(
          isValid: true,
          message: branchSummary,
          detectedBranches: branches,
        );
      } else {
        final cleanedError = cleanRemoteErrorMessage(stderr);
        return GitRemoteValidationResult(
          isValid: false,
          message: cleanedError,
          rawError: stderr,
        );
      }
    } on TimeoutException {
      return const GitRemoteValidationResult(
        isValid: false,
        message:
            'Tiempo de espera agotado al intentar conectar o completar el inicio de sesión.',
      );
    } catch (e) {
      return GitRemoteValidationResult(
        isValid: false,
        message: 'Error al ejecutar git ls-remote: $e',
      );
    }
  }
}

/// Resultado de la validación remota de credenciales y URL Git
class GitRemoteValidationResult {
  final bool isValid;
  final String message;
  final String? rawError;
  final List<String> detectedBranches;

  const GitRemoteValidationResult({
    required this.isValid,
    required this.message,
    this.rawError,
    this.detectedBranches = const [],
  });
}

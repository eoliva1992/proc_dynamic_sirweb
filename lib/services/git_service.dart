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

/// Token cooperativo para cancelar comandos Git en curso (terminando el proceso activo).
class GitCancelToken {
  bool _cancelled = false;
  final Set<Process> _activeProcesses = <Process>{};
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  void attach(Process process) {
    if (_cancelled) {
      _terminateProcessTree(process);
      return;
    }
    _activeProcesses.add(process);
  }

  void detach(Process process) {
    _activeProcesses.remove(process);
  }

  /// Cancela el token y termina cualquier proceso Git activo asociado.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;

    final processes = List<Process>.from(_activeProcesses);
    _activeProcesses.clear();
    for (final p in processes) {
      _terminateProcessTree(p);
    }

    final listeners = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } catch (_) {}
    }
  }

  static void _terminateProcessTree(Process process) {
    if (Platform.isWindows) {
      try {
        Process.run('taskkill', ['/F', '/T', '/PID', '${process.pid}']);
      } catch (_) {}
    }
    try {
      process.kill();
    } catch (_) {}
  }
}

/// Representa una rama Git disponible (local, remota o ambas) para selección en UI.
class GitBranchOption {
  final String name;
  final bool isLocal;
  final bool isRemote;
  final bool isCurrent;

  const GitBranchOption({
    required this.name,
    required this.isLocal,
    required this.isRemote,
    this.isCurrent = false,
  });

  /// Etiqueta compacta del origen de la rama.
  String get scopeLabel {
    if (isLocal && isRemote) return 'local + remota';
    if (isLocal) return 'local';
    return 'remota';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GitBranchOption &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          isLocal == other.isLocal &&
          isRemote == other.isRemote &&
          isCurrent == other.isCurrent;

  @override
  int get hashCode => Object.hash(name, isLocal, isRemote, isCurrent);

  @override
  String toString() =>
      'GitBranchOption(name: $name, local: $isLocal, remote: $isRemote, current: $isCurrent)';
}

/// Resultado de validar si una rama hotfix corresponde al número de solicitud
/// del ticket actual según la nomenclatura `hf_{ticket}_{yymmdd}` (ignorando la fecha).
class HotfixBranchTicketCheck {
  final String branchName;
  final String expectedTicketToken;
  final String? detectedBranchTicketToken;
  final bool belongsToCurrentTicket;
  final bool belongsToOtherTicket;
  final String suggestedBranchName;

  const HotfixBranchTicketCheck({
    required this.branchName,
    required this.expectedTicketToken,
    required this.detectedBranchTicketToken,
    required this.belongsToCurrentTicket,
    required this.belongsToOtherTicket,
    required this.suggestedBranchName,
  });

  @override
  String toString() =>
      'HotfixBranchTicketCheck(branch: $branchName, expected: $expectedTicketToken, detected: $detectedBranchTicketToken, current: $belongsToCurrentTicket, other: $belongsToOtherTicket)';
}

/// Servicio que encapsula operaciones Git mediante CLI local (`Process.run`).
///
/// Todas las operaciones se ejecutan dentro del directorio raíz local del repositorio
/// (`workingDirectory: rutaDirectorioLocal`).
class GitService {
  /// Ramas protegidas excluidas por defecto para evitar push accidental.
  static const Set<String> protectedBranches = {'master', 'main'};

  /// Indica si el nombre de rama corresponde a una rama protegida (`master`/`main`).
  static bool isProtectedBranch(String branchName) {
    final normalized = branchName.trim().toLowerCase();
    return normalized.isNotEmpty && protectedBranches.contains(normalized);
  }

  /// Timeout por defecto para comandos Git locales.
  static const Duration defaultLocalTimeout = Duration(seconds: 60);

  /// Timeout por defecto para comandos Git remotos (fetch/pull/push).
  static const Duration defaultRemoteTimeout = Duration(seconds: 120);

  final String workingDirectory;
  final GitCommandLogCallback? onCommandLog;
  final GitCancelToken? cancelToken;

  const GitService({
    required this.workingDirectory,
    this.onCommandLog,
    this.cancelToken,
  });

  /// Ejecuta un comando git con los argumentos especificados, con soporte de
  /// timeout y cancelación cooperativa mediante [GitCancelToken].
  Future<GitCommandResult> runGit(
    List<String> args, {
    Map<String, String>? environment,
    String? description,
    Duration timeout = defaultLocalTimeout,
    GitCancelToken? cancelToken,
  }) async {
    final effectiveToken = cancelToken ?? this.cancelToken;

    // Sanitizar token para que no aparezca en texto claro en logs ni consolas
    final sanitizedArgs = args.map((arg) {
      if (arg.contains('Authorization: Basic')) {
        return 'http.extraHeader=Authorization: Basic [REDACTED]';
      }
      return arg;
    }).toList();
    final cmdStr = 'git ${sanitizedArgs.join(' ')}';

    if (effectiveToken?.isCancelled == true) {
      const cancelMsg = 'Operación Git cancelada por el usuario.';
      final logEntry = GitCommandLog(
        timestamp: DateTime.now(),
        command: cmdStr,
        description: description,
        exitCode: -1,
        stdout: '',
        stderr: cancelMsg,
        isSuccess: false,
      );
      onCommandLog?.call(logEntry);
      return GitCommandResult(
        exitCode: -1,
        stdout: '',
        stderr: cancelMsg,
        command: cmdStr,
      );
    }

    Process? process;
    var timedOut = false;
    try {
      final env = <String, String>{'GIT_TERMINAL_PROMPT': '0', ...?environment};

      process = await Process.start(
        'git',
        args,
        workingDirectory: workingDirectory,
        runInShell: true,
        environment: env,
      );

      final activeProcess = process;
      effectiveToken?.attach(activeProcess);

      // Evitar bloqueos si git espera entrada interactiva por stdin
      try {
        await activeProcess.stdin.close();
      } catch (_) {}

      final stdoutFuture = activeProcess.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final stderrFuture = activeProcess.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();

      int exitCode;
      try {
        exitCode = await activeProcess.exitCode.timeout(timeout);
      } on TimeoutException {
        timedOut = true;
        GitCancelToken._terminateProcessTree(activeProcess);
        exitCode = -1;
      }

      effectiveToken?.detach(activeProcess);

      final stdoutText = (await stdoutFuture.timeout(
        const Duration(seconds: 2),
        onTimeout: () => '',
      )).trim();
      var stderrText = (await stderrFuture.timeout(
        const Duration(seconds: 2),
        onTimeout: () => '',
      )).trim();

      if (effectiveToken?.isCancelled == true) {
        exitCode = -1;
        stderrText = 'Operación Git cancelada por el usuario.';
      } else if (timedOut) {
        final timeoutDetail =
            'Tiempo de espera agotado (${timeout.inSeconds}s) al ejecutar "$cmdStr". '
            'Verifica la conectividad o si Git está esperando autenticación interactiva.';
        stderrText = stderrText.isEmpty
            ? timeoutDetail
            : '$timeoutDetail\n$stderrText';
      }

      final cmdResult = GitCommandResult(
        exitCode: exitCode,
        stdout: stdoutText,
        stderr: stderrText,
        command: cmdStr,
      );

      final logEntry = GitCommandLog(
        timestamp: DateTime.now(),
        command: cmdStr,
        description: description,
        exitCode: exitCode,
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
      if (process != null) {
        effectiveToken?.detach(process);
      }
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

  /// Parsea y unifica las ramas locales y remotas en una lista ordenada de [GitBranchOption].
  ///
  /// - Descarta referencias simbólicas (`HEAD`, `<remote>/HEAD`, flechas `->`).
  /// - Unifica ramas existentes tanto localmente como en `<remote>/`.
  /// - Excluye de forma insensible a mayúsculas las ramas indicadas en [excludedBranches]
  ///   (por defecto `master` y `main`).
  /// - Ordena priorizando la rama actual (`isCurrent`), luego ramas locales y orden alfabético.
  static List<GitBranchOption> parseBranchList({
    required String localOutput,
    required String remoteOutput,
    String? currentBranch,
    String remote = 'origin',
    Set<String> excludedBranches = protectedBranches,
  }) {
    final excludedLower = excludedBranches
        .map((b) => b.trim().toLowerCase())
        .where((b) => b.isNotEmpty)
        .toSet();
    final activeBranch = currentBranch?.trim();
    final remotePrefix = '${remote.trim()}/';

    final localSet = <String>{};
    final remoteSet = <String>{};
    final allNames = <String>{};

    bool isIgnored(String name) {
      if (name.isEmpty) return true;
      if (name == 'HEAD' || name.contains('->')) return true;
      if (name.startsWith('(') && name.endsWith(')')) return true;
      return excludedLower.contains(name.toLowerCase());
    }

    for (final rawLine in localOutput.split(RegExp(r'\r?\n'))) {
      var name = rawLine.trim();
      if (name.startsWith('* ')) {
        name = name.substring(2).trim();
      } else if (name.startsWith('+ ')) {
        name = name.substring(2).trim();
      }
      if (isIgnored(name)) continue;
      localSet.add(name);
      allNames.add(name);
    }

    for (final rawLine in remoteOutput.split(RegExp(r'\r?\n'))) {
      var name = rawLine.trim();
      if (name.isEmpty || name.contains('->')) continue;
      if (name == remote.trim() || name == '${remote.trim()}/HEAD') continue;
      if (remotePrefix.length > 1 && name.startsWith(remotePrefix)) {
        name = name.substring(remotePrefix.length).trim();
      } else if (name.startsWith('remotes/$remotePrefix')) {
        name = name.substring('remotes/$remotePrefix'.length).trim();
      }
      if (isIgnored(name)) continue;
      remoteSet.add(name);
      allNames.add(name);
    }

    final options = allNames
        .map(
          (name) => GitBranchOption(
            name: name,
            isLocal: localSet.contains(name),
            isRemote: remoteSet.contains(name),
            isCurrent:
                activeBranch != null &&
                activeBranch.isNotEmpty &&
                activeBranch != 'HEAD' &&
                name == activeBranch,
          ),
        )
        .toList();

    options.sort((a, b) {
      if (a.isCurrent != b.isCurrent) return a.isCurrent ? -1 : 1;
      if (a.isLocal != b.isLocal) return a.isLocal ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

    return options;
  }

  /// Lista las ramas disponibles (locales y refs remotas de [remote]).
  ///
  /// Por defecto excluye ramas protegidas (`master`, `main`).
  Future<List<GitBranchOption>> listAvailableBranches({
    bool excludeProtected = true,
    String remote = 'origin',
  }) async {
    final current = await getCurrentBranch();
    final localRes = await runGit([
      'for-each-ref',
      '--format=%(refname:short)',
      'refs/heads',
    ]);
    final remoteRes = await runGit([
      'for-each-ref',
      '--format=%(refname:short)',
      'refs/remotes/$remote',
    ]);

    return parseBranchList(
      localOutput: localRes.isSuccess ? localRes.stdout : '',
      remoteOutput: remoteRes.isSuccess ? remoteRes.stdout : '',
      currentBranch: current,
      remote: remote,
      excludedBranches: excludeProtected ? protectedBranches : const {},
    );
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

  /// Crea una rama local con tracking a partir de una rama remota existente
  /// (`git checkout --track <remote>/<branchName>`).
  Future<GitCommandResult> checkoutRemoteBranch(
    String branchName, {
    String remote = 'origin',
    String? description,
  }) async {
    return runGit(
      ['checkout', '--track', '$remote/$branchName'],
      description:
          description ??
          'Creando seguimiento local para la rama remota $remote/$branchName',
    );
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

  /// Actualiza referencias remotas (`git fetch --prune <remote> [branch]`) con soporte
  /// para autenticación segura (PAT / SSH / Sistema GCM).
  Future<GitCommandResult> fetch({
    String remote = 'origin',
    String? branch,
    String? remoteUrl,
    GitAuthType authType = GitAuthType.token,
    String? username,
    String? token,
    String? description,
    Duration timeout = defaultRemoteTimeout,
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

    args.addAll(['fetch', '--prune', remote]);
    if (branch != null && branch.trim().isNotEmpty) {
      args.add(branch.trim());
    }
    final desc =
        description ??
        (branch != null && branch.trim().isNotEmpty
            ? 'Actualizando referencia remota $remote/${branch.trim()} (git fetch)'
            : 'Actualizando referencias de ramas remotas ($remote) (git fetch --prune)');

    return runGit(args, environment: env, description: desc, timeout: timeout);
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
    Duration timeout = defaultRemoteTimeout,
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

    return runGit(args, environment: env, description: desc, timeout: timeout);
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
    Duration timeout = defaultRemoteTimeout,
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
    return runGit(args, environment: env, description: desc, timeout: timeout);
  }

  /// Cuenta cuántos commits existen en [toRef] que aún no están incluidos en [fromRef]
  /// (`git rev-list --count <fromRef>..<toRef>`).
  /// Devuelve `null` si el comando falla (por ejemplo, si alguna referencia no existe).
  Future<int?> countCommitsBetween(
    String fromRef,
    String toRef, {
    String? description,
  }) async {
    final res = await runGit(
      ['rev-list', '--count', '$fromRef..$toRef'],
      description:
          description ??
          'Verificando commits pendientes de $toRef respecto a $fromRef',
    );
    if (!res.isSuccess) return null;
    return int.tryParse(res.stdout.trim());
  }

  /// Combina (merge) [sourceRef] dentro de la rama actual (`git merge [--no-edit] <sourceRef>`).
  Future<GitCommandResult> merge(
    String sourceRef, {
    bool noEdit = true,
    String? description,
  }) async {
    final args = <String>['merge'];
    if (noEdit) {
      args.add('--no-edit');
    }
    args.add(sourceRef);
    return runGit(
      args,
      description:
          description ??
          'Integrando cambios de $sourceRef en la rama actual (git merge)',
    );
  }

  /// Aborta un merge en progreso (`git merge --abort`) para dejar el árbol de trabajo limpio.
  Future<GitCommandResult> abortMerge({String? description}) async {
    return runGit(
      ['merge', '--abort'],
      description:
          description ?? 'Abortando merge con conflictos (git merge --abort)',
    );
  }

  /// Obtiene el estado resumido del repositorio (`git status --short`)
  Future<GitCommandResult> status() async {
    return runGit(['status', '--short']);
  }

  /// Sanitiza un número de solicitud conservando únicamente caracteres alfanuméricos.
  static String sanitizeTicketToken(String numeroSolicitud) {
    return numeroSolicitud.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '').trim();
  }

  /// Sanitiza el número de solicitud y genera el nombre oficial sugerido:
  /// `hf_{numeroSolicitud_sanitizado}_{yymmdd}`
  static String formatHotfixBranchName({
    required String numeroSolicitud,
    DateTime? date,
  }) {
    final sanitizedSol = sanitizeTicketToken(numeroSolicitud);
    final d = date ?? DateTime.now();
    final yy = (d.year % 100).toString().padLeft(2, '0');
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    final dateStr = '$yy$mm$dd';

    final base = sanitizedSol.isNotEmpty ? sanitizedSol : 'ticket';
    return 'hf_${base}_$dateStr';
  }

  /// Evalúa si [branchName] es una rama hotfix (`hf_{ticket}_{yymmdd}` o `hotfix/{ticket}...`)
  /// correspondiente a [numeroSolicitud] ignorando la fecha `yymmdd`.
  ///
  /// - Si la rama es una hotfix con el mismo token sanitizado del ticket → `belongsToCurrentTicket = true`.
  /// - Si la rama es una hotfix con un token distinto → `belongsToOtherTicket = true` y se expone
  ///   `detectedBranchTicketToken`.
  /// - Si [numeroSolicitud] está vacío o la rama no sigue el patrón hotfix → `belongsToOtherTicket = false`.
  static HotfixBranchTicketCheck evaluateHotfixBranchForTicket({
    required String branchName,
    required String numeroSolicitud,
    DateTime? date,
  }) {
    var normalized = branchName.trim();
    normalized = normalized.replaceFirst(
      RegExp(
        r'^(?:refs/heads/|refs/remotes/origin/|origin/)',
        caseSensitive: false,
      ),
      '',
    );

    final expectedToken = sanitizeTicketToken(numeroSolicitud);
    final suggested = formatHotfixBranchName(
      numeroSolicitud: numeroSolicitud,
      date: date,
    );

    if (normalized.isEmpty || expectedToken.isEmpty) {
      return HotfixBranchTicketCheck(
        branchName: normalized,
        expectedTicketToken: expectedToken,
        detectedBranchTicketToken: null,
        belongsToCurrentTicket: false,
        belongsToOtherTicket: false,
        suggestedBranchName: suggested,
      );
    }

    final hfMatch =
        RegExp(
          r'^hf_([a-zA-Z0-9]+)(?:_\d{6})?(?:_.*)?$',
          caseSensitive: false,
        ).firstMatch(normalized) ??
        RegExp(
          r'^hotfix/([a-zA-Z0-9]+)(?:[_/-].*)?$',
          caseSensitive: false,
        ).firstMatch(normalized);

    if (hfMatch != null) {
      final detectedToken = hfMatch.group(1)!;
      final matchesCurrent =
          detectedToken.toLowerCase() == expectedToken.toLowerCase();
      return HotfixBranchTicketCheck(
        branchName: normalized,
        expectedTicketToken: expectedToken,
        detectedBranchTicketToken: detectedToken,
        belongsToCurrentTicket: matchesCurrent,
        belongsToOtherTicket: !matchesCurrent,
        suggestedBranchName: suggested,
      );
    }

    final sanitizedBranch = sanitizeTicketToken(normalized).toLowerCase();
    final containsTicket = sanitizedBranch.contains(
      expectedToken.toLowerCase(),
    );
    return HotfixBranchTicketCheck(
      branchName: normalized,
      expectedTicketToken: expectedToken,
      detectedBranchTicketToken: null,
      belongsToCurrentTicket: containsTicket,
      belongsToOtherTicket: false,
      suggestedBranchName: suggested,
    );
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
